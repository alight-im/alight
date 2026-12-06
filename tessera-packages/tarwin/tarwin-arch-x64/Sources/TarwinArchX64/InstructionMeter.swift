/// The x64 retired-instruction meter used by Tarwin's native-probe
/// enforcement (sections 27.2 and 30.2). One architectural performance
/// counter of each CPU is claimed for the life of the kernel composition,
/// programmed to count retired instructions only while that CPU is in ring
/// 0, free-running without an overflow interrupt, and never lent to a
/// profiling session. This file owns discovery, exact programming and the
/// wrapping-aware widening of successive readings. Hook admission, per-hit
/// comparison and the profiling allocator's busy mask remain probe and
/// counter composition.
///
/// Intel CPUs use fixed counter 0 when it exists: that counter is the
/// architectural instructions-retired counter and costs no programmable
/// counter. Where it is reserved or absent the highest unreserved
/// programmable counter is used. AMD CPUs use the highest unimplemented-free
/// core counter, at its legacy or extended MSR address as CPUID describes.
/// The counter slot namespace follows Tarwin's x64 counter composition:
/// programmable counters are slots 0...31 and Intel fixed counters are
/// slots 32...34.

/// Architectural event selection for retired instructions. The numeric
/// event is the same on Intel and AMD; the register layout around it is
/// not, so the counter kind owns the exact addresses.
public enum X64InstructionMeterEvent {
  /// Intel architectural event 0x00, unit mask 0xc0: instructions retired.
  /// AMD core event 0xc0 is the same architectural measurement.
  public static let retiredInstructions: UInt64 = 0xc0

  /// PerfEvtSel USR. The meter never sets it: no user instruction retires
  /// inside a probe hit, so user work must not consume the hit's verified
  /// kernel budget.
  public static let countUser: UInt64 = 1 << 16
  /// PerfEvtSel OS. Ring 0 is Tarwin's kernel mode. Interrupting kernel
  /// handlers are included in a hit they interrupt, exactly as section
  /// 27.2 requires.
  public static let countKernel: UInt64 = 1 << 17
  /// PerfEvtSel INT. The meter is free-running and never interrupts.
  public static let interruptEnable: UInt64 = 1 << 20
  /// PerfEvtSel EN. Configuration keeps this clear; arming sets it.
  public static let counterEnable: UInt64 = 1 << 22

  /// The exact event-select value of a configured but stopped programmable
  /// instruction meter.
  @_semantics("tarwin.context.any")
  public static var configuredControl: UInt64 {
    retiredInstructions | countKernel
  }

  /// The exact event-select value of the armed meter.
  @_semantics("tarwin.context.any")
  public static var armedControl: UInt64 {
    configuredControl | counterEnable
  }
}

/// MSRs used by the instruction meter. Discovery decides which subset
/// exists; nothing here is touched before that evidence exists.
public enum X64InstructionMeterMSR {
  /// IA32_PMC0, with programmable counter `i` at this plus `i`.
  public static let intelCounter0: UInt32 = 0xc1
  /// IA32_PERFEVTSEL0, with programmable counter `i` at this plus `i`.
  public static let intelEventSelect0: UInt32 = 0x186
  /// IA32_FIXED_CTR0; fixed counter 0 is instructions retired.
  public static let intelFixedCounter0: UInt32 = 0x309
  /// IA32_FIXED_CTR_CTRL.
  public static let intelFixedControl: UInt32 = 0x38d
  /// IA32_PERF_GLOBAL_CTRL.
  public static let intelGlobalControl: UInt32 = 0x38f
  /// IA32_PERF_GLOBAL_OVF_CTRL.
  public static let intelGlobalStatusReset: UInt32 = 0x390
  /// AMD legacy PerfEvtSel0/PerfCtr0 bases.
  public static let amdLegacyEventSelect0: UInt32 = 0xc001_0000
  public static let amdLegacyCounter0: UInt32 = 0xc001_0004
  /// AMD extended PerfEvtSel0/PerfCtr0 bases, two MSR numbers apart.
  public static let amdExtendedEventSelect0: UInt32 = 0xc001_0200
  public static let amdExtendedCounter0: UInt32 = 0xc001_0201
  /// AMD PerfMonV2 global control and overflow-clear registers.
  public static let amdGlobalControl: UInt32 = 0xc000_0301
  public static let amdGlobalStatusClear: UInt32 = 0xc000_0302
}

