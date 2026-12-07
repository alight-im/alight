import TarwinTime

/// The architectural meaning of one compare word. This rule is independent
/// of the instruction veneer so host tests can prove the exact edge behavior
/// and every architecture adapter shares one implementation.
public enum DeepArchitecturalCompareRule: Equatable, Sendable {
  /// The aarch64 generic timer's signed-wraparound compare. A target more
  /// than Int64.max ticks in the future already appears expired, so it is
  /// not representable. A target that passed while the program was being
  /// written is clamped to the current count rather than reinterpreted
  /// through wraparound.
  case signedWraparound
  /// x64 TSC-deadline. Zero is the architectural disarm encoding, never an
  /// armed immediate deadline; every nonzero word, including UInt64.max,
  /// is representable.
  case nonzeroWord
  /// rv64 Sstc `stimecmp`. The whole UInt64 compare word is architectural
  /// state, including zero and UInt64.max.
  case exactWord

  /// Normalize an absolute counter target for programming after sampling
  /// `now`, or refuse a word the architecture cannot represent. The caller
  /// has not yet disturbed the old compare. Refusal therefore leaves the
  /// state the tickless owner last knew armed intact; validation failure is
  /// never a silent loss of that older deadline.
  @_semantics("tarwin.context.any")
  public func compareWord(_ target: UInt64, at now: UInt64) -> UInt64? {
    switch self {
    case .signedWraparound:
      guard target <= now || target - now <= UInt64(Int64.max) else { return nil }
      return max(now, target)
    case .nonzeroWord:
      return target == 0 ? nil : target
    case .exactWord:
      return target
    }
  }
}

/// A CPU-local architectural counter/compare pair whose instruction veneer
/// is supplied by the port. The extension supplies the
/// `DeepDeadlineTimerHardware` contract, so the portable tickless planner
/// can run unchanged over the generic timer, TSC-deadline or Sstc.
///
/// Implementations are used only on the CPU that owns the comparator, with
/// the same interrupt masking and serialization as `DeepTicklessCPU.replan`.
public protocol DeepCompareTimerHardware: DeepDeadlineTimerHardware {
  /// The compare-word rule of the architecture's timer.
  @_semantics("tarwin.context.any")
  var compareRule: DeepArchitecturalCompareRule { get }
  /// Read the architectural counter on this CPU.
  @_semantics("tarwin.context.any")
  mutating func readArchitecturalCounter() -> UInt64
  /// Write the already validated absolute compare word.
  @_semantics("tarwin.context.any")
  mutating func programArchitecturalCompare(_ word: UInt64)
  /// Disable the comparator without writing a deadline.
  @_semantics("tarwin.context.any")
  mutating func disarmArchitecturalCompare()
}

extension DeepCompareTimerHardware {
  @_semantics("tarwin.context.any")
  public mutating func readCounter() -> UInt64 {
    readArchitecturalCounter()
  }

  /// Program exactly one one-shot compare. The word is validated against a
  /// fresh architectural sample before the old compare is touched: refusal
  /// therefore preserves the previously armed state exactly as
  /// `DeepTicklessUpdate.programmingRefused` reports it. Once the word is
  /// known representable, the old compare is disarmed and the architectural
  /// write is made in the same preemption-disabled lane; those writes are
  /// infallible in all three veneers.
  @_semantics("tarwin.context.any")
  public mutating func programDeadline(_ counter: UInt64) -> Bool {
    let now = readArchitecturalCounter()
    guard let word = compareRule.compareWord(counter, at: now) else { return false }
    disarmArchitecturalCompare()
    programArchitecturalCompare(word)
    return true
  }

  @_semantics("tarwin.context.any")
  public mutating func cancelDeadline() {
    disarmArchitecturalCompare()
  }
}

#if arch(arm64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
  @_extern(c, "tarwin_clock_physical_ticks")
  @_semantics("tarwin.context.any")
  private func deepArmPhysicalTicks() -> UInt64
  @_extern(c, "tarwin_clock_physical_compare")
  @_semantics("tarwin.context.any")
  private func deepArmPhysicalCompare(_ value: UInt64)
  @_extern(c, "tarwin_clock_physical_disarm")
  @_semantics("tarwin.context.any")
  private func deepArmPhysicalDisable()

  /// The EL2 physical generic-timer comparator used by Tarwin's VHE host
  /// kernel. The platform owns IRQ routing and the interrupt mask; this
  /// object is only the counter/compare veneer beneath `DeepTimerLane`.
  public struct DeepArmPhysicalDeadlineHardware: DeepCompareTimerHardware {
    @_semantics("tarwin.context.any")
    public var compareRule: DeepArchitecturalCompareRule { .signedWraparound }

    @_semantics("tarwin.context.any")
    public init() {}

    @_semantics("tarwin.context.any")
    public mutating func readArchitecturalCounter() -> UInt64 { deepArmPhysicalTicks() }

    @_semantics("tarwin.context.any")
    public mutating func programArchitecturalCompare(_ word: UInt64) {
      deepArmPhysicalCompare(word)
    }

    @_semantics("tarwin.context.any")
    public mutating func disarmArchitecturalCompare() { deepArmPhysicalDisable() }
  }

  @_extern(c, "tarwin_clock_ticks")
  @_semantics("tarwin.context.any")
  private func deepArmVirtualTicks() -> UInt64
  @_extern(c, "tarwin_clock_compare")
  @_semantics("tarwin.context.any")
  private func deepArmVirtualCompare(_ value: UInt64)
  @_extern(c, "tarwin_clock_disarm")
  @_semantics("tarwin.context.any")
  private func deepArmVirtualDisable()

  /// The accessible virtual generic-timer comparator of an aarch64 CPU.
  /// Construction requires the exact zero-offset proof for this CPU because
  /// otherwise the virtual counter is a different clock from the physical
  /// counter used to calibrate and synchronize the machine. VHE host
  /// composition normally uses the physical adapter above; this adapter is
  /// for platforms that deliberately select the virtual pair after proving
  /// that it is the same clock.
  public struct DeepArmVirtualDeadlineHardware: DeepCompareTimerHardware {
    /// Per-CPU register evidence on which use of the virtual counter rests.
    public let counterProof: ArmVirtualCounterProof

    @_semantics("tarwin.context.any")
    public var compareRule: DeepArchitecturalCompareRule { .signedWraparound }

    @_semantics("tarwin.context.any")
    public init(counterProof: ArmVirtualCounterProof) {
      self.counterProof = counterProof
    }

    @_semantics("tarwin.context.any")
    public mutating func readArchitecturalCounter() -> UInt64 { deepArmVirtualTicks() }

    @_semantics("tarwin.context.any")
    public mutating func programArchitecturalCompare(_ word: UInt64) {
      deepArmVirtualCompare(word)
    }

    @_semantics("tarwin.context.any")
    public mutating func disarmArchitecturalCompare() { deepArmVirtualDisable() }
  }
