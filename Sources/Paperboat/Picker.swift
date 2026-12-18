import AppKit
import PaperboatClientKit
import PaperboatKit
import SwiftUI

/// A window of one of the Macs: the Mac (`MacLink.id`) and the window's
/// number there. Two Macs may have windows of the same number.
struct WindowKey: Hashable {
    var mac: Int
    var id: UInt32
}

/// An app one of the Macs could open, by where it is there.
struct AppPath: Hashable {
    var mac: Int
    var path: String
}

/// What the window list shows.
final class PickerModel: ObservableObject {
    /// What the window shows when it is about one Mac, or none: with several
    /// Macs it is `ready`, and each Mac's own state is in `macs`.
    enum Status: Equatable {
        /// No host chosen yet: the Macs to choose from.
        case choosing
        case connecting
        case ready
        case failed(String)
        /// Another device connected to the host and has this Mac's place.
        case replaced
        case pairing(Pairing)
    }

    /// One Mac this Mac is connected to, or trying to be, and what the list
    /// shows of it.
    struct MacGroup: Identifiable, Equatable {
        enum State: Equatable {
            case connecting
            case ready
            case failed(String)
            /// An older host, which serves one device at a time, gave this
            /// Mac's place to another device.
            case replaced
            /// There is no key for it yet.
            case needsPairing
        }

        /// `MacLink.id`.
        let id: Int
        var name: String
        var address: String
        /// The id the Mac is paired under, when known: what its card in the
        /// list of Macs is.
        var hostID: String?
        var state: State = .connecting
        /// The failure is one pairing again could mend.
        var canPair = true
        var windows: [WindowInfo] = []
        /// Its apps' small icons, by process.
        var icons: [Int32: NSImage] = [:]
        /// Small pictures of its windows, by their number.
        var previews: [UInt32: NSImage] = [:]
        /// The apps it could open, and their icons by where each is.
        var apps: [LaunchableApp] = []
        var appIcons: [String: NSImage] = [:]
    }

    /// In the order they were connected.
    @Published var macs: [MacGroup] = []
    /// The list of Macs is shown while connected, to connect another.
    @Published var addingMac = false

    /// Changes one Mac's part of the list; nothing is published when nothing changed.
    func update(mac id: Int, _ change: (inout MacGroup) -> Void) {
        guard let index = macs.firstIndex(where: { $0.id == id }) else { return }
        var group = macs[index]
        change(&group)
        if group != macs[index] { macs[index] = group }
    }

    /// The Mac whose card this is, when it is connected or being connected.
    func group(for card: HostCard) -> MacGroup? {
        let address = Discovery.normalized(card.host.address)
        return macs.first { $0.hostID == card.id || Discovery.normalized($0.address) == address }
    }

    /// Each Mac under a heading of its own: only when there are several.
    var showsMacHeaders: Bool { macs.count > 1 }

    /// The title bar's name: the connected Mac's, or how many there are.
    var titleName: String {
        macs.count > 1 ? L("\(macs.count) 台 Mac", "\(macs.count) Macs") : hostName
    }

    enum Pairing: Equatable {
        /// Reaching the host's pairing port.
        case contacting(String)
        /// The number both Macs show, for the host's user to compare.
        case confirming(code: String, host: String)
    }

    @Published var status: Status = .connecting
    /// The one Mac's name, while the window is about one.
    @Published var hostName = ""
    /// The address field, and the one Mac's address.
    @Published var address = ""
    @Published var search = ""
    @Published var notice: String?
    /// The failure is one pairing again could mend: not when the host
    /// turned this Mac away with a reason (missing permissions there).
    @Published var failureCanPair = true
    @Published var pulling: WindowKey?
    /// The app being opened on one of the Macs, until its window is here.
    @Published var opening: AppPath?
    /// What the list shows of the other Mac while nothing is searched for:
    /// its open windows, or the apps it could open. Under the windows the
    /// apps were out of sight below everything that is open there.
    enum Scope: String { case windows, apps }
    @Published var scope = Scope.windows
    /// Paperboat Hosts on this network, and which of them this Mac is paired with.
    @Published var hosts: [DiscoveredHost] = []
    @Published var pairedIDs: Set<String> = []
    /// Still in the first seconds of looking for them.
    @Published var searching = true
    /// The system does not let Paperboat look on the local network.
    @Published var localNetworkDenied = false
    /// What Tailscale on this Mac says (nil: not asked yet), and the Macs
    /// on it that run Paperboat Host: the way to a Mac on another network.
    @Published var tailscale: TailscaleStatus?
    @Published var tailscaleHosts: [DiscoveredHost] = []
    @Published var checkingTailscale = false
    /// Tailscale here is the app, which a click can open.
    @Published var tailscaleHasApp = true
    /// The connected Mac can also be reached when this one is elsewhere.
    @Published var reachableFromAnywhere = false
    /// The explanation of that is open.
    @Published var showingAway = false
    /// The rows under the list of Macs that are open: typing an address,
    /// and the way to a Mac on another network.
    @Published var showingAddress = false
    @Published var showingTailscale = false
    /// The row for sharing this Mac's own windows is open; whether sharing
    /// is on (Sharing), and whether this build can share at all.
    @Published var showingShare = false
    @Published var sharing = false
    @Published var canShare = true
    /// Whether Paperboat Host, sharing this Mac, has both permissions (nil:
    /// not known, or not sharing).
    @Published var sharingIssue: String?
    @Published var sharingReady: Bool?
    /// The "?" popovers.
    @Published var showingHelp = false
    @Published var showingTailscaleHelp = false

    /// What the list says about this Mac's microphone, which apps on the
    /// other Mac can record from.
    enum MicrophoneNote: Equatable {
        /// These apps are hearing it now.
        case inUse([String])
        /// These apps want it, and Paperboat may not record.
        case denied([String])
        /// It would not open.
        case failed(String)
    }
    @Published var microphone: MicrophoneNote?

    /// How the windows are shown: pictures in a grid, or a list grouped by
    /// app. Kept for the next launch.
    enum ListStyle: String { case grid, list }
    @Published var listStyle = ListStyle(rawValue: UserDefaults.standard.string(forKey: "windowListStyle") ?? "") ?? .grid {
        didSet { UserDefaults.standard.set(listStyle.rawValue, forKey: "windowListStyle") }
    }

    /// The gear: the Settings window.
    var onOpenSettings: (() -> Void)?

    /// A window of a Mac (`MacGroup.id`) is clicked, or sent back.
    var onPull: ((Int, WindowInfo) -> Void)?
    var onRelease: ((Int, WindowInfo) -> Void)?
    /// Opens an app on a Mac and fetches its window.
    var onOpenApp: ((Int, LaunchableApp) -> Void)?
    var onConnect: ((String) -> Void)?
    var onChoose: ((DiscoveredHost) -> Void)?
    /// Leaves every connected Mac for the list of Macs.
    var onDisconnect: (() -> Void)?
    /// One Mac of several: tried again (also to take it back), paired, left.
    var onReconnect: ((Int) -> Void)?
    var onPairMac: ((Int) -> Void)?
    var onDisconnectMac: ((Int) -> Void)?
    /// Shows the list of Macs, to connect another one.
    var onAddMac: (() -> Void)?
    var onPair: ((String) -> Void)?
    var onCancelPairing: (() -> Void)?
    /// Opens the Tailscale app, or the page to get it from.
    var onOpenTailscale: (() -> Void)?
    var onCheckTailscale: (() -> Void)?
    /// Opens System Settings at Privacy > Microphone.
    var onOpenMicrophoneSettings: (() -> Void)?
    /// Opens System Settings at Privacy > Local Network.
    var onOpenLocalNetworkSettings: (() -> Void)?
    /// Looks for hosts on this network again.
    var onSearchAgain: (() -> Void)?
    /// Opens one of `PaperboatLinks`.
    var onOpenLink: ((URL) -> Void)?
    /// Turns sharing this Mac's windows on or off.
    var onShare: ((Bool) -> Void)?
    /// Opens Paperboat Host's setup window.
    var onOpenHostSetup: (() -> Void)?

    /// What the part of the list for this network shows.
    var nearby: HostSearch.Nearby {
        HostSearch.nearby(found: hosts.count, searching: searching, localNetworkDenied: localNetworkDenied)
    }

