import TarwinTime

/// The machine clock after an architecture-specific boot-clock start: one
/// process-visible time page and the fixed machine admission table bound to
/// exactly the same counter epoch.
///
/// The composition exists because neither half is meaningful with a loosely
/// paired other half. The page publishes `start.clocks`; the admission table
/// must use the same frequency, because every secondary rendezvous window is
/// sized in that counter epoch, and its boot CPU is the CPU whose clock start
/// defined the epoch. A caller that joins those facts by hand can silently
/// admit CPUs into a foreign epoch or publish a page no admission proof names.
/// Here the frequency enters the table only from the already constructed
/// clock publication, and the boot CPU's epoch-definition membership is
/// recorded in the same operation.
///
/// The storage contract is the contract of the two composed owners: the page
/// remains pinned until every process mapping is destroyed, and admission
/// storage is pinned, dense in CPU index and exclusively owned for the
/// machine epoch. Secondary CPUs still join through the bare-metal
/// rendezvous or the paravirtual host-stability composition; this object is
/// the epoch they join.
@available(macOS 15, *)
@safe
public struct DeepMachineClock: ~Copyable {
  /// The kernel/user time-page clock. Mutate it only under the machine's
  /// clock serialization; timer lanes replan through the transition forms.
  public var time: DeepTimePageClock
  /// Epoch-membership and refresh-participation evidence indexed by CPU.
  public let admission: DeepMachineClockAdmission
  /// The CPU whose boot-clock start defined this counter epoch.
  public let bootCPU: Int
  /// The architectural or synthetic counter word at which the epoch starts.
  public let originCounter: UInt64

  /// The counter frequency shared by the page and admission table.
  @_semantics("tarwin.context.any")
  public var frequency: UInt64 { time.frequency }

  /// The counter period in nanoseconds, rounded up unless the clock domain
  /// itself is exact synthetic nanoseconds.
  @_semantics("tarwin.context.any")
  public var resolution: UInt64 { time.resolution }

  @_semantics("tarwin.context.any")
  private static func admissionStorage(
    _ storage: UnsafeMutableBufferPointer<DeepClockAdmissionSlot>, contains cpu: Int
  ) -> Bool {
    cpu >= 0 && cpu < storage.count
  }

  // Invariant: `time` is a pinned valid deep time-page clock constructed
  // from the same boot-clock start whose frequency and origin are passed
  // here. `admissionStorage` is pinned backing exclusively held for the
  // machine epoch and initialized with `DeepClockAdmissionSlot()` values.
  @_semantics("tarwin.context.any")
  @unsafe private init?(
    time: consuming DeepTimePageClock,
    admissionStorage: UnsafeMutableBufferPointer<DeepClockAdmissionSlot>,
    bootCPU: Int, originCounter: UInt64
  ) {
    guard bootCPU >= 0, bootCPU < admissionStorage.count,
      let admission = unsafe DeepMachineClockAdmission(
        storage: admissionStorage, frequency: time.frequency, bootCPU: bootCPU)
    else { return nil }
    self.time = consume time
    self.admission = consume admission
    self.bootCPU = bootCPU
    self.originCounter = originCounter
  }

  /// Bind an x64 boot-clock start to its page and machine epoch table. The
  /// CPU identity carried by the architecture start must be the boot CPU
  /// admitted into the table; a caller cannot pair a clock measured on one
  /// logical CPU with epoch-definition membership for another.
  /// `verificationCounter` has the post-publication optional counter-port
  /// contract of the composed time-page clock.
  // Invariant: the page and admission storage invariants of the composed
  // initializers apply unchanged; the caller vouches for both lifetimes.
  @_semantics("tarwin.context.any")
  @unsafe public init?(
    freshPage: UnsafeMutableRawBufferPointer, x64Start start: DeepX64ClockStart,
    admissionStorage: UnsafeMutableBufferPointer<DeepClockAdmissionSlot>,
    bootCPU: Int, clockResource: UInt64, powerResource: UInt64,
    verificationCounter: () -> UInt64?
  ) {
    guard unsafe Self.admissionStorage(admissionStorage, contains: bootCPU),
      let machineBootCPU = UInt64(exactly: bootCPU),
      start.cpu == machineBootCPU
    else { return nil }
    guard let time = unsafe DeepTimePageClock(
      freshPage: freshPage, start: start.clock,
      clockResource: clockResource, powerResource: powerResource,
      verificationCounter: verificationCounter)
    else { return nil }
    unsafe self.init(
      time: consume time, admissionStorage: admissionStorage,
      bootCPU: bootCPU, originCounter: start.originCounter)
  }