#endif

#if arch(x86_64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
  @_extern(c, "tarwin_x64_tsc_ticks")
  @_semantics("tarwin.context.any")
  func deepX64TscTicks() -> UInt64
  @_extern(c, "tarwin_x64_tsc_deadline")
  @_semantics("tarwin.context.any")
  private func deepX64TscDeadline(_ value: UInt64)
  @_extern(c, "tarwin_x64_tsc_disarm")
  @_semantics("tarwin.context.any")
  private func deepX64TscDisarm()

  /// The local-APIC TSC-deadline comparator of one x64 CPU. Construction
  /// carries exact per-CPU evidence that CPUID advertises x2APIC,
  /// TSC-deadline and invariant-TSC support and that the live APIC-base
  /// state has x2APIC mode active; the veneer itself implements TS-062's
  /// exact symbol contract. Frequency calibration and cross-CPU counter
  /// synchronization remain separate epoch evidence.
  public struct DeepX64TscDeadlineHardware: DeepCompareTimerHardware {
    /// Per-CPU architectural evidence on which use of the comparator rests.
    public let capability: X64TscDeadlineCapabilityProof

    @_semantics("tarwin.context.any")
    public var compareRule: DeepArchitecturalCompareRule { .nonzeroWord }

    @_semantics("tarwin.context.any")
    public init(capability: X64TscDeadlineCapabilityProof) {
      self.capability = capability
    }

    @_semantics("tarwin.context.any")
    public mutating func readArchitecturalCounter() -> UInt64 { deepX64TscTicks() }

    @_semantics("tarwin.context.any")
    public mutating func programArchitecturalCompare(_ word: UInt64) {
      deepX64TscDeadline(word)
    }

    @_semantics("tarwin.context.any")
    public mutating func disarmArchitecturalCompare() { deepX64TscDisarm() }
  }
#endif

#if arch(riscv64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
  @_extern(c, "tarwin_rv_ticks")
  @_semantics("tarwin.context.any")
  private func deepRvTicks() -> UInt64
  @_extern(c, "tarwin_rv_compare")
  @_semantics("tarwin.context.any")
  private func deepRvCompare(_ value: UInt64)
  @_extern(c, "tarwin_rv_disarm")
  @_semantics("tarwin.context.any")
  private func deepRvDisable()

  /// The Sstc `stimecmp` comparator of one rv64 hart. Construction binds
  /// the firmware-advertised hart frequency to the calibrated clock's
  /// frequency once, so a mismatched hart cannot later receive compare words
  /// computed for another counter rate. Construction additionally carries
  /// the exact comparator probe of `RvSstcCapabilityProof`; STCE/STIP
  /// delegation and interrupt masking remain platform work.
  public struct DeepRvSstcDeadlineHardware: DeepCompareTimerHardware {
    /// Exact per-hart register evidence that the live comparator exists.
    public let capability: RvSstcCapabilityProof
    public let hartHz: UInt32

    @_semantics("tarwin.context.any")
    public var compareRule: DeepArchitecturalCompareRule { .exactWord }

    @_semantics("tarwin.context.any")
    public init?(
      capability: RvSstcCapabilityProof, hartHz: UInt32?, clockFrequency: UInt64
    ) {
      guard let hartHz, hartHz != 0, UInt64(hartHz) == clockFrequency else { return nil }
      self.capability = capability
      self.hartHz = hartHz
    }

    @_semantics("tarwin.context.any")
    public mutating func readArchitecturalCounter() -> UInt64 { deepRvTicks() }

    @_semantics("tarwin.context.any")
    public mutating func programArchitecturalCompare(_ word: UInt64) {
      deepRvCompare(word)
    }

    @_semantics("tarwin.context.any")
    public mutating func disarmArchitecturalCompare() { deepRvDisable() }
  }
#endif
