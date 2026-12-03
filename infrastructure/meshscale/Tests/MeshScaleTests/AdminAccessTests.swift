import Foundation
import Testing

@testable import MeshScaleManagement

/// Admin access: the root token comparison, the mesh ARN ACS evaluates,
/// and how long ACS's answers are remembered.
@Suite("Admin access")
struct AdminAccessTests {
  @Test func equalSecretsMatchAndOthersDoNot() {
    #expect(ManagementService.constantTimeEqual("root-secret", "root-secret"))
    #expect(!ManagementService.constantTimeEqual("root-secret", "root-secreT"))
    #expect(!ManagementService.constantTimeEqual("root-secret", "root-secret-longer"))
    #expect(!ManagementService.constantTimeEqual("", "root-secret"))
  }

  @Test func meshResourceUsesTheACSScheme() throws {
    let bridge = TCSBridge(address: try #require(URL(string: "https://localhost:8090")))
    #expect(bridge.resource(mesh: "local") == "arn:acs:meshscale::*:mesh/local")
    let scoped = TCSBridge(address: try #require(URL(string: "https://localhost:8090")), requiredProject: "dev")
    #expect(scoped.resource(mesh: "m1") == "arn:acs:meshscale::dev:mesh/m1")
  }

  @Test func answersAreRememberedUntilTheyExpire() async {
    let sessions = AdminSessions()
    let start = Date(timeIntervalSince1970: 1_000_000)
    #expect(await sessions.answer(for: "session", at: start) == nil)
    await sessions.remember(true, for: "session", at: start)
    await sessions.remember(false, for: "other", at: start)
    #expect(await sessions.answer(for: "session", at: start) == true)
    #expect(await sessions.answer(for: "other", at: start) == false)
    let later = start.addingTimeInterval(AdminSessions.lifetime + 1)
    #expect(await sessions.answer(for: "session", at: later) == nil)
  }

  @Test func theCacheStartsOverWhenFull() async {
    let sessions = AdminSessions()
    for index in 0..<AdminSessions.capacity { await sessions.remember(true, for: "token-\(index)") }
    await sessions.remember(true, for: "one-more")
    #expect(await sessions.answer(for: "token-0") == nil)
    #expect(await sessions.answer(for: "one-more") == true)
  }
}