/// The exact performance-monitoring evidence used to select an instruction
/// meter. Inputs are CPUID register images of the CPU being configured;
/// missing leaves must be passed as zero. The type is evidence only and
/// performs no machine access.
public struct X64InstructionMeterEvidence: Equatable, Sendable {
  /// Whose performance-monitoring architecture the CPU implements.
  public let vendor: X64MachineCheckVendor
  /// CPUID leaf 0x0a, used on Intel. `leafAECX` is the fixed-counter
  /// bitmap present in architectural PMU version 5 and later.
  public let leafAEAX: UInt32
  public let leafAEBX: UInt32
  public let leafAECX: UInt32
  public let leafAEDX: UInt32
  /// CPUID.1:ECX bit 31. Under a hypervisor AMD's otherwise architectural
  /// counters are trusted only when CPUID names them.
  public let hypervisor: Bool
  /// CPUID.8000_0001:ECX. Bit 23 is AMD's extended core counters.
  public let extendedFeaturesECX: UInt32
  /// CPUID.8000_0022:EAX/EBX. EAX bit 0 is AMD PerfMonV2; EBX bits 3...0
  /// are the number of core counters where nonzero.
  public let performanceMonitorV2EAX: UInt32
  public let performanceMonitorV2EBX: UInt32

  @_semantics("tarwin.context.any")
  public init(
    vendor: X64MachineCheckVendor,
    leafAEAX: UInt32 = 0, leafAEBX: UInt32 = 0, leafAECX: UInt32 = 0,
    leafAEDX: UInt32 = 0, hypervisor: Bool = false,
    extendedFeaturesECX: UInt32 = 0, performanceMonitorV2EAX: UInt32 = 0,
    performanceMonitorV2EBX: UInt32 = 0
  ) {
    self.vendor = vendor
    self.leafAEAX = leafAEAX
    self.leafAEBX = leafAEBX
    self.leafAECX = leafAECX
    self.leafAEDX = leafAEDX
    self.hypervisor = hypervisor
    self.extendedFeaturesECX = extendedFeaturesECX
    self.performanceMonitorV2EAX = performanceMonitorV2EAX
    self.performanceMonitorV2EBX = performanceMonitorV2EBX
  }
}

/// Which architectural counter the meter owns.
public enum X64InstructionMeterCounterKind: Equatable, Sendable {
  /// Intel IA32_FIXED_CTR0, the architectural instructions-retired fixed
  /// counter.
  case intelFixedInstructions
  /// Intel programmable counter `index`.
  case intelGeneral(index: UInt8)
  /// AMD core counter `index`, addressed through the extended MSR window
  /// when `extended` is true and through the legacy window otherwise.
  case amdGeneral(index: UInt8, extended: Bool)
}

/// One local x64 counter usable as this CPU's instruction meter.
public struct X64InstructionMeterCounter: Equatable, Sendable {
  /// The counter and register form selected from CPUID evidence.
  public let kind: X64InstructionMeterCounterKind
  /// Implemented counter width in bits.
  public let width: UInt8
  /// AMD PerfMonV2 only: the counter has global enable/overflow bits.
  public let amdGlobalRegisters: Bool