    /// Whether this Mac has paired with a host before: then the one it
    /// looks for is that one, not a new one.
    var guide: HostSearch.Guide {
        HostSearch.guide(found: hosts.count, reachable: tailscaleHosts.count, paired: !pairedIDs.isEmpty,
                         searching: searching, localNetworkDenied: localNetworkDenied)
    }

    /// One card per Mac, found on this network, over Tailscale, or both.
    struct HostCard: Identifiable {
        let host: DiscoveredHost
        var nearby: Bool
        var overTailscale: Bool
        var id: String { host.id }
    }

    /// A Mac on this network that Tailscale also reaches says both: that is
    /// what tells it can be reached from elsewhere.
    var hostCards: [HostCard] {
        var cards = hosts.map { HostCard(host: $0, nearby: true, overTailscale: false) }
        for host in tailscaleHosts {
            if let index = cards.firstIndex(where: { $0.id == host.id }) {
                cards[index].overTailscale = true
            } else {
                cards.append(HostCard(host: host, nearby: false, overTailscale: true))
            }
        }
        return cards
    }

    /// Every Mac's windows, in the order of the Macs.
    var windows: [WindowInfo] { macs.flatMap(\.windows) }

    /// Every Mac's windows the search lets through, as the list shows them.
    var shownWindows: [WindowInfo] { macs.flatMap(shownWindows(of:)) }

    /// The windows of one Mac the search lets through, in the order of their
    /// apps' names, each app's windows together.
    func shownWindows(of group: MacGroup) -> [WindowInfo] {
        let windows = group.windows
        let needle = search.trimmingCharacters(in: .whitespaces).lowercased()
        let shown = needle.isEmpty ? windows : windows.filter {
            $0.app.lowercased().contains(needle) || $0.title.lowercased().contains(needle)
        }
        var order: [Int32] = []
        var byApp: [Int32: [WindowInfo]] = [:]
        for window in shown {
            if byApp[window.pid] == nil { order.append(window.pid) }
            byApp[window.pid, default: []].append(window)
        }
        return order
            .sorted { (byApp[$0]?.first?.app ?? "").localizedCaseInsensitiveCompare(byApp[$1]?.first?.app ?? "") == .orderedAscending }
            .flatMap { byApp[$0] ?? [] }
    }

    /// The apps of one Mac the search lets through.
    func shownApps(of group: MacGroup) -> [LaunchableApp] {
        let needle = search.trimmingCharacters(in: .whitespaces)
        return needle.isEmpty ? group.apps : group.apps.filter { $0.matches(needle) }
    }

    /// Some Mac says which apps it could open.
    var listsApps: Bool { macs.contains { !$0.apps.isEmpty } }
}

/// The texts about several Macs at once.
enum MacsCopy {
    static var connecting: String { L("正在连接…", "Connecting…") }
    static var connected: String { L("已连接", "Connected") }
    static var notConnected: String { L("未连接", "Not Connected") }
    static var replaced: String { L("已被另一台设备接管", "Taken Over by Another Device") }
    static var replacedDetail: String { L("这台 Mac 一次只能连接一台设备。", "This Mac serves one device at a time.") }
    static var needsPairing: String { L("需要配对", "Pairing Required") }
    static var noWindows: String { L("没有打开的窗口。", "No open windows.") }
    static var connectAnother: String { L("连接其他 Mac…", "Connect Another Mac…") }
    static var disconnectAll: String { L("断开所有 Mac", "Disconnect All Macs") }
    static var back: String { L("返回", "Back") }
    /// A window another device has now; fetching it takes it from there.
    static func elsewhere(_ device: String) -> String { L("正在 \(device) 上", "On \(device)") }
    static func taken(_ title: String, by device: String) -> String {
        L("「\(title)」已移到 \(device) 上。", "“\(title)” moved to \(device).")
    }
    static var limit: String {
        L("最多可同时连接 \(Paperboat.maxDevices) 台 Mac。请先断开其中一台。",
          "You can connect to up to \(Paperboat.maxDevices) Macs at once. Disconnect one first.")
    }
    /// A notice from one of several Macs says which.
    static func from(_ mac: String, _ text: String) -> String { L("\(mac)：\(text)", "\(mac): \(text)") }
    static func sendBack(_ window: String, mac: String?) -> String {
        guard let mac else { return L("送回：\(window)", "Send Back: \(window)") }
        return L("送回：\(window)（\(mac)）", "Send Back: \(window) (\(mac))")
    }
}

/// The texts of the part of the list that opens apps on the other Mac.
enum DropCopy {
    static var folders: String { L("不支持发送文件夹，请先压缩。", "Folders cannot be sent. Compress them first.") }
    static var failed: String { L("无法将文件发送到另一台 Mac。", "The files could not be sent to the other Mac.") }
    static var tooLarge: String { L("一次最多发送 4 GB、500 个文件。", "You can send up to 4 GB and 500 files at a time.") }
    static var saved: String { L("文件未被窗口接收，已存入另一台 Mac 的“下载”文件夹。", "The window did not accept the files. They were saved to the Downloads folder on the other Mac.") }
}

enum LaunchCopy {
    static var heading: String { L("另一台 Mac 上的 App", "Apps on the Other Mac") }
    static func tooltip(_ name: String) -> String { L("在另一台 Mac 上打开“\(name)”，并将窗口移到这台 Mac", "Open \(name) on the other Mac and bring its window to this Mac") }
    static var noMatches: String { L("没有匹配的 App 或窗口。", "No matching apps or windows.") }
    static func noWindow(_ name: String) -> String { L("“\(name)”已在另一台 Mac 上打开，但未显示可移到这台 Mac 的窗口。", "\(name) opened on the other Mac, but it did not show a window that could be brought to this Mac.") }
    static func failed(_ name: String, reason: String) -> String {
        reason.isEmpty ? L("无法在另一台 Mac 上打开“\(name)”。", "Could not open \(name) on the other Mac.") : L("无法在另一台 Mac 上打开“\(name)”。\(reason)", "Could not open \(name) on the other Mac. \(reason)")
    }
}

struct PickerView: View {
    @ObservedObject var model: PickerModel

    private var pairing: Bool {
        if case .pairing = model.status { return true }
        return false
    }

    var body: some View {
        VStack(spacing: 0) {
            switch model.status {
            case .pairing(let pairing):
                pairingView(pairing)
            case _ where model.addingMac:
                Chooser(model: model)
            case .ready:
                WindowList(model: model)
            case .choosing, .failed:
                Chooser(model: model)
            case .connecting:
                WaitingScreen(title: L("正在连接到 \(target)…", "Connecting to \(target)…"))
            case .replaced:
                replacedView
            }
            if let banner = microphoneBanner {
                banner
            }
            if showsFooter {
                footer
            }
        }
        .frame(minWidth: 440, minHeight: 460)
        .windowGround()
        // In the row of the window's three buttons while connected (the
        // app sets whether the title shows).
        .toolbar {
            // The connected list has its own row of buttons (WindowList),
            // the gear at its end; the other screens have the gear alone.
            if model.addingMac && !pairing {
                // The list of Macs while connected: back to the windows.
                ToolbarItem(placement: .navigation) {
                    Button { model.addingMac = false } label: {
                        Label(MacsCopy.back, systemImage: "chevron.left")
                    }
                    .help(MacsCopy.back)
                }
                ToolbarItem(placement: .automatic) { SettingsMenu(model: model) }
            } else if model.status == .ready {
                // The connected Mac's name, its windows' count and a ⌄: a
                // click switches to another Mac. Drawn here, as the window's
                // own title shows no menu (the window keeps the name for
                // Mission Control; ClientApp sets it and hides it).
                ToolbarItem(placement: .navigation) {
                    Menu { SwitchMacItems(model: model) } label: {
                        HStack(spacing: 6) {
                            VStack(alignment: .leading, spacing: 0) {
                                Text(model.titleName).font(.headline).lineLimit(1)
                                Text(windowCount).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                            }
                            Image(systemName: "chevron.down")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(.secondary)
                        }
                    }
                    .menuIndicator(.hidden)
                    .menuStyle(.button)
                    .buttonStyle(.plain)
                    .fixedSize()
                    .help(L("连接或断开 Mac", "Connect or Disconnect Macs"))
                }
                // What the hidden title used to fill: the list's buttons stay
                // at the right end.
                if #available(macOS 26.0, *) { ToolbarSpacer(.flexible) }
            } else {
                ToolbarItem(placement: .automatic) { SettingsMenu(model: model) }
            }
        }
    }

