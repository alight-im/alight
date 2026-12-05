/// scounteren, the supervisor counter-enable register, and the exact access
/// contract of the unprivileged counter reads Tarwin's time page depends on
/// (sections 10.4 and 17.1). Values are architectural encodings; the machine
/// gate mcounteren is firmware's own register and enters this model only as
/// evidence the composition already holds.
///
/// Every counter is behind two gates in series: a machine-mode bit in
/// mcounteren admits the counter to supervisor and user mode at all, and the
/// matching scounteren bit admits it to user mode. A user read of a counter
/// either gate closes is an illegal-instruction exception in user mode, so
/// the user-visible set is the bitwise intersection, never either register
/// alone. scounteren is a 32-bit register: on rv64 the upper half reads as
/// zero and writes to it are ignored, so a readback with any upper bit set
/// is not counter-enable state the hart architecturally reported.
public struct Rv64CounterEnable: Equatable, Sendable {
  /// cycle, time and instret are the architectural bits 0, 1 and 2. Bits
  /// 3...31 admit hpmcounter3...hpmcounter31 by the counter's own number,
  /// so the register's low 32 bits are entirely architectural.
  public static let cycle: UInt64 = 1 << 0
  public static let time: UInt64 = 1 << 1
  public static let instret: UInt64 = 1 << 2
  public static let knownBits: UInt64 = 0xffff_ffff

  public let rawValue: UInt64

  /// Decode a read scounteren. A nonzero upper half is malformed evidence:
  /// silently masking it would invent an enable state the hart never wrote.
  @_semantics("tarwin.context.any")
  public init?(rawValue: UInt64) {
    guard rawValue & ~Self.knownBits == 0 else { return nil }
    self.rawValue = rawValue
  }

  /// Construct the exact write value for one grant set. hpmMask carries bit
  /// `n` for hpmcounter`n`; only counters 3...31 exist architecturally.
  @_semantics("tarwin.context.any")
  public init?(cycle: Bool, time: Bool, instret: Bool, hpmMask: UInt32) {
    guard hpmMask & 0x7 == 0 else { return nil }
    var value: UInt64 = 0
    if cycle { value |= Self.cycle }
    if time { value |= Self.time }
    if instret { value |= Self.instret }
    value |= UInt64(hpmMask)
    self.rawValue = value
  }

  /// The architectural enable bit of hpmcounter`index`, which exists only
  /// for indices 3...31; counters 0...2 are cycle, time and instret.
  @_semantics("tarwin.context.any")
  public static func hpm(_ index: UInt8) -> UInt64? {
    guard index >= 3, index <= 31 else { return nil }
    return UInt64(1) << index
  }

  @_semantics("tarwin.context.any")
  public var grantsTime: Bool { rawValue & Self.time != 0 }

  @_semantics("tarwin.context.any")
  public var grantsCycle: Bool { rawValue & Self.cycle != 0 }

  @_semantics("tarwin.context.any")
  public var grantsInstret: Bool { rawValue & Self.instret != 0 }

  /// Whether this value admits hpmcounter`index` to user mode. A counter
  /// outside 3...31 has no enable bit and is never granted through one.
  @_semantics("tarwin.context.any")
  public func grantsHpm(_ index: UInt8) -> Bool {
    guard let bit = Self.hpm(index) else { return false }
    return rawValue & bit != 0
  }
}

/// The counter bits user mode can actually read: the series intersection of
/// the machine's mcounteren admission and the supervisor's scounteren grant.
/// `machine` is the mcounteren evidence the composition obtained at boot or
/// was statically promised by its firmware contract; bit meanings are the
/// same in both registers. A counter absent from either word is not merely
/// disallowed in user mode: with the machine bit clear the read traps in
/// supervisor mode too, so a composition that publishes the time page while
/// `machine` lacks `time` ships a user page whose counter read always
/// faults. The intersection is what the composition must audit, not the
/// grant alone.
@_semantics("tarwin.context.any")
public func rv64EffectiveUserCounterAccess(
  grant: Rv64CounterEnable, machineMask: UInt64
) -> UInt64 {
  grant.rawValue & machineMask & Rv64CounterEnable.knownBits
}

