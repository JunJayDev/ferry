import AppKit

// What `--demo` serves instead of the test windows: four windows that
// look like ordinary Mac apps (Notes, Terminal, Calculator, TextEdit), for
// pictures of the client such as the README's animation.
// All but Calculator take the size a client lays them out to, as the apps'
// own windows do.
//
// Each window is a real AppKit window that is never shown: its frame view,
// title bar and toolbar included, is drawn once into a picture at twice its
// size. Only the contents are drawn by hand, and the three buttons of the
// front window are painted in their colours, since a window that was never
// key draws them grey.

struct DemoApp {
    var id: UInt32
    var pid: Int32
    var name: String
    var bundleID: String
    /// Where the app is on this Mac, for its icon.
    var path: String
    var title: String
    /// Where it is put on the stage when fetched: Terminal lies over the
    /// lower left of Notes, as in the README's animation.
    var origin: CGPoint
    var size: CGSize
    /// The menu bar's titles, the app menu first, each with a few items.
    var menus: [(title: String, items: [String])]
}

final class DemoWindows {
    let dark: Bool
    let apps: [DemoApp]
    private var pictures: [String: CGImage] = [:]
    private var icons: [String: Data] = [:]

    init(dark: Bool) {
        self.dark = dark
        _ = NSApplication.shared
        func menus(_ list: [(String, [String])]) -> [(title: String, items: [String])] { list.map { (title: $0.0, items: $0.1) } }
        apps = [
            DemoApp(id: 201, pid: 21, name: "Notes", bundleID: "com.apple.Notes",
                    path: "/System/Applications/Notes.app", title: "Notes", origin: CGPoint(x: 120, y: 90),
                    size: CGSize(width: 640, height: 420),
                    menus: menus([("Notes", ["About Notes", "Settings…", "Quit Notes"]), ("File", ["New Note", "New Folder"]),
                                 ("Edit", ["Undo", "Copy", "Paste", "Select All"]), ("Format", ["Title", "Body", "Checklist"]),
                                 ("View", ["Show Folders", "as List"]), ("Window", ["Minimize", "Zoom"]), ("Help", ["Notes Help"])])),
            DemoApp(id: 202, pid: 22, name: "Terminal", bundleID: "com.apple.Terminal",
                    path: "/System/Applications/Utilities/Terminal.app", title: "ferry — -zsh — 80×24", origin: CGPoint(x: 60, y: 270),
                    size: CGSize(width: 600, height: 380),
                    menus: menus([("Terminal", ["About Terminal", "Settings…", "Quit Terminal"]), ("Shell", ["New Window", "New Tab"]),
                                 ("Edit", ["Copy", "Paste", "Select All"]), ("View", ["Bigger", "Smaller"]),
                                 ("Window", ["Minimize", "Zoom"]), ("Help", ["Terminal Help"])])),
            DemoApp(id: 203, pid: 23, name: "Calculator", bundleID: "com.apple.calculator",
                    path: "/System/Applications/Calculator.app", title: "Calculator", origin: CGPoint(x: 900, y: 90),
                    size: CGSize(width: 232, height: 400),
                    menus: menus([("Calculator", ["About Calculator", "Quit Calculator"]), ("Edit", ["Copy", "Paste"]),
                                 ("View", ["Basic", "Scientific"]), ("Convert", ["Currency", "Length"]),
                                 ("Window", ["Minimize"]), ("Help", ["Calculator Help"])])),
            DemoApp(id: 204, pid: 24, name: "TextEdit", bundleID: "com.apple.TextEdit",
                    path: "/System/Applications/TextEdit.app", title: "Island Weekend.rtf", origin: CGPoint(x: 200, y: 200),
                    size: CGSize(width: 580, height: 400),
                    menus: menus([("TextEdit", ["About TextEdit", "Settings…", "Quit TextEdit"]), ("File", ["New", "Open…"]),
                                 ("Edit", ["Undo", "Copy", "Paste"]), ("Format", ["Font", "Text"]), ("View", ["Actual Size"]),
                                 ("Window", ["Minimize", "Zoom"]), ("Help", ["TextEdit Help"])])),
        ]
    }

    func app(_ id: UInt32) -> DemoApp? { apps.first { $0.id == id } }

