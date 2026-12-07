import TarwinTime

/// The kernel's published clocks at the depth every native composition
/// needs: one pinned page, one writer, one calibrated clock state, and a
/// lock-free reader that observes exactly what a process will observe once
/// the page is mapped read-only. Resource-object authorization remains a
/// word check here; proving that the word came from the resource handle is
/// the system-call layer's work.
@available(macOS 15, *)
@safe
public struct DeepTimePageClock: ~Copyable {
  private var published: PublishedClocks
  private let reader: TimePageReader
  /// The pinned page. The memory manager maps it read-only and
  /// non-executable into every process at the section A.2 shared-page
  /// address; this value never implies ownership transfer.
  public let page: UnsafeRawBufferPointer
  public let frequency: UInt64
  /// Counter period in nanoseconds, rounded up. All five clocks are computed
  /// from the same counter, so this is the resolution of every one of them.
  public let resolution: UInt64

  @_semantics("tarwin.context.any")
  private static func resolution(for frequency: UInt64) -> UInt64 {
    let scale: UInt64 = 1_000_000_000
    return scale / frequency + (scale % frequency == 0 ? 0 : 1)
  }

  // Invariant: passes `freshPage` to `PublishedClocks`, which validates the
  // page before writing. The caller of this `@unsafe` initializer vouches
  // that the page and the resulting clock object are pinned until every
  // process mapping of the page has been destroyed.
  @_semantics("tarwin.context.any")
  @unsafe private init?(
    freshPage: UnsafeMutableRawBufferPointer, clocks: SystemClocks,
    frequency: UInt64, resolution: UInt64,
    clockResource: UInt64, powerResource: UInt64, verificationCounter: () -> UInt64?
  ) {
    guard
      let published = unsafe PublishedClocks(
        freshPage: freshPage, clock: clocks, clockResource: clockResource,
        powerResource: powerResource),
      let reader = unsafe TimePageReader(page: UnsafeRawBufferPointer(freshPage)),
      let verification = verificationCounter(),
      reader.read(counter: { verification }) != nil
    else { return nil }
    self.published = consume published
    self.reader = reader
    unsafe page = UnsafeRawBufferPointer(freshPage)
    self.frequency = frequency
    self.resolution = resolution
  }

  /// Publish a calibrated clock on a fresh page and verify that the page can
  /// answer before the composition exposes it. `verificationCounter` reads a
  /// counter sample at or after `start.originCounter` on the boot CPU; nil is
  /// unreadable or unplaced counter evidence and fails construction. The
  /// composition invokes it once, only after the first publication write, so
  /// a conforming counter port cannot produce a sample taken before the page
  /// became process-readable. Failure means the page remains the caller's
  /// pinned memory but is not a time page any composition may map.
  // Invariant: identical to the private publication initializer's; the page
  // and clock object are pinned until every process mapping is destroyed.
  @_semantics("tarwin.context.any")
  @unsafe public init?(
    freshPage: UnsafeMutableRawBufferPointer, start: DeepClockStart,
    clockResource: UInt64, powerResource: UInt64, verificationCounter: () -> UInt64?
  ) {
    unsafe self.init(
      freshPage: freshPage, clocks: start.clocks, frequency: start.frequency,
      resolution: DeepTimePageClock.resolution(for: start.frequency),
      clockResource: clockResource, powerResource: powerResource,
      verificationCounter: verificationCounter)
  }

  /// Publish an aarch64 or rv64 platform-calibrated clock on a fresh page.
  /// This is the same process-visible publication contract as the x64
  /// calibrated form; keeping the platform start type here prevents boot
  /// code from unwrapping the clock and re-pairing its frequency with a
  /// foreign epoch.
  // Invariant: identical to the calibrated initializer's; the page and the
  // clock object are pinned until every process mapping is destroyed.
  @_semantics("tarwin.context.any")
  @unsafe public init?(
    freshPage: UnsafeMutableRawBufferPointer, platformStart start: DeepPlatformClockStart,
    clockResource: UInt64, powerResource: UInt64, verificationCounter: () -> UInt64?
  ) {
    unsafe self.init(
      freshPage: freshPage, clocks: start.clocks, frequency: start.frequency,
      resolution: DeepTimePageClock.resolution(for: start.frequency),
      clockResource: clockResource, powerResource: powerResource,
      verificationCounter: verificationCounter)
  }

  /// Publish the rv64 clock whose start carries the CPU/hart identity of its
  /// architectural epoch evidence. Publication consumes the already paired
  /// frequency, clock epoch, origin and CPU evidence together rather than
  /// letting boot code re-pair the clock with a separately asserted hart.
  // Invariant: identical to the calibrated initializer's; the page and the
  // clock object are pinned until every process mapping is destroyed.
  @_semantics("tarwin.context.any")
  @unsafe public init?(
    freshPage: UnsafeMutableRawBufferPointer, rv64Start start: DeepRv64ClockStart,
    clockResource: UInt64, powerResource: UInt64, verificationCounter: () -> UInt64?
  ) {
    unsafe self.init(
      freshPage: freshPage, platformStart: start.clock,
      clockResource: clockResource, powerResource: powerResource,
      verificationCounter: verificationCounter)
  }

  /// Publish the aarch64 clock whose start carried exact zero-offset proof
  /// for the process-visible virtual counter. The proof remains part of the
  /// start object returned to the architecture composition; publication
  /// consumes the already paired frequency, clock epoch and origin together.
  // Invariant: identical to the calibrated initializer's; the page and the
  // clock object are pinned until every process mapping is destroyed.
  @_semantics("tarwin.context.any")
  @unsafe public init?(
    freshPage: UnsafeMutableRawBufferPointer, aarch64Start start: DeepAarch64ClockStart,
    clockResource: UInt64, powerResource: UInt64, verificationCounter: () -> UInt64?
  ) {
    unsafe self.init(
      freshPage: freshPage, platformStart: start.clock,
      clockResource: clockResource, powerResource: powerResource,
      verificationCounter: verificationCounter)
  }

