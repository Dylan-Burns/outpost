import Foundation
import UniformTypeIdentifiers

/// Where Outpost keeps what it downloads, and how.
enum Storage {
    /// Creates the data folder and sets it up: out of the device's backups
    /// (all of it can be downloaded again, and it can be hundreds of
    /// gigabytes), and on iPhone and iPad readable from the first unlock on,
    /// so downloads can write while the phone is locked.
    static func prepare(_ dir: URL) throws {
        var attributes: [FileAttributeKey: Any] = [:]
        #if os(iOS)
        attributes[.protectionKey] = FileProtectionType.completeUntilFirstUserAuthentication
        #endif
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: attributes)
        #if os(iOS)
        try FileManager.default.setAttributes(attributes, ofItemAtPath: dir.path)
        #endif
        var url = dir
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try url.setResourceValues(values)
    }
}

extension UTType {
    /// A ZIM archive, the format of Kiwix's libraries.
    static let zim = UTType(importedAs: "org.openzim.zim", conformingTo: .data)
}