    /// The app's icon as this Mac has it, a PNG `side` pixels square.
    func icon(pid: Int32, side: Int) -> Data? {
        guard let app = apps.first(where: { $0.pid == pid }) else { return nil }
        let key = "\(pid)-\(side)"
        if let png = icons[key] { return png }
        let image = NSWorkspace.shared.icon(forFile: app.path)
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side, bitsPerSample: 8,
                                         samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                         bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        image.draw(in: NSRect(x: 0, y: 0, width: side, height: side))
        NSGraphicsContext.restoreGraphicsState()
        let png = rep.representation(using: .png, properties: [:])
        icons[key] = png
        return png
    }

    /// The window at twice its size, as the front window (`active`) or one
    /// behind it. `size`: the whole window's, title bar included, when it
    /// was asked for another than its own (a client lays it out to fit).
    func picture(_ id: UInt32, active: Bool, size: CGSize? = nil) -> CGImage? {
        var wanted = size.map { CGSize(width: $0.width.rounded(), height: $0.height.rounded()) }
        if let own = pictures["\(id)-false"], wanted == CGSize(width: Double(own.width) / 2, height: Double(own.height) / 2) {
            wanted = nil
        }
        let key = wanted.map { "\(id)-\(active)-\(Int($0.width))x\(Int($0.height))" } ?? "\(id)-\(active)"
        if let image = pictures[key] { return image }
        guard let app = app(id) else { return nil }
        // A window dragged to many sizes leaves many pictures; its own stay.
        if pictures.count > 48 { pictures = pictures.filter { $0.key.split(separator: "-").count == 2 } }
        let image = render(app, active: active, size: wanted)
        pictures[key] = image
        return image
    }

    /// Whether the window can be made larger or smaller, as its app's can:
    /// Calculator's cannot.
    func resizable(_ id: UInt32) -> Bool { app(id)?.pid != 23 }

    /// The smallest whole window the app allows.
    func minimumSize(_ id: UInt32) -> CGSize {
        guard resizable(id) else { return windowSize(id) }
        return app(id)?.pid == 21 ? CGSize(width: 420, height: 300) : CGSize(width: 320, height: 200)
    }