    /// Every connected Mac's together.
    private var windowCount: String { Self.windowCount(model.windows.count) }

    static func windowCount(_ count: Int) -> String {
        count == 1 ? L("1 个打开的窗口", "1 open window") : L("\(count) 个打开的窗口", "\(count) open windows")
    }

    /// The host's name once it said it, its address until then.
    private var target: String { model.hostName.isEmpty ? model.address : model.hostName }

    /// Said when an app on the other Mac wants the microphone and does not
    /// get it, with what to do.
    private var microphoneBanner: AnyView? {
        let content: AnyView
        switch model.microphone {
        case .denied(let apps):
            let who = apps.isEmpty ? L("另一台 Mac 上的某个 App", "An app on the other Mac") : apps.map { L("「\($0)」", "“\($0)”") }.joined(separator: L("、", ", "))
            content = AnyView(HStack(spacing: 12) {
                SymbolTile("mic.slash", tint: MacLook.warning, side: 30)
                Text(L("\(who) 请求使用这台 Mac 的麦克风，但 Paperboat 没有麦克风权限。", "\(who) requested this Mac's microphone, but Paperboat does not have Microphone permission."))
                    .font(.system(size: 12))
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                Button(L("打开系统设置", "Open System Settings")) { model.onOpenMicrophoneSettings?() }
                    .buttonStyle(.secondary)
                    .help(L("前往“隐私与安全性”→“麦克风”打开 Paperboat。", "Turn on Paperboat in Privacy & Security → Microphone."))
            })
        case .failed(let text):
            content = AnyView(HStack(spacing: 12) {
                SymbolTile("mic.slash", tint: MacLook.warning, side: 30)
                Text(text).font(.system(size: 12)).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            })
        case .inUse, nil:
            return nil
        }
        return AnyView(content
            .padding(12)
            .cardSurface()
            .padding(.horizontal, 16)
            .padding(.bottom, 12))
    }

    /// The host serves one device at a time, and the newest one wins. Coming
    /// straight back would take the Mac from whoever just picked it up, so
    /// this waits to be asked.
    private var replacedView: some View {
        let name = target
        return CenteredScreen {
            SymbolTile("arrow.left.arrow.right", side: 72)
        } title: {
            L("另一台设备已接管 \(name)", "Another Device Took Over \(name)")
        } line: {
            L("另一台 Mac 一次只能连接一台设备。待该设备使用完毕后，点击下方按钮即可重新接管。", "The other Mac serves one device at a time. When that device is done, click below to take it back.")
        } actions: {
            Button(L("重新接管", "Take Back")) { model.onConnect?(model.address) }
                .buttonStyle(.prominent)
                .keyboardShortcut(.defaultAction)
        }
    }

    @ViewBuilder private func pairingView(_ pairing: PickerModel.Pairing) -> some View {
        switch pairing {
        case .contacting(let host):
            WaitingScreen(title: L("正在联系 \(host)…", "Contacting \(host)…")) {
                Button(L("取消", "Cancel")) { model.onCancelPairing?() }
                    .buttonStyle(.secondary)
                    .keyboardShortcut(.cancelAction)
            }
        case .confirming(let code, let host):
            CenteredScreen {
                CodeDigits(code: code)
            } title: {
                L("正在与 \(host) 配对", "Pairing with \(host)")
            } line: {
                L("请确认 \(host) 显示了相同的数字，然后在 \(host) 上点击“允许”。", "Check that \(host) shows the same number, then click Allow on \(host).")
            } actions: {
                HStack(spacing: 12) {
                    ProgressView().controlSize(.small)
                    Button(L("取消", "Cancel")) { model.onCancelPairing?() }
                        .buttonStyle(.secondary)
                        .keyboardShortcut(.cancelAction)
                }
            }
        }
    }

    private var showsFooter: Bool {
        if model.notice != nil { return true }
        if case .inUse = model.microphone, model.status == .ready { return true }
        return false
    }

    /// A short line at the bottom: what the host said, or who is using the
    /// microphone.
    private var footer: some View {
        HStack(spacing: 8) {
            if let notice = model.notice {
                Image(systemName: "info.circle.fill").foregroundStyle(MacLook.accent)
                Text(notice)
                    .lineLimit(2)
                    .help(notice)
            }
            Spacer(minLength: 8)
            if case .inUse(let apps) = model.microphone, model.status == .ready {
                // Modest, like the system's own indicator: who is listening.
                let names = apps.joined(separator: L("、", ", "))
                Label {
                    Text(apps.isEmpty
                         ? L("另一台 Mac 上的 App 正在使用麦克风", "An app on the other Mac is using this Mac's microphone")
                         : L("\(names) 正在使用麦克风", "Microphone in use by \(names)"))
                        .lineLimit(1)
                } icon: {
                    Image(systemName: "mic.fill").foregroundStyle(MacLook.warning)
                }
                // Whole: the notice beside it gives way instead.
                .fixedSize()
                .help(L("另一台 Mac 上的这些 App 正在使用这台 Mac 的麦克风。你可以在 Paperboat 菜单中关闭此功能。", "These apps on the other Mac are using this Mac's microphone. You can turn this off in the Paperboat menu."))
            }
        }
        .font(.system(size: 12))
        .foregroundStyle(.secondary)
        .padding(.horizontal, 18)
        .padding(.vertical, 9)
        .background(MacLook.surface.opacity(0.6))
        .overlay(alignment: .top) { Rectangle().fill(MacLook.hairline).frame(height: 1) }
    }
}

// MARK: - Before a host is chosen

/// Choosing a Mac: the Macs found as large cards, or a pulse while still
/// looking, or what to do when there are none; below, typing an address
/// and the way to a Mac on another network, each one quiet row.
private struct Chooser: View {
    @ObservedObject var model: PickerModel

    private var failure: String? {
        if case .failed(let reason) = model.status { return reason }
        return nil
    }

    // Anchored at the top, a little way down the window, not centred: a
    // row that opens pushes what is under it down, and the rest stays
    // where it was (the owner, 2026-11-25).
    var body: some View {
        GeometryReader { geometry in
            ScrollView {
                content
                    .padding(.top, max(0, geometry.size.height * 0.1))
                    .frame(maxWidth: .infinity, alignment: .top)
                    .overlayScrollers()
            }
            .scrollBounceBehavior(.basedOnSize)
        }
    }

    private var content: some View {
        VStack(spacing: 0) {
                header
                if !model.hostCards.isEmpty {
                    VStack(spacing: 10) {
                        ForEach(model.hostCards) { card in
                            HostCardView(card: card, paired: model.pairedIDs.contains(card.id),
                                         connected: model.group(for: card)?.state == .ready) { model.onChoose?(card.host) }
                        }
                    }
                    .padding(.top, 24)
                }
                MoreRows(model: model, prominentConnect: failure == nil && model.hostCards.isEmpty == false)
                    .padding(.top, 24)
            }
            .padding(.horizontal, 28)
            .padding(.vertical, 24)
            .frame(maxWidth: 520)
            .frame(maxWidth: .infinity)
    }

