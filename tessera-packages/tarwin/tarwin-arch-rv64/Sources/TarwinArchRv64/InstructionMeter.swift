/// The rv64 retired-instruction meter used by Tarwin's native-probe
/// enforcement (sections 27.2 and 30.2). One hardware performance counter
/// of each hart is claimed for the life of the kernel composition,
/// programmed through the SBI PMU extension to count retired instructions
/// in supervisor mode, started free-running without an overflow interrupt
/// and never lent to a profiling session. This file owns exact discovery,
/// admission, starting and wrapping-aware widening. Probe hit admission,
/// per-hit comparison and the profiling allocator's busy mask remain probe
/// and counter composition.
///
/// RISC-V separates the fixed `instret` counter from programmable
/// `hpmcounter3...31`. The fixed counter cannot be privilege-filtered, so
/// it is never the meter even though it counts retired instructions: user
/// instructions must not consume a hit's kernel budget. SBI's privilege
/// filter bits are architectural filtering hints to firmware, not a value
/// supervisor software can read back. Configuration therefore requires
/// explicit machine evidence that the firmware contract applies them
/// exactly; a successful configure call alone is not that evidence.
public enum Rv64InstructionMeterEvent {
  /// SBI PMU hardware general event 2: one count for each completed
  /// instruction. The type field is zero, so the event index is the code.
  public static let retiredInstructions: UInt64 = 2

  /// `SBI_PMU_CFG_FLAG_CLEAR_VALUE`: configuration clears the counter.
  /// Starting still carries an explicit initial value; clearing at configure
  /// time means a caller that accidentally starts without the meter's arm
  /// operation cannot inherit the previous owner's count.
  public static let clearValue: UInt64 = 1 << 1

  /// The exact configure flags of the meter: count in supervisor mode,
  /// inhibit user, virtual-user, virtual-supervisor and machine modes, and
  /// clear any prior value. Bit 6 (`SINH`) is deliberately clear because
  /// Tarwin's kernel executes in supervisor mode. Interrupting kernel
  /// handlers are included in a hit they interrupt, exactly as section
  /// 27.2 requires. These bits do not request an overflow interrupt; the
  /// meter is read as a free-running counter.
  @_semantics("tarwin.context.any")
  public static var configurationFlags: UInt64 {
    Rv64PMU.supervisorOnlyConfigFlags | clearValue
  }
}

/// Machine evidence needed before an rv64 hpmcounter can be a probe
/// instruction meter. `machineCounterAccess` is the mcounteren admission
/// evidence the composition holds for supervisor counter reads. It is not
/// scounteren, which only gates user mode, and it is not inferred from the
/// presence of the SBI PMU extension. `exactPrivilegeFiltering` means the
/// platform firmware contract states that the SBI configure flags' mode
/// inhibit bits are implemented exactly rather than ignored or broadened,
/// which the SBI specification otherwise permits.
public struct Rv64InstructionMeterMachineEvidence: Equatable, Sendable {
  /// mcounteren-shaped admission evidence. Bits 0...31 are the
  /// architectural counter bits; hpmcounter3...31 use their own numbers.
  public let machineCounterAccess: UInt64

  @_semantics("tarwin.context.any")
  public init?(machineCounterAccess: UInt64, exactPrivilegeFiltering: Bool) {
    guard exactPrivilegeFiltering,
      machineCounterAccess & ~Rv64CounterEnable.knownBits == 0
    else { return nil }
    self.machineCounterAccess = machineCounterAccess
  }

  /// Whether supervisor software may read hpmcounter`index` under the
  /// machine-mode admission evidence. Counters outside 3...31 have no hpm
  /// gate and are never meter counters.
  @_semantics("tarwin.context.any")
  public func admitsHpm(_ index: UInt8) -> Bool {
    guard let bit = Rv64CounterEnable.hpm(index) else { return false }
    return machineCounterAccess & bit != 0
  }
}

/// The machine boundary of one hart's instruction meter. It extends the
/// PMU machine used by the hard-lockup source with direct counter reads.
/// The hpm index is the architectural counter number (3...31), never the
/// SBI logical counter index: logical numbering is firmware-owned and may
/// be sparse or interleaved with firmware counters.
public protocol Rv64InstructionMeterMachine: Rv64PerformanceMachine {
  /// The current raw value of hpmcounter`hpmIndex`, or nil when the counter
  /// is not readable in supervisor mode under the machine's admission
  /// evidence. The value is not masked here; the meter owns its width.
  @_semantics("tarwin.context.any")
  mutating func pmuReadHpmCounter(_ hpmIndex: UInt8) -> UInt64?
}

