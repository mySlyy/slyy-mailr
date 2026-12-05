import XCTest
@testable import SlyyMailKit

/// Hub spec 003 conformance against a real debug `havend` (CI: `.github/workflows/haven.yml`). Runs only when
/// HAVEN_CONFORMANCE_SOCKET (the daemon's socket) and HAVEN_BIN (the havend binary, for `grants approve`) are set.
final class HavenConformanceTests: XCTestCase {
    func testAgainstHavend() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let socket = env["HAVEN_CONFORMANCE_SOCKET"], let bin = env["HAVEN_BIN"] else { throw XCTSkip("no havend") }
        // The user approves in Haven's CLI, as the tray app would (G2).
        let approve: HavenClient.GrantPending = { id in
            Task.detached {
                let p = Process()
                p.executableURL = URL(fileURLWithPath: bin)
                p.arguments = ["grants", "approve", id]
                p.environment = ["HAVEN_SOCKET": socket, "HOME": env["HOME"] ?? "/tmp"]
                try? p.run()
                p.waitUntilExit()
            }
        }
        // S3
        let client = try await HavenClient.connect(path: socket, app: "Slyy Mailr", version: "conformance")
        let status = await client.status
        XCTAssertEqual(status, .slyyNotConnected, "an unpaired Haven reports its link state")
        // G1–G2, then chat/stream unpaired → SLYYD_UNAVAILABLE {configured: false}
        let asked = HavenTests.Seen()
        do {
            _ = try await client.chat([["role": "user", "content": "Hi"]], grantPending: { asked.add(.ready); approve($0) })
            XCTFail("expected SLYYD_UNAVAILABLE")
        } catch {
            XCTAssertEqual(error as? HavenClient.Failure, .slyydUnavailable(configured: false))
        }
        XCTAssertEqual(asked.all.count, 1, "the first class grant waits for the user")
        // A granted class is not pending again.
        do { _ = try await client.chat([["role": "user", "content": "Hi"]], grantPending: { _ in XCTFail("asked twice") }) }
        catch { XCTAssertEqual(error as? HavenClient.Failure, .slyydUnavailable(configured: false)) }
        // G1 (agent) → assist/run not served yet → -32601 "not available yet"
        do {
            _ = try await client.assist(prompt: "x", context: ["kind": "mailbox"], tools: MailAssistant.tools, appTools: { _, _ in .null }, grantPending: approve)
            XCTFail("expected -32601")
        } catch {
            XCTAssertEqual(error as? HavenClient.Failure, .notAvailable)
        }
        await client.close()
    }
}