    /// One focal point, one title, at most one line, at most one prominent button.
    @ViewBuilder private var header: some View {
        if let failure {
            Hero {
                SymbolTile("exclamationmark.triangle.fill", tint: MacLook.warning, side: 64)
            } title: {
                L("未连接", "Not Connected")
            } line: {
                failure
            } actions: {
                HStack(spacing: 10) {
                    Button(L("重试", "Try Again")) { model.onConnect?(model.address) }
                        .buttonStyle(.prominent)
                        .keyboardShortcut(.defaultAction)
                    if model.failureCanPair {
                        Button(L("配对", "Pair")) { model.onPair?(model.address) }
                            .buttonStyle(.secondary)
                            .help(L("与该地址的 Mac 配对。", "Pair with the Mac at this address."))
                    }
                }
            }
        } else if model.sharing && model.hostCards.isEmpty {
            // This Mac shares its windows and nothing is here to connect
            // to: say how sharing stands, not that no Mac was found.
            Hero {
                AppIconView(side: 72)
            } title: {
                model.sharingReady != true ? L("窗口共享尚未就绪", "Window Sharing Isn’t Ready") : L("窗口共享已就绪", "Window Sharing Is Ready")
            } line: {
                model.sharingReady != true
                    ? (model.sharingIssue ?? L("正在检查共享状态…", "Checking sharing status…"))
                    : L("现可在另一台 Mac 的 Paperboat 中使用这台 Mac 的窗口。", "You can now use this Mac’s windows in Paperboat on another Mac.")
            } actions: {
                if model.sharingReady != true {
                    Button(L("打开 Paperboat Host 设置", "Open Paperboat Host Settings")) { model.onOpenHostSetup?() }
                        .buttonStyle(.prominent)
                        .keyboardShortcut(.defaultAction)
                } else {
                    Button(L("打开 Paperboat Host 设置", "Open Paperboat Host Settings")) { model.onOpenHostSetup?() }
                        .buttonStyle(.secondary)
                }
            }
        } else {
            switch model.guide {
            case .choose where !model.hostCards.isEmpty:
                Hero {
                    AppIconView(side: 72)
                } title: {
                    L("选择一台 Mac", "Choose a Mac")
                } line: {
                    L("以下 Mac 正在共享其窗口。", "These Macs are sharing their windows.")
                }
            case .choose:
                Hero {
                    SearchPulse()
                        .padding(-24)
                } title: {
                    L("正在查找 Mac…", "Looking for Macs…")
                } line: {
                    L("另一台 Mac 必须在 Paperboat 中打开窗口共享。", "Window sharing must be turned on in Paperboat on the other Mac.")
                }
            case .localNetworkDenied:
                Hero {
                    SymbolTile("network.slash", tint: MacLook.warning, side: 64)
                } title: {
                    L("无本地网络权限", "No Local Network Permission")
                } line: {
                    L("没有此权限，Paperboat 将无法查找此网络上的 Mac。", "Without this permission, Paperboat cannot find Macs on this network.")
                } actions: {
                    Button(L("打开系统设置", "Open System Settings")) { model.onOpenLocalNetworkSettings?() }
                        .buttonStyle(.prominent)
                        .keyboardShortcut(.defaultAction)
                        .help(L("前往“隐私与安全性”→“本地网络”打开 Paperboat。", "Turn on Paperboat in Privacy & Security → Local Network."))
                }
            case .install, .notFound:
                Hero {
                    SymbolTile("desktopcomputer.trianglebadge.exclamationmark", tint: .secondary, side: 64)
                } title: {
                    model.guide == .notFound ? L("未找到已配对的 Mac", "Paired Mac Not Found") : L("未找到 Mac", "No Macs Found")
                } line: {
                    model.guide == .notFound
                        ? L("请检查已配对的 Mac 是否已开机、已在 Paperboat 中打开窗口共享，并处于同一网络。", "Check that your paired Mac is on, sharing its windows in Paperboat, and on the same network.")
                        : L("在另一台 Mac 上打开 Paperboat 并打开“共享这台 Mac 的窗口”后，它会显示在这里。", "Open Paperboat on the other Mac and turn on “Share This Mac’s Windows”. It will appear here.")
                } actions: {
                    HStack(spacing: 8) {
                        Button(L("重新查找", "Search Again")) { model.onSearchAgain?() }
                            .buttonStyle(.prominent)
                            .keyboardShortcut(.defaultAction)
                        HelpButton(isPresented: $model.showingHelp) { noneHelp }
                    }
                }
            }
        }
    }

    @ViewBuilder private var noneHelp: some View {
        if model.guide == .notFound {
            HelpLine("power", L("已配对的 Mac 必须保持开机和唤醒状态，并已打开窗口共享。", "The paired Mac must be on, awake, and sharing its windows."))
        } else {
            HelpLine("arrow.down.circle", L("请在你想使用其窗口的 Mac 上安装 Paperboat，并打开“共享这台 Mac 的窗口”。", "Install Paperboat on the Mac whose windows you want to use, then turn on “Share This Mac’s Windows”."))
        }
        HelpLine("wifi", L("两台 Mac 必须位于同一网络。如需连接位于其他网络的 Mac，请使用下方的 Tailscale。", "Both Macs must be on the same network. For a Mac on another network, use Tailscale below."))
        HelpLine("keyboard", L("你也可以输入另一台 Mac 的主机名（例如 Mac-mini.local）或 IP 地址。", "You can also enter the other Mac's hostname (for example, Mac-mini.local) or IP address."))
        Button(L("访问 Paperboat 支持页面", "Paperboat Support")) { model.onOpenLink?(PaperboatLinks.support) }
            .buttonStyle(.plain)
            .foregroundStyle(MacLook.accent)
    }
}

/// One Paperboat Host: a large card with its name and what is known of it.
private struct HostCardView: View {
    let card: PickerModel.HostCard
    let paired: Bool
    /// This Mac uses its windows now: choosing it shows them.
    var connected = false
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 14) {
                SymbolTile("desktopcomputer", side: 44)
                VStack(alignment: .leading, spacing: 5) {
                    Text(card.host.name)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    HStack(spacing: 5) {
                        if connected {
                            Badge(MacsCopy.connected, tint: MacLook.success, symbol: "link")
                        }
                        if paired {
                            Badge(L("已配对", "Paired"), tint: MacLook.success, symbol: "checkmark")
                        }
                        if card.nearby {
                            Badge(L("本地网络", "Local Network"))
                        }
                        if card.overTailscale {
                            Badge(L("Tailscale", "Tailscale"), tint: .secondary)
                        }
                    }
                }
                Spacer(minLength: 8)
                Image(systemName: "chevron.right")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 13)
            .frame(maxWidth: .infinity, alignment: .leading)
            .cardSurface(highlighted: hovering)
            .contentShape(Rectangle())
        }
        .buttonStyle(CardButtonStyle())
        .help(card.host.address)
        .onHover { hovering = $0 }
    }
}