    /// Writes every window's pictures, front and behind (`<id>-active.png`,
    /// `<id>-inactive.png`), its app's icon (`<pid>-icon.png`, 256 pixels)
    /// and `windows.json` (id, pid, app, title, size in points, the menu
    /// bar's titles), for drawing the host's own screen without the mock
    /// (Scripts/readme-demo.swift).
    func export(to directory: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        func write(_ image: CGImage, _ name: String) throws {
            let url = directory.appendingPathComponent(name)
            guard let destination = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil) else {
                throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: url.path])
            }
            CGImageDestinationAddImage(destination, image, nil)
            guard CGImageDestinationFinalize(destination) else { throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: url.path]) }
        }
        var entries: [[String: Any]] = []
        for app in apps {
            guard let active = picture(app.id, active: true), let inactive = picture(app.id, active: false) else { continue }
            try write(active, "\(app.id)-active.png")
            try write(inactive, "\(app.id)-inactive.png")
            try icon(pid: app.pid, side: 256)?.write(to: directory.appendingPathComponent("\(app.pid)-icon.png"))
            let size = windowSize(app.id)
            entries.append(["id": app.id, "pid": app.pid, "app": app.name, "title": app.title,
                            "width": size.width, "height": size.height,
                            "menus": app.menus.map(\.title)])
        }
        let data = try JSONSerialization.data(withJSONObject: ["windows": entries], options: [.prettyPrinted, .sortedKeys])
        try data.write(to: directory.appendingPathComponent("windows.json"))
    }

    /// The whole window's size in points, title bar included, as its
    /// pictures show it (`DemoApp.size` is its contents').
    func windowSize(_ id: UInt32) -> CGSize {
        guard let image = picture(id, active: false) else { return app(id)?.size ?? .zero }
        return CGSize(width: Double(image.width) / 2, height: Double(image.height) / 2)
    }

    // MARK: Windows

    private final class Window: NSWindow {
        // Draws as the key window would, as far as AppKit asks.
        override var isKeyWindow: Bool { true }
        override var isMainWindow: Bool { true }
    }

    private func render(_ app: DemoApp, active: Bool, size: CGSize?) -> CGImage? {
        let window: NSWindow
        switch app.pid {
        case 21: window = notes(app, width: size?.width)
        case 22: window = terminal(app)
        case 23: window = calculator(app)
        default: window = textEdit(app)
        }
        if let size {
            window.setFrame(NSRect(origin: .zero, size: size), display: false)
        } else {
            window.setContentSize(app.size)
        }
        guard let frameView = window.contentView?.superview else { return nil }
        frameView.layoutSubtreeIfNeeded()
        let size = frameView.bounds.size
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * 2), pixelsHigh: Int(size.height * 2),
                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
        rep.size = size
        frameView.cacheDisplay(in: frameView.bounds, to: rep)
        if active {
            // The title as the key window's: in the label colour, not grey.
            func titleField(in view: NSView) -> NSTextField? {
                if let field = view as? NSTextField, field.stringValue == window.title, !field.isHidden { return field }
                return view.subviews.lazy.compactMap(titleField).first
            }
            let field = window.titleVisibility == .visible ? titleField(in: frameView) : nil
            if let field {
                field.isHidden = true
                frameView.cacheDisplay(in: frameView.bounds, to: rep)
            }
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
            if let field, let superview = field.superview, let font = field.font {
                let frame = frameView.convert(field.frame, from: superview)
                window.effectiveAppearance.performAsCurrentDrawingAppearance {
                    (window.title as NSString).draw(at: CGPoint(x: frame.minX + 2, y: frame.minY),
                                                    withAttributes: [.font: font, .foregroundColor: NSColor.labelColor])
                }
            }
            for (kind, fill, edge) in [(NSWindow.ButtonType.closeButton, 0xFF5F57, 0xE2463F),
                                       (.miniaturizeButton, 0xFEBC2E, 0xE1A116), (.zoomButton, 0x28C840, 0x14AE2B)] {
                guard let button = window.standardWindowButton(kind), let superview = button.superview else { continue }
                let frame = frameView.convert(superview.convert(button.frame, to: nil), from: nil)
                let side = 14.0
                let circle = NSRect(x: frame.midX - side / 2, y: frame.midY - side / 2, width: side, height: side)
                color(fill).setFill()
                NSBezierPath(ovalIn: circle.insetBy(dx: -0.25, dy: -0.25)).fill()
                color(edge).setStroke()
                let ring = NSBezierPath(ovalIn: circle.insetBy(dx: 0.25, dy: 0.25))
                ring.lineWidth = 0.5
                ring.stroke()
            }
            NSGraphicsContext.restoreGraphicsState()
        }
        return rep.cgImage
    }

    private func color(_ hex: Int, alpha: Double = 1) -> NSColor {
        NSColor(srgbRed: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255,
                blue: Double(hex & 0xFF) / 255, alpha: alpha)
    }

    private func window(_ app: DemoApp, style: NSWindow.StyleMask, dark: Bool) -> NSWindow {
        let window = Window(contentRect: NSRect(origin: .zero, size: app.size), styleMask: style, backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.title = app.title
        window.isReleasedWhenClosed = false
        return window
    }

    // MARK: Notes

    private let toolbars = Toolbars()

    /// Narrower than `width` Notes folds its folders away, as it does.
    private func notes(_ app: DemoApp, width: CGFloat?) -> NSWindow {
        let window = window(app, style: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], dark: dark)
        let split = NSSplitViewController()
        let folders = NSSplitViewItem(sidebarWithViewController: controller(NotesFolders()))
        folders.minimumThickness = 192
        folders.maximumThickness = 192
        let list = NSSplitViewItem(contentListWithViewController: controller(NotesList()))
        list.minimumThickness = 186
        list.maximumThickness = 186
        folders.isCollapsed = (width ?? .infinity) < 700
        split.addSplitViewItem(folders)
        split.addSplitViewItem(list)
        split.addSplitViewItem(NSSplitViewItem(viewController: controller(NoteBody())))
        window.contentViewController = split
        toolbars.splitView = split.splitView
        let toolbar = NSToolbar(identifier: "notes")
        toolbar.delegate = toolbars
        toolbar.displayMode = .iconOnly
        window.toolbar = toolbar
        window.toolbarStyle = .unified
        window.titleVisibility = .hidden
        return window
    }

    private func controller(_ view: NSView) -> NSViewController {
        let controller = NSViewController()
        controller.view = view
        return controller
    }

    // MARK: Terminal

    private func terminal(_ app: DemoApp) -> NSWindow {
        // Terminal's dark profile, whatever the appearance.
        let window = window(app, style: [.titled, .closable, .miniaturizable, .resizable], dark: true)
        window.contentView = TerminalText()
        return window
    }

    // MARK: Calculator

    private func calculator(_ app: DemoApp) -> NSWindow {
        let window = window(app, style: [.titled, .closable, .miniaturizable, .fullSizeContentView], dark: dark)
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.contentView = CalculatorKeys(dark: dark)
        return window
    }

    // MARK: TextEdit

    private func textEdit(_ app: DemoApp) -> NSWindow {
        let window = window(app, style: [.titled, .closable, .miniaturizable, .resizable], dark: dark)
        let scroll = NSScrollView(frame: NSRect(origin: .zero, size: app.size))
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder
        let text = NSTextView(frame: NSRect(origin: .zero, size: app.size))
        text.isRichText = true
        text.usesRuler = true
        text.textContainerInset = NSSize(width: 18, height: 14)
        text.autoresizingMask = [.width]
        scroll.documentView = text
        window.contentView = scroll
        scroll.hasHorizontalRuler = true
        scroll.rulersVisible = true
        text.isRulerVisible = true
        let body = NSFont.systemFont(ofSize: 13)
        let ink = NSColor.textColor
        let paragraph = NSMutableParagraphStyle()
        paragraph.paragraphSpacing = 8
        paragraph.lineSpacing = 2
        let document = NSMutableAttributedString()
        func add(_ string: String, _ font: NSFont) {
            document.append(NSAttributedString(string: string, attributes: [.font: font, .foregroundColor: ink, .paragraphStyle: paragraph]))
        }
        add("Weekend on the Island\n", NSFont.boldSystemFont(ofSize: 20))
        add("Saturday: the 9:40 ferry from pier 3, back on the last boat at 17:15.\n", body)
        add("Walk the cliff path to the lighthouse, then lunch at the harbour café. Swim if the water is warm.\n", body)
        add("Bring: camera, a jacket, sunscreen, the tickets.\n", body)
        text.textStorage?.setAttributedString(document)
        return window
    }
}