/// The Sstc supervisor timer comparator and interrupt. stimecmp is CSR
/// 0x14D, a full 64-bit read-write register on rv64: one write updates the
/// whole compare atomically, so the two-write halfword interlock the RV32
/// form needs has no rv64 counterpart and no composition may serialize one.
/// The time CSR (0xC01) is the read-only counter shadow it compares
/// against.
public enum Rv64SupervisorTimer {
  /// Architectural CSR addresses, for link-boundary assembly checks and the
  /// composition's own decode evidence; the primitives themselves keep the
  /// CSR names in assembly.
  public static let compareCSR: UInt16 = 0x14d
  public static let counterCSR: UInt16 = 0xc01

  /// The supervisor timer interrupt is cause 5 with the interrupt bit set,
  /// enabled through sie bit 5 (`Rv64InterruptEnable.timer`) and reported
  /// pending in the same bit of sip.
  public static let interruptBit: UInt64 = 1 << 5
}

/// Whether the supervisor timer interrupt is posted for a counter value and
/// a compare word. The architectural rule is one unsigned comparison across
/// the whole 64-bit words: the interrupt is pending whenever `time` is
/// greater than or equal to `stimecmp`, with no wraparound window and no
/// low-bit masking. A compare in the counter's past is therefore pending
/// immediately, which is how an expired deadline reaches the hart without a
/// separate software pend, and UInt64.max is the largest programmable
/// deadline rather than a disarm encoding.
@_semantics("tarwin.context.any")
public func rv64TimerInterruptPending(time: UInt64, compare: UInt64) -> Bool {
  time >= compare
}

/// How a taken supervisor timer interrupt is retired. With Sstc mandatory
/// (RvExtensionBit.sstc is in the RVA23S64 admission closure) sip.STIP is
/// read-only to supervisor software: it reflects the comparison itself, so
/// there is no pending bit to clear and a composition must never write one.
public enum Rv64TimerRetirement: Equatable, Sendable {
  /// Program a new compare word. If it still lies in the counter's past the
  /// interrupt posts again immediately, which is the exact behavior an
  /// overruning tickless deadline requires: the handler runs again rather
  /// than the deadline being silently dropped.
  case reprogram(UInt64)
  /// Mask sie bit 5 without touching the comparator. The comparison keeps
  /// running and the pending fact remains observable in sip, so unmasking
  /// a still-expired compare delivers the interrupt then.
  case maskInterrupt

  /// The compare word a reprogramming retirement writes, or nil when the
  /// retirement programs nothing.
  @_semantics("tarwin.context.any")
  public var compareWord: UInt64? {
    switch self {
    case .reprogram(let word): return word
    case .maskInterrupt: return nil
    }
  }
}
#if arch(riscv64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
  @_extern(c, "tarwin_rv64_read_stimecmp")
  @_semantics("tarwin.context.any")
  private func readSupervisorTimeCompareAssembly() -> UInt64
  @_extern(c, "tarwin_rv64_read_scounteren")
  @_semantics("tarwin.context.any")
  private func readCounterEnableAssembly() -> UInt64
  @_extern(c, "tarwin_rv64_write_scounteren")
  @_semantics("tarwin.context.any")
  private func writeCounterEnableAssembly(_ value: UInt64)

  /// The live Sstc comparator value. One readback after
  /// `rv64WriteSupervisorTimeCompare` proves the exact deadline word the hart
  /// holds; extension or device-tree evidence alone cannot prove that state.
  @_semantics("tarwin.context.any")
  public func rv64ReadSupervisorTimeCompare() -> UInt64 {
    readSupervisorTimeCompareAssembly()
  }

  /// This hart's scounteren as architectural evidence. Nil means the readback
  /// carried upper-half bits no 32-bit counter-enable register can hold, which
  /// the composition treats as malformed hardware rather than masking away.
  @_semantics("tarwin.context.any")
  public func rv64ReadCounterEnable() -> Rv64CounterEnable? {
    Rv64CounterEnable(rawValue: readCounterEnableAssembly())
  }

  /// Publish one exact counter-enable grant on this hart. The caller owns
  /// the policy of which counters user code may read; section 17.1 requires
  /// `time` for the time page and the machine's mcounteren admission is a
  /// series gate this write cannot override. Because the register is WARL
  /// the hart may drop bits the machine never implements; a composition
  /// that needs the grant proven reads it back with `rv64ReadCounterEnable`
  /// and intersects with `rv64EffectiveUserCounterAccess`.
  @_semantics("tarwin.context.any")
  public func rv64WriteCounterEnable(_ grant: Rv64CounterEnable) {
    writeCounterEnableAssembly(grant.rawValue)
  }
#endif
