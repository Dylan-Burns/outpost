import Foundation

/// Decides where a link goes. The dashboard and the library are two
/// addresses on this device; archive pages run their own scripts, so they
/// open in the reader, which never holds the owner's pass.
struct LinkRouter {
    enum Route: Equatable {
        case stay      // load it in this web view
        case reader    // open it in the reader
        case outside   // hand it to the system (the browser, Mail)
        case blocked   // do nothing
        case app(String) // something only the app can do, asked for by a page
    }

    var dashboard: URL?
    var library: URL?
    /// Whether the links come from the reader rather than the dashboard.
    var inReader = false

    func route(_ url: URL) -> Route {
        switch url.scheme?.lowercased() {
        case "about", "blob", "data":
            return .stay
        case "mailto", "tel", "sms":
            return .outside
        case "outpost-app":
            // Only the dashboard may ask; an archive page cannot.
            return inReader ? .blocked : .app(url.absoluteString.replacingOccurrences(of: "outpost-app:", with: ""))
        case "http", "https":
            break
        default:
            return .blocked // javascript:, file: and anything unknown
        }
        let host = url.host?.lowercased() ?? ""
        guard host == "127.0.0.1" || host == "localhost" else { return .outside }
        if let library, url.port == library.port {
            return inReader ? .stay : .reader
        }
        if let dashboard, url.port == dashboard.port {
            return inReader ? .blocked : .stay
        }
        return .blocked // another program on this device
    }

    /// Whether a frame inside a page may load `url`: only a page that would
    /// stay in this same web view.
    func allowsSubframe(_ url: URL) -> Bool {
        route(url) == .stay
    }
}
