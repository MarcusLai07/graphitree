import AppKit
import SwiftUI
import WebKit

// The front page's pictures of the map. Scripts/readme-pictures.sh draws them and puts them in docs/images.
//
//   GraphitreeShots film <folder> [-width 960] [-height 540] [-scale 2]
//
// The map as a film: from every project into one, into a folder, and into a file. The map does the
// moving: it flies to a dot, as when you look for one, and comes in on the next level, as it does
// between findings. Writes `<level>-<frame>.png`, 15 a second, and `map.png`, the first level with
// nothing over it. The page's clock stands still between frames, so the film is as smooth however
// long a picture takes.
//
//   GraphitreeShots card <out.png> -cardMap <map.png>
//
// The 1280 × 640 card that shows where the repo's link is shared, uploaded in GitHub's settings.

private struct FilmLevel {
    var title: String
    /// What the camera flies to at the end, if there's a level after this one.
    var opens: String?
    var step: String?
    /// How long it stays, in frames.
    var stays: Int
}

@MainActor
func shootFilm(folder: URL) async throws {
    let levels = [
        FilmLevel(title: "Every project", opens: "work/shop", step: nil, stays: 26),
        FilmLevel(title: "One project", opens: "src/cart", step: "work/shop", stays: 20),
        FilmLevel(title: "One folder", opens: "work/shop/src/cart/cart.ts", step: "src/cart", stays: 20),
        FilmLevel(title: "One file, down to its functions", opens: nil, step: "work/shop/src/cart/cart.ts", stays: 36),
    ]
    let defaults = UserDefaults.standard
    let size = NSSize(
        width: defaults.double(forKey: "width") > 0 ? defaults.double(forKey: "width") : 960,
        height: defaults.double(forKey: "height") > 0 ? defaults.double(forKey: "height") : 540
    )
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let model = try await openModel()
    guard var level = await model.rootLevel() else { throw ShotError(message: "the map has nothing to open on") }

    GraphCanvas.page = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("App/Resources/graph.html")
    let page = try await offscreenMap(size: size)
    try await page.evaluateJavaScript("""
    (() => {
      let now = performance.now(), queue = [];
      const start = Date.now() - now;
      performance.now = () => now;
      Date.now = () => start + now;
      window.requestAnimationFrame = (step) => queue.push(step);
      window.cancelAnimationFrame = (id) => { queue[id - 1] = null; };
      window.filmTick = (ms) => {
        now += ms;
        const due = queue;
        queue = [];
        for (const step of due) step?.(now);
      };
    })(); void 0
    """)
    try await page.evaluateJavaScript("window.studio.setMotion(true); void 0")

    for (index, part) in levels.enumerated() {
        if let step = part.step {
            guard let next = await model.childLevel(of: level, nodeID: step) else { throw ShotError(message: "there's nothing inside \(step)") }
            level = next
        }
        guard let scene = await model.ringScene(at: level, showHidden: false), !scene.nodes.isEmpty else { throw ShotError(message: "the map has nothing at \(level)") }
        let json = String(decoding: try JSONEncoder().encode(scene), as: UTF8.self)
        try await page.evaluateJavaScript("window.studio.render(\(json), 'rings', \(index > 0), false); void 0")
        let title = try drawn(FilmTitle(text: part.title), width: 460, onPanel: false)
        let legend = scene.groups.count >= 2 ? try drawn(MapLegend(scene: scene, isolated: .constant(nil))) : NSImage()
        let card = try drawn(MapLevelCard(title: await model.title(of: level), scene: scene, level: level))

        var frame = 0
        func shoot(_ count: Int, over milliseconds: Double) async throws {
            for _ in 0..<count {
                // Twice, because the map asks for its next picture from inside a step.
                try await page.evaluateJavaScript("window.filmTick(\(milliseconds / Double(count))); window.filmTick(0); void 0")
                let picture = try await page.takeSnapshot(configuration: nil)
                if index == 0, frame == 12 { try framed(picture, size: size).write(to: folder.appendingPathComponent("map.png")) }
                try framed(picture, size: size, title: title, legend: legend, card: card)
                    .write(to: folder.appendingPathComponent(String(format: "%d-%03d.png", index, frame)))
                frame += 1
            }
        }
        // Coming in, staying, and flying on. The map's own times are 420 and 500 ms.
        if index > 0 { try await shoot(15, over: 430) }
        try await shoot(part.stays, over: Double(part.stays) * 1000 / 15)
        if let opens = part.opens {
            guard scene.nodes.contains(where: { $0.id == opens }) else { throw ShotError(message: "\(opens) isn't on the map here") }
            let quoted = String(decoding: try JSONEncoder().encode(opens), as: UTF8.self)
            try await page.evaluateJavaScript("window.studio.focus(\(quoted)); void 0")
            try await shoot(17, over: 500)
        }
        print("\(part.title): \(frame) frames")
    }
}