/// Below the Macs: typing an address, and the way to a Mac on another
/// network. Each is one row that opens in place.
private struct MoreRows: View {
    @ObservedObject var model: PickerModel
    /// Connect is the screen's one prominent button only when nothing
    /// else is.
    let prominentConnect: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 0) {
            row(symbol: "network", title: L("另一网络上的 Mac（Tailscale）", "Mac on another network (Tailscale)"), open: $model.showingTailscale) {
                tailscaleSummary
            }
            if model.showingTailscale {
                tailscalePanel
                    .padding(.horizontal, 16)
                    .padding(.bottom, 14)
                    .transition(.opacity)
            }
            Rectangle().fill(MacLook.hairline).frame(height: 1).padding(.leading, 50)
            row(symbol: "keyboard", title: L("手动输入地址", "Enter an address manually"), open: $model.showingAddress) {
                EmptyView()
            }
            if model.showingAddress {
                addressField
                    .padding(.horizontal, 16)
                    .padding(.bottom, 14)
                    .transition(.opacity)
            }
            // The other way round: this Mac lends its windows.
            if model.canShare {
                Rectangle().fill(MacLook.hairline).frame(height: 1).padding(.leading, 50)
                row(symbol: "macwindow.on.rectangle", title: L("共享这台 Mac 的窗口", "Share this Mac's windows"), open: $model.showingShare) {
                    if model.sharing {
                        HStack(spacing: 5) {
                            Circle().fill(MacLook.success).frame(width: 6, height: 6)
                            Text(L("已打开", "On"))
                                .font(.system(size: 12))
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                if model.showingShare {
                    sharePanel
                        .padding(.horizontal, 16)
                        .padding(.bottom, 14)
                        .transition(.opacity)
                }
            }
        }
        .cardSurface()
        .animation(reduceMotion ? nil : .smooth(duration: 0.25), value: model.showingAddress)
        .animation(reduceMotion ? nil : .smooth(duration: 0.25), value: model.showingTailscale)
        .animation(reduceMotion ? nil : .smooth(duration: 0.25), value: model.showingShare)
    }

    private var sharePanel: some View {
        HStack(spacing: 8) {
            Text(L("打开后，另一台 Mac 上的 Paperboat 可以使用这台 Mac 的窗口。", "When on, Paperboat on another Mac can use this Mac's windows."))
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            Toggle("", isOn: Binding(get: { model.sharing }, set: { model.onShare?($0) }))
                .toggleStyle(.switch)
                .controlSize(.small)
                .labelsHidden()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.leading, 34)
    }

    private func row<Trailing: View>(symbol: String, title: String, open: Binding<Bool>,
                                     @ViewBuilder trailing: () -> Trailing) -> some View {
        Button { open.wrappedValue.toggle() } label: {
            HStack(spacing: 12) {
                Image(systemName: symbol)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(MacLook.accent)
                    .frame(width: 22)
                Text(title)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.primary)
                Spacer(minLength: 8)
                trailing()
                Image(systemName: "chevron.right")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.tertiary)
                    .rotationEffect(.degrees(open.wrappedValue ? 90 : 0))
            }
            .padding(.horizontal, 16)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    /// Tailscale's state in a word, beside the row's title.
    @ViewBuilder private var tailscaleSummary: some View {
        if model.checkingTailscale && model.tailscale == nil {
            ProgressView().controlSize(.mini)
        } else if let summary = tailscaleSummaryText {
            HStack(spacing: 5) {
                Circle().fill(summary.on ? MacLook.success : Color.secondary.opacity(0.6)).frame(width: 6, height: 6)
                Text(summary.text)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
    }

    private var tailscaleSummaryText: (text: String, on: Bool)? {
        guard let tailscale = model.tailscale else { return nil }
        switch tailscale.state {
        case .notInstalled: return (L("未安装", "Not Installed"), false)
        case .stopped: return (L("未运行", "Not Running"), false)
        case .needsLogin: return (L("未登录", "Not Signed In"), false)
        case .running: return (L("已连接", "Connected"), true)
        }
    }

    /// What Tailscale says, and what to do about it: on one line when
    /// there is no button, on two when there is.
    private var tailscalePanel: some View {
        let advice = TailscaleAdvice(model: model)
        let status = Text(advice?.status ?? L("通过 Tailscale 找到的 Mac 已显示在上方列表中。", "Macs found over Tailscale are listed above."))
            .font(.system(size: 12))
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        let controls = HStack(spacing: 8) {
            if let detail = advice?.detail {
                HelpButton(isPresented: $model.showingTailscaleHelp) {
                    HelpLine("network", detail)
                }
            }
            refreshTailscale
        }
        return Group {
            if let button = advice?.button {
                VStack(alignment: .leading, spacing: 10) {
                    status
                    HStack(spacing: 8) {
                        Button(button) { model.onOpenTailscale?() }
                            .buttonStyle(.secondary)
                        Spacer(minLength: 0)
                        controls
                    }
                }
            } else {
                HStack(spacing: 8) {
                    status
                    Spacer(minLength: 8)
                    controls
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.leading, 34)
    }

    @ViewBuilder private var refreshTailscale: some View {
            if model.checkingTailscale {
                ProgressView().controlSize(.small).frame(width: 24)
            } else {
                Button { model.onCheckTailscale?() } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 13, weight: .medium))
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .help(L("重新检查 Tailscale", "Check Tailscale Again"))
            }
    }

    private var addressField: some View {
        HStack(spacing: 8) {
            TextField(L("主机名或 IP 地址", "Hostname or IP address"), text: $model.address)
                .textFieldStyle(.plain)
                .font(.system(size: 13))
                .padding(.horizontal, 10)
                .frame(minHeight: 30)
                .background(MacLook.ground, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color.primary.opacity(0.12)))
                .onSubmit { model.onConnect?(model.address) }
            if prominentConnect {
                Button(L("连接", "Connect")) { model.onConnect?(model.address) }
                    .buttonStyle(.prominent)
            } else {
                Button(L("连接", "Connect")) { model.onConnect?(model.address) }
                    .buttonStyle(.secondary)
            }
            Button(L("配对", "Pair")) { model.onPair?(model.address) }
                .buttonStyle(.secondary)
                .help(L("与该地址的 Mac 配对。", "Pair with the Mac at this address."))
        }
        .padding(.leading, 34)
    }
}

/// What to tell the user about Tailscale: its state in a few words, what
/// to do about it at more length (behind "?"), and the button that helps.
struct TailscaleAdvice {
    var status: String
    var detail: String?
    var button: String?

    /// Nothing to say once it shows Macs that run Paperboat Host.
    init?(model: PickerModel) {
        guard let tailscale = model.tailscale else {
            self.status = L("正在检查这台 Mac 上的 Tailscale…", "Checking Tailscale on this Mac…")
            return
        }
        switch tailscale.state {
        case .notInstalled:
            status = L("未安装 Tailscale。借助 Tailscale，Paperboat 可以连接位于其他网络的 Mac。", "Tailscale is not installed. Tailscale lets Paperboat reach a Mac on another network.")
            detail = L("当两台 Mac 位于不同网络时，Paperboat 会通过 Tailscale 连接。在两台 Mac 上安装 Tailscale 并登录同一账号后，另一台 Mac 就会出现在列表中。", "When both Macs are on different networks, Paperboat connects through Tailscale. Install it on both Macs and sign in to the same account, and the other Mac will appear in the list.")
            button = L("下载 Tailscale", "Download Tailscale")
        case .stopped:
            status = L("Tailscale 未在这台 Mac 上运行。", "Tailscale is not running on this Mac.")
            detail = model.tailscaleHasApp
                ? L("打开 Tailscale 并连接后，即可访问位于其他网络的 Mac。", "Open Tailscale and connect to reach a Mac on another network.")
                : L("在“终端”中运行 tailscale up 后，即可访问位于其他网络的 Mac。", "Run \"tailscale up\" in Terminal to reach a Mac on another network.")
            button = model.tailscaleHasApp ? L("打开 Tailscale", "Open Tailscale") : nil
        case .needsLogin:
            status = L("这台 Mac 上的 Tailscale 尚未登录。", "Tailscale is not signed in on this Mac.")
            detail = model.tailscaleHasApp
                ? L("登录与另一台 Mac 相同的 Tailscale 账号后，它就会出现在列表中。", "Sign in to the same Tailscale account as the other Mac so it appears in the list.")
                : L("在“终端”中运行 tailscale up，并登录与另一台 Mac 相同的账号。", "Run \"tailscale up\" in Terminal and sign in to the same account as the other Mac.")
            button = model.tailscaleHasApp ? L("打开 Tailscale", "Open Tailscale") : nil
        case .running:
            if !model.tailscaleHosts.isEmpty { return nil }
            let macs = tailscale.peers.filter(\.isMac)
            let online = macs.filter(\.online).map(\.name)
            if !online.isEmpty {
                let names = online.joined(separator: L("、", ", "))
                status = L("\(names) 无响应。", "No response from \(names).")
                detail = L("Tailscale 已连接，且 \(names) 在线，但 Paperboat 未响应。请检查对方是否已打开窗口共享，并已将 Paperboat 更新至最新版本。", "Tailscale is connected and \(names) can be seen online, but Paperboat is not responding. Check that window sharing is turned on and Paperboat is up to date.")
            } else if !macs.isEmpty {
                let names = macs.map(\.name).joined(separator: L("、", ", "))
                status = L("\(names) 当前离线。", "Offline: \(names).")
                detail = L("Tailscale 已连接，但 \(names) 处于离线状态：对方可能已关机、处于睡眠状态，或未运行 Tailscale。", "Tailscale is connected, but \(names) cannot be reached while offline. The Mac may be off, asleep, or not running Tailscale.")
            } else {
                status = L("你的 Tailscale 网络中没有其他 Mac。", "No other Macs on your Tailscale network.")
                detail = L("请在另一台 Mac 上也安装 Tailscale，并登录同一账号。", "Install Tailscale on the other Mac as well and sign in to the same account.")
            }
        }
    }
}

/// A screen with one thing in the middle: a focal point, a title, a line,
/// the buttons.
private struct CenteredScreen<Focus: View, Actions: View>: View {
    let focus: Focus
    let title: String
    let line: String?
    let actions: Actions

    init(@ViewBuilder focus: () -> Focus, title: () -> String, line: () -> String? = { nil },
         @ViewBuilder actions: () -> Actions = { EmptyView() }) {
        self.focus = focus()
        self.title = title()
        self.line = line()
        self.actions = actions()
    }

    var body: some View {
        VStack {
            Spacer(minLength: 20)
            Hero { focus } title: { title } line: { line } actions: { actions }
                .padding(.horizontal, 32)
            Spacer(minLength: 20)
        }
        .frame(maxWidth: .infinity)
    }
}

/// The top of a screen: a focal point, one title, at most one line, then
/// the buttons.
private struct Hero<Focus: View, Actions: View>: View {
    let focus: Focus
    let title: String
    let line: String?
    let actions: Actions

    init(@ViewBuilder focus: () -> Focus, title: () -> String, line: () -> String? = { nil },
         @ViewBuilder actions: () -> Actions = { EmptyView() }) {
        self.focus = focus()
        self.title = title()
        self.line = line()
        self.actions = actions()
    }

    var body: some View {
        VStack(spacing: 0) {
            focus
            Text(title)
                .font(.system(size: 22, weight: .bold))
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 18)
            if let line {
                Text(line)
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .lineLimit(4)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: 440)
                    .padding(.top, 6)
            }
            actions
                .padding(.top, 18)
        }
    }
}

