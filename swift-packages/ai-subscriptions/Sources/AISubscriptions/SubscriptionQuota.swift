import AI
import Foundation

/// A subscription's usage windows, read from the rate-limit headers of one of
/// its responses.
public struct SubscriptionQuota: Sendable, Equatable, Codable {
  /// The provider the windows belong to, such as `codex`.
  public var provider: String
  /// The windows, as the provider reported them.
  public var windows: [SubscriptionQuotaWindow]

  /// Creates a quota of `provider`'s windows.
  public init(provider: String, windows: [SubscriptionQuotaWindow]) {
    self.provider = provider
    self.windows = windows
  }

  /// The windows in a Codex backend response's `x-codex-<primary|secondary>-`
  /// `used-percent`, `window-minutes` and `reset-at` (seconds since 1970) or
  /// `reset-after-seconds` headers; nil when it has none.
  public static func codex(_ head: HTTPResponseHead, now: Date = .now) -> SubscriptionQuota? {
    let windows = ["primary", "secondary"].compactMap { window -> SubscriptionQuotaWindow? in
      let prefix = "x-codex-\(window)-"
      guard let used = head.value(for: prefix + "used-percent").flatMap(Double.init) else { return nil }
      let resetsAt =
        head.value(for: prefix + "reset-at").flatMap(Double.init).map { Date(timeIntervalSince1970: $0) }
        ?? head.value(for: prefix + "reset-after-seconds").flatMap(Double.init).map { now.addingTimeInterval($0) }
      return SubscriptionQuotaWindow(
        name: window, usedPercent: used, resetsAt: resetsAt,
        minutes: head.value(for: prefix + "window-minutes").flatMap(Int.init))
    }
    return windows.isEmpty ? nil : SubscriptionQuota(provider: "codex", windows: windows)
  }
}
