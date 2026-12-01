import Foundation
import XCTest
@testable import HostsCore

final class HostsDocumentTests: XCTestCase {
    private let source = "## Host Database\n\n127.0.0.1\tlocalhost # system\n::1 localhost\n  # 10.0.0.2 app.test api.test # staging\n# Leave this note alone\n"

    func testLoadsEnabledDisabledIPv6AndAliases() throws {
        let doc = try HostsDocument(text: source)
        XCTAssertEqual(doc.text, source)
        XCTAssertEqual(doc.mappings.count, 3)
        XCTAssertEqual(doc.mappings.map(\.isEnabled), [true, true, false])
        XCTAssertEqual(doc.mappings.last?.hostnames, ["app.test", "api.test"])
        XCTAssertEqual(doc.mappings.last?.comment, "staging")
    }

    func testTogglePreservesOtherLinesAndInlineComments() throws {
        let doc = try HostsDocument(text: source)
        let disabled = try doc.settingEnabled(false, id: 2)
        XCTAssertEqual(disabled.text, source.replacingOccurrences(of: "127.0.0.1\t", with: "# 127.0.0.1\t"))
        XCTAssertEqual(try disabled.settingEnabled(true, id: 2).text, source)
        XCTAssertTrue(try doc.settingEnabled(true, id: 4).text.contains("  10.0.0.2 app.test api.test # staging"))
    }

    func testRoundTripLineEndingsAndMissingFinalNewline() throws {
        for text in ["", "\n", "# title\r\n127.0.0.1\tapp.test\r\n", "127.0.0.1 app.test", "# notes\n\n", "127.0.0.1 app.test\r\n# note\n"] {
            XCTAssertEqual(try HostsDocument(text: text).text, text)
        }
        let doc = try HostsDocument(text: "# Header\r\n127.0.0.1 old.test")
        XCTAssertEqual(try doc.adding(address: "::1", hostnames: "new.test").text, "# Header\r\n127.0.0.1 old.test\r\n::1\tnew.test\r\n")
    }

    func testDeleteOnlyRemovesSelectedMapping() throws {
        let doc = try HostsDocument(text: source)
        XCTAssertEqual(try doc.removing(id: 4).text, source.replacingOccurrences(of: "  # 10.0.0.2 app.test api.test # staging\n", with: ""))
        XCTAssertThrowsError(try doc.removing(id: 0))
        XCTAssertThrowsError(try doc.settingEnabled(true, id: 100))
    }

    func testAddIPv6AndMultipleDomains() throws {
        let doc = try HostsDocument(text: "# retained")
        let result = try doc.adding(address: " 2001:db8::1 ", hostnames: " app.test\tapi.test ")
        XCTAssertEqual(result.text, "# retained\n2001:db8::1\tapp.test api.test\n")
        XCTAssertEqual(result.mappings.first?.isEnabled, true)
    }

    func testRejectsInvalidIPsAndHostnames() throws {
        let doc = try HostsDocument(text: "")
        for address in ["256.1.1.1", "127.1", "example.com", "1.2.3.4; touch /tmp/bad", "::g", "", "01.2.3.4"] {
            XCTAssertThrowsError(try doc.adding(address: address, hostnames: "app.test"), address)
        }
        for hostname in ["", "https://app.test", "app.test/path", "app.test:8080", "-bad.test", "bad..test", "bad.test;whoami", "$(whoami)", "*.test", "中文.test", String(repeating: "a", count: 64) + ".test"] {
            XCTAssertThrowsError(try doc.adding(address: "127.0.0.1", hostnames: hostname), hostname)
        }
        for hostname in ["app.test", "localhost", "_service.test", "app.test."] {
            XCTAssertNoThrow(try doc.adding(address: "127.0.0.1", hostnames: hostname), hostname)
        }
    }

    func testDuplicateCheckIncludesDisabledAliasesAndCanonicalIPv6() throws {
        let doc = try HostsDocument(text: "# 2001:db8::1 app.test API.test\n")
        XCTAssertThrowsError(try doc.adding(address: "2001:0db8:0:0:0:0:0:1", hostnames: "api.TEST."))
        XCTAssertThrowsError(try doc.adding(address: "127.0.0.1", hostnames: "foo.test FOO.test"))
        XCTAssertNoThrow(try doc.adding(address: "127.0.0.1", hostnames: "app.test"))
    }

    func testRejectsNulAndOversizedFiles() {
        XCTAssertThrowsError(try HostsDocument(text: "127.0.0.1 app.test\0"))
        XCTAssertThrowsError(try HostsDocument(text: String(repeating: "x", count: HostsDocument.maximumSize + 1)))
    }

    func testCommentedExamplesWithNoSpaceAndUnknownLinesArePreserved() throws {
        let text = "#127.0.0.1 app.test\nnot-a-host-line\n## 10.0.0.1 nested-comment.test\n"
        let doc = try HostsDocument(text: text)
        XCTAssertEqual(doc.mappings.count, 1)
        XCTAssertEqual(try doc.settingEnabled(true, id: 0).text, "127.0.0.1 app.test\nnot-a-host-line\n## 10.0.0.1 nested-comment.test\n")
    }

    func testRequestRoundTripAndDigest() throws {
        let doc = try HostsDocument(text: source)
        let change = HostChange.setEnabled(id: 2, enabled: false)
        let request = ApplyRequest(expectedDigest: doc.digest, change: change)
        let decoded = try JSONDecoder().decode(ApplyRequest.self, from: JSONEncoder().encode(request))
        XCTAssertEqual(decoded.expectedDigest, doc.digest)
        XCTAssertEqual(try decoded.change.applying(to: doc), try change.applying(to: doc))
        XCTAssertNotEqual(doc.digest, try HostsDocument(text: source + "\n").digest)
    }

    func testQuotingKeepsShellMetacharactersLiteral() throws {
        let argument = "/tmp/a'b \" $HOME `whoami` $(id)\\file"
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", "printf '%s' " + ShellQuoting.argument(argument)]
        let pipe = Pipe()
        process.standardOutput = pipe
        try process.run()
        let result = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0)
        XCTAssertEqual(String(decoding: result, as: UTF8.self), argument)
        let script = Process()
        script.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        script.arguments = ["-e", "return " + ShellQuoting.appleScriptString(argument)]
        let scriptOutput = Pipe()
        script.standardOutput = scriptOutput
        try script.run()
        let scriptResult = scriptOutput.fileHandleForReading.readDataToEndOfFile()
        script.waitUntilExit()
        XCTAssertEqual(script.terminationStatus, 0)
        XCTAssertEqual(String(decoding: scriptResult, as: UTF8.self), argument + "\n")
    }
}
