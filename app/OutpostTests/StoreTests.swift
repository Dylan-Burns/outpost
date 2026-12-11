import XCTest
@testable import Outpost

@MainActor
final class StoreTests: XCTestCase {
    private func defaults() -> UserDefaults {
        let name = "outpost-test-\(UUID().uuidString)"
        addTeardownBlock { UserDefaults().removePersistentDomain(forName: name) }
        return UserDefaults(suiteName: name)!
    }

    /// The notice is shown before the first setup, and once only.
    func testFirstRunNoticeShowsOnce() {
        let d = defaults()
        XCTAssertTrue(FirstRunNotice.shouldShow(d))
        FirstRunNotice.understood(d)
        XCTAssertFalse(FirstRunNotice.shouldShow(d))
    }

    func testTheNoticeSaysWhatMatters() {
        let text = FirstRunNotice.text
        for words in ["not a doctor", "emergency", "can be wrong"] {
            XCTAssertTrue(text.contains(words), "the notice does not say “\(words)”")
        }
    }

    /// Every part of the app is listed with its licence, and the source is linked.
    func testLicencesListEveryPart() {
        let names = Licences.parts.map(\.name)
        for part in ["Outpost", "libkiwix", "libzim", "Xapian", "llama.cpp", "go-pmtiles", "Go"] {
            XCTAssertTrue(names.contains(part), "\(part) is not listed")
        }
        XCTAssertEqual(Licences.parts.first { $0.name == "libkiwix" }?.licence, "GPL-3.0-or-later")
        XCTAssertEqual(Licences.source.absoluteString, "https://github.com/Dylan-Burns/outpost")
    }

    /// The privacy manifest says no tracking and no data collected.
    func testPrivacyManifest() throws {
        let url = try XCTUnwrap(Bundle(for: NodeController.self).url(forResource: "PrivacyInfo", withExtension: "xcprivacy")
                                ?? Bundle.main.url(forResource: "PrivacyInfo", withExtension: "xcprivacy"), "no privacy manifest in the app")
        let plist = try XCTUnwrap(NSDictionary(contentsOf: url) as? [String: Any])
        XCTAssertEqual(plist["NSPrivacyTracking"] as? Bool, false)
        XCTAssertEqual((plist["NSPrivacyCollectedDataTypes"] as? [Any])?.count, 0)
        let declared = (plist["NSPrivacyAccessedAPITypes"] as? [[String: Any]] ?? []).compactMap { $0["NSPrivacyAccessedAPIType"] as? String }
        // Every required-reason API the app uses must be declared, or App
        // Store Connect refuses the upload (ITMS-91053): UserDefaults (the
        // first-run notice), file timestamps, disk space, and the system's
        // boot time (the Go runtime's clock).
        for api in ["NSPrivacyAccessedAPICategoryUserDefaults", "NSPrivacyAccessedAPICategoryFileTimestamp",
                    "NSPrivacyAccessedAPICategoryDiskSpace", "NSPrivacyAccessedAPICategorySystemBootTime"] {
            XCTAssertTrue(declared.contains(api), "\(api) is not declared")
        }
    }

    func testThePagesCanOpenTheLicences() {
        XCTAssertEqual(LinkRouter().route(URL(string: "outpost-app:licences")!), .app("licences"))
    }
}
