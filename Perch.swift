// Perch — hides menu bar icons; click empty menu bar space to toggle.
//
// How it works: Perch owns one status item, a thin divider. Any icon you
// ⌘-drag to the LEFT of the divider gets pushed off-screen when collapsed,
// because the divider grows to a huge width and shoves everything to its left
// out of view. A global mouse monitor watches for clicks on empty menu bar
// space (not on an app menu or an icon) and toggles.

import AppKit
import ApplicationServices
import ServiceManagement

final class AppDelegate: NSObject, NSApplicationDelegate {
    // Created first so they sit to the right of the divider and don't get hidden.
    private let claude = ClaudeStatus()
    private let hue = HueStatus()
    private let divider = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)

    private let collapsedLength: CGFloat = 10_000
    private var isCollapsed = false
    private var clickMonitor: Any?

    // Where macOS remembers the user's ⌘-drag position for the divider. Growing
    // the divider to collapsedLength makes the system re-lay out the bar, which
    // can overwrite this, so we snapshot it and write it straight back.
    private let dividerPositionKey = "NSStatusItem Preferred Position PerchDivider"
    private let defaults = UserDefaults.standard

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Autosave name makes macOS remember where the user dragged the divider.
        divider.autosaveName = "PerchDivider"
        if let button = divider.button {
            button.target = self
            button.action = #selector(dividerClicked)
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }

        // Accessibility lets us tell empty bar space apart from app menus.
        // Without it we fall back to a coarser check (see isEmptyMenuBarSpace).
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        AXIsProcessTrustedWithOptions(options)

        clickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
            self?.handleGlobalClick(event)
        }

        // Start collapsed shortly after launch so the bar has laid out first.
        // After this, the bar only opens and closes when clicked.
        expand()
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in self?.collapse() }
    }

    // MARK: - Clicks

    private func handleGlobalClick(_ event: NSEvent) {
        guard !event.modifierFlags.contains(.command) else { return } // ⌘-drag rearranging
        let point = NSEvent.mouseLocation
        guard isEmptyMenuBarSpace(point) else { return }
        if event.type == .rightMouseDown {
            showMenu(at: point)
        } else {
            toggle()
        }
    }

    // When collapsed, the stretched divider covers the empty bar, so clicks land here.
    @objc private func dividerClicked() {
        let event = NSApp.currentEvent
        if event?.type == .rightMouseUp || event?.modifierFlags.contains(.control) == true {
            showMenu(at: NSEvent.mouseLocation)
        } else {
            toggle()
        }
    }

    private func isEmptyMenuBarSpace(_ point: NSPoint) -> Bool {
        guard let screen = NSScreen.screens.first(where: { NSMouseInRect(point, $0.frame, false) }) else { return false }
        let barHeight = max(screen.safeAreaInsets.top, NSStatusBar.system.thickness)
        guard point.y >= screen.frame.maxY - barHeight else { return false }

        // AX uses top-left origin relative to the primary screen.
        let primaryHeight = NSScreen.screens.first?.frame.maxY ?? screen.frame.maxY
        let axPoint = CGPoint(x: point.x, y: primaryHeight - point.y)

        if AXIsProcessTrusted() {
            var element: AXUIElement?
            let systemWide = AXUIElementCreateSystemWide()
            guard AXUIElementCopyElementAtPosition(systemWide, Float(axPoint.x), Float(axPoint.y), &element) == .success,
                  let element else { return false }
            var role: CFTypeRef?
            AXUIElementCopyAttributeValue(element, kAXRoleAttribute as CFString, &role)
            // Empty space reports the menu bar itself; app menus and icons are menu bar items.
            return (role as? String) == kAXMenuBarRole
        }

        // Fallback: right half of the screen, and not on another app's status item.
        guard point.x > screen.frame.midX else { return false }
        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
        let statusLevel = Int(CGWindowLevelForKey(.statusWindow))
        for info in windows where (info[kCGWindowLayer as String] as? Int) == statusLevel {
            if let dict = info[kCGWindowBounds as String] as? NSDictionary,
               let rect = CGRect(dictionaryRepresentation: dict), rect.contains(axPoint) {
                return false
            }
        }
        return true
    }

    // MARK: - Toggling

    private func toggle() {
        isCollapsed ? expand() : collapse()
    }

    private func collapse() {
        isCollapsed = true
        withPinnedDividerPosition {
            divider.length = collapsedLength
            divider.button?.image = nil
        }
    }

    private func expand() {
        isCollapsed = false
        withPinnedDividerPosition {
            divider.length = NSStatusItem.variableLength
            divider.button?.image = symbol("line.diagonal", size: 12)
        }
    }

    // Reads the divider's remembered position, resizes it, then puts the
    // position back — including once more after the bar has re-laid out.
    private func withPinnedDividerPosition(_ resize: () -> Void) {
        let saved = defaults.object(forKey: dividerPositionKey)
        resize()
        guard let saved else { return }
        defaults.set(saved, forKey: dividerPositionKey)
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.defaults.set(saved, forKey: self.dividerPositionKey)
        }
    }

    // MARK: - Menu

    private func showMenu(at point: NSPoint) {
        let menu = NSMenu()

        let help = NSMenuItem(title: "Click empty menu bar space to hide/show", action: nil, keyEquivalent: "")
        help.isEnabled = false
        menu.addItem(help)
        let help2 = NSMenuItem(title: "⌘-drag icons left of the divider to hide them", action: nil, keyEquivalent: "")
        help2.isEnabled = false
        menu.addItem(help2)
        menu.addItem(.separator())

        let login = NSMenuItem(title: "Launch at Login", action: #selector(toggleLoginItem), keyEquivalent: "")
        login.target = self
        login.state = SMAppService.mainApp.status == .enabled ? .on : .off
        menu.addItem(login)

        let hueItem = NSMenuItem(title: hue.isConnected ? "Disconnect Hue Bridge" : "Connect Hue Bridge…",
                                 action: #selector(toggleHue), keyEquivalent: "")
        hueItem.target = self
        menu.addItem(hueItem)

        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Quit Perch", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))

        menu.popUp(positioning: nil, at: point, in: nil)
    }

    @objc private func toggleLoginItem() {
        do {
            if SMAppService.mainApp.status == .enabled {
                try SMAppService.mainApp.unregister()
            } else {
                try SMAppService.mainApp.register()
            }
        } catch {
            let alert = NSAlert()
            alert.messageText = "Couldn't change the login item"
            alert.informativeText = error.localizedDescription
            alert.runModal()
        }
    }

    @objc private func toggleHue() {
        hue.isConnected ? hue.disconnect() : hue.connect()
    }

    // MARK: - Helpers

    private func symbol(_ name: String, size: CGFloat) -> NSImage? {
        let config = NSImage.SymbolConfiguration(pointSize: size, weight: .semibold)
        let image = NSImage(systemSymbolName: name, accessibilityDescription: "Perch")?.withSymbolConfiguration(config)
        image?.isTemplate = true
        return image
    }
}

// MARK: - Claude Code status

// Shows whether Claude Code is working, done, or waiting on you. Claude Code
// hooks (claude-status.sh) write one file per session into
// ~/.perch/sessions; this polls that folder. The icon disappears entirely
// when there's nothing to report.
final class ClaudeStatus: NSObject, NSMenuDelegate {
    enum State: Int, Comparable {
        case idle, done, working, attention
        static func < (a: State, b: State) -> Bool { a.rawValue < b.rawValue }
    }

    struct Session {
        let id: String
        let state: State
        let path: String   // project folder Claude is running in ("" if unknown)
        var folder: String { path.isEmpty ? "Claude Code" : (path as NSString).lastPathComponent }
    }

    private let cursorBundleID = "com.todesktop.230313mzl4w4u92"

    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let dir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".perch/sessions")
    private let customIcon = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".perch/icon.png")
    // Last resort for a session file with no pid to check; see refresh().
    private let staleAfter: TimeInterval = 60 * 60
    // How long a "working" session may go quiet before Perch stops believing
    // it; see refresh().
    private let workingStale: TimeInterval = 5 * 60
    // How long an unanswered prompt keeps the icon on "!"; see refresh().
    private let attentionStale: TimeInterval = 30 * 60
    private var sessions: [Session] = []
    private var shown: State?
    private var animation: Timer?
    private let animationStart = Date()
    private let defaults = UserDefaults.standard
    private let positionKey = "NSStatusItem Preferred Position PerchClaude"
    // Where the item sat before it left the bar, so it can go back there.
    private var savedPosition: Double?

    override init() {
        super.init()
        item.autosaveName = "PerchClaude"
        keepRightOfDivider()
        item.button?.target = self
        item.button?.action = #selector(clicked)
        item.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        refresh()
        Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in self?.refresh() }
    }

    // This icon reports what Claude is doing, so the divider must never hide
    // it. macOS stores each item's spot as points from the right edge of the
    // bar — smaller is further right — so anything at or past the divider's
    // spot sits on the hidden side. Nudge it back, leaving a position the user
    // dragged somewhere safe alone. Runs before the item is laid out.
    private func keepRightOfDivider() {
        let dividerKey = "NSStatusItem Preferred Position PerchDivider"
        guard defaults.object(forKey: dividerKey) != nil else { return } // divider not placed yet
        let divider = defaults.double(forKey: dividerKey)
        let mine = defaults.object(forKey: positionKey) != nil ? defaults.double(forKey: positionKey) : Double.infinity
        guard mine >= divider else { return }
        defaults.set(max(divider - 24, 1), forKey: positionKey) // one icon's width to the right
    }

    private func refresh() {
        let fm = FileManager.default
        let files = (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        sessions = files.compactMap { url in
            guard let text = try? String(contentsOf: url, encoding: .utf8) else { return nil }
            let lines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
            let state: State
            switch lines.first {
            case "working": state = .working
            case "done": state = .done
            case "attention": state = .attention
            default: state = .idle
            }
            // A session that quit without running its SessionEnd hook — Cursor
            // closed, a crash — would otherwise sit in the bar forever asking
            // for help nobody can give. Its file names the Claude process that
            // wrote it, so a dead owner means the file can go.
            let pid = lines.count > 2 ? pid_t(lines[2]) ?? 0 : 0
            if pid != 0, !isClaudeRunning(pid) {
                try? fm.removeItem(at: url)
                return nil
            }
            let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
            let quiet = Date().timeIntervalSince(modified)
            // Pressing esc ends the turn without running the Stop hook, so an
            // interrupted session goes on claiming it is working while its
            // process sits idle in Cursor — alive, so the pid check above keeps
            // it. A session that really is working rewrites this file after
            // every tool call, so a long silence means it stopped. If it was
            // only a slow tool call, the next one brings the icon straight back.
            if state == .working, quiet > workingStale { return nil }
            // A prompt nobody answers — a question left behind when the
            // conversation moved on, a permission dialog in a tab that was
            // closed — leaves a file saying "attention" for as long as its
            // process lives, which in Cursor's panel can be days. Attention
            // outranks every other state, so one such file would pin the icon
            // on "!" however busy the other sessions were. Give up on it after
            // a while; answering the prompt brings the session straight back.
            if state == .attention, quiet > attentionStale { return nil }
            // Fallback for files written before the pid was recorded.
            if pid == 0, state != .done, quiet > staleAfter { return nil }
            let path = lines.count > 1 ? lines[1] : ""
            return Session(id: url.lastPathComponent, state: state, path: path)
        }
        render(sessions.map(\.state).max() ?? .idle)
    }

    // True while that pid is still a Claude Code process. The name check keeps a
    // recycled pid from passing for the session that first claimed it.
    private func isClaudeRunning(_ pid: pid_t) -> Bool {
        guard pid > 1 else { return false }
        var path = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        guard proc_pidpath(pid, &path, UInt32(path.count)) > 0 else { return false }
        return String(cString: path).contains("claude")
    }

    private func render(_ state: State) {
        guard state != shown else { return }
        shown = state
        setVisible(state != .idle)
        guard let button = item.button else { return }
        switch state {
        case .idle:
            button.image = nil
            button.toolTip = nil
        case .working:
            button.image = workingFrame()
            button.toolTip = "Claude is working…"
        case .done:
            button.image = customDoneIcon() ?? symbol("checkmark.circle", color: .systemGreen)
            button.toolTip = "Claude is done"
        case .attention:
            button.image = symbol("exclamationmark.circle", color: .systemOrange)
            button.toolTip = "Claude needs you"
        }
        animate(state == .working)
    }

    // macOS holds a status item to about 16pt even at zero length, so an idle
    // icon still leaves a gap and pushes every icon left of it along. Taking
    // the item out of the bar is the only way to give that space back. The
    // catch is that an item which leaves comes back as the newest one, at the
    // left end — the side the divider hides — so its remembered spot has to go
    // back with it, and again after the bar re-lays out and overwrites it.
    private func setVisible(_ visible: Bool) {
        guard item.isVisible != visible else { return }
        guard visible else {
            savedPosition = defaults.object(forKey: positionKey) as? Double
            item.isVisible = false
            return
        }
        item.isVisible = true
        if let savedPosition {
            defaults.set(savedPosition, forKey: positionKey)
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.defaults.set(savedPosition, forKey: self.positionKey)
            }
        }
        keepRightOfDivider()
    }

    // MARK: Working animation

    private func animate(_ on: Bool) {
        animation?.invalidate()
        animation = nil
        guard on else { return }
        let timer = Timer(timeInterval: 1.0 / 30, repeats: true) { [weak self] _ in
            guard let self else { return }
            self.item.button?.image = self.workingFrame()
        }
        RunLoop.main.add(timer, forMode: .common) // keep animating while a menu is open
        animation = timer
    }

    // The same outline circle as the other icons, with three dots that hop
    // up one after another like a wave.
    private func workingFrame() -> NSImage? {
        guard let circle = symbol("circle", color: nil) else { return nil }
        let size = circle.size
        let t = Date().timeIntervalSince(animationStart)
        let period = 1.5, hopLength = 0.5, stagger = 0.18
        let image = NSImage(size: size, flipped: false) { rect in
            circle.draw(in: rect)
            NSColor.black.setFill() // template image: only the alpha matters
            let d = size.width * 0.125
            let spacing = size.width * 0.23
            for i in 0..<3 {
                let u = (t - Double(i) * stagger).truncatingRemainder(dividingBy: period)
                let phase = u < 0 ? u + period : u
                let hop = phase < hopLength ? sin(.pi * phase / hopLength) : 0
                let x = rect.midX + CGFloat(i - 1) * spacing - d / 2
                let y = rect.midY - d / 2 + CGFloat(hop) * size.height * 0.15
                NSBezierPath(ovalIn: NSRect(x: x, y: y, width: d, height: d)).fill()
            }
            return true
        }
        image.isTemplate = true
        return image
    }

    // Left-click jumps to Cursor, at the project that most needs you.
    // Right-click lists every session; pick one to open its project.
    @objc private func clicked() {
        let event = NSApp.currentEvent
        if event?.type == .rightMouseUp || event?.modifierFlags.contains(.control) == true {
            showSessions()
        } else {
            let order: [State] = [.attention, .done, .working]
            open(order.lazy.compactMap { st in self.sessions.first { $0.state == st } }.first)
        }
    }

    // Jumping to a session means the user has gone to look, so a "!" has done
    // its job and goes; answering the prompt brings the session back through
    // the next hook. The ✓s go too, as they always have.
    private func open(_ session: Session?) {
        openInCursor(session?.path ?? "")
        if let session, session.state == .attention {
            try? FileManager.default.removeItem(at: dir.appendingPathComponent(session.id))
        }
        clearDone()
    }

    private func showSessions() {
        let menu = NSMenu()
        menu.delegate = self
        for state in [State.attention, .working, .done] {
            for s in sessions where s.state == state {
                let label: String
                switch state {
                case .attention: label = "⚠︎ \(s.folder) — needs you"
                case .working: label = "… \(s.folder) — working"
                default: label = "✓ \(s.folder) — done"
                }
                let row = NSMenuItem(title: label, action: #selector(openSession(_:)), keyEquivalent: "")
                row.target = self
                row.representedObject = s
                menu.addItem(row)
            }
        }
        item.menu = menu
        item.button?.performClick(nil)
    }

    @objc private func openSession(_ sender: NSMenuItem) {
        open(sender.representedObject as? Session)
    }

    // Handing Cursor a folder it already has open can still open a second
    // window for it, so first look for the window showing that project and
    // bring it forward. Only when there isn't one does the folder get opened.
    private func openInCursor(_ path: String) {
        guard let cursor = NSWorkspace.shared.urlForApplication(withBundleIdentifier: cursorBundleID) else { return }
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        if raiseCursorWindow(for: path) {
            // Activating a running Cursor brings forward the window just raised.
            NSWorkspace.shared.openApplication(at: cursor, configuration: config)
        } else if !path.isEmpty, FileManager.default.fileExists(atPath: path) {
            NSWorkspace.shared.open([URL(fileURLWithPath: path)], withApplicationAt: cursor, configuration: config)
        } else {
            NSWorkspace.shared.openApplication(at: cursor, configuration: config)
        }
    }

    // Cursor titles each window "<file> — <project folder>", so the project's
    // window is the one whose title ends with the folder's name. Needs the
    // Accessibility permission Perch already asks for.
    private func raiseCursorWindow(for path: String) -> Bool {
        guard !path.isEmpty, AXIsProcessTrusted(),
              let app = NSRunningApplication.runningApplications(withBundleIdentifier: cursorBundleID).first
        else { return false }
        let name = (path as NSString).lastPathComponent
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(AXUIElementCreateApplication(app.processIdentifier),
                                            kAXWindowsAttribute as CFString, &value) == .success,
              let windows = value as? [AXUIElement]
        else { return false }
        func title(_ window: AXUIElement) -> String {
            var t: CFTypeRef?
            AXUIElementCopyAttributeValue(window, kAXTitleAttribute as CFString, &t)
            return t as? String ?? ""
        }
        guard let window = windows.first(where: {
            let t = title($0)
            return t == name || t.hasSuffix(" — \(name)") || t.hasSuffix(" - \(name)")
        }) else { return false }
        AXUIElementSetAttributeValue(window, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
        AXUIElementSetAttributeValue(window, kAXMainAttribute as CFString, kCFBooleanTrue)
        AXUIElementPerformAction(window, kAXRaiseAction as CFString)
        return true
    }

    private func clearDone() {
        for s in sessions where s.state == .done {
            try? FileManager.default.removeItem(at: dir.appendingPathComponent(s.id))
        }
        refresh()
    }

    func menuDidClose(_ menu: NSMenu) {
        item.menu = nil
        clearDone()
    }

    private func customDoneIcon() -> NSImage? {
        guard let image = NSImage(contentsOf: customIcon) else { return nil }
        image.size = NSSize(width: 18, height: 18)
        return image
    }

    private func symbol(_ name: String, color: NSColor?) -> NSImage? {
        var config = NSImage.SymbolConfiguration(pointSize: 14, weight: .regular)
        if let color { config = config.applying(.init(paletteColors: [color])) }
        let image = NSImage(systemSymbolName: name, accessibilityDescription: "Claude status")?.withSymbolConfiguration(config)
        image?.isTemplate = color == nil
        return image
    }
}

// MARK: - Philips Hue

// A lightbulb in the bar for the Hue lights on this network: filled while
// something is lit, outlined when the house is dark. Left-click turns
// everything off, or puts it all back on; right-click lists the rooms and
// their scenes. The icon only shows up once a bridge is paired — connect one
// from the right-click settings menu — and ~/.perch/hue.json remembers it.
final class HueStatus: NSObject, NSMenuDelegate {
    private struct Config: Codable {
        let bridge: String   // the bridge's address on this network
        let key: String      // the application key pairing handed back
    }

    // A room or zone. Hue switches every light in one through a single
    // grouped_light resource, so that one id is all it takes to turn it on.
    private struct Group {
        let id: String
        let name: String
        let light: String
        let isOn: Bool
    }

    private struct Scene {
        let id: String
        let name: String
        let group: String    // the room or zone it belongs to
    }

    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let file = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".perch/hue.json")
    private let session = URLSession(configuration: .ephemeral, delegate: HueTrust(), delegateQueue: nil)
    private let defaults = UserDefaults.standard
    private let positionKey = "NSStatusItem Preferred Position PerchHue"

    private var config: Config?
    private var groups: [Group] = []
    private var scenes: [Scene] = []
    private var homeLight: String?        // the grouped_light covering the whole house
    private var shown: Look?              // what the icon is currently drawing

    private enum Look { case on, off, unreachable }

    var isConnected: Bool { config != nil }

    override init() {
        super.init()
        item.autosaveName = "PerchHue"
        item.button?.target = self
        item.button?.action = #selector(clicked)
        item.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
        config = loadConfig()
        item.isVisible = isConnected
        render(.off)
        if isConnected { loadRooms() }
        // Lights get switched from phones and wall switches too, so the icon
        // only stays honest by asking the bridge again every so often.
        Timer.scheduledTimer(withTimeInterval: 10, repeats: true) { [weak self] _ in self?.refresh() }
        refresh()
    }

    // MARK: - Pairing

    // Called from the settings menu. Finds a bridge, waits for the user to
    // press its button, then stores the key it hands back.
    func connect() {
        discover { [weak self] found in
            guard let self else { return }
            self.pair(with: found ?? self.askForAddress() ?? "")
        }
    }

    func disconnect() {
        config = nil
        try? FileManager.default.removeItem(at: file)
        groups = []
        scenes = []
        homeLight = nil
        shown = nil
        item.isVisible = false
    }

    // Signify's own lookup: it answers with the bridges sharing this network's
    // public address. One request, only while pairing — after that Perch talks
    // to nothing but the bridge itself. Typing the address by hand skips it.
    private func discover(then handler: @escaping (String?) -> Void) {
        guard let url = URL(string: "https://discovery.meethue.com") else { return handler(nil) }
        var request = URLRequest(url: url)
        request.timeoutInterval = 5
        session.dataTask(with: request) { data, _, _ in
            let rows = data.flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [[String: Any]]
            DispatchQueue.main.async { handler(rows?.first?["internalipaddress"] as? String) }
        }.resume()
    }

    private func askForAddress() -> String? {
        let alert = NSAlert()
        alert.messageText = "Which Hue Bridge?"
        alert.informativeText = "Perch couldn't find a bridge by itself. Its address is in the Hue app under Settings → My Hue System → your bridge."
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 220, height: 24))
        field.placeholderString = "192.168.1.2"
        alert.accessoryView = field
        alert.addButton(withTitle: "Continue")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        let typed = field.stringValue.trimmingCharacters(in: .whitespaces)
        return typed.isEmpty ? nil : typed
    }

    // The bridge only hands out a key while its button has just been pressed,
    // so ask first and post after.
    private func pair(with address: String) {
        guard !address.isEmpty, let url = URL(string: "https://\(address)/api") else { return }

        let ask = NSAlert()
        ask.messageText = "Press the button on your Hue Bridge"
        ask.informativeText = "Found a bridge at \(address). Press the big round button on top of it, then click Pair."
        ask.addButton(withTitle: "Pair")
        ask.addButton(withTitle: "Cancel")
        guard ask.runModal() == .alertFirstButtonReturn else { return }

        // Hue caps devicetype at 40 characters and shows it in the Hue app's
        // list of connected apps, so name the Mac it's running on.
        let mac = Host.current().localizedName ?? "Mac"
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONSerialization.data(withJSONObject: ["devicetype": String("perch#\(mac)".prefix(40))])
        request.timeoutInterval = 10

        session.dataTask(with: request) { [weak self] data, _, error in
            let reply = (data.flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [[String: Any]])?.first
            let key = (reply?["success"] as? [String: Any])?["username"] as? String
            DispatchQueue.main.async {
                guard let self else { return }
                guard let key else {
                    let why = (reply?["error"] as? [String: Any])?["description"] as? String
                    self.report("Couldn't pair with the bridge", why ?? error?.localizedDescription ?? "The bridge didn't answer.")
                    return
                }
                self.save(Config(bridge: address, key: key))
                self.appear()
                self.loadRooms()
                self.refresh()
            }
        }.resume()
    }

    // macOS puts a status item that has just joined the bar at the left end,
    // which is the side the divider hides — so a freshly paired icon would
    // look like it never arrived. Nudge it to the right of the divider once.
    // Drag it back over afterwards and it stays there.
    private func appear() {
        let dividerKey = "NSStatusItem Preferred Position PerchDivider"
        if defaults.object(forKey: dividerKey) != nil {
            let divider = defaults.double(forKey: dividerKey)
            let mine = defaults.object(forKey: positionKey) != nil ? defaults.double(forKey: positionKey) : Double.infinity
            if mine >= divider { defaults.set(max(divider - 24, 1), forKey: positionKey) }
        }
        item.isVisible = true
    }

    private func loadConfig() -> Config? {
        guard let data = try? Data(contentsOf: file) else { return nil }
        return try? JSONDecoder().decode(Config.self, from: data)
    }

    private func save(_ config: Config) {
        self.config = config
        let folder = file.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        guard let data = try? JSONEncoder().encode(config) else { return }
        try? data.write(to: file, options: [.atomic])
        // The key switches every light in the house, so keep it to this user.
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }

    // MARK: - Reading the bridge

    // The on/off state of every room, which is all the icon needs. One request,
    // because grouped_light reports them all at once.
    private func refresh() {
        guard isConnected else { return }
        get("/clip/v2/resource/grouped_light") { [weak self] json in
            guard let self else { return }
            var on: [String: Bool] = [:]
            for row in Self.rows(json) {
                guard let id = row["id"] as? String else { continue }
                on[id] = ((row["on"] as? [String: Any])?["on"] as? Bool) ?? false
            }
            self.groups = self.groups.map {
                Group(id: $0.id, name: $0.name, light: $0.light, isOn: on[$0.light] ?? false)
            }
            guard !on.isEmpty else { return self.render(.unreachable) }
            self.render(on.values.contains(true) ? .on : .off)
        }
    }

    // Room names and scenes, which change far more rarely than the lights do:
    // read at launch, after pairing, and after each time the menu is used.
    private func loadRooms() {
        guard isConnected else { return }
        get("/clip/v2/resource/bridge_home") { [weak self] json in
            self?.homeLight = Self.groupedLight(of: Self.rows(json).first)
        }
        var places: [[String: Any]] = []
        let done = DispatchGroup()
        for path in ["/clip/v2/resource/room", "/clip/v2/resource/zone"] {
            done.enter()
            get(path) { json in
                places += Self.rows(json)
                done.leave()
            }
        }
        done.notify(queue: .main) { [weak self] in
            guard let self else { return }
            let was = Dictionary(uniqueKeysWithValues: self.groups.map { ($0.light, $0.isOn) })
            self.groups = places.compactMap { place in
                guard let id = place["id"] as? String,
                      let name = (place["metadata"] as? [String: Any])?["name"] as? String,
                      let light = Self.groupedLight(of: place) else { return nil }
                return Group(id: id, name: name, light: light, isOn: was[light] ?? false)
            }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            self.refresh()
        }
        get("/clip/v2/resource/scene") { [weak self] json in
            self?.scenes = Self.rows(json).compactMap { row in
                guard let id = row["id"] as? String,
                      let name = (row["metadata"] as? [String: Any])?["name"] as? String,
                      let group = (row["group"] as? [String: Any])?["rid"] as? String else { return nil }
                return Scene(id: id, name: name, group: group)
            }
        }
    }

    private static func rows(_ json: Any?) -> [[String: Any]] {
        ((json as? [String: Any])?["data"] as? [[String: Any]]) ?? []
    }

    // A room, zone or bridge_home lists its services; the grouped_light among
    // them is the one that switches all of its lights together.
    private static func groupedLight(of place: [String: Any]?) -> String? {
        let services = place?["services"] as? [[String: Any]] ?? []
        return services.first { $0["rtype"] as? String == "grouped_light" }?["rid"] as? String
    }

    private func get(_ path: String, then handler: @escaping (Any?) -> Void) {
        send("GET", path, body: nil, then: handler)
    }

    private func put(_ path: String, _ body: [String: Any]) {
        send("PUT", path, body: body) { [weak self] _ in
            // The bridge reports the new state a moment after it acts on it.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { self?.refresh() }
        }
    }

    private func send(_ method: String, _ path: String, body: [String: Any]?, then handler: @escaping (Any?) -> Void) {
        guard let config, let url = URL(string: "https://\(config.bridge)\(path)") else { return }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue(config.key, forHTTPHeaderField: "hue-application-key")
        request.timeoutInterval = 5
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try? JSONSerialization.data(withJSONObject: body)
        }
        session.dataTask(with: request) { data, _, _ in
            let json = data.flatMap { try? JSONSerialization.jsonObject(with: $0) }
            DispatchQueue.main.async { handler(json) }
        }.resume()
    }

    // MARK: - Icon

    private func render(_ look: Look) {
        guard look != shown else { return }
        shown = look
        switch look {
        case .on:
            item.button?.image = symbol("lightbulb.fill")
            item.button?.toolTip = "Lights are on — click to turn them off"
        case .off:
            item.button?.image = symbol("lightbulb")
            item.button?.toolTip = "Lights are off — click to turn them on"
        case .unreachable:
            item.button?.image = symbol("lightbulb.slash")
            item.button?.toolTip = "Perch can't reach the Hue Bridge"
        }
    }

    private func symbol(_ name: String) -> NSImage? {
        let config = NSImage.SymbolConfiguration(pointSize: 14, weight: .regular)
        let image = NSImage(systemSymbolName: name, accessibilityDescription: "Hue lights")?.withSymbolConfiguration(config)
        image?.isTemplate = true
        return image
    }

    // MARK: - Clicks

    @objc private func clicked() {
        let event = NSApp.currentEvent
        if event?.type == .rightMouseUp || event?.modifierFlags.contains(.control) == true {
            showMenu()
        } else {
            toggleHouse()
        }
    }

    // One click for the whole house: dark if anything is lit, lit if it's all
    // dark. bridge_home gathers every light, so it takes one request.
    private func toggleHouse() {
        guard let homeLight else { return }
        let anyOn = groups.contains { $0.isOn }
        render(anyOn ? .off : .on)                // don't wait on the bridge to look right
        put("/clip/v2/resource/grouped_light/\(homeLight)", ["on": ["on": !anyOn]])
    }

    private func showMenu() {
        let menu = NSMenu()
        menu.delegate = self

        if groups.isEmpty {
            let empty = NSMenuItem(title: "No rooms found", action: nil, keyEquivalent: "")
            empty.isEnabled = false
            menu.addItem(empty)
        }
        for (index, group) in groups.enumerated() {
            let row = NSMenuItem(title: group.name, action: #selector(toggleGroup(_:)), keyEquivalent: "")
            row.target = self
            row.state = group.isOn ? .on : .off
            row.tag = index
            menu.addItem(row)
        }

        // Scenes live one level down: a house can have dozens, and their names
        // ("Bright", "Relax") only mean something next to their room.
        let withScenes = groups.filter { group in scenes.contains { $0.group == group.id } }
        if !withScenes.isEmpty {
            menu.addItem(.separator())
            let scenesItem = NSMenuItem(title: "Scenes", action: nil, keyEquivalent: "")
            let submenu = NSMenu()
            for group in withScenes {
                let roomItem = NSMenuItem(title: group.name, action: nil, keyEquivalent: "")
                let roomMenu = NSMenu()
                for scene in scenes where scene.group == group.id {
                    let row = NSMenuItem(title: scene.name, action: #selector(recallScene(_:)), keyEquivalent: "")
                    row.target = self
                    row.representedObject = scene.id
                    roomMenu.addItem(row)
                }
                roomItem.submenu = roomMenu
                submenu.addItem(roomItem)
            }
            scenesItem.submenu = submenu
            menu.addItem(scenesItem)
        }

        item.menu = menu
        item.button?.performClick(nil)
    }

    @objc private func toggleGroup(_ sender: NSMenuItem) {
        guard groups.indices.contains(sender.tag) else { return }
        let group = groups[sender.tag]
        put("/clip/v2/resource/grouped_light/\(group.light)", ["on": ["on": !group.isOn]])
    }

    @objc private func recallScene(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        put("/clip/v2/resource/scene/\(id)", ["recall": ["action": "active"]])
    }

    func menuDidClose(_ menu: NSMenu) {
        item.menu = nil        // put the left-click toggle back
        loadRooms()            // so a room renamed or added shows up next time
    }

    private func report(_ title: String, _ detail: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = detail
        alert.runModal()
    }
}

// The bridge serves HTTPS with a certificate signed by Signify's own root,
// which this Mac doesn't trust, and it names itself by bridge id rather than by
// address — so the handshake can't be checked the usual way. Perch accepts it
// for private network addresses, where a bridge lives, and nowhere else: the
// discovery lookup out on the internet is still verified properly.
final class HueTrust: NSObject, URLSessionDelegate {
    func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
              let trust = challenge.protectionSpace.serverTrust,
              Self.isPrivate(challenge.protectionSpace.host) else {
            return completionHandler(.performDefaultHandling, nil)
        }
        completionHandler(.useCredential, URLCredential(trust: trust))
    }

    private static func isPrivate(_ host: String) -> Bool {
        let parts = host.split(separator: ".").compactMap { UInt8($0) }
        guard parts.count == 4 else { return false }
        switch (parts[0], parts[1]) {
        case (10, _), (127, _): return true
        case (172, 16...31): return true
        case (192, 168): return true
        case (169, 254): return true
        default: return false
        }
    }
}

// One Perch at a time: a second copy puts a second set of icons in the bar,
// both polling the same files. The newer copy wins, so opening a fresh build
// replaces the one already running instead of sitting beside it.
let others = NSRunningApplication.runningApplications(withBundleIdentifier: Bundle.main.bundleIdentifier ?? "com.robin.perch")
    .filter { $0.processIdentifier != getpid() }
others.forEach { $0.terminate() }
let gone = Date().addingTimeInterval(3)
while others.contains(where: { !$0.isTerminated }), Date() < gone {
    RunLoop.main.run(until: Date().addingTimeInterval(0.05))
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
