import Foundation
import Testing

@testable import MeshScaleManagement

/// Network-map long-polls cross a Cloudflare Tunnel, whose edge answers
/// HTTP 524 for an origin that has not started its response within 100
/// seconds. A poll must always end in the server's own answer.
@Suite("Network-map long-poll")
struct NetworkMapPollTests {
  /// Cloudflare's origin response limit: an external contract, not ours.
  static let cloudflareOriginResponseLimit: TimeInterval = 100

  @Test func testAnyRequestedWaitEndsBeforeTheTunnelGivesUp() {
    for requested in [90, 100, 120, 600, Int.max] {
      #expect(ManagementService.networkMapHold(requested: requested) < Self.cloudflareOriginResponseLimit)
    }
  }

  @Test func testTheAgentsWaitIsHeldInFull() {
    // `meshscaled` polls with `wait=30`; a short wait is honoured as asked.
    #expect(ManagementService.networkMapHold(requested: 30) == 30)
    #expect(ManagementService.networkMapHold(requested: 0) == 0)
  }

  @Test func testANegativeWaitAnswersAtOnce() {
    #expect(ManagementService.networkMapHold(requested: -5) == 0)
  }
}