  /// Bind a calibrated non-x64 or firmware-flat boot-clock start to its
  /// process page and machine epoch table as one operation.
  /// `verificationCounter` reads a boot-CPU architectural counter sample at
  /// or after the start origin, returning nil when that evidence is
  /// unavailable; the composed page invokes it only after its first
  /// publication write.
  // Invariant: the page and admission storage invariants of the composed
  // initializers apply unchanged; the caller vouches for both lifetimes.
  @_semantics("tarwin.context.any")
  @unsafe public init?(
    freshPage: UnsafeMutableRawBufferPointer, start: DeepClockStart,
    admissionStorage: UnsafeMutableBufferPointer<DeepClockAdmissionSlot>,
    bootCPU: Int, clockResource: UInt64, powerResource: UInt64,
    verificationCounter: () -> UInt64?
  ) {
    guard unsafe Self.admissionStorage(admissionStorage, contains: bootCPU) else { return nil }
    guard let time = unsafe DeepTimePageClock(
      freshPage: freshPage, start: start,
      clockResource: clockResource, powerResource: powerResource,
      verificationCounter: verificationCounter)
    else { return nil }
    unsafe self.init(
      time: consume time, admissionStorage: admissionStorage,
      bootCPU: bootCPU, originCounter: start.originCounter)
  }

  /// Bind an rv64 or other platform-reference boot-clock start to its page
  /// and machine epoch table. The platform reference description remains in
  /// the caller's start evidence; this composition carries the epoch facts
  /// that must agree rather than duplicating firmware evidence.
  /// `verificationCounter` has the post-publication optional counter-port
  /// contract of the composed time-page clock.
  // Invariant: the page and admission storage invariants of the composed
  // initializers apply unchanged; the caller vouches for both lifetimes.
  @_semantics("tarwin.context.any")
  @unsafe public init?(
    freshPage: UnsafeMutableRawBufferPointer, platformStart start: DeepPlatformClockStart,
    admissionStorage: UnsafeMutableBufferPointer<DeepClockAdmissionSlot>,
    bootCPU: Int, clockResource: UInt64, powerResource: UInt64,
    verificationCounter: () -> UInt64?
  ) {
    guard unsafe Self.admissionStorage(admissionStorage, contains: bootCPU) else { return nil }
    guard let time = unsafe DeepTimePageClock(
      freshPage: freshPage, platformStart: start,
      clockResource: clockResource, powerResource: powerResource,
      verificationCounter: verificationCounter)
    else { return nil }
    unsafe self.init(
      time: consume time, admissionStorage: admissionStorage,
      bootCPU: bootCPU, originCounter: start.originCounter)
  }