/// Connecting, or reaching the host to pair: the app's icon in a pulse.
private struct WaitingScreen<Actions: View>: View {
    let title: String
    let actions: Actions

    init(title: String, @ViewBuilder actions: () -> Actions = { EmptyView() }) {
        self.title = title
        self.actions = actions()
    }

    var body: some View {
        CenteredScreen {
            SearchPulse { AppIconView(side: 64) }
                .padding(-16)
        } title: {
            title
        } actions: {
            actions
        }
    }
}

/// The six digits both Macs show, large, in a monospaced face, in two
/// groups of three.
private struct CodeDigits: View {
    let code: String

    var body: some View {
        let digits = Array(code)
        HStack(spacing: 14) {
            group(digits.prefix(3))
            group(digits.dropFirst(3))
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(PairingCode.display(code)))
    }

    private func group(_ digits: ArraySlice<Character>) -> some View {
        HStack(spacing: 6) {
            ForEach(Array(digits.enumerated()), id: \.offset) { _, digit in
                Text(String(digit))
                    .font(.system(size: 40, weight: .semibold, design: .monospaced))
                    .foregroundStyle(MacLook.accent)
                    .frame(width: 46, height: 60)
                    .cardSurface()
            }
        }
    }
}

// MARK: - The connected window list

/// The windows of the connected Mac, as pictures the way the iPhone app
/// shows them, or as a list grouped by app. The host's name and how many
/// windows it has are in the title bar row; at its right, the network badge,
/// the switch between the two views and the settings.
private struct WindowList: View {
    @ObservedObject var model: PickerModel

    /// One measure for the edges and one for the space between things, so
    /// the search field and the cards share their edges and every gap is
    /// the same (the owner, 2026-11-26: gaps of all sizes).
    static let gutter: CGFloat = 20
    /// Every space from top to bottom: above and below the search field,
    /// between cards, between a row of pictures and the next.
    static let gap: CGFloat = 16
    /// A row in a list card, the app's own row too.
    static let rowHeight: CGFloat = 30

    /// One Mac's part of the list: what of it the search and the scope let through.
    private struct Section: Identifiable {
        let group: PickerModel.MacGroup
        let windows: [WindowInfo]
        let apps: [LaunchableApp]
        var id: Int { group.id }
        var isEmpty: Bool { windows.isEmpty && apps.isEmpty }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                searchField
                // Only for a host that says which apps it could open.
                if model.listsApps {
                    Picker(selection: $model.scope) {
                        Text(L("窗口", "Windows")).tag(PickerModel.Scope.windows)
                        Text(L("App", "Apps")).tag(PickerModel.Scope.apps)
                    } label: {
                        EmptyView()
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .controlSize(.large)
                    .fixedSize()
                    // A search shows both.
                    .disabled(!model.search.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
                .padding(.horizontal, Self.gutter)
                .padding(.top, Self.gap)
                .padding(.bottom, Self.gap)
            // A search looks through both; otherwise the one chosen beside
            // the search field.
            let searching = !model.search.trimmingCharacters(in: .whitespaces).isEmpty
            let sections = model.macs.map { group in
                Section(group: group,
                        windows: searching || model.scope == .windows || group.apps.isEmpty ? model.shownWindows(of: group) : [],
                        apps: searching || model.scope == .apps ? model.shownApps(of: group) : [])
            }
            if !model.showsMacHeaders && sections.allSatisfy(\.isEmpty) {
                Spacer()
                if !searching {
                    ContentUnavailableView(L("另一台 Mac 上没有打开的窗口。", "No open windows on the other Mac."), systemImage: "macwindow")
                } else if !model.listsApps {
                    ContentUnavailableView(L("没有匹配的窗口。", "No matching windows."), systemImage: "magnifyingglass")
                } else {
                    ContentUnavailableView(LaunchCopy.noMatches, systemImage: "magnifyingglass")
                }
                Spacer()
            } else {
                ScrollView {
                    VStack(spacing: Self.gap) {
                        ForEach(sections) { section in
                            // Several Macs: each under its name and state.
                            if model.showsMacHeaders {
                                MacHeader(group: section.group, model: model)
                                if section.isEmpty, section.group.state == .ready {
                                    Text(searching ? (model.listsApps ? LaunchCopy.noMatches : L("没有匹配的窗口。", "No matching windows.")) : MacsCopy.noWindows)
                                        .font(.system(size: 12))
                                        .foregroundStyle(.secondary)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .padding(.horizontal, WindowRow.cardPadding + WindowRow.inset)
                                }
                            }
                            if !section.windows.isEmpty {
                                switch model.listStyle {
                                case .grid: grid(section.windows, of: section.group)
                                case .list: list(section.windows, of: section.group)
                                }
                            }
                            if !section.apps.isEmpty { launcher(section.apps, of: section.group, heading: searching) }
                        }
                    }
                    .padding(.horizontal, Self.gutter)
                    .padding(.bottom, Self.gutter)
                    .overlayScrollers()
                }
            }
        }
        .toolbar {
            // .automatic: at the right end of the row (.primaryAction is the
            // left end on the Mac).
            ToolbarItemGroup(placement: .automatic) {
                // About the one Mac connected: with several it would not say which.
                if model.tailscale != nil && !model.showsMacHeaders { awayBadge }
                Picker(selection: $model.listStyle) {
                    Label(L("网格视图", "Grid View"), systemImage: "square.grid.2x2").tag(PickerModel.ListStyle.grid)
                        .help(L("网格视图", "Grid View"))
                    Label(L("列表视图", "List View"), systemImage: "list.bullet").tag(PickerModel.ListStyle.list)
                        .help(L("列表视图", "List View"))
                } label: {
                    Text(L("网格视图", "Grid View"))
                }
                .pickerStyle(.segmented)
                .labelStyle(.iconOnly)
                SettingsMenu(model: model)
            }
        }
    }

    private func grid(_ shown: [WindowInfo], of group: PickerModel.MacGroup) -> some View {
        // A row is as tall as its tallest picture, so the space between rows
        // is the same whatever shape the windows are.
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 170, maximum: 280), spacing: Self.gutter, alignment: .bottom)],
                  spacing: Self.gap) {
            ForEach(shown) { window in
                WindowCard(window: window, icon: group.icons[window.pid], preview: group.previews[window.id],
                           busy: model.pulling == WindowKey(mac: group.id, id: window.id),
                           action: { model.onPull?(group.id, window) },
                           release: { model.onRelease?(group.id, window) })
            }
        }
    }

    /// Each app a card: its icon and name, then a row per window.
    private func list(_ shown: [WindowInfo], of group: PickerModel.MacGroup) -> some View {
        var groups: [[WindowInfo]] = []
        for window in shown {
            if groups.last?.first?.pid == window.pid { groups[groups.count - 1].append(window) } else { groups.append([window]) }
        }
        // The app's row and its windows' rows are the same height, inside
        // the same inset, so the card has one rhythm top to bottom.
        return LazyVStack(spacing: Self.gap) {
            ForEach(groups, id: \.first!.pid) { windows in
                VStack(spacing: 0) {
                    HStack(spacing: 8) {
                        if let icon = group.icons[windows[0].pid] {
                            Image(nsImage: icon).resizable().frame(width: 18, height: 18)
                        }
                        Text(windows[0].app)
                            .font(.system(size: 13, weight: .semibold))
                            .lineLimit(1)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, WindowRow.inset)
                    .frame(height: Self.rowHeight)
                    ForEach(windows) { window in
                        WindowRow(window: window, busy: model.pulling == WindowKey(mac: group.id, id: window.id),
                                  action: { model.onPull?(group.id, window) },
                                  release: { model.onRelease?(group.id, window) })
                            .frame(height: Self.rowHeight)
                    }
                }
                .padding(WindowRow.cardPadding)
                .cardSurface()
            }
        }
    }

    /// The other Mac's apps: a click opens one there and brings its window
    /// here. Icons with their names under them where windows are pictures,
    /// rows in a card where they are rows. With a heading under the windows
    /// a search found.
    private func launcher(_ apps: [LaunchableApp], of group: PickerModel.MacGroup, heading: Bool) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            if heading {
                Text(LaunchCopy.heading)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, WindowRow.cardPadding + WindowRow.inset)
                    .padding(.top, 4)
            }
            switch model.listStyle {
            case .grid:
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 84, maximum: 120), spacing: 8, alignment: .top)], spacing: 12) {
                    ForEach(apps) { app in
                        AppTile(app: app, icon: group.appIcons[app.path], busy: model.opening == AppPath(mac: group.id, path: app.path)) {
                            model.onOpenApp?(group.id, app)
                        }
                    }
                }
            case .list:
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 200), spacing: 0)], spacing: 0) {
                    ForEach(apps) { app in
                        AppRow(app: app, icon: group.appIcons[app.path], busy: model.opening == AppPath(mac: group.id, path: app.path)) {
                            model.onOpenApp?(group.id, app)
                        }
                        .frame(height: Self.rowHeight)
                    }
                }
                .padding(WindowRow.cardPadding)
                .cardSurface()
            }
        }
    }

    private var host: String { model.hostName }

    private var awayBadge: some View {
        Button { model.showingAway.toggle() } label: {
            Badge(model.reachableFromAnywhere ? L("跨网络可用", "Any Network") : L("仅限当前网络", "This Network Only"),
                  tint: model.reachableFromAnywhere ? MacLook.success : .secondary,
                  symbol: model.reachableFromAnywhere ? "checkmark.circle" : "exclamationmark.circle")
        }
        .buttonStyle(.plain)
        .help(L("显示这台 Mac 切换到其他网络后是否仍可连接 \(host)。", "Whether this Mac can still reach \(host) from another network."))
        .popover(isPresented: $model.showingAway, arrowEdge: .bottom) { awayExplanation }
    }

    private var searchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
            TextField(L("搜索 App 和窗口", "Search apps and windows"), text: $model.search)
                .textFieldStyle(.plain)
                .font(.system(size: 13))
            if !model.search.isEmpty {
                Button { model.search = "" } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.tertiary)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, WindowRow.cardPadding + WindowRow.inset)
        .frame(height: 34)
        .cardSurface()
    }

    /// What the badge means, and what to do when the answer is no.
    private var awayExplanation: some View {
        VStack(alignment: .leading, spacing: 10) {
            if model.reachableFromAnywhere {
                HelpLine("network", L("两台 Mac 均已加入 Tailscale。当这台 Mac 切换到其他网络时，Paperboat 会自动改用 \(host) 的 Tailscale 地址进行连接。", "Both Macs are on Tailscale. When this Mac moves to another network, Paperboat switches to \(host)'s Tailscale address automatically."))
                HelpLine("moon.zzz", L("\(host) 必须保持开机且处于唤醒状态。", "\(host) must stay on and awake."))
            } else {
                HelpLine("wifi", L("目前只能在当前网络中连接 \(host)。", "For now, \(host) can be reached only on this network."))
                if let advice = TailscaleAdvice(model: model) {
                    HelpLine("network", advice.detail ?? advice.status)
                    if let button = advice.button {
                        Button(button) { model.onOpenTailscale?() }
                            .buttonStyle(.secondary)
                    }
                }
                if model.tailscale?.state == .running, model.tailscaleHosts.isEmpty == false {
                    HelpLine("person.crop.circle.badge.questionmark", L("Tailscale 发现了其他 Mac，但未发现 \(host)。请检查 \(host) 上的 Tailscale 是否登录了同一账号。", "Tailscale sees other Macs, but not \(host). Check that Tailscale on \(host) is signed in to the same account."))
                }
                Button(L("重新检查 Tailscale", "Check Tailscale Again")) { model.onCheckTailscale?() }
                    .buttonStyle(.secondary)
            }
        }
        .font(.callout)
        .fixedSize(horizontal: false, vertical: true)
        .padding(16)
        .frame(width: 300, alignment: .leading)
    }
}

