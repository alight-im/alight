import AI
import AISubscriptions
import Foundation
import Testing

struct SubscriptionQuotaTests {
  @Test func readsCodexPrimaryAndSecondary() throws {
    let now = Date(timeIntervalSince1970: 1_000)
    let head = HTTPResponseHead(
      status: 200,
      headers: [
        "x-codex-primary-used-percent": "12.5",
        "x-codex-primary-window-minutes": "300",
        "x-codex-primary-reset-after-seconds": "60",
        "x-codex-secondary-used-percent": "3",
        "x-codex-secondary-window-minutes": "10080",
        "x-codex-secondary-reset-at": "5000",
      ])
    let quota = try #require(SubscriptionQuota.codex(head, now: now))
    #expect(quota.windows.map(\.name) == ["primary", "secondary"])
    #expect(quota.windows[0].usedPercent == 12.5)
    #expect(quota.windows[0].resetsAt == Date(timeIntervalSince1970: 1_060))
    #expect(quota.windows[1].minutes == 10_080)
    #expect(quota.windows[1].resetsAt == Date(timeIntervalSince1970: 5_000))
  }

  @Test func noHeadersMeansNoQuota() {
    #expect(SubscriptionQuota.codex(HTTPResponseHead(status: 200)) == nil)
  }
}