/// Why no exact instruction meter could be configured. These failures are
/// machine-evidence failures, never reasons to use the unfiltered `instret`
/// counter or to attach probes with a meter that reads zero forever.
public enum Rv64InstructionMeterConfigurationFailure: UInt8, Error, Equatable, Sendable {
  /// The reservation word used bits below hpmcounter3 or otherwise named
  /// counters that cannot be hpm reservations.
  case malformedReservation = 0
  /// The SBI PMU extension is absent or its transport failed at the first
  /// architectural probe.
  case pmuUnavailable = 1
  /// Firmware did not provide a usable logical-counter count.
  case counterCountUnavailable = 2
  /// A logical counter inside the firmware-counted namespace had no
  /// readable counter_info word.
  case counterInfoUnavailable = 3
  /// counter_info carried reserved bits, a duplicate hardware CSR or other
  /// evidence that makes ownership ambiguous.
  case malformedCounterInfo = 4
  /// Every unreserved readable hpmcounter was absent, already reserved or
  /// excluded by mcounteren evidence.
  case noUnreservedCounter = 5
  /// No candidate accepted the architectural instructions-retired event
  /// with the exact supervisor-only configuration.
  case instructionsUnsupported = 6
  /// Firmware answered configure with a logical counter outside the exact
  /// one-counter mask it was given. The wrongly configured counter is
  /// stopped with reset before this failure is returned.
  case malformedFirmwareSelection = 7
}

/// One hardware performance counter usable as a hart's instruction meter.
/// Unlike the hard-lockup counter it needs no scountovf bit beyond the hpm
/// identity itself: it never overflows into an interrupt and is read through
/// the counter CSR. It still must be programmable hpmcounter3...31 rather
/// than fixed `instret`, because only a programmable counter can carry the
/// supervisor-only event configuration.
public struct Rv64InstructionMeterCounter: Equatable, Sendable {
  /// SBI logical counter index used in start/stop transactions.
  public let logicalIndex: UInt64
  /// hpmcounter number and mcounteren/scountovf bit number.
  public let hpmIndex: UInt8
  /// Implemented bits of the counter.
  public let width: UInt8

  @_semantics("tarwin.context.any")
  public init?(logicalIndex: UInt64, info: Rv64PMUCounterInfo) {
    guard info.isWellFormed, let hpm = info.hpmIndex,
      info.width >= 32, info.width <= 64
    else { return nil }
    self.logicalIndex = logicalIndex
    hpmIndex = hpm
    width = info.width
  }

  /// The reservation bit for hpmcounter`index` in the boot composition's
  /// meter reservation word. Bits 0...2 are invalid because cycle, time and
  /// instret are not programmable hpm counters.
  @_semantics("tarwin.context.any")
  public static func reservationBit(_ index: UInt8) -> UInt32? {
    guard index >= 3, index <= 31 else { return nil }
    return UInt32(1) << index
  }

  @_semantics("tarwin.context.any")
  public var counterMask: UInt64 {
    width == 64 ? .max : (UInt64(1) << UInt64(width)) - 1
  }

  /// The 64-counter window base and in-window bit used by every SBI PMU
  /// start/stop transaction. Logical indices are not themselves masks:
  /// logical counter 70 is bit 6 of base 64. Keeping this translation in
  /// the counter type makes sparse firmware namespaces exact instead of
  /// accidentally addressing logical counter 6 in a window starting at 70.
  @_semantics("tarwin.context.any")
  public var sbiBase: UInt64 { logicalIndex & ~UInt64(63) }

  @_semantics("tarwin.context.any")
  public var sbiMask: UInt64 { UInt64(1) << (logicalIndex & 63) }
}

/// The per-hart retired-instruction meter. `total` is widened from
/// sequential same-hart readings; `lastRaw` is the counter's last
/// width-masked value. The value is hart-local and must not migrate with a
/// thread. A failed read does not advance either field, so a hit cannot be
/// mistaken for a zero-cost execution after ownership evidence is lost.
public struct Rv64InstructionMeter: Equatable, Sendable {
  public let counter: Rv64InstructionMeterCounter
  public private(set) var lastRaw: UInt64 = 0
  public private(set) var total: UInt64 = 0

  @_semantics("tarwin.context.any")
  public init(counter: Rv64InstructionMeterCounter) {
    self.counter = counter
  }

