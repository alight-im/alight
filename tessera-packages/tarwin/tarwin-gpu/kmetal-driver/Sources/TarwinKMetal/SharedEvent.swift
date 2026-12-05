/// The outcome of one timeline point.
public enum KMetalTimelineOutcome: Equatable {
  case pending
  case completed
  case failed
}

/// The client's view of one shared event (Tarwin.md section 22): a
/// 64-bit value that only advances. Work is given the next point when it is
/// submitted; the value reaches that point only when exactly that work
/// completed or failed. Submitting, encoding and ringing a doorbell never
/// move it.
///
/// When the event is exported, the same timeline is a Tarwin fence that the
/// driver's completion handling signals; this value is what a client that
/// reads its own completion ring observes of it.
public struct KMetalSharedEvent {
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
  /// indeterminate (Tarwin.md section 22).
  internal mutating func fail(_ point: UInt64) -> Bool {
    guard point > value, point <= reserved else { return false }
    value = point
    failedPoint = point
    return true
  }

  public func outcome(of point: UInt64) -> KMetalTimelineOutcome {
    if point > value { return .pending }
    return point == failedPoint && point != 0 ? .failed : .completed
  }
}

/// The Tarwin fence an exported shared event is (Tarwin.md sections 22.2 and 22.9). Its timeline is the event's: the driver's
/// completion handling signals it with the event's value, the kernel writes
/// that value where CPUs and devices read it and then wakes the waiters it
/// satisfies.
public protocol KMetalEventFence: ~Copyable {
  /// Advance the fence to `value`. False when the fence took no signal: its
  /// device is gone, and Tarwin has ended every wait on it with `DeviceLost`.
  mutating func signal(_ value: UInt64) -> Bool
}

/// A presentation backend whose queue's shared event is exported as a
/// fence. It passes everything to `Base` and signals the fence each time the
/// event advances, so a waiter on the fence, in this process or the one it
/// was exported to, wakes on exactly the completion or failure of the work
/// its value names and on nothing else.
public struct KMetalExportedPresentation<
  Base: KMetalPresentationBackend & ~Copyable, Fence: KMetalEventFence & ~Copyable
>: KMetalPresentationBackend, ~Copyable {
  private var base: Base
  private var fence: Fence
  /// The value the fence holds: the highest it was signaled with.
  public private(set) var fenceValue: UInt64
  /// True once the fence refused a signal; nothing more is sent to it.
  public private(set) var fenceLost = false

  /// `fence` was made holding `value`, which is where the queue's event
  /// starts (`KMetalPresentationQueue.init(context:exporting:lowLatency:)`).
  public init(base: consuming Base, fence: consuming Fence, value: UInt64) {
    self.base = base
    self.fence = fence
    fenceValue = value
  }

  public var width: UInt32 { base.width }
  public var height: UInt32 { base.height }
  public var sourceRequirement: KMetalTextureRequirement? { base.sourceRequirement }
  public var outputProtection: KMetalOutputProtection { base.outputProtection }
  public mutating func submit(
    process: UInt64, epoch: UInt64, now: UInt64, deadline: UInt64, source: KMetalBackendSource
  ) -> KMetalBackendSubmission {
    base.submit(process: process, epoch: epoch, now: now, deadline: deadline, source: source)
  }
  public mutating func poll() -> KMetalBackendEvent { base.poll() }
  public mutating func revoke() { base.revoke() }
  public mutating func eventAdvanced(to value: UInt64) {
    base.eventAdvanced(to: value)
    guard !fenceLost, value > fenceValue else { return }
    if fence.signal(value) { fenceValue = value } else { fenceLost = true }
  }

  public mutating func withBase<R>(_ body: (inout Base) -> R) -> R { body(&base) }
  public mutating func withFence<R>(_ body: (inout Fence) -> R) -> R { body(&fence) }
}