/// The menu under the connected Mac's name in the title bar: the Macs that
/// share their windows, the connected ones checked. A click on another
/// connects it as well; a click on a checked one leaves it. Disconnect
/// leaves them all and goes back to the list of Macs.
private struct SwitchMacItems: View {
    @ObservedObject var model: PickerModel

    var body: some View {
        ForEach(model.hostCards) { card in
            Toggle(isOn: Binding(get: { model.group(for: card) != nil }, set: { on in
                if let group = model.group(for: card) {
                    if !on { model.onDisconnectMac?(group.id) }
                } else if on {
                    model.onChoose?(card.host)
                }
            })) {
                Text(card.host.name)
            }
        }
        // Macs reached at an address typed in, which no card stands for.
        ForEach(typedIn) { group in
            Toggle(isOn: Binding(get: { true }, set: { on in if !on { model.onDisconnectMac?(group.id) } })) {
                Text(group.name)
            }
        }
        Divider()
        Button(MacsCopy.connectAnother) { model.onAddMac?() }
        Divider()
        Button(model.macs.count > 1 ? MacsCopy.disconnectAll : L("断开连接", "Disconnect")) { model.onDisconnect?() }
    }

    private var typedIn: [PickerModel.MacGroup] {
        model.macs.filter { group in !model.hostCards.contains { model.group(for: $0)?.id == group.id } }
    }
}

/// One Mac's heading in the list while several are connected: its name,
/// how its connection stands, and what can be done about that.
private struct MacHeader: View {
    let group: PickerModel.MacGroup
    @ObservedObject var model: PickerModel

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            Image(systemName: "desktopcomputer")
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(MacLook.accent)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 8) {
                    Text(group.name)
                        .font(.system(size: 14, weight: .semibold))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    stateLabel
                }
                if let detail {
                    Text(detail)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                        .help(detail)
                }
            }
            Spacer(minLength: 8)
            actions
            Button(L("断开连接", "Disconnect")) { model.onDisconnectMac?(group.id) }
                .buttonStyle(.secondary)
                .controlSize(.small)
        }
        .padding(.horizontal, WindowRow.cardPadding + WindowRow.inset)
        .padding(.top, 4)
        .help(group.address)
    }

    @ViewBuilder private var stateLabel: some View {
        HStack(spacing: 5) {
            switch group.state {
            case .connecting:
                ProgressView().controlSize(.mini)
                Text(MacsCopy.connecting)
            case .ready:
                Circle().fill(MacLook.success).frame(width: 6, height: 6)
                Text(MacsCopy.connected)
            case .failed:
                Circle().fill(MacLook.warning).frame(width: 6, height: 6)
                Text(MacsCopy.notConnected)
            case .replaced:
                Circle().fill(Color.secondary.opacity(0.6)).frame(width: 6, height: 6)
                Text(MacsCopy.replaced)
            case .needsPairing:
                Circle().fill(MacLook.warning).frame(width: 6, height: 6)
                Text(MacsCopy.needsPairing)
            }
        }
        .font(.system(size: 12))
        .foregroundStyle(.secondary)
        .lineLimit(1)
    }

    private var detail: String? {
        switch group.state {
        case .failed(let reason): return reason
        case .replaced: return MacsCopy.replacedDetail
        case .connecting, .ready, .needsPairing: return nil
        }
    }

    @ViewBuilder private var actions: some View {
        switch group.state {
        case .failed:
            Button(L("重试", "Try Again")) { model.onReconnect?(group.id) }
                .buttonStyle(.secondary)
                .controlSize(.small)
            if group.canPair {
                Button(L("配对", "Pair")) { model.onPairMac?(group.id) }
                    .buttonStyle(.secondary)
                    .controlSize(.small)
            }
        case .replaced:
            Button(L("重新接管", "Take Back")) { model.onReconnect?(group.id) }
                .buttonStyle(.secondary)
                .controlSize(.small)
        case .needsPairing:
            Button(L("配对", "Pair")) { model.onPairMac?(group.id) }
                .buttonStyle(.secondary)
                .controlSize(.small)
        case .connecting, .ready:
            EmptyView()
        }
    }
}

