import AppKit
import SwiftUI
import WebKit

// The map itself, for GraphitreeShots. The other pictures draw SwiftUI, which leaves web pages out:
//
//   GraphitreeShots map <out.png> [-mapLayout links|circle|rings|areas] [-width 1200] [-height 800]
//
// It shows the projects, or one level further in with each of these, added in this order:
// `-mapProject work/shop`, `-mapFolder src/cart`, `-mapFile work/shop/src/cart/cart.ts`.
// The legend and the card that says where you are go in the bottom corners, as in the window, and
// `-mapSelect src/cart` puts that one's drawer in the top right.

@MainActor
func shootMap(output: URL) async throws {
    let defaults = UserDefaults.standard
    let settle = defaults.double(forKey: "settle") > 0 ? defaults.double(forKey: "settle") : 4
    let size = NSSize(
        width: defaults.double(forKey: "width") > 0 ? defaults.double(forKey: "width") : 1200,
        height: defaults.double(forKey: "height") > 0 ? defaults.double(forKey: "height") : 800
    )
    let model = try await openModel()
    let layout = defaults.string(forKey: "mapLayout").flatMap(GraphLayout.init(rawValue:)) ?? .links
    guard var level = await model.rootLevel() else { throw ShotError(message: "the map has nothing to open on") }
    for step in ["mapProject", "mapFolder", "mapFile"].compactMap({ defaults.string(forKey: $0) }) {
        guard let next = await model.childLevel(of: level, nodeID: step) else { throw ShotError(message: "there's nothing inside \(step)") }
        level = next
    }
    let scene = layout.needsRingScene ? await model.ringScene(at: level, showHidden: false) : await model.scene(at: level, showHidden: false)
    guard let scene, !scene.nodes.isEmpty else { throw ShotError(message: "the map has nothing at \(level)") }
    print(scene.summary(at: level) + " " + scene.groups.map { "\($0.label) \($0.count)" }.joined(separator: ", "))

    GraphCanvas.page = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("App/Resources/graph.html")
    var problem: String?
    let canvas = GraphCanvas(
        scene: scene, sceneID: "shot", place: "shot", layout: layout, showsLabels: true, isolatedGroup: nil, focus: nil, fitRequest: 0, zoom: nil,
        insets: GraphInsets(left: 20, right: 20, top: 20, bottom: 20), reducesMotion: true, isReviewing: false, spotlight: nil,
        onEvent: { if case .failed(let message) = $0 { problem = message } }
    )
    let hosting = NSHostingView(rootView: canvas.frame(width: size.width, height: size.height))
    hosting.frame = NSRect(origin: .zero, size: size)
    // Far off every screen, because a page in a window that was never ordered in doesn't draw.
    let window = NSWindow(contentRect: NSRect(origin: NSPoint(x: -20_000, y: -20_000), size: size), styleMask: [.borderless], backing: .buffered, defer: false)
    window.contentView = hosting
    window.isReleasedWhenClosed = false
    hosting.layoutSubtreeIfNeeded()
    guard let page = webView(in: hosting) else { throw ShotError(message: "the map has no page") }
    let always = Selector(("_setWindowOcclusionDetectionEnabled:"))
    if page.responds(to: always) { page.perform(always, with: nil) }
    window.orderBack(nil)
    try await Task.sleep(for: .seconds(settle))
    if let problem { throw ShotError(message: problem) }

    let picture = try await page.takeSnapshot(configuration: nil)
    let legend = scene.groups.count >= 2 ? try drawn(MapLegend(scene: scene, isolated: .constant(nil))) : NSImage()
    let card = try drawn(MapLevelCard(title: await model.title(of: level), scene: scene, level: level))
    var drawer = NSImage()
    if let picked = defaults.string(forKey: "mapSelect") {
        guard let node = scene.nodes.first(where: { $0.id == picked }), let snapshot = model.snapshot else {
            throw ShotError(message: "\(picked) isn't on the map here")
        }
        drawer = try drawn(SelectionDrawer(
            node: node, project: level == .projects ? picked : nil, snapshot: snapshot, canOpen: await model.childLevel(of: level, nodeID: picked) != nil,
            drill: {}, openList: { _ in }, review: { _ in }
        ).environment(model), width: 332)
    }
    let drawn = NSImage(size: size, flipped: false) { frame in
        NSColor(Palette.ink).setFill()
        frame.fill()
        picture.draw(in: frame)
        legend.draw(at: NSPoint(x: 16, y: 16), from: .zero, operation: .sourceOver, fraction: 1)
        card.draw(at: NSPoint(x: size.width - card.size.width - 16, y: 16), from: .zero, operation: .sourceOver, fraction: 1)
        drawer.draw(at: NSPoint(x: size.width - drawer.size.width - 16, y: size.height - drawer.size.height - 16), from: .zero, operation: .sourceOver, fraction: 1)
        return true
    }
    guard let data = drawn.tiffRepresentation, let png = NSBitmapImageRep(data: data)?.representation(using: .png, properties: [:]) else {
        throw ShotError(message: "couldn't encode the PNG")
    }
    try png.write(to: output)
    print("wrote \(output.path)")
}

/// A piece of the window, as wide as the window has it: 216 for its side columns. Glass can't be
/// drawn this way, so it's on a plain panel.
@MainActor
func drawn(_ piece: some View, width: CGFloat = 216, onPanel: Bool = true) throws -> NSImage {
    let panel = piece.background(onPanel ? Palette.panel : .clear, in: RoundedRectangle(cornerRadius: 14, style: .continuous)).frame(width: width)
    let hosting = NSHostingView(rootView: panel.environment(\.colorScheme, .dark))
    hosting.appearance = NSAppearance(named: .darkAqua)
    hosting.frame = NSRect(origin: .zero, size: hosting.fittingSize)
    let window = SharpWindow(contentRect: hosting.frame, styleMask: [.borderless], backing: .buffered, defer: false)
    window.contentView = hosting
    window.isReleasedWhenClosed = false
    hosting.layoutSubtreeIfNeeded()
    let image = NSImage(size: hosting.bounds.size)
    guard let bitmap = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) else { throw ShotError(message: "couldn't draw the map's corners") }
    hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
    image.addRepresentation(bitmap)
    return image
}

@MainActor
func webView(in view: NSView) -> WKWebView? {
    (view as? WKWebView) ?? view.subviews.lazy.compactMap { webView(in: $0) }.first
}

/// Draws at `-scale`, whatever display is plugged in: 1 unless it's given.
final class SharpWindow: NSWindow {
    static var scale: CGFloat { max(1, UserDefaults.standard.double(forKey: "scale")) }
    override var backingScaleFactor: CGFloat { Self.scale }
}