  /// Bind an rv64 boot-clock start to its page and machine epoch table. The
  /// CPU/hart identity carried by the architecture start must be the boot CPU
  /// admitted into the table; a caller cannot pair a clock epoch measured on
  /// one hart with epoch-definition membership for another.
  /// `verificationCounter` has the post-publication optional counter-port
  /// contract of the composed time-page clock.
  // Invariant: the page and admission storage invariants of the composed
  // initializers apply unchanged; the caller vouches for both lifetimes.
  @_semantics("tarwin.context.any")
  @unsafe public init?(
    freshPage: UnsafeMutableRawBufferPointer, rv64Start start: DeepRv64ClockStart,
    admissionStorage: UnsafeMutableBufferPointer<DeepClockAdmissionSlot>,
    bootCPU: Int, clockResource: UInt64, powerResource: UInt64,
    verificationCounter: () -> UInt64?
  ) {
    guard unsafe Self.admissionStorage(admissionStorage, contains: bootCPU),
      let machineBootCPU = UInt64(exactly: bootCPU),
      start.cpu == machineBootCPU
    else { return nil }
    guard let time = unsafe DeepTimePageClock(
      freshPage: freshPage, rv64Start: start,
      clockResource: clockResource, powerResource: powerResource,
      verificationCounter: verificationCounter)
    else { return nil }
    unsafe self.init(
      time: consume time, admissionStorage: admissionStorage,
      bootCPU: bootCPU, originCounter: start.originCounter)
  }

  /// Bind an aarch64 boot-clock start to its page and machine epoch table.
  /// Using the architecture start type keeps the virtual-counter proof and
  /// clock epoch in one boot chain: compositions cannot publish the clock
  /// while discarding the fact that the virtual view was never proven.
  /// `verificationCounter` has the post-publication optional counter-port
  /// contract of the composed time-page clock.
  // Invariant: the page and admission storage invariants of the composed
  // initializers apply unchanged; the caller vouches for both lifetimes.
  @_semantics("tarwin.context.any")
  @unsafe public init?(
    freshPage: UnsafeMutableRawBufferPointer, aarch64Start start: DeepAarch64ClockStart,
    admissionStorage: UnsafeMutableBufferPointer<DeepClockAdmissionSlot>,
    bootCPU: Int, clockResource: UInt64, powerResource: UInt64,
    verificationCounter: () -> UInt64?
  ) {
    guard unsafe Self.admissionStorage(admissionStorage, contains: bootCPU),
      let machineBootCPU = UInt64(exactly: bootCPU),
      start.virtualCounter.cpu == machineBootCPU
    else { return nil }
    guard let time = unsafe DeepTimePageClock(
      freshPage: freshPage, aarch64Start: start,
      clockResource: clockResource, powerResource: powerResource,
      verificationCounter: verificationCounter)
    else { return nil }
    unsafe self.init(
      time: consume time, admissionStorage: admissionStorage,
      bootCPU: bootCPU, originCounter: start.originCounter)
  }

  /// Bind a paravirtual boot-clock start to its page and machine epoch
  /// table. `verificationCounter` reads a synthetic nanosecond counter sample
  /// through the boot lane after publication, returning nil when that lane
  /// evidence is unavailable; it never reads a raw architectural counter word.
  // Invariant: the page and admission storage invariants of the composed
  // initializers apply unchanged; the caller vouches for both lifetimes.
  @_semantics("tarwin.context.any")
  @unsafe public init?(
    freshPage: UnsafeMutableRawBufferPointer, paravirtualStart start: DeepParavirtualClockStart,
    admissionStorage: UnsafeMutableBufferPointer<DeepClockAdmissionSlot>,
    bootCPU: Int, clockResource: UInt64, powerResource: UInt64,
    verificationCounter: () -> UInt64?
  ) {
    guard unsafe Self.admissionStorage(admissionStorage, contains: bootCPU),
      let machineBootCPU = UInt64(exactly: bootCPU),
      start.lane.cpu == machineBootCPU
    else { return nil }
    guard let time = unsafe DeepTimePageClock(
      freshPage: freshPage, paravirtualStart: start,
      clockResource: clockResource, powerResource: powerResource,
      verificationCounter: verificationCounter)
    else { return nil }
    unsafe self.init(
      time: consume time, admissionStorage: admissionStorage,
      bootCPU: bootCPU, originCounter: start.originCounter)
  }
}