  /// The architectural forward distance between two readings of a counter
  /// `width` bits wide. Any nonzero count below the modulus is exact,
  /// including across a wrap; an exact multiple of the modulus is
  /// necessarily indistinguishable from zero by any finite counter reader.
  /// Section 27.2 keeps the two readings of one hit far inside half the
  /// width of even a 32-bit counter, so that inherent aliasing cannot occur
  /// where the measurement is enforced. Absolute use still accumulates one
  /// exact sequential difference at a time.
  @_semantics("tarwin.context.any")
  public static func advance(before: UInt64, after: UInt64, width: UInt8) -> UInt64 {
    guard width < 64 else { return after &- before }
    let mask = (UInt64(1) << UInt64(width)) - 1
    return (after &- before) & mask
  }

  /// Discover and configure the calling hart's meter counter without
  /// starting it. `reservedHPMask` uses bit `n` for hpmcounter`n`; the
  /// hard-lockup heartbeat's bit is how boot composition keeps the two
  /// machine-wide PMU owners disjoint. The highest unreserved hpmcounter
  /// is preferred, leaving low counters available to profiling owners that
  /// allocate in architectural order.
  ///
  /// Discovery scans the complete logical-counter namespace once because
  /// SBI permits firmware counters at low logical indices and hardware
  /// counters in later 64-counter windows. Every hardware CSR must be
  /// unique: duplicate logical aliases would make the reservation evidence
  /// ambiguous. Each candidate is configured with a one-bit mask, so a
  /// firmware answer naming any other logical counter is malformed rather
  /// than an implementation choice. A candidate refusal moves to the next
  /// hpmcounter; malformed firmware evidence ends configuration instead.
  @_semantics("tarwin.context.any")
  public static func configureResult<M: Rv64InstructionMeterMachine>(
    evidence: Rv64InstructionMeterMachineEvidence, reservedHPMask: UInt32,
    machine: inout M
  ) -> Result<Rv64InstructionMeter, Rv64InstructionMeterConfigurationFailure> {
    guard reservedHPMask & 0x7 == 0 else { return .failure(.malformedReservation) }
    guard machine.pmuPresent() else { return .failure(.pmuUnavailable) }
    guard let count = machine.pmuCounterCount() else {
      return .failure(.counterCountUnavailable)
    }
    guard count != 0 else { return .failure(.noUnreservedCounter) }

    var logicalByHpm = InlineArray<32, UInt64>(repeating: UInt64.max)
    var widthByHpm = InlineArray<32, UInt8>(repeating: 0)
    var logical: UInt64 = 0
    while logical < count {
      guard let raw = machine.pmuCounterInfo(logical) else {
        return .failure(.counterInfoUnavailable)
      }
      let info = Rv64PMUCounterInfo(rawValue: raw)
      guard info.isWellFormed else { return .failure(.malformedCounterInfo) }
      if !info.isFirmware, let hpm = info.hpmIndex {
        let index = Int(hpm)
        guard logicalByHpm[index] == UInt64.max else {
          return .failure(.malformedCounterInfo)
        }
        logicalByHpm[index] = logical
        widthByHpm[index] = info.width
      }
      logical &+= 1
      if logical == 0 { break }
    }

    var sawCandidate = false
    var hpm: UInt8 = 32
    while hpm > 3 {
      hpm -= 1
      let index = Int(hpm)
      let candidateLogical = logicalByHpm[index]
      guard candidateLogical != UInt64.max,
        widthByHpm[index] >= 32, widthByHpm[index] <= 64,
        evidence.admitsHpm(hpm),
        let reservationBit = Rv64InstructionMeterCounter.reservationBit(hpm),
        reservedHPMask & reservationBit == 0
      else { continue }
      sawCandidate = true

      let base = candidateLogical & ~UInt64(63)
      let bit = UInt64(1) << (candidateLogical & 63)
      guard let selected = machine.pmuConfigureMatching(
        base: base, mask: bit, flags: Rv64InstructionMeterEvent.configurationFlags,
        event: Rv64InstructionMeterEvent.retiredInstructions, eventData: 0)
      else { continue }
      guard selected == candidateLogical else {
        _ = machine.pmuStopCounter(
          base: selected & ~UInt64(63), mask: UInt64(1) << (selected & 63),
          flags: Rv64PMU.stopReset)
        return .failure(.malformedFirmwareSelection)
      }
      // Firmware can theoretically change or withdraw information across
      // the configuring call. Re-read it before ownership is accepted; a
      // changed counter is given back and is never a meter.
      guard let configuredRaw = machine.pmuCounterInfo(candidateLogical) else {
        _ = machine.pmuStopCounter(
          base: candidateLogical & ~UInt64(63), mask: UInt64(1) << (candidateLogical & 63),
          flags: Rv64PMU.stopReset)
        return .failure(.counterInfoUnavailable)
      }
      let configuredInfo = Rv64PMUCounterInfo(rawValue: configuredRaw)
      guard let counter = Rv64InstructionMeterCounter(
        logicalIndex: candidateLogical, info: configuredInfo),
        counter.hpmIndex == hpm
      else {
        _ = machine.pmuStopCounter(
          base: candidateLogical & ~UInt64(63), mask: UInt64(1) << (candidateLogical & 63),
          flags: Rv64PMU.stopReset)
        return .failure(.malformedCounterInfo)
      }
      return .success(Rv64InstructionMeter(counter: counter))
    }
    return .failure(sawCandidate ? .instructionsUnsupported : .noUnreservedCounter)
  }

