import SwiftUI
import WebKit

enum GraphLayout: String, CaseIterable, Identifiable {
    case links, circle, rings, areas

    var id: String { rawValue }

    var title: String {
        switch self {
        case .links: return "Links"
        case .circle: return "Circle"
        case .rings: return "Rings"
        case .areas: return "Areas"
        }
    }

    var symbol: String {
        switch self {
        case .links: return "point.3.filled.connected.trianglepath.dotted"
        case .circle: return "circle.dotted"
        case .rings: return "circle.circle"
        case .areas: return "circle.grid.cross"
        }
    }

    /// Rings draw a level with its children's children, so they need their own scene.
    var needsRingScene: Bool { self == .rings }
}

/// A request to select a node and move the camera onto it, once it's drawn.
struct GraphFocus: Equatable {
    let id: String
    var movesCamera = true
    let token = UUID()
}

/// A request to zoom one step.
struct GraphZoom: Equatable {
    let zoomsIn: Bool
    let token = UUID()
}

/// How much of the canvas the floating panels cover, so the graph centres in what's left.
struct GraphInsets: Equatable, Encodable {
    var left: Double
    var right: Double
    var top: Double
    var bottom: Double
}

enum GraphCanvasEvent {
    case select(String)
    case clear
    case drill(String)
    case failed(String)
    /// A scene was drawn in full, so an earlier failure no longer covers what's on screen.
    case rendered
}

/// Draws a `GraphScene`. Everything renderer-specific stays behind this view and its events,
/// so a Metal implementation can replace it without touching `GraphView`.
struct GraphCanvas: NSViewRepresentable {
    let scene: GraphScene?
    let sceneID: String
    /// What the scene is a picture of. A new scene of the same place keeps the view and the selection.
    let place: String
    let layout: GraphLayout
    let showsLabels: Bool
    let isolatedGroup: Int?
    let focus: GraphFocus?
    let fitRequest: Int
    let zoom: GraphZoom?
    let insets: GraphInsets
    let reducesMotion: Bool
    let isReviewing: Bool
    let spotlight: [String]?
    let onEvent: (GraphCanvasEvent) -> Void

