import Foundation
#if canImport(UIKit)
import UIKit
#endif

/// Facts about the device the node reports and the pages show.
enum Device {
    /// "iPhone", "iPad" or "Mac".
    @MainActor static var kind: String {
        #if os(macOS)
        return "Mac"
        #else
        return UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : "iPhone"
        #endif
    }

    /// The name the node takes on first start.
    @MainActor static var name: String {
        #if os(macOS)
        return Host.current().localizedName ?? "Mac"
        #else
        return UIDevice.current.name
        #endif
    }

    static var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev"
    }

    /// Whether the app is running as the host of the unit tests.
    static var underTest: Bool {
        ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
    }
}