  /// Discover the counter. `reservedSlots` uses the Tarwin x64 counter
  /// slot namespace: bits 0...31 are programmable counters and bit 32 is
  /// Intel fixed counter 0. Reserving the hard-lockup counter is how boot
  /// composition keeps machine-wide PMU owners disjoint; profiling ownership
  /// of the rest remains the counter composition's busy-mask work.
  ///
  /// Intel fixed counter 0 is preferred because it is already bound to the
  /// instructions-retired event. The highest unreserved programmable counter
  /// is otherwise selected, keeping low counters available to profiling
  /// implementations that allocate in their own architectural order. Nil
  /// means the CPU has no counter that can be proved to count retired
  /// instructions in kernel mode.
  @_semantics("tarwin.context.any")
  public init?(evidence: X64InstructionMeterEvidence, reservedSlots: UInt64) {
    switch evidence.vendor {
    case .intel:
      let version = evidence.leafAEAX & 0xff
      let generalCount = min((evidence.leafAEAX >> 8) & 0xff, 32)
      let generalWidth = (evidence.leafAEAX >> 16) & 0xff
      let eventVectorLength = evidence.leafAEAX >> 24
      let instructionsAvailable = eventVectorLength > 1 && evidence.leafAEBX & (1 << 1) == 0
      guard version >= 2, instructionsAvailable else { return nil }

      let fixedCount = evidence.leafAEDX & 0x1f
      let fixedWidth = (evidence.leafAEDX >> 5) & 0xff
      let fixedBitmapAvailable = version >= 5 && evidence.leafAECX & 1 != 0
      let fixedAvailable = fixedCount > 0 || fixedBitmapAvailable
      if fixedAvailable, fixedWidth >= 32, fixedWidth <= 64,
        reservedSlots & (UInt64(1) << 32) == 0
      {
        kind = .intelFixedInstructions
        width = UInt8(fixedWidth)
        amdGlobalRegisters = false
        return
      }

      guard generalCount > 0, generalWidth >= 32, generalWidth <= 64 else { return nil }
      var candidate = UInt8(generalCount)
      var selected: UInt8?
      while candidate != 0 {
        candidate -= 1
        if reservedSlots & (UInt64(1) << candidate) == 0 {
          selected = candidate
          break
        }
      }
      guard let selected else { return nil }
      kind = .intelGeneral(index: selected)
      width = UInt8(generalWidth)
      amdGlobalRegisters = false
    case .amd:
      let global = evidence.performanceMonitorV2EAX & 1 != 0
      let extended = evidence.extendedFeaturesECX & (1 << 23) != 0
      // Outside a hypervisor AMD's four legacy core counters are architectural.
      // Under one, only counters CPUID explicitly names are machine evidence.
      guard global || extended || !evidence.hypervisor else { return nil }
      var count: UInt32 = extended ? 6 : 4
      if global {
        let reported = evidence.performanceMonitorV2EBX & 0xf
        if reported != 0 { count = min(reported, extended ? 6 : 4) }
      }
      count = min(count, 32)
      guard count > 0 else { return nil }
      var candidate = UInt8(count)
      var selected: UInt8?
      while candidate != 0 {
        candidate -= 1
        if reservedSlots & (UInt64(1) << candidate) == 0 {
          selected = candidate
          break
        }
      }
      guard let selected else { return nil }
      kind = .amdGeneral(index: selected, extended: extended)
      width = 48
      amdGlobalRegisters = global
    }
  }

  /// The counter composition's slot number.
  @_semantics("tarwin.context.any")
  public var slot: UInt8 {
    switch kind {
    case .intelFixedInstructions: return 32
    case .intelGeneral(let index), .amdGeneral(let index, _): return index
    }
  }

  @_semantics("tarwin.context.any")
  public var bit: UInt64 { UInt64(1) << slot }

  /// Mask of the implemented counter bits.
  @_semantics("tarwin.context.any")
  public var mask: UInt64 {
    width >= 64 ? .max : (UInt64(1) << UInt64(width)) - 1
  }

  /// The bit this counter owns in its global control/status register.
  @_semantics("tarwin.context.any")
  var globalBit: UInt64 {
    switch kind {
    case .intelFixedInstructions: return UInt64(1) << 32
    case .intelGeneral(let index), .amdGeneral(let index, _): return UInt64(1) << index
    }
  }

  @_semantics("tarwin.context.any")
  var counterMSR: UInt32 {
    switch kind {
    case .intelFixedInstructions:
      return X64InstructionMeterMSR.intelFixedCounter0
    case .intelGeneral(let index):
      return X64InstructionMeterMSR.intelCounter0 + UInt32(index)
    case .amdGeneral(let index, let extended):
      return extended
        ? X64InstructionMeterMSR.amdExtendedCounter0 + 2 * UInt32(index)
        : X64InstructionMeterMSR.amdLegacyCounter0 + UInt32(index)
    }
  }

  /// Nil for Intel fixed counter 0, whose event is architectural and whose
  /// control lives in IA32_FIXED_CTR_CTRL instead.
  @_semantics("tarwin.context.any")
  var eventSelectMSR: UInt32? {
    switch kind {
    case .intelFixedInstructions:
      return nil
    case .intelGeneral(let index):
      return X64InstructionMeterMSR.intelEventSelect0 + UInt32(index)
    case .amdGeneral(let index, let extended):
      return extended
        ? X64InstructionMeterMSR.amdExtendedEventSelect0 + 2 * UInt32(index)
        : X64InstructionMeterMSR.amdLegacyEventSelect0 + UInt32(index)
    }
  }
}