// MARK: - Notes' parts

/// The toolbar items Notes has, as AppKit draws them.
private final class Toolbars: NSObject, NSToolbarDelegate {
    weak var splitView: NSSplitView?
    private static let symbols = ["sidebar": "sidebar.left", "compose": "square.and.pencil", "format": "textformat", "checklist": "checklist",
                                  "table": "tablecells", "share": "square.and.arrow.up", "search": "magnifyingglass"]

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        // The sidebar's button drawn like the others: AppKit's own draws as
        // pressed in a window that was never shown.
        [.init("sidebar"), .sidebarTrackingSeparator, .init("compose"), .init("listEnd"),
         .init("format"), .init("checklist"), .init("table"), .flexibleSpace, .init("share"), .init("search")]
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarDefaultItemIdentifiers(toolbar)
    }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier,
                 willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        if id.rawValue == "listEnd" {
            // Where the list's column ends, as in Notes.
            return splitView.map { NSTrackingSeparatorToolbarItem(identifier: id, splitView: $0, dividerIndex: 1) }
        }
        guard let symbol = Self.symbols[id.rawValue] else { return nil }
        let item = NSToolbarItem(itemIdentifier: id)
        item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        item.isBordered = true
        item.label = id.rawValue
        return item
    }
}

/// A flipped view that knows where the toolbar ends.
private class Pane: NSView {
    override var isFlipped: Bool { true }

    /// The height the title bar and toolbar take from the top.
    var top: CGFloat {
        guard let window else { return 52 }
        let layout = convert(window.contentLayoutRect, from: nil)
        return max(0, layout.minY)
    }

    func text(_ string: String, at point: CGPoint, size: CGFloat, weight: NSFont.Weight = .regular,
              color: NSColor = .labelColor, width: CGFloat? = nil) {
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        let attributes: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: size, weight: weight),
                                                         .foregroundColor: color, .paragraphStyle: style]
        let string = string as NSString
        if let width {
            string.draw(with: CGRect(x: point.x, y: point.y, width: width, height: size * 1.6),
                        options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], attributes: attributes)
        } else {
            string.draw(at: point, withAttributes: attributes)
        }
    }

    func symbol(_ name: String, in rect: CGRect, color: NSColor, size: CGFloat = 13, colors: [NSColor]? = nil) {
        guard let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: size, weight: .regular).applying(.init(paletteColors: colors ?? [color]))) else { return }
        let fitted = CGRect(x: rect.midX - image.size.width / 2, y: rect.midY - image.size.height / 2,
                            width: image.size.width, height: image.size.height)
        image.draw(in: fitted, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    }
}