/// The gear at the right of the title bar row: the Settings window.
private struct SettingsMenu: View {
    @ObservedObject var model: PickerModel

    var body: some View {
        Button { model.onOpenSettings?() } label: {
            Label(L("设置", "Settings"), systemImage: "gearshape")
        }
        .help(L("设置", "Settings"))
    }
}

/// One window in the list view: its title, where it is, and Send Back for
/// one that is on this Mac. A click brings it over.
private struct WindowRow: View {
    /// Between the card's edge and a row's highlight.
    static let cardPadding: CGFloat = 6
    /// Between a row's highlight and its words.
    static let inset: CGFloat = 8
    let window: WindowInfo
    let busy: Bool
    let action: () -> Void
    let release: () -> Void
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 8) {
            Button(action: action) {
                HStack(spacing: 8) {
                    Text(window.title.isEmpty ? L("（无标题）", "(Untitled)") : window.title)
                        .font(.system(size: 13))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: 12)
                    if busy {
                        ProgressView().controlSize(.small)
                    } else if window.onStage {
                        Badge(L("在此 Mac 上", "On This Mac"))
                    } else if let device = window.elsewhere {
                        Text(MacsCopy.elsewhere(device))
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    } else if window.minimized {
                        Text(L("已最小化", "Minimized"))
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if window.onStage && !busy {
                Button(L("送回", "Send Back"), action: release)
                    .buttonStyle(.secondary)
                    .controlSize(.small)
                    .help(L("将此窗口送回另一台 Mac，窗口会保持打开。", "Send this window back to the other Mac. It stays open."))
            }
        }
        .padding(.horizontal, Self.inset)
        .background(RoundedRectangle(cornerRadius: 7, style: .continuous)
            .fill(hovering ? MacLook.accent.opacity(0.10) : .clear))
        .onHover { hovering = $0 }
        .help(window.title.isEmpty ? window.app : window.app + " — " + window.title)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(window.title.isEmpty ? window.app : window.app + ", " + window.title)
    }
}

/// One app the other Mac could open, among the pictures: its icon, its name
/// under it.
private struct AppTile: View {
    let app: LaunchableApp
    let icon: NSImage?
    let busy: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            VStack(spacing: 6) {
                AppGlyph(icon: icon, side: 48)
                    .opacity(busy ? 0.35 : 1)
                    .overlay { if busy { ProgressView().controlSize(.small) } }
                Text(app.name)
                    .font(.system(size: 11))
                    .multilineTextAlignment(.center)
                    .lineLimit(2, reservesSpace: true)
            }
            .padding(.horizontal, 4)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(hovering ? MacLook.accent.opacity(0.10) : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(CardButtonStyle())
        .onHover { hovering = $0 }
        .help(LaunchCopy.tooltip(app.name))
        .accessibilityLabel(app.name)
    }
}

/// The same app among the rows.
private struct AppRow: View {
    let app: LaunchableApp
    let icon: NSImage?
    let busy: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                AppGlyph(icon: icon, side: 18)
                Text(app.name)
                    .font(.system(size: 13))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 8)
                if busy { ProgressView().controlSize(.small) }
            }
            .padding(.horizontal, WindowRow.inset)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(hovering ? MacLook.accent.opacity(0.10) : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(LaunchCopy.tooltip(app.name))
        .accessibilityLabel(app.name)
    }
}

/// An app's icon, or its place until the icon has come.
private struct AppGlyph: View {
    let icon: NSImage?
    let side: CGFloat

    var body: some View {
        if let icon {
            Image(nsImage: icon).resizable().interpolation(.high).frame(width: side, height: side)
        } else {
            RoundedRectangle(cornerRadius: side * 0.22, style: .continuous)
                .fill(Color.primary.opacity(0.06))
                .padding(side * 0.08)
                .frame(width: side, height: side)
        }
    }
}

/// One window: its picture in its own shape, standing on the row's line,
/// and under it the app's icon and the window's title. A window that is
/// on this Mac has a teal ring and a button to send it back.
private struct WindowCard: View {
    let window: WindowInfo
    let icon: NSImage?
    let preview: NSImage?
    let busy: Bool
    let action: () -> Void
    /// Sends a window that is here back to the other Mac.
    let release: () -> Void
    @State private var hovering = false

    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: MacLook.windowCorner, style: .continuous) }

    /// The picture's own shape, width over height: no space above a wide
    /// window. A very tall one is shown narrower inside a box no taller
    /// than 4:3 upright, a very wide one no flatter than 2.4:1.
    private var frameAspect: CGFloat {
        let size = preview?.size ?? CGSize(width: window.width, height: window.height)
        guard size.width > 0, size.height > 0 else { return 4.0 / 3 }
        return max(0.75, min(2.4, size.width / size.height))
    }

    var body: some View {
        VStack(spacing: 9) {
            Button(action: action) {
                Color.clear
                    .aspectRatio(frameAspect, contentMode: .fit)
                    .overlay(alignment: .bottom) { picture }
                    .contentShape(Rectangle())
            }
            .buttonStyle(CardButtonStyle())
            .overlay(alignment: .bottomTrailing) {
                if window.onStage && !busy {
                    Button(L("送回", "Send Back"), action: release)
                        .buttonStyle(.secondary)
                        .help(L("将此窗口送回另一台 Mac，窗口会保持打开。", "Send this window back to the other Mac. It stays open."))
                        .padding(8)
                }
            }
            HStack(spacing: 6) {
                if let icon {
                    Image(nsImage: icon)
                        .resizable()
                        .frame(width: 16, height: 16)
                }
                Text(window.title.isEmpty ? window.app : window.title)
                    .font(.system(size: 12, weight: .medium))
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .frame(maxWidth: .infinity)
            .help(window.title.isEmpty ? window.app : window.app + " — " + window.title)
        }
        .onHover { hovering = $0 }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(window.title.isEmpty ? window.app : window.app + ", " + window.title)
    }

    @ViewBuilder private var picture: some View {
        Group {
            if let preview {
                Image(nsImage: preview)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
            } else {
                // Not here yet: the window's place, in its shape, with what is known of it.
                MacLook.surface
                    .aspectRatio(frameAspect,
                                 contentMode: .fit)
                    .overlay {
                        if let icon {
                            Image(nsImage: icon).resizable().frame(width: 40, height: 40)
                        } else {
                            Image(systemName: "macwindow").font(.title).foregroundStyle(.tertiary)
                        }
                    }
            }
        }
        .clipShape(shape)
        .overlay {
            shape.strokeBorder(window.onStage ? AnyShapeStyle(MacLook.accent) : AnyShapeStyle(hovering ? MacLook.accent.opacity(0.5) : MacLook.hairline),
                               lineWidth: window.onStage ? 2.5 : (hovering ? 1.5 : 1))
        }
        .shadow(color: .black.opacity(hovering ? 0.22 : 0.14), radius: hovering ? 12 : 8, y: hovering ? 5 : 3)
        .overlay {
            if busy {
                ProgressView()
                    .controlSize(.regular)
                    .padding(12)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
        }
        .overlay(alignment: .topLeading) {
            if window.onStage {
                Badge(L("在此 Mac 上", "On This Mac"), tint: .white)
                    .background(MacLook.action, in: Capsule())
                    .padding(8)
            } else if let device = window.elsewhere {
                // Another device has it; a click takes it from there.
                Text(MacsCopy.elsewhere(device))
                    .font(.system(size: 11, weight: .semibold))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(.regularMaterial, in: Capsule())
                    .padding(8)
            } else if window.minimized {
                Text(L("已最小化", "Minimized"))
                    .font(.system(size: 11, weight: .semibold))
                    .lineLimit(1)
                    .fixedSize()
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(.regularMaterial, in: Capsule())
                    .padding(8)
            }
        }
        .opacity(window.minimized && !window.onStage ? 0.7 : 1)
        .scaleEffect(hovering ? 1.015 : 1)
        .animation(.easeOut(duration: 0.15), value: hovering)
    }
}