    /// Where the page is. The picture tool has no bundle, so it says where.
    static var page = Bundle.main.url(forResource: "graph", withExtension: "html")

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.userContentController.add(context.coordinator, name: "studio")
        if let page = Self.page {
            let server = CanvasPageServer(directory: page.deletingLastPathComponent())
            configuration.setURLSchemeHandler(server, forURLScheme: CanvasPageServer.scheme)
        }
        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.setValue(false, forKey: "drawsBackground")
        webView.appearance = NSAppearance(named: .darkAqua)
        #if DEBUG
        webView.isInspectable = true
        #endif
        context.coordinator.webView = webView
        if Self.page != nil {
            webView.load(URLRequest(url: CanvasPageServer.pageURL))
        }
        return webView
    }

    func updateNSView(_ webView: WKWebView, context: Context) {
        context.coordinator.onEvent = onEvent
        context.coordinator.update(
            scene: scene,
            sceneID: sceneID,
            place: place,
            layout: layout,
            showsLabels: showsLabels,
            isolatedGroup: isolatedGroup,
            focus: focus,
            fitRequest: fitRequest,
            zoom: zoom,
            insets: insets,
            reducesMotion: reducesMotion,
            isReviewing: isReviewing,
            spotlight: spotlight
        )
    }

    static func dismantleNSView(_ webView: WKWebView, coordinator: Coordinator) {
        webView.configuration.userContentController.removeScriptMessageHandler(forName: "studio")
    }

    @MainActor
    final class Coordinator: NSObject, WKScriptMessageHandler {
        weak var webView: WKWebView?
        var onEvent: ((GraphCanvasEvent) -> Void)?

        private var isReady = false
        private var scene: GraphScene?
        private var sceneID = ""
        private var renderedSceneID: String?
        private var place = ""
        private var rendered: (scene: GraphScene, place: String)?
        private var renderedRingScene = false
        private var layout = GraphLayout.links
        private var sentLayout: GraphLayout?
        private var showsLabels = true
        private var sentLabels: Bool?
        private var isolatedGroup: Int?
        private var sentIsolation: Int?
        private var focus: GraphFocus?
        private var sentFocus: GraphFocus?
        private var fitRequest = 0
        private var sentFit = 0
        private var zoom: GraphZoom?
        private var sentZoom: GraphZoom?
        private var insets = GraphInsets(left: 0, right: 0, top: 0, bottom: 0)
        private var sentInsets: GraphInsets?
        private var reducesMotion = false
        private var sentReducesMotion: Bool?
        private var isReviewing = false
        private var sentReviewing: Bool?
        private var spotlight: [String]?
        private var sentSpotlight: [String]??

        func update(
            scene: GraphScene?,
            sceneID: String,
            place: String,
            layout: GraphLayout,
            showsLabels: Bool,
            isolatedGroup: Int?,
            focus: GraphFocus?,
            fitRequest: Int,
            zoom: GraphZoom?,
            insets: GraphInsets,
            reducesMotion: Bool,
            isReviewing: Bool,
            spotlight: [String]?
        ) {
            self.scene = scene
            self.sceneID = sceneID
            self.place = place
            self.layout = layout
            self.showsLabels = showsLabels
            self.isolatedGroup = isolatedGroup
            self.focus = focus
            self.fitRequest = fitRequest
            self.zoom = zoom
            self.insets = insets
            self.reducesMotion = reducesMotion
            self.isReviewing = isReviewing
            self.spotlight = spotlight
            flush()
        }

        /// A JavaScript string literal, so IDs with quotes or slashes can't break the call.
        private func literal(_ text: String) -> String {
            (try? JSONEncoder().encode(text)).flatMap { String(data: $0, encoding: .utf8) } ?? "\"\""
        }

        /// Runs a call into the page. A call that throws reports WebKit's own message for it: the page's
        /// error listener only ever sees "Script error.", because the script is a file URL.
        private func run(_ script: String) {
            webView?.evaluateJavaScript(script) { [weak self] _, error in
                guard let error = error as NSError?,
                      error.domain == WKError.errorDomain,
                      error.code == WKError.Code.javaScriptExceptionOccurred.rawValue else { return }
                let message = error.userInfo["WKJavaScriptExceptionMessage"] as? String ?? error.localizedDescription
                self?.onEvent?(.failed(message))
            }
        }

        private func flush() {
            guard isReady, webView != nil else { return }
            // Insets go first, so the first drawing already centres in the free space.
            if sentInsets != insets, let data = try? JSONEncoder().encode(insets), let json = String(data: data, encoding: .utf8) {
                sentInsets = insets
                run("window.studio.setInsets(\(json)); void 0")
            }
            if sentReducesMotion != reducesMotion {
                sentReducesMotion = reducesMotion
                run("window.studio.setMotion(\(!reducesMotion)); void 0")
            }
            if sentReviewing != isReviewing {
                sentReviewing = isReviewing
                run("window.studio.setReviewing(\(isReviewing)); void 0")
            }
            let isSamePlace = rendered?.place == place
            // A refresh that changed nothing here leaves the picture alone.
            if isSamePlace, let scene, rendered?.scene == scene { renderedSceneID = sceneID }
            if let scene, renderedSceneID != sceneID,
               let data = try? JSONEncoder().encode(scene),
               let json = String(data: data, encoding: .utf8) {
                renderedSceneID = sceneID
                rendered = (scene, place)
                renderedRingScene = scene.nodes.contains { $0.ring != nil }
                sentIsolation = nil
                sentLayout = layout
                run("window.studio.render(\(json), \(literal(layout.rawValue)), \(isReviewing), \(isSamePlace)); void 0")
            } else if sentLayout != layout, renderedSceneID != nil, layout.needsRingScene == renderedRingScene {
                // Switching to or from Rings waits for its own scene instead of re-laying the old one.
                sentLayout = layout
                run("window.studio.setLayout(\(literal(layout.rawValue))); void 0")
            }
            if sentLabels != showsLabels {
                sentLabels = showsLabels
                run("window.studio.setLabels(\(showsLabels)); void 0")
            }
            // Focus waits until the drawn scene contains the node.
            if let focus, sentFocus != focus, renderedSceneID == sceneID,
               scene?.nodes.contains(where: { $0.id == focus.id }) == true {
                sentFocus = focus
                run("window.studio.focus(\(literal(focus.id)), \(focus.movesCamera)); void 0")
            }
            if sentIsolation != isolatedGroup {
                sentIsolation = isolatedGroup
                run("window.studio.isolate(\(isolatedGroup.map(String.init) ?? "null")); void 0")
            }
            if sentSpotlight != .some(spotlight) {
                sentSpotlight = .some(spotlight)
                let ids = spotlight.flatMap { try? JSONEncoder().encode($0) }.flatMap { String(data: $0, encoding: .utf8) } ?? "null"
                run("window.studio.spotlight(\(ids)); void 0")
            }
            if sentFit != fitRequest {
                sentFit = fitRequest
                run("window.studio.fit(); void 0")
            }
            if let zoom, sentZoom != zoom {
                sentZoom = zoom
                run("window.studio.zoom(\(zoom.zoomsIn)); void 0")
            }
        }

        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            guard let body = message.body as? [String: Any], let type = body["type"] as? String else { return }
            switch type {
            case "ready":
                isReady = true
                flush()
            case "select":
                if let id = body["id"] as? String { onEvent?(.select(id)) }
            case "clear":
                onEvent?(.clear)
            case "drill":
                if let id = body["id"] as? String { onEvent?(.drill(id)) }
            case "rendered":
                onEvent?(.rendered)
            case "error":
                onEvent?(.failed(body["message"] as? String ?? "The graph couldn't be drawn."))
            default:
                break
            }
        }
    }
}
