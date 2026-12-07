/// FEAT_AMUv1 activity-monitor machine operations (Tarwin §12.7 and §26.5).
///
/// The scheduler's utilization decay and the power package's delivered-frequency
/// residency need per-CPU frequency evidence. On aarch64 there is no
/// model-specific frequency register; the architectural evidence mechanism is
/// the activity-monitor unit. Its architected counter group measures processor
/// cycles against constant-frequency cycles, which is exactly the
/// delivered-frequency ratio the frequency governor composes with its requested
/// operating point.
///
/// This file owns only the architecture facts: which architected counters
/// exist, how AMCGCR_EL0 counter-group evidence is decoded without inferring
/// reserved state, how one exact counter sample is validated, and how the
/// frequency ratio of two samples is widened without floating point or
/// allocation. Counter access is CPU-local machine state: composition owns
/// reading a counter on the CPU it describes, the ordering of the two reads
/// against migration, and the decision of how often to sample. Nothing here
/// enables or disables counting; whether the counters run in every power
/// state the machine enters is platform evidence the power composition must
/// establish before treating a zero delta as idleness rather than as a
/// stopped counter.

/// The four architected group-zero activity-monitor events. Their meaning is
/// fixed by the architecture and does not depend on AMEVTYPER programmability:
/// group-zero event types are read-only evidence of the architected mapping.
/// Auxiliary group-one counters are implementation-defined and are never
/// interpreted by index alone.
public enum ArmArchitectedActivityEvent: UInt8, Equatable, Sendable {
  /// AMEVCNTR00: cycles counted at the processor's own frequency. This is the
  /// delivered-work numerator of the frequency ratio.
  case processorCycles = 0
  /// AMEVCNTR01: cycles counted at the constant system counter frequency.
  /// This is the reference denominator of the frequency ratio, immune to the
  /// processor's own clock scaling.
  case constantFrequencyCycles = 1
  /// AMEVCNTR02: instructions retired.
  case instructionsRetired = 2
  /// AMEVCNTR03: cycles stalled on memory.
  case memoryStallCycles = 3
}

/// Exact decode of AMCGCR_EL0 counter-group evidence. The register is the
/// machine's own statement of how many counters each group implements; the
/// architected group-zero count is the fixed four of FEAT_AMUv1, and every
/// bit outside CG0NC and CG1NC is reserved. A machine reporting fewer than
/// the four architected group-zero counters, or any reserved nonzero bit, is
/// fail-closed evidence rather than a partially usable activity monitor.
public struct ArmActivityMonitorGroups: Equatable, Sendable {
  /// Number of implemented group-zero counters. Architecturally exactly four
  /// for any implementation Tarwin admits.
  public let architectedCount: UInt8
  /// Number of implemented auxiliary group-one counters. Their event meaning
  /// is implementation-defined; the count is preserved exactly and never
  /// rounded to a power of two or clamped.
  public let auxiliaryCount: UInt8

  /// Decode AMCGCR_EL0 exactly. CG0NC is bits [7:0] and CG1NC bits [15:8];
  /// every other bit is reserved and nonzero state there is malformed machine
  /// evidence. nil refuses a group-zero count below the architected four:
  /// admitting it would silently lose exactly the frequency evidence this
  /// mechanism exists to provide.
  @_semantics("tarwin.context.any")
  public init?(rawValue: UInt64) {
    guard rawValue >> 16 == 0 else { return nil }
    let architected = UInt8(rawValue & 0xff)
    let auxiliary = UInt8((rawValue >> 8) & 0xff)
    guard architected >= 4 else { return nil }
    architectedCount = architected
    auxiliaryCount = auxiliary
  }

  /// Whether counter `index` of the architected group exists. Counter indices
  /// at or above `architectedCount` are not implemented machine state and a
  /// read of one is undefined rather than zero.
  @_semantics("tarwin.context.any")
  public func hasArchitectedCounter(_ index: UInt8) -> Bool {
    index < architectedCount
  }