/// The per-CPU retired-instruction meter. `total` is the widened count
/// since `arm`; `lastRaw` is the counter's last reading. Both are CPU-local
/// state: the owner must not migrate a use of this value between CPUs.
public struct X64InstructionMeter: Equatable, Sendable {
  public let counter: X64InstructionMeterCounter
  public private(set) var lastRaw: UInt64 = 0
  public private(set) var total: UInt64 = 0

  @_semantics("tarwin.context.any")
  public init(counter: X64InstructionMeterCounter) {
    self.counter = counter
  }

  /// The architectural forward distance between two counter readings. One
  /// wrap is exact. The enforcement contract keeps two readings of one hit
  /// far inside half the counter width, so the wrap cannot be ambiguous
  /// there; long-running absolute use still accumulates one exact wrapping
  /// difference at a time.
  @_semantics("tarwin.context.any")
  public static func advance(before: UInt64, after: UInt64, width: UInt8) -> UInt64 {
    let mask = width >= 64 ? UInt64.max : (UInt64(1) << UInt64(width)) - 1
    return (after &- before) & mask
  }

  @_semantics("tarwin.context.any")
  private static func disable<R: X64PerformanceRegisters>(
    _ counter: X64InstructionMeterCounter, registers: inout R
  ) {
    switch counter.kind {
    case .intelFixedInstructions:
      let global = registers.readMSR(X64InstructionMeterMSR.intelGlobalControl)
      registers.writeMSR(
        X64InstructionMeterMSR.intelGlobalControl, global & ~counter.globalBit)
      let control = registers.readMSR(X64InstructionMeterMSR.intelFixedControl)
      registers.writeMSR(X64InstructionMeterMSR.intelFixedControl, control & ~UInt64(0xf))
      registers.writeMSR(
        X64InstructionMeterMSR.intelGlobalStatusReset, counter.globalBit)
    case .intelGeneral:
      let global = registers.readMSR(X64InstructionMeterMSR.intelGlobalControl)
      registers.writeMSR(
        X64InstructionMeterMSR.intelGlobalControl, global & ~counter.globalBit)
      if let select = counter.eventSelectMSR { registers.writeMSR(select, 0) }
      registers.writeMSR(
        X64InstructionMeterMSR.intelGlobalStatusReset, counter.globalBit)
    case .amdGeneral:
      if let select = counter.eventSelectMSR { registers.writeMSR(select, 0) }
      if counter.amdGlobalRegisters {
        let global = registers.readMSR(X64InstructionMeterMSR.amdGlobalControl)
        registers.writeMSR(
          X64InstructionMeterMSR.amdGlobalControl, global & ~counter.globalBit)
        registers.writeMSR(
          X64InstructionMeterMSR.amdGlobalStatusClear, counter.globalBit)
      }
    }
  }

  /// Discover and configure the calling CPU's meter counter without
  /// starting it. Nil means this CPU has no unreserved architected
  /// instruction counter whose ownership-significant writes can be proved.
  /// Programmable counters are left disabled with kernel-only retired-
  /// instruction event selection. The Intel fixed counter's ring-0 field is
  /// programmed and proved while its global enable remains clear, because
  /// that fixed-control field is also the architectural counting enable.
  @_semantics("tarwin.context.any")
  public static func configure<R: X64PerformanceRegisters>(
    evidence: X64InstructionMeterEvidence, reservedSlots: UInt64, registers: inout R
  ) -> X64InstructionMeter? {
    guard let counter = X64InstructionMeterCounter(
      evidence: evidence, reservedSlots: reservedSlots)
    else { return nil }
    disable(counter, registers: &registers)
    switch counter.kind {
    case .intelFixedInstructions:
      let fixed = registers.readMSR(X64InstructionMeterMSR.intelFixedControl)
      registers.writeMSR(
        X64InstructionMeterMSR.intelFixedControl, fixed & ~UInt64(0xf) | 1)
      guard registers.readMSR(X64InstructionMeterMSR.intelFixedControl) & 0xf == 1,
        registers.readMSR(X64InstructionMeterMSR.intelGlobalControl) & counter.globalBit == 0
      else {
        disable(counter, registers: &registers)
        return nil
      }
    case .intelGeneral, .amdGeneral:
      guard let select = counter.eventSelectMSR else { return nil }
      registers.writeMSR(select, X64InstructionMeterEvent.configuredControl)
      guard registers.readMSR(select) == X64InstructionMeterEvent.configuredControl
      else {
        disable(counter, registers: &registers)
        return nil
      }
    }
    return X64InstructionMeter(counter: counter)
  }