/// The map's page with nothing on it yet, in a window far off every screen (see MapShot.swift).
@MainActor
private func offscreenMap(size: NSSize) async throws -> WKWebView {
    var problem: String?
    let canvas = GraphCanvas(
        scene: nil, sceneID: "film", place: "film", layout: .rings, showsLabels: true, isolatedGroup: nil, focus: nil, fitRequest: 0, zoom: nil,
        insets: GraphInsets(left: 20, right: 20, top: 34, bottom: 34), reducesMotion: false, isReviewing: false, spotlight: nil,
        onEvent: { if case .failed(let message) = $0 { problem = message } }
    )
    let hosting = NSHostingView(rootView: canvas.frame(width: size.width, height: size.height))
    hosting.frame = NSRect(origin: .zero, size: size)
    let window = SharpWindow(contentRect: NSRect(origin: NSPoint(x: -20_000, y: -20_000), size: size), styleMask: [.borderless], backing: .buffered, defer: false)
    window.contentView = hosting
    window.isReleasedWhenClosed = false
    hosting.layoutSubtreeIfNeeded()
    guard let page = webView(in: hosting) else { throw ShotError(message: "the map has no page") }
    let always = Selector(("_setWindowOcclusionDetectionEnabled:"))
    if page.responds(to: always) { page.perform(always, with: nil) }
    window.orderBack(nil)
    try await Task.sleep(for: .seconds(2))
    if let problem { throw ShotError(message: problem) }
    return page
}

/// What the camera is in, over the map's top corner.
private struct FilmTitle: View {
    let text: String
    var body: some View {
        Text(text)
            .font(.system(size: 21, weight: .semibold))
            .foregroundStyle(Palette.gold)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

@MainActor
private func framed(_ picture: NSImage, size: NSSize, title: NSImage = NSImage(), legend: NSImage = NSImage(), card: NSImage = NSImage()) throws -> Data {
    let scale = SharpWindow.scale
    guard let bitmap = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: Int(size.width * scale), pixelsHigh: Int(size.height * scale), bitsPerSample: 8,
        samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
    ) else { throw ShotError(message: "couldn't make a bitmap") }
    bitmap.size = size
    NSGraphicsContext.saveGraphicsState()
    defer { NSGraphicsContext.restoreGraphicsState() }
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
    NSColor(Palette.ink).setFill()
    NSRect(origin: .zero, size: size).fill()
    picture.draw(in: NSRect(origin: .zero, size: size))
    legend.draw(at: NSPoint(x: 16, y: 16), from: .zero, operation: .sourceOver, fraction: 1)
    card.draw(at: NSPoint(x: size.width - card.size.width - 16, y: 16), from: .zero, operation: .sourceOver, fraction: 1)
    title.draw(at: NSPoint(x: 22, y: size.height - title.size.height - 18), from: .zero, operation: .sourceOver, fraction: 1)
    guard let png = bitmap.representation(using: .png, properties: [:]) else { throw ShotError(message: "couldn't encode the PNG") }
    return png
}

@MainActor
func shootCard(output: URL) throws {
    guard let path = UserDefaults.standard.string(forKey: "cardMap"), let map = NSImage(contentsOfFile: path),
          let icon = NSImage(contentsOfFile: "docs/images/icon.png") else { throw ShotError(message: "card needs -cardMap <map.png>, and docs/images/icon.png") }
    let size = NSSize(width: 1280, height: 640)
    let hosting = NSHostingView(rootView: ShareCard(icon: icon, map: map).frame(width: size.width, height: size.height).environment(\.colorScheme, .dark))
    hosting.frame = NSRect(origin: .zero, size: size)
    hosting.layoutSubtreeIfNeeded()
    guard let bitmap = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: 1280, pixelsHigh: 640, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
        colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
    ) else { throw ShotError(message: "couldn't make a bitmap") }
    hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
    guard let png = bitmap.representation(using: .png, properties: [:]) else { throw ShotError(message: "couldn't encode the PNG") }
    try png.write(to: output)
    print("wrote \(output.path)")
}

private struct ShareCard: View {
    let icon: NSImage
    let map: NSImage

    var body: some View {
        ZStack(alignment: .leading) {
            Palette.ink
            // The map runs off the right edge, and fades out behind the words.
            Image(nsImage: map).resizable().scaledToFit().frame(height: 700)
                .mask(LinearGradient(stops: [.init(color: .clear, location: 0.1), .init(color: .black, location: 0.3)], startPoint: .leading, endPoint: .trailing))
                .offset(x: 290)
            VStack(alignment: .leading, spacing: 0) {
                Image(nsImage: icon).resizable().frame(width: 116, height: 116)
                Text("Graphitree").font(.system(size: 76, weight: .bold)).padding(.top, 26)
                Text("All your code as one map,\nand your AI tools can ask it.")
                    .font(.system(size: 29, weight: .medium)).foregroundStyle(.white.opacity(0.82)).lineSpacing(5).padding(.top, 8)
                Text("NATIVE MAC APP  ·  FREE  ·  OPEN SOURCE")
                    .font(.system(size: 15, weight: .bold)).tracking(1.6).foregroundStyle(Palette.gold).padding(.top, 44)
            }
            .foregroundStyle(.white)
            .padding(.leading, 64)
        }
        .frame(width: 1280, height: 640)
        .clipped()
    }
}