private final class NotesFolders: Pane {
    override func draw(_ dirtyRect: NSRect) {
        var y = top + 8
        text("iCloud", at: CGPoint(x: 18, y: y), size: 11, weight: .semibold, color: .secondaryLabelColor)
        y += 22
        let rows = [("folder", "Notes", "12"), ("folder", "Travel", "4"), ("folder", "Home", "7"), ("trash", "Recently Deleted", "2")]
        for (index, row) in rows.enumerated() {
            let rect = CGRect(x: 10, y: y, width: bounds.width - 20, height: 26)
            if index == 1 {
                NSColor.labelColor.withAlphaComponent(0.09).setFill()
                NSBezierPath(roundedRect: rect, xRadius: 7, yRadius: 7).fill()
            }
            symbol(row.0, in: CGRect(x: rect.minX + 6, y: rect.minY, width: 18, height: rect.height),
                   color: .systemYellow)
            let count = (row.2 as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 12)]).width
            text(row.1, at: CGPoint(x: rect.minX + 30, y: rect.minY + 5), size: 13, width: rect.width - 48 - count)
            text(row.2, at: CGPoint(x: rect.maxX - 12 - count, y: rect.minY + 5), size: 12, color: .secondaryLabelColor)
            y += 28
        }
    }
}

private final class NotesList: Pane {
    override func draw(_ dirtyRect: NSRect) {
        NSColor.textBackgroundColor.setFill()
        bounds.fill()
        var y = top + 6
        let notes = [("Saturday", "9:12", "9:40 ferry from pier 3"), ("Groceries", "Yesterday", "Oranges, bread, coffee"),
                          ("Books to Read", "Monday", "The Old Man and the Sea"), ("Gift Ideas", "12/11/26", "A tide clock for Dad")]
        for (index, note) in notes.enumerated() {
            let rect = CGRect(x: 8, y: y, width: bounds.width - 16, height: 52)
            if index == 0 {
                NSColor.systemYellow.withAlphaComponent(0.85).setFill()
                NSBezierPath(roundedRect: rect, xRadius: 8, yRadius: 8).fill()
            }
            let ink: NSColor = index == 0 ? NSColor(white: 0.1, alpha: 1) : .labelColor
            let soft: NSColor = index == 0 ? NSColor(white: 0.1, alpha: 0.6) : .secondaryLabelColor
            text(note.0, at: CGPoint(x: rect.minX + 12, y: rect.minY + 8), size: 13, weight: .bold, color: ink, width: rect.width - 24)
            text(note.1, at: CGPoint(x: rect.minX + 12, y: rect.minY + 28), size: 12, color: ink)
            let dateWidth = (note.1 as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 12)]).width
            text(note.2, at: CGPoint(x: rect.minX + 18 + dateWidth, y: rect.minY + 28), size: 12, color: soft,
                 width: rect.width - 30 - dateWidth)
            if index > 1 {
                NSColor.separatorColor.setFill()
                CGRect(x: rect.minX + 12, y: rect.minY - 1, width: rect.width - 24, height: 1).fill()
            }
            y += 54
        }
    }
}

private final class NoteBody: Pane {
    override func draw(_ dirtyRect: NSRect) {
        NSColor.textBackgroundColor.setFill()
        bounds.fill()
        let date = "25 November 2026 at 9:12"
        let dateSize = (date as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 11)])
        text(date, at: CGPoint(x: (bounds.width - dateSize.width) / 2, y: top + 10), size: 11, color: .tertiaryLabelColor)
        var y = top + 38
        text("Saturday", at: CGPoint(x: 24, y: y), size: 22, weight: .bold)
        y += 40
        text("9:40 ferry from pier 3", at: CGPoint(x: 24, y: y), size: 14)
        y += 30
        let checks = [("Tickets in Wallet", true), ("Camera and a jacket", true), ("Lunch on the island, 12:30", false),
                           ("Last boat back 17:15", false)]
        for (title, done) in checks {
            symbol(done ? "checkmark.circle.fill" : "circle", in: CGRect(x: 24, y: y, width: 18, height: 20),
                   color: done ? .systemYellow : .tertiaryLabelColor, size: 15, colors: done ? [.white, .systemYellow] : nil)
            text(title, at: CGPoint(x: 50, y: y + 1), size: 14, color: done ? .secondaryLabelColor : .labelColor)
            y += 28
        }
    }
}

