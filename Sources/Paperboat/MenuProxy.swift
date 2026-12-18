import AppKit
import PaperboatClientKit
import PaperboatKit

/// Shows the remote app's menus in the local menu bar while one of its
/// windows has the keyboard, and passes a chosen item back to the host.
/// There is one per Mac connected to, and the menu bar shows one of them:
/// the one of the Mac whose window has the keyboard.
final class MenuProxy: NSObject, NSMenuDelegate {
    /// The proxy whose menus are in the menu bar now.
    private static weak var shown: MenuProxy?

    private let send: (ClientMessage) -> Void
    private var bar: MenuBar?
    /// Paperboat's own menus other than the app menu, set aside while the remote
    /// app's menus are showing.
    private var ownItems: [NSMenuItem] = []
    private var remoteItems: [NSMenuItem] = []
    private(set) var showing = false
    private var lastRequest = 0.0

    private final class Choice: NSObject {
        let pid: Int32
        let path: [Int]
        let titles: [String]
        init(pid: Int32, path: [Int], titles: [String]) {
            self.pid = pid
            self.path = path
            self.titles = titles
        }
    }

    init(send: @escaping (ClientMessage) -> Void) {
        self.send = send
    }

    /// For tests: each menu's title and how many entries it has.
    var summary: [String] {
        bar?.menus.map { "\($0.title) (\($0.children?.count ?? 0))" } ?? []
    }

    /// For tests: choose the item reached by these titles.
    func choose(titles: [String]) -> Bool {
        guard let bar else { return false }
        var entries = bar.menus
        var path: [Int] = []
        for title in titles {
            guard let index = entries.firstIndex(where: { $0.title == title }) else { return false }
            path.append(index)
            entries = entries[index].children ?? []
        }
        send(.chooseMenu(pid: bar.pid, path: path, titles: titles))
        return true
    }

    /// A mirrored window took the keyboard.
    func activate() {
        requestRefresh(force: true)
        // Another Mac's menus go first, and Paperboat's own come back, so that
        // what is set aside below is Paperboat's whatever order the Macs hear
        // of the change in.
        if let other = Self.shown, other !== self { other.deactivate() }
        guard !showing, let main = NSApp.mainMenu else { return }
        showing = true
        Self.shown = self
        ownItems = Array(main.items.dropFirst())
        ownItems.forEach(main.removeItem)
        rebuild()
    }

    /// The keyboard went to one of Paperboat's own windows.
    func deactivate() {
        guard showing, let main = NSApp.mainMenu else { return }
        showing = false
        if Self.shown === self { Self.shown = nil }
        remoteItems.forEach(main.removeItem)
        remoteItems = []
        ownItems.forEach(main.addItem)
        ownItems = []
    }

    /// `interval` is the least time since the previous request.
    func requestRefresh(force: Bool = false, interval: Double = 0.4) {
        let now = uptime()
        guard force || now - lastRequest > interval else { return }
        lastRequest = now
        send(.requestMenus)
    }

    func receive(_ bar: MenuBar) {
        guard bar != self.bar else { return }
        let sameShape = bar.pid == self.bar?.pid && bar.menus.map(\.title) == self.bar?.menus.map(\.title)
        self.bar = bar
        guard showing else { return }
        if sameShape, remoteItems.count == bar.menus.count {
            // Same menus, different contents (an item got enabled, a title
            // changed): refill in place, so a menu that is open stays open.
            for (index, entry) in bar.menus.enumerated() {
                if let submenu = remoteItems[index].submenu {
                    fill(submenu, with: entry.children ?? [], pid: bar.pid, path: [index], titles: [entry.title])
                }
            }
        } else {
            rebuild()
        }
    }

    private func rebuild() {
        guard let main = NSApp.mainMenu else { return }
        remoteItems.forEach(main.removeItem)
        remoteItems = []
        guard let bar else { return }
        for (index, entry) in bar.menus.enumerated() {
            let item = NSMenuItem(title: entry.title, action: nil, keyEquivalent: "")
            let submenu = NSMenu(title: entry.title)
            submenu.autoenablesItems = false
            submenu.delegate = self
            fill(submenu, with: entry.children ?? [], pid: bar.pid, path: [index], titles: [entry.title])
            item.submenu = submenu
            main.addItem(item)
            remoteItems.append(item)
        }
    }

    private func fill(_ menu: NSMenu, with entries: [MenuEntry], pid: Int32, path: [Int], titles: [String]) {
        menu.removeAllItems()
        for (index, entry) in entries.enumerated() {
            if entry.separator {
                menu.addItem(.separator())
                continue
            }
            let item = NSMenuItem(title: entry.title, action: nil, keyEquivalent: entry.key ?? "")
            item.keyEquivalentModifierMask = NSEvent.ModifierFlags(rawValue: entry.modifiers)
            item.isEnabled = entry.enabled
            if let mark = entry.mark {
                item.state = mark == "-" ? .mixed : .on
            }
            let here = path + [index], names = titles + [entry.title]
            if let children = entry.children {
                let submenu = NSMenu(title: entry.title)
                submenu.autoenablesItems = false
                fill(submenu, with: children, pid: pid, path: here, titles: names)
                item.submenu = submenu
            } else {
                item.target = self
                item.action = #selector(chosen(_:))
                item.representedObject = Choice(pid: pid, path: here, titles: names)
            }
            menu.addItem(item)
        }
    }

    @objc private func chosen(_ sender: NSMenuItem) {
        guard let choice = sender.representedObject as? Choice else { return }
        send(.chooseMenu(pid: choice.pid, path: choice.path, titles: choice.titles))
    }

    /// What is enabled or checked can change at any time on the host; ask
    /// again whenever a menu is about to be looked at.
    func menuWillOpen(_ menu: NSMenu) {
        requestRefresh()
    }
}