  /// Start the meter from zero on the calling CPU. Every ownership-
  /// significant write is read back; a write that did not take leaves the
  /// counter and its interrupt disabled and answers false.
  @_semantics("tarwin.context.any")
  public mutating func arm<R: X64PerformanceRegisters>(_ registers: inout R) -> Bool {
    Self.disable(counter, registers: &registers)
    registers.writeMSR(counter.counterMSR, 0)
    guard registers.readMSR(counter.counterMSR) & counter.mask == 0 else {
      Self.disable(counter, registers: &registers)
      return false
    }

    var armed = false
    switch counter.kind {
    case .intelFixedInstructions:
      // Fixed counter 0 is architecturally instructions-retired. Field bits
      // 0...3 are OS, USR, AnyThread and PMI; only OS is set.
      let fixed = registers.readMSR(X64InstructionMeterMSR.intelFixedControl)
      registers.writeMSR(
        X64InstructionMeterMSR.intelFixedControl, fixed & ~UInt64(0xf) | 1)
      let global = registers.readMSR(X64InstructionMeterMSR.intelGlobalControl)
      registers.writeMSR(
        X64InstructionMeterMSR.intelGlobalControl, global | counter.globalBit)
      armed =
        registers.readMSR(X64InstructionMeterMSR.intelFixedControl) & 0xf == 1
        && registers.readMSR(X64InstructionMeterMSR.intelGlobalControl) & counter.globalBit != 0
    case .intelGeneral:
      guard let select = counter.eventSelectMSR else { return false }
      registers.writeMSR(select, X64InstructionMeterEvent.armedControl)
      let global = registers.readMSR(X64InstructionMeterMSR.intelGlobalControl)
      registers.writeMSR(
        X64InstructionMeterMSR.intelGlobalControl, global | counter.globalBit)
      armed =
        registers.readMSR(select) == X64InstructionMeterEvent.armedControl
        && registers.readMSR(X64InstructionMeterMSR.intelGlobalControl) & counter.globalBit != 0
    case .amdGeneral:
      guard let select = counter.eventSelectMSR else { return false }
      registers.writeMSR(select, X64InstructionMeterEvent.armedControl)
      armed = registers.readMSR(select) == X64InstructionMeterEvent.armedControl
      if armed, counter.amdGlobalRegisters {
        let global = registers.readMSR(X64InstructionMeterMSR.amdGlobalControl)
        registers.writeMSR(
          X64InstructionMeterMSR.amdGlobalControl, global | counter.globalBit)
        armed =
          registers.readMSR(X64InstructionMeterMSR.amdGlobalControl) & counter.globalBit != 0
      }
    }

    guard armed else {
      Self.disable(counter, registers: &registers)
      return false
    }
    lastRaw = 0
    total = 0
    return true
  }

  /// Read and widen the calling CPU's meter. Nil means the meter's exact
  /// ownership evidence is absent: the counter is disabled, its interrupt
  /// was enabled or its event programming no longer matches. Nothing then
  /// advances `total`, so a failed read cannot be mistaken for a zero-cost
  /// hit.
  @_semantics("tarwin.context.any")
  public mutating func read<R: X64PerformanceRegisters>(_ registers: inout R) -> UInt64? {
    switch counter.kind {
    case .intelFixedInstructions:
      guard registers.readMSR(X64InstructionMeterMSR.intelFixedControl) & 0xf == 1,
        registers.readMSR(X64InstructionMeterMSR.intelGlobalControl) & counter.globalBit != 0
      else { return nil }
    case .intelGeneral:
      guard let select = counter.eventSelectMSR,
        registers.readMSR(select) == X64InstructionMeterEvent.armedControl,
        registers.readMSR(X64InstructionMeterMSR.intelGlobalControl) & counter.globalBit != 0
      else { return nil }
    case .amdGeneral:
      guard let select = counter.eventSelectMSR,
        registers.readMSR(select) == X64InstructionMeterEvent.armedControl
      else { return nil }
      if counter.amdGlobalRegisters,
        registers.readMSR(X64InstructionMeterMSR.amdGlobalControl) & counter.globalBit == 0
      { return nil }
    }
    let raw = registers.readMSR(counter.counterMSR) & counter.mask
    total &+= Self.advance(before: lastRaw, after: raw, width: counter.width)
    lastRaw = raw
    return total
  }
}