  /// Publish a paravirtual machine's boot clock on a fresh page. The
  /// synthetic counter domain makes the resolution exact: one tick is one
  /// nanosecond, so no rounding is introduced anywhere in the publication.
  /// `verificationCounter` reads a synthetic counter sample at or after
  /// `start.originCounter` through the boot lane on the boot CPU, with nil
  /// meaning unavailable lane evidence — never a raw architectural word,
  /// which is not the clock's domain. As in the calibrated forms, the
  /// composition invokes it only after publication.
  // Invariant: identical to the calibrated initializer's; the page and the
  // clock object are pinned until every process mapping is destroyed.
  @_semantics("tarwin.context.any")
  @unsafe public init?(
    freshPage: UnsafeMutableRawBufferPointer, paravirtualStart start: DeepParavirtualClockStart,
    clockResource: UInt64, powerResource: UInt64, verificationCounter: () -> UInt64?
  ) {
    unsafe self.init(
      freshPage: freshPage, clocks: start.clocks, frequency: start.frequency,
      resolution: start.resolution,
      clockResource: clockResource, powerResource: powerResource,
      verificationCounter: verificationCounter)
  }

  /// Read as a process does, without touching the writer or taking a clock
  /// lock. Nil while suspend is published or after sequence exhaustion.
  // Invariant: `page` is the pinned initialized time page the initializer
  // was promised; `reader` was bound to that same page.
  @_semantics("tarwin.context.any")
  public func read(counter: () -> UInt64) -> SystemTime? {
    reader.read(counter: counter)
  }

  /// The kernel snapshot and its serialization token. Call only under the
  /// composition's clock lock; timer replanning compares against this same
  /// snapshot and counter sample.
  @_semantics("tarwin.context.any")
  public func withKernelClocks<Result>(
    counter: UInt64, _ body: (SystemClocks, UInt64) -> Result
  ) -> Result? {
    guard let snapshot = published.snapshot else { return nil }
    return body(snapshot, counter)
  }

  /// Apply one already-authorized clock transition. The page is published
  /// before `afterPublish` runs, so timer and idle replanning can never act
  /// on a clock user readers cannot yet observe.
  // Invariant: the composition serializes this with every other mutation
  // and with counter sampling on the CPU making the transition.
  @_semantics("tarwin.context.any")
  @discardableResult
  public mutating func update(
    _ change: ClockUpdate, counter: UInt64, authorizedBy resource: UInt64,
    afterPublish: (SystemClocks, UInt64) -> Void = { _, _ in }
  ) -> Bool {
    published.update(
      change, counter: counter, authorizedBy: resource, afterPublish: afterPublish)
  }

  /// Stop Monotonic before the CPUs lose counter synchronization. The power
  /// composer must first drain due timers and admit the sleep; this method
  /// only publishes the clock half of the transition.
  @_semantics("tarwin.context.any")
  @discardableResult
  public mutating func suspend(
    counter: UInt64, authorizedBy powerResource: UInt64,
    afterPublish: (SystemClocks, UInt64) -> Void = { _, _ in }
  ) -> Bool {
    update(.suspend, counter: counter, authorizedBy: powerResource, afterPublish: afterPublish)
  }

  /// Resume after the independent sleep clock has supplied `sleepNS`. Boot
  /// advances by that interval and Monotonic does not. The caller replans
  /// every CPU in `afterPublish`; architectural comparators themselves are
  /// recomputed after their ports observe the resumed counter epoch.
  @_semantics("tarwin.context.any")
  @discardableResult
  public mutating func resume(
    counter: UInt64, sleptNS: UInt64, authorizedBy powerResource: UInt64,
    afterPublish: (SystemClocks, UInt64) -> Void = { _, _ in }
  ) -> Bool {
    update(
      .resume(sleptNS: sleptNS), counter: counter, authorizedBy: powerResource,
      afterPublish: afterPublish)
  }

  /// The time service's UTC step through the Clock resource.
  @_semantics("tarwin.context.any")
  @discardableResult
  public mutating func stepUTC(
    to utc: UInt64, counter: UInt64, authorizedBy clockResource: UInt64,
    afterPublish: (SystemClocks, UInt64) -> Void = { _, _ in }
  ) -> Bool {
    update(.stepUTC(utc), counter: counter, authorizedBy: clockResource, afterPublish: afterPublish)
  }

  /// The time service's UTC slew through the Clock resource. The underlying
  /// clock implementation applies the 500 ppm publication budget.
  @_semantics("tarwin.context.any")
  @discardableResult
  public mutating func slewUTC(
    by ns: Int64, counter: UInt64, authorizedBy clockResource: UInt64,
    afterPublish: (SystemClocks, UInt64) -> Void = { _, _ in }
  ) -> Bool {
    update(.slewUTC(ns), counter: counter, authorizedBy: clockResource, afterPublish: afterPublish)
  }

  /// Schedule the 24-hour smear of one leap second through the Clock
  /// resource. `startingAtBoot` is the Boot instant at which the smear
  /// begins.
  @_semantics("tarwin.context.any")
  @discardableResult
  public mutating func leap(
    _ leap: LeapSecond, startingAtBoot start: UInt64, counter: UInt64,
    authorizedBy clockResource: UInt64,
    afterPublish: (SystemClocks, UInt64) -> Void = { _, _ in }
  ) -> Bool {
    update(
      .leap(leap, startingAtBoot: start), counter: counter, authorizedBy: clockResource,
      afterPublish: afterPublish)
  }
}
