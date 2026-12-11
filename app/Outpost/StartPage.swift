import Foundation

/// The page the dashboard opens at. A debug build reads OUTPOST_START_PATH
/// (for App Store screenshots), such as /maps or /search?q=clean+water; a
/// release build always opens Home.
enum StartPage {
    static func url(_ home: URL, path: String?) -> URL {
        guard let path, path.range(of: #"^/[a-z]+(\?q=[A-Za-z0-9+%]+)?$"#, options: .regularExpression) != nil,
              let url = URL(string: path, relativeTo: home)?.absoluteURL,
              url.host == home.host, url.port == home.port else { return home }
        return url
    }

    static func url(_ home: URL) -> URL {
        #if DEBUG
        return url(home, path: ProcessInfo.processInfo.environment["OUTPOST_START_PATH"])
        #else
        return home
        #endif
    }
}