  /// Whether one of the four architected events has a counter on this
  /// machine. Tarwin's frequency and stall evidence requires the complete
  /// architected quartet; this is exactly `architectedCount >= 4` re-expressed
  /// per event so callers cannot accidentally test only the counter they use
  /// first.
  @_semantics("tarwin.context.any")
  public func implements(_ event: ArmArchitectedActivityEvent) -> Bool {
    hasArchitectedCounter(event.rawValue)
  }
}

/// One atomic-in-effect sample of the architected activity counters. The
/// counters are independent free-running machine state, so the four reads are
/// never simultaneous; composition that needs a tight interval reads in a
/// fixed order on one CPU and treats the sample as evidence of a bounded
/// window rather than an instant. Each value is the full 64-bit counter with
/// no truncation: wraparound is ordinary evidence the delta arithmetic
/// handles exactly.
public struct ArmActivityCounterSample: Equatable, Sendable {
  public let processorCycles: UInt64
  public let constantFrequencyCycles: UInt64
  public let instructionsRetired: UInt64
  public let memoryStallCycles: UInt64

  @_semantics("tarwin.context.any")
  public init(
    processorCycles: UInt64,
    constantFrequencyCycles: UInt64,
    instructionsRetired: UInt64,
    memoryStallCycles: UInt64
  ) {
    self.processorCycles = processorCycles
    self.constantFrequencyCycles = constantFrequencyCycles
    self.instructionsRetired = instructionsRetired
    self.memoryStallCycles = memoryStallCycles
  }
}

/// Exact frequency evidence between two counter samples, expressed in
/// millionths of the constant reference frequency. A ratio of 1_000_000 means
/// the processor ran at the reference frequency for the whole window; smaller
/// values are evidence of frequency reduction or idle-stopped counting, which
/// composition distinguishes using its own idle evidence rather than by
/// treating one sample as conclusive.
public struct ArmFrequencyRatio: Equatable, Sendable {
  /// Delivered processor cycles per million constant-frequency cycles.
  public let millionths: UInt64
  /// Constant-frequency cycles elapsed in the window. Zero means the sample
  /// pair spans no reference time and the ratio is meaningless; composition
  /// must discard the window rather than divide.
  public let windowCycles: UInt64

  @_semantics("tarwin.context.any")
  public init(millionths: UInt64, windowCycles: UInt64) {
    self.millionths = millionths
    self.windowCycles = windowCycles
  }
}

/// Compute exact frequency evidence between two samples of one CPU's
/// architected counters. Counter wraparound is correct modulo-2^64 evidence
/// as long as the window is shorter than one full wrap, which is a sampling
/// bound composition owns. The multiplication is widened exactly: a saturated
/// or truncated ratio would silently overstate delivery on a fast processor
/// in a long window, so windows whose product exceeds 64 bits are refused
/// with nil rather than clipped. At the reference frequency of the generic
/// timer the representable window is centuries long in cycle terms, so a nil
/// result is evidence of a composition error in sampling cadence, never of
/// ordinary operation.
///
/// nil is also the answer when the window has no reference cycles: the ratio
/// of zero elapsed reference time is not zero frequency, it is no evidence.
@_semantics("tarwin.context.any")
public func armFrequencyRatioEvidence(
  from earlier: ArmActivityCounterSample,
  to later: ArmActivityCounterSample
) -> ArmFrequencyRatio? {
  let window = later.constantFrequencyCycles &- earlier.constantFrequencyCycles
  guard window != 0 else { return nil }
  let delivered = later.processorCycles &- earlier.processorCycles
  let product = delivered.multipliedFullWidth(by: 1_000_000)
  guard product.high == 0 else { return nil }
  return ArmFrequencyRatio(millionths: product.low / window, windowCycles: window)
}

