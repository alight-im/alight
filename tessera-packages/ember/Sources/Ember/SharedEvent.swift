/// The outcome of one timeline point.
public enum EmberTimelineOutcome: Equatable {
  case pending
  case completed
  case failed
}

/// The client's view of one shared event (Ember.md sections 11 and 12): a
/// 64-bit value that only advances. Work is given the next point when it is
/// submitted; the value reaches that point only when exactly that work
/// completed or failed. Submitting, encoding and ringing a doorbell never
/// move it.
///
/// When the event is exported, the same timeline is a Tarwin fence that the
/// driver's completion handling signals; this value is what a client that
/// reads its own completion ring observes of it.
public struct EmberSharedEvent {
  /// The highest point that completed or failed.
  public private(set) var value: UInt64
  /// The highest point handed to submitted work.
  public private(set) var reserved: UInt64
  private var failedPoint: UInt64 = 0

  public init(initialValue: UInt64 = 0) {
    value = initialValue
    reserved = initialValue
  }

  /// Reserve the point the next submission signals.
  internal mutating func reserve() -> UInt64? {
    guard reserved != .max else { return nil }
    reserved += 1
    return reserved
  }

  /// Give back a point whose submission definitely did not happen. Only the
  /// most recent reservation can be returned.
  internal mutating func unreserve(_ point: UInt64) {
    if point == reserved, point > value { reserved -= 1 }
  }

  internal mutating func complete(_ point: UInt64) -> Bool {
    guard point > value, point <= reserved else { return false }
    value = point
    return true
  }

  /// A failed point still advances the value: no waiter is left
  /// indeterminate (Ember.md section 11).
  internal mutating func fail(_ point: UInt64) -> Bool {
    guard point > value, point <= reserved else { return false }
    value = point
    failedPoint = point
    return true
  }

  public func outcome(of point: UInt64) -> EmberTimelineOutcome {
    if point > value { return .pending }
    return point == failedPoint && point != 0 ? .failed : .completed
  }
}