// MARK: - Terminal's text

private final class TerminalText: NSView {
    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        NSColor(srgbRed: 0.11, green: 0.11, blue: 0.12, alpha: 1).setFill()
        bounds.fill()
        let font = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
        let plain = NSColor(white: 0.92, alpha: 1)
        let dim = NSColor(white: 0.62, alpha: 1)
        let green = NSColor(srgbRed: 0.42, green: 0.85, blue: 0.45, alpha: 1)
        let prompt = "dev@mini ferry % "
        let lines: [[(String, NSColor)]] = [
            [("Last login: Tue Nov 25 09:38:12 on ttys001", plain)],
            [(prompt, plain), ("git pull", plain)],
            [("Already up to date.", plain)],
            [(prompt, plain), ("swift build", plain)],
            [("Building for debugging...", dim)],
            [("[1/9] Write sources", dim)],
            [("[4/9] Compiling FerryKit Messages.swift", dim)],
            [("[7/9] Compiling Ferry ClientApp.swift", dim)],
            [("[9/9] Linking Ferry", dim)],
            [("Build complete! ", green), ("(12.84s)", plain)],
            [(prompt, plain)],
        ]
        var y = 6.0
        var cursor = CGPoint.zero
        for line in lines {
            var x = 8.0
            for (string, color) in line {
                let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
                (string as NSString).draw(at: CGPoint(x: x, y: y), withAttributes: attributes)
                x += (string as NSString).size(withAttributes: attributes).width
            }
            cursor = CGPoint(x: x, y: y)
            y += 16
        }
        NSColor(white: 0.85, alpha: 1).setFill()
        CGRect(x: cursor.x + 1, y: cursor.y + 1, width: 7, height: 14).fill()
    }
}

// MARK: - Calculator's keys

private final class CalculatorKeys: NSView {
    let dark: Bool
    init(dark: Bool) {
        self.dark = dark
        super.init(frame: .zero)
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        (dark ? NSColor(white: 0.13, alpha: 1) : NSColor(white: 0.95, alpha: 1)).setFill()
        bounds.fill()
        let ink: NSColor = dark ? .white : .black
        let display = "1,284" as NSString
        let displayFont = NSFont.systemFont(ofSize: 50, weight: .light)
        let size = display.size(withAttributes: [.font: displayFont])
        display.draw(at: CGPoint(x: bounds.width - 18 - size.width, y: 52), withAttributes: [.font: displayFont, .foregroundColor: ink])
        let rows = [["⌫", "AC", "%", "÷"], ["7", "8", "9", "×"], ["4", "5", "6", "−"], ["1", "2", "3", "+"], ["±", "0", ".", "="]]
        let gap = 10.0
        let side = (bounds.width - 16 - gap * 3) / 4
        var y = bounds.height - 12 - Double(rows.count) * side - Double(rows.count - 1) * gap
        let orange = NSColor(srgbRed: 1, green: 0.62, blue: 0.04, alpha: 1)
        for (row, keys) in rows.enumerated() {
            for (column, key) in keys.enumerated() {
                let rect = CGRect(x: 8 + Double(column) * (side + gap), y: y, width: side, height: side)
                let fill: NSColor
                var label = ink
                if column == 3 {
                    fill = orange
                    label = .white
                } else if row == 0 {
                    fill = dark ? NSColor(white: 0.36, alpha: 1) : NSColor(white: 0.83, alpha: 1)
                } else {
                    fill = dark ? NSColor(white: 0.24, alpha: 1) : .white
                }
                fill.setFill()
                NSBezierPath(ovalIn: rect).fill()
                let font = NSFont.systemFont(ofSize: column == 3 ? 24 : 20, weight: .regular)
                let text = key as NSString
                let textSize = text.size(withAttributes: [.font: font])
                text.draw(at: CGPoint(x: rect.midX - textSize.width / 2, y: rect.midY - textSize.height / 2),
                          withAttributes: [.font: font, .foregroundColor: label])
            }
            y += side + gap
        }
    }
}