#if arch(x86_64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
  /// Read the executing CPU's performance-monitoring CPUID evidence. The
  /// read is a sequence of independent architectural leaf queries; boot
  /// composition serializes processor admission, so no leaf can appear or
  /// vanish while it runs. Missing optional leaves decode as zero rows,
  /// never as invented counters. Nil means even the vendor or basic leaf-one
  /// evidence needed to interpret those rows is absent.
  // Invariant: `row` is one local four-word InlineArray alive for the whole
  // closure; every x64ReadCPUID call writes exactly those four aligned words,
  // values are copied before the row is reused, and no pointer escapes.
  @_semantics("tarwin.context.any")
  public func x64ReadInstructionMeterEvidence() -> X64InstructionMeterEvidence? {
    var row = InlineArray<4, UInt32>(repeating: 0)
    return withUnsafeMutableBytes(of: &row) { rawBytes in
      let words = unsafe rawBytes.bindMemory(to: UInt32.self)
      guard unsafe x64ReadCPUID(leaf: 0, subleaf: 0, into: words) else { return nil }
      let maximumLeaf = unsafe words[0]
      let vendorEBX = unsafe words[1]
      let vendorECX = unsafe words[2]
      let vendorEDX = unsafe words[3]
      let vendor: X64MachineCheckVendor
      switch (vendorEBX, vendorEDX, vendorECX) {
      case (0x756e_6547, 0x4965_6e69, 0x6c65_746e): vendor = .intel
      case (0x6874_7541, 0x6974_6e65, 0x444d_4163): vendor = .amd
      default: return nil
      }
      guard maximumLeaf >= 1 else { return nil }

      guard unsafe x64ReadCPUID(leaf: 1, subleaf: 0, into: words) else { return nil }
      let hypervisor = unsafe words[2] & (UInt32(1) << 31) != 0

      var leafAEAX: UInt32 = 0
      var leafAEBX: UInt32 = 0
      var leafAECX: UInt32 = 0
      var leafAEDX: UInt32 = 0
      if maximumLeaf >= 0xa {
        guard unsafe x64ReadCPUID(leaf: 0xa, subleaf: 0, into: words) else { return nil }
        leafAEAX = unsafe words[0]
        leafAEBX = unsafe words[1]
        leafAECX = unsafe words[2]
        leafAEDX = unsafe words[3]
      }

      guard unsafe x64ReadCPUID(leaf: 0x8000_0000, subleaf: 0, into: words) else { return nil }
      let maximumExtendedLeaf = unsafe words[0]
      var extendedFeaturesECX: UInt32 = 0
      var performanceMonitorV2EAX: UInt32 = 0
      var performanceMonitorV2EBX: UInt32 = 0
      if maximumExtendedLeaf >= 0x8000_0001 {
        guard unsafe x64ReadCPUID(leaf: 0x8000_0001, subleaf: 0, into: words) else { return nil }
        extendedFeaturesECX = unsafe words[2]
      }
      if maximumExtendedLeaf >= 0x8000_0022 {
        guard unsafe x64ReadCPUID(leaf: 0x8000_0022, subleaf: 0, into: words) else { return nil }
        performanceMonitorV2EAX = unsafe words[0]
        performanceMonitorV2EBX = unsafe words[1]
      }

      return X64InstructionMeterEvidence(
        vendor: vendor,
        leafAEAX: leafAEAX, leafAEBX: leafAEBX, leafAECX: leafAECX, leafAEDX: leafAEDX,
        hypervisor: hypervisor, extendedFeaturesECX: extendedFeaturesECX,
        performanceMonitorV2EAX: performanceMonitorV2EAX,
        performanceMonitorV2EBX: performanceMonitorV2EBX)
    }
  }
#endif