/// Exact instructions-retired evidence of the same window, in instructions
/// per million constant-frequency cycles. This is not a frequency: it is the
/// work-intensity evidence §12.7's utilization decay compares against the
/// frequency ratio so a stalled processor is not mistaken for a fast one.
/// The same exact widening and refusal rules apply.
@_semantics("tarwin.context.any")
public func armRetiredInstructionRate(
  from earlier: ArmActivityCounterSample,
  to later: ArmActivityCounterSample
) -> UInt64? {
  let window = later.constantFrequencyCycles &- earlier.constantFrequencyCycles
  guard window != 0 else { return nil }
  let retired = later.instructionsRetired &- earlier.instructionsRetired
  let product = retired.multipliedFullWidth(by: 1_000_000)
  guard product.high == 0 else { return nil }
  return product.low / window
}

/// Exact memory-stall share of delivered processor cycles in one window, in
/// millionths. The stall counter counts cycles the processor could not
/// retire because of memory; its ratio to processor cycles is the evidence a
/// memory-bound composition uses. nil refuses a window in which the processor
/// counted no cycles at all, which is stopped-counter or fully-idle evidence
/// rather than a zero stall share.
@_semantics("tarwin.context.any")
public func armMemoryStallShare(
  from earlier: ArmActivityCounterSample,
  to later: ArmActivityCounterSample
) -> UInt64? {
  let cycles = later.processorCycles &- earlier.processorCycles
  guard cycles != 0 else { return nil }
  let stalls = later.memoryStallCycles &- earlier.memoryStallCycles
  let product = stalls.multipliedFullWidth(by: 1_000_000)
  guard product.high == 0 else { return nil }
  return product.low / cycles
}

#if arch(arm64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
  @_extern(c, "tarwin_aarch64_read_amcgcr")
  @_semantics("tarwin.context.any")
  private func readAMCGCR() -> UInt64

  @_extern(c, "tarwin_aarch64_read_amevcntr00")
  @_semantics("tarwin.context.any")
  private func readAMEVCNTR00() -> UInt64

  @_extern(c, "tarwin_aarch64_read_amevcntr01")
  @_semantics("tarwin.context.any")
  private func readAMEVCNTR01() -> UInt64

  @_extern(c, "tarwin_aarch64_read_amevcntr02")
  @_semantics("tarwin.context.any")
  private func readAMEVCNTR02() -> UInt64

  @_extern(c, "tarwin_aarch64_read_amevcntr03")
  @_semantics("tarwin.context.any")
  private func readAMEVCNTR03() -> UInt64

  /// Raw AMCGCR_EL0 machine state of this CPU. Decoding through
  /// `ArmActivityMonitorGroups` is what separates implemented counter
  /// evidence from reserved state; the raw value is never counter content.
  /// The caller must already hold machine-wide `.activityMonitors` evidence:
  /// without the feature the register access is undefined rather than zero.
  @_semantics("tarwin.context.any")
  public func armReadActivityMonitorGroupsRaw() -> UInt64 { readAMCGCR() }

  /// Sample the four architected counters of this CPU in their fixed
  /// architectural order. Machine-wide `.activityMonitors` evidence and the
  /// validated group count must already exist; without them the reads are
  /// undefined rather than zero. The sample is CPU-local: calling this after
  /// migration measures a different processor's delivery, so composition
  /// pins the read to the CPU the evidence describes.
  @_semantics("tarwin.context.any")
  public func armSampleActivityCounters(
    machineWideFeatures: ArmOptionalProcessorFeatures,
    groups: ArmActivityMonitorGroups
  ) -> ArmActivityCounterSample? {
    guard machineWideFeatures.contains(.activityMonitors),
      groups.implements(.processorCycles),
      groups.implements(.constantFrequencyCycles),
      groups.implements(.instructionsRetired),
      groups.implements(.memoryStallCycles)
    else { return nil }
    return ArmActivityCounterSample(
      processorCycles: readAMEVCNTR00(),
      constantFrequencyCycles: readAMEVCNTR01(),
      instructionsRetired: readAMEVCNTR02(),
      memoryStallCycles: readAMEVCNTR03())
  }
#endif
