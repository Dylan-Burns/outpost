import WebKit
import XCTest
@testable import Outpost

/// The dashboard's pages, as the app shows them: no sign-in, no lines to
/// paste into Terminal, the device's own name for itself, and a first
/// selection that fits.
@MainActor
final class EmbeddedPagesTests: XCTestCase {
    private func text(_ page: PageLoader) async throws -> String {
        try await page.run("return document.body.textContent") as? String ?? ""
    }

    private func assertNoComputerTalk(_ text: String, _ page: String, file: StaticString = #filePath, line: UInt = #line) {
        for word in ["setup code", "sudo", "curl", "PowerShell", "Terminal", "password", "Sign out", "Sign in", "Ollama", "this computer", "your own network"] {
            XCTAssertFalse(text.localizedCaseInsensitiveContains(word), "\(page) says “\(word)”", file: file, line: line)
        }
    }

    func testPagesInsideTheApp() async throws {
        let node = NodeController(dataDir: temporaryFolder(self))
        await node.start()
        defer { node.stop() }
        let page = PageLoader()
        await node.giveOwnerPass(to: page.webView.configuration.websiteDataStore)
        try await page.load(try XCTUnwrap(node.dashboardURL))

        // The wizard opens at once: nothing to claim, nothing to sign in to.
        try await waitUntil("the wizard") { try await self.text(page).contains("What should your Outpost do?") }
        let first = try await text(page)
        XCTAssertTrue(first.contains("This \(Device.kind):"), first)
        let passwords = try await page.run("return document.querySelectorAll('input[type=password]').length") as? Int
        XCTAssertEqual(passwords, 0)
        assertNoComputerTalk(first, "the wizard's first step")

        // Continue to the last step: what is chosen fits in half the space.
        for _ in 0..<6 {
            if try await text(page).contains("Ready to download") { break }
            _ = try await page.run("[...document.querySelectorAll('button')].find(b => b.textContent.trim() === 'Continue').click()")
            try await Task.sleep(nanoseconds: 300_000_000)
        }
        let last = try await text(page)
        XCTAssertTrue(last.contains("Ready to download"), last)
        let sizes = try await page.run("""
            const cell = (name) => [...document.querySelectorAll('table.facts tr')].find(r => r.cells[0].textContent === name).cells[1].textContent;
            return [cell('Total size'), cell('Free space now')];
            """) as? [String]
        let total = try XCTUnwrap(sizes.flatMap { bytes($0[0]) }), free = try XCTUnwrap(sizes.flatMap { bytes($0[1]) })
        XCTAssertGreaterThan(total, 0, "nothing was chosen to start with")
        XCTAssertLessThanOrEqual(total, free / 2 * 1.01, "the first selection (\(sizes![0])) is more than half the free space (\(sizes![1]))")
        assertNoComputerTalk(last, "the wizard's last step")

        // Settings, once set up, has nothing about accounts or the website's updates.
        let api = try NodeAPI(node)
        _ = try await api.post("/api/setup/complete", ["nodeName": "Test", "apps": ["library": true, "maps": true, "assistant": false],
                                                       "selection": ["wikipedia": "", "tiers": [String: String](), "regions": [String](), "models": [String]()]])
        try await page.load(try XCTUnwrap(URL(string: "/settings", relativeTo: node.dashboardURL)))
        try await waitUntil("the settings page") { try await self.text(page).contains("App Store") }
        let settings = try await text(page)
        assertNoComputerTalk(settings, "Settings")
        XCTAssertFalse(settings.contains("Anyone on your Wi-Fi"), "Settings offers public access")
        XCTAssertTrue(settings.contains("This \(Device.kind)"), settings)

        // Content, with the assistant switched off, has no installing to suggest.
        try await page.load(try XCTUnwrap(URL(string: "/content", relativeTo: node.dashboardURL)))
        try await waitUntil("the content page") { try await self.text(page).contains("AI models") }
        _ = try await page.run("[...document.querySelectorAll('button, [role=tab]')].find(b => b.textContent.trim() === 'AI models')?.click()")
        try await Task.sleep(nanoseconds: 500_000_000)
        assertNoComputerTalk(try await text(page), "Content")

        // And the home page has no sign-out button.
        try await page.load(try XCTUnwrap(node.dashboardURL))
        try await waitUntil("the home page") { try await self.text(page).contains("Name, storage and the catalog.") }
        let home = try await text(page)
        assertNoComputerTalk(home, "Home")
        XCTAssertTrue(home.contains("on this \(Device.kind)"), "Home does not say where the library is: \(home.prefix(300))")

        // Where models cannot run, the assistant offers none to add.
        if !HostBridge.canRunModels {
            try await page.load(try XCTUnwrap(URL(string: "/assistant", relativeTo: node.dashboardURL)))
            try await waitUntil("the assistant page") { try await self.text(page).contains("cannot run") }
            let assistant = try await text(page)
            XCTAssertFalse(assistant.contains("Add a model"), "the assistant offers a model it cannot run")
        }
    }

    /// "1.2 GB" and the like, as the pages write sizes.
    private func bytes(_ s: String) -> Double? {
        let parts = s.split(separator: " ")
        guard parts.count == 2, let n = Double(parts[0]) else { return nil }
        let unit: [String: Double] = ["B": 1, "KB": 1e3, "MB": 1e6, "GB": 1e9, "TB": 1e12]
        return unit[String(parts[1])].map { n * $0 }
    }
}
