import PaperboatKit
import Foundation

/// What the host's menu says about reaching this Mac from another network,
/// and the one thing it offers to do about it.
struct RemoteAccess: Equatable {
    /// This Mac's name on the Tailscale network as last read, for telling a
    /// client that connects. Main queue.
    static var tailscaleAddress: String?

    enum Action: Equatable {
        /// This Mac's name on the Tailscale network, for the other Mac's
        /// address field.
        case copyAddress(String)
        case openTailscale
        case download

        var title: String {
            switch self {
            case .copyAddress: return L("拷贝这台 Mac 的 Tailscale 地址", "Copy This Mac's Tailscale Address")
            case .openTailscale: return L("打开 Tailscale", "Open Tailscale")
            case .download: return L("下载 Tailscale…", "Download Tailscale…")
            }
        }
    }

    var title: String
    var action: Action?

    /// `hasApp`: Tailscale here is the app, which can be opened, and not
    /// only the command line tool.
    init(_ status: TailscaleStatus?, hasApp: Bool) {
        guard let status else {
            title = L("跨网络：正在检查 Tailscale…", "Other networks: checking Tailscale…")
            return
        }
        switch status.state {
        case .notInstalled:
            title = L("跨网络：需要在两台 Mac 上安装 Tailscale", "Other networks: install Tailscale on both Macs")
            action = .download
        case .stopped:
            title = hasApp ? L("跨网络：Tailscale 没有在运行", "Other networks: Tailscale isn't running") : L("跨网络：Tailscale 没有在运行（终端里运行 tailscale up）", "Other networks: Tailscale isn't running (run tailscale up in Terminal)")
            action = hasApp ? .openTailscale : nil
        case .needsLogin:
            title = hasApp ? L("跨网络：Tailscale 还没有登录", "Other networks: Tailscale isn't signed in") : L("跨网络：Tailscale 还没有登录（终端里运行 tailscale up）", "Other networks: Tailscale isn't signed in (run tailscale up in Terminal)")
            action = hasApp ? .openTailscale : nil
        case .running:
            if let address = status.own?.address {
                title = L("跨网络：可以连接，\(address)", "Other networks: reachable at \(address)")
                action = .copyAddress(address)
            } else {
                title = L("跨网络：Tailscale 已连接", "Other networks: Tailscale connected")
            }
        }
    }
}
