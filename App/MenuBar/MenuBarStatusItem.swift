import AppKit
import Combine
import SwiftUI

/// Graphitree's menu bar item, drawn by AppKit. macOS redraws an item for each display's menu bar
/// whenever the colour behind it or a neighbouring item changes. SwiftUI's `MenuBarExtra` rebuilt
/// and laid out its whole label for every one of those redraws, about half a second of CPU a
/// minute while Graphitree sat idle. Here the item holds one template image, which AppKit redraws
/// for next to nothing, and the image is replaced only when the figures beside the mark change.
///
/// The popover's views exist only while it's open, so nothing redraws them while it's closed.
@MainActor
final class MenuBarStatusItem: NSObject, NSPopoverDelegate {
    static let shared = MenuBarStatusItem()

    private var item: NSStatusItem?
    private var visibility: NSKeyValueObservation?
    private var popover: NSPopover?
    /// When the popover last closed. A click on the item closes an open popover before the item's
    /// own action runs, and that action mustn't open it again.
    private var closedAt: Date = .distantPast
    /// Watches for clicks in other apps while the popover is open, which close it. macOS does that by
    /// itself only while Graphitree is the active app, and a click in the menu bar doesn't always make
    /// it so. Clicks in Graphitree's own windows never come here, so the panel beside the menu is safe.
    private var clicksElsewhere: Any?
    private var shown: MenuBarLabel.Content?
    private var observers: [AnyCancellable] = []
    private var updateIsPending = false

    private override init() {}

    /// Puts the item in the menu bar, when the setting says so, and keeps it current. Called once,
    /// at launch.
    func start() {
        guard observers.isEmpty else { return }
        // Everything the label is drawn from. Each says it will change, not what changed, so the
        // label is worked out again once the change has landed, and redrawn only if it differs.
        let changes: [AnyPublisher<Void, Never>] = [
            UsageRefresher.shared.objectWillChange.map { _ in }.eraseToAnyPublisher(),
            CodexLimits.shared.objectWillChange.map { _ in }.eraseToAnyPublisher(),
            ToolLimitsModel.gemini.objectWillChange.map { _ in }.eraseToAnyPublisher(),
            ToolLimitsModel.antigravity.objectWillChange.map { _ in }.eraseToAnyPublisher(),
            ToolLimitsModel.copilot.objectWillChange.map { _ in }.eraseToAnyPublisher(),
            ToolLimitsModel.opencode.objectWillChange.map { _ in }.eraseToAnyPublisher(),
            ShownProviders.shared.objectWillChange.map { _ in }.eraseToAnyPublisher(),
            // The item's own setting, the figures beside it, and Used or Left.
            NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification).map { _ in }.eraseToAnyPublisher(),
        ]
        Publishers.MergeMany(changes)
            .sink { [weak self] in self?.scheduleUpdate() }
            .store(in: &observers)
        update()
    }

    /// Closes the popover, for when the main window comes forward.
    ///
    /// `close`, not `performClose`, which does nothing while the panel beside the menu is open.
    func closePopover() {
        if let popover, popover.isShown { popover.close() }
    }

    // MARK: The item

    /// Once the run loop has taken in the change: a burst of changes makes one update.
    private func scheduleUpdate() {
        guard !updateIsPending else { return }
        updateIsPending = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            updateIsPending = false
            update()
        }
    }

    private func update() {
        // The item is made the first time it's wanted, then shown and hidden, never made again.
        let wanted = MenuBarItem.presence.isInserted(setting: MenuBarSettings.shows)
        if wanted, item == nil { makeItem() }
        guard let item, let button = item.button else { return }
        // Only Graphitree's own choice is written. An outside hide already shows as not visible and
        // not wanted, so nothing here argues with it.
        if item.isVisible != wanted {
            if !wanted { closePopover() }
            item.isVisible = wanted
        }
        let content = MenuBarLabel.current()
        guard content != shown else { return }
        if content.figures != shown?.figures { button.image = MenuBarIcon.label(content.figures) }
        if content.accessibility != shown?.accessibility { button.setAccessibilityLabel(content.accessibility) }
        shown = content
    }

    private func makeItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.autosaveName = "Graphitree"
        // ⌘-dragging the item out of the menu bar hides it, as with any app's item.
        item.behavior = .removalAllowed
        item.isVisible = true
        if let button = item.button {
            button.imagePosition = .imageOnly
            button.target = self
            button.action = #selector(toggle(_:))
            button.sendAction(on: [.leftMouseDown, .rightMouseDown])
        }
        self.item = item
        // AppKit reports the item's visibility after every change, Graphitree's own included. The
        // report goes to `MenuBarItem.presence`, never to the setting: see `MenuBarPresence` for the
        // loop that writing it there once caused.
        visibility = item.observe(\.isVisible, options: [.new]) { item, _ in
            let visible = item.isVisible
            DispatchQueue.main.async {
                MenuBarItem.presence.report(visible: visible, setting: MenuBarSettings.shows)
                MenuBarStatusItem.shared.scheduleUpdate()
            }
        }
    }

    // MARK: The popover

    @objc private func toggle(_ sender: NSStatusBarButton) {
        // Open, or still closing: a click on the item only closes it.
        guard popover == nil else { return closePopover() }
        guard Date().timeIntervalSince(closedAt) > 0.3 else { return }
        let popover = NSPopover()
        popover.behavior = .transient
        popover.delegate = self
        let content = NSHostingController(rootView: MenuBarView())
        // The popover takes the view's size, and follows it when a plan's section comes or goes.
        content.sizingOptions = .preferredContentSize
        popover.contentViewController = content
        self.popover = popover
        // Active, so the popover takes the keyboard: its ⌘U, ⌘O, ⌘, and ⌘Q work at once.
        NSApp.activate()
        popover.show(relativeTo: sender.bounds, of: sender, preferredEdge: .minY)
        clicksElsewhere = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] _ in
            self?.closePopover()
        }
        // After the click that opened it, which leaves the button unhighlighted when it ends.
        DispatchQueue.main.async { [weak self] in
            if self?.popover != nil { sender.highlight(true) }
        }
    }

    func popoverWillClose(_ notification: Notification) {
        closedAt = Date()
        if let clicksElsewhere { NSEvent.removeMonitor(clicksElsewhere) }
        clicksElsewhere = nil
        item?.button?.highlight(false)
    }

    func popoverDidClose(_ notification: Notification) {
        closedAt = Date()
        // Its views go with it, so nothing redraws them while it's closed.
        popover?.contentViewController = nil
        popover = nil
    }
}
