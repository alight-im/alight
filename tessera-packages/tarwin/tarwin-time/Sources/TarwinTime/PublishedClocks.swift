public enum ClockUpdate {
  case stepUTC(UInt64), slewUTC(Int64)
  case leap(LeapSecond, startingAtBoot: UInt64)
  case suspend, resume(sleptNS: UInt64)
}

/// The sole owner of a pinned time page and its kernel clock state.
/// Serialize counter sampling, updates and timer replanning under the clock
/// lock. The service or power controller must authorize its operation first.
@available(macOS 15, *)
public struct PublishedClocks: ~Copyable {
  private let writer: TimePageWriter
  private let clockResource: UInt64
  private let powerResource: UInt64
  public private(set) var snapshot: SystemClocks?

  @unsafe public init?(
    freshPage: UnsafeMutableRawBufferPointer, clock: SystemClocks, clockResource: UInt64,
    powerResource: UInt64
  ) {
    guard clockResource != 0, powerResource != 0, clockResource != powerResource,
      let writer = TimePageWriter(freshPage: freshPage),
      writer.publish(clock)
    else { return nil }
    self.writer = consume writer
    self.clockResource = clockResource
    self.powerResource = powerResource
    snapshot = clock
  }

  /// Bad inputs leave both views unchanged. Sequence exhaustion instead
  /// closes both until the page can be replaced after all readers retire.
  /// After a successful publication, invoke timer reprogramming with the new
  /// kernel clock and same counter sample before dropping the clock lock. The
  /// publication precedes the callback: an IRQ arriving in between rechecks
  /// the new clock under that lock, while a publication failure leaves the
  /// old comparator safely closed with the clock. Timerless boot callers may
  /// use the empty default; every owner with timer queues must supply the
  /// replanning edge rather than leaving the architectural comparator stale.
  public mutating func update(
    _ change: ClockUpdate, counter: UInt64, authorizedBy resource: UInt64? = nil,
    replanTimers: (SystemClocks, UInt64) -> Void = { _, _ in }
  ) -> Bool {
    guard var next = snapshot else { return false }
    switch change {
    case .stepUTC, .slewUTC, .leap:
      guard resource == clockResource else { return false }
    case .suspend, .resume:
      guard resource == powerResource else { return false }
    }
    let ok = switch change {
    case .stepUTC(let utc): next.stepUTC(to: utc, counter: counter)
    case .slewUTC(let ns): next.slewUTC(by: ns, counter: counter)
    case .leap(let leap, let start): next.scheduleLeap(leap, startingAtBoot: start, counter: counter)
    case .suspend: next.suspend(counter: counter)
    case .resume(let ns): next.resume(counter: counter, sleepNS: ns)
    }
    guard ok else { return false }
    guard writer.publish(next) else { snapshot = nil; return false }
    snapshot = next
    replanTimers(next, counter)
    return true
  }
}
