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
        expectEqual(await client.status, .slyyNotConnected, "an unpaired Haven reports its link state")
        // G1–G2, then chat/stream unpaired → SLYYD_UNAVAILABLE {configured: false}
        let asked = Locked(0)
        await assertFails(HavenClient.Failure.slyydUnavailable(configured: false)) {
            try await client.chat([["role": "user", "content": "Hi"]], grantPending: { asked.value += 1; approve($0) })
        }
        XCTAssertEqual(asked.value, 1, "the first class grant waits for the user")
        // A granted class is not pending again.
        await assertFails(HavenClient.Failure.slyydUnavailable(configured: false)) {
            try await client.chat([["role": "user", "content": "Hi"]], grantPending: { _ in XCTFail("asked twice") })
        }
        // G1 (agent) → assist/run, served since Haven 0.3 (hub ADR 0008): unpaired → SLYYD_UNAVAILABLE {configured: false}
        await assertFails(HavenClient.Failure.slyydUnavailable(configured: false)) {
            try await client.assist(prompt: "x", context: ["kind": "mailbox"], tools: MailAssistant.tools, appTools: { _, _ in .null }, grantPending: approve)
        }
        await client.close()
    }
}
