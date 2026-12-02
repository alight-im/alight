import Foundation

/// One rate-limit window of a subscription, as its last response reported it.
public struct SubscriptionQuotaWindow: Sendable, Equatable, Codable {
  /// The window as the provider names it, such as `primary` or `secondary`
  /// for Codex.
  public var name: String
  /// How much of the window is used, in percent; above 100 when over.
  public var usedPercent: Double
  /// When the window starts over, if the provider said.
  public var resetsAt: Date?
  /// The window's length in minutes, if the provider said.
  public var minutes: Int?

  public init(name: String, usedPercent: Double, resetsAt: Date? = nil, minutes: Int? = nil) {
    self.name = name
    self.usedPercent = usedPercent
    self.resetsAt = resetsAt
    self.minutes = minutes
  }
}