  /// Optional form used by composition layers whose machine admission is
  /// already fail-closed. `configureResult` remains the diagnostic form.
  @_semantics("tarwin.context.any")
  public static func configure<M: Rv64InstructionMeterMachine>(
    evidence: Rv64InstructionMeterMachineEvidence, reservedHPMask: UInt32,
    machine: inout M
  ) -> Rv64InstructionMeter? {
    guard case .success(let meter) = configureResult(
      evidence: evidence, reservedHPMask: reservedHPMask, machine: &machine)
    else { return nil }
    return meter
  }

  /// Start the meter on the calling hart. The counter is loaded with zero
  /// by the exact SBI start transaction, so the widened total starts from
  /// raw zero as on the other architectures. One immediate read proves that
  /// the counter really is readable before the meter is published; its value
  /// is not treated as a baseline because instructions since the successful
  /// start are part of the count. If the counter cannot be read, the
  /// configuration is stopped with reset and false is answered: an
  /// unreadable meter is not machine evidence and must not make every hit
  /// look zero-cost.
  @_semantics("tarwin.context.any")
  public mutating func arm<M: Rv64InstructionMeterMachine>(_ machine: inout M) -> Bool {
    guard machine.pmuStartCounter(
      base: counter.sbiBase, mask: counter.sbiMask, flags: Rv64PMU.startSetInitialValue,
      initialValue: 0) == 0,
      machine.pmuReadHpmCounter(counter.hpmIndex) != nil
    else {
      _ = machine.pmuStopCounter(base: counter.sbiBase, mask: counter.sbiMask, flags: Rv64PMU.stopReset)
      return false
    }
    lastRaw = 0
    total = 0
    return true
  }

  /// Read and widen the calling hart's meter. Nil means the hpmcounter is
  /// not readable under the machine's evidence; neither the raw checkpoint
  /// nor the total advances. Ownership itself is constructive: the counter
  /// is reserved for the life of the composition and is never released or
  /// offered to profiling sessions, so no per-read SBI transaction is
  /// needed on the hot probe path.
  @_semantics("tarwin.context.any")
  public mutating func read<M: Rv64InstructionMeterMachine>(_ machine: inout M) -> UInt64? {
    guard let sample = machine.pmuReadHpmCounter(counter.hpmIndex) else { return nil }
    let raw = sample & counter.counterMask
    total &+= Self.advance(before: lastRaw, after: raw, width: counter.width)
    lastRaw = raw
    return total
  }
}

#if arch(riscv64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
  @_extern(c, "tarwin_rv64_read_hpmcounter")
  @_semantics("tarwin.context.any")
  private func readHpmCounterAssembly(_ hpmIndex: UInt64) -> UInt64

  extension Rv64LocalPerformanceMachine: Rv64InstructionMeterMachine {
    /// Read one hpmcounter of the running hart. The index was validated
    /// when the meter counter was admitted, so the assembly primitive is a
    /// direct jump-table read with no interpretive fallback. Firmware's
    /// mcounteren admission is the composition evidence in
    /// `Rv64InstructionMeterMachineEvidence`; a hart violating it traps
    /// rather than returning a counterfeit zero.
    @_semantics("tarwin.context.any")
    public func pmuReadHpmCounter(_ hpmIndex: UInt8) -> UInt64? {
      guard hpmIndex >= 3, hpmIndex <= 31 else { return nil }
      return readHpmCounterAssembly(UInt64(hpmIndex))
    }
  }
#endif
