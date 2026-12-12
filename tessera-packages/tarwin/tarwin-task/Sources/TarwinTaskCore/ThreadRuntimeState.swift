public enum ExtendedVectorUnit: UInt8, Equatable, Sendable {
  case sve, sme, amx
}

/// Machine evidence of the optional extended units user code may enable on
/// the CPUs available to this process. The bits are architectural capability
/// facts supplied by the processor/placement owner, not preferences and not
/// derived merely from the ISA: SVE and SME are optional on aarch64, AMX is
/// optional on x64, and rv64 has none of these three lazy units.
public struct ExtendedVectorUnits: OptionSet, Equatable, Sendable {
  public let rawValue: UInt8
  public init(rawValue: UInt8) { self.rawValue = rawValue }

  public static let sve = Self(rawValue: 1 << 0)
  public static let sme = Self(rawValue: 1 << 1)
  public static let amx = Self(rawValue: 1 << 2)

  /// Every unit the ISA can architecturally implement. This is only an upper
  /// bound for tests and machine construction; production evidence must be
  /// the intersection with the CPUs on which the process may run.
  public static func architecturallyPossible(for isa: TaskISA) -> Self {
    switch isa {
    case .aarch64: return [.sve, .sme]
    case .x64: return [.amx]
    case .rv64: return []
    }
  }
}

public enum ExtendedFirstUse: Equatable, Sendable {
  case trapOnceAndEnable
  /// x64 AMX first use is an XFD trap; the handler enables the unit once and
  /// then records it in this thread's lazy save mask.
  case trapOnceAndEnableXFD
  case alreadyEnabled
  case unsupported
}

public struct ThreadStateSaveMask: Equatable, Sendable {
  public let baseFloatingPointAndVector: Bool
  public let sve: Bool
  public let sme: Bool
  public let amx: Bool

  public init(baseFloatingPointAndVector: Bool, sve: Bool, sme: Bool, amx: Bool) {
    self.baseFloatingPointAndVector = baseFloatingPointAndVector
    self.sve = sve
    self.sme = sme
    self.amx = amx
  }
}

/// Lazy extended-unit ownership for one thread. Ordinary floating-point and
/// vector state is not optional: every context switch saves it eagerly.
/// SVE, SME and AMX exist in the switch frame only after first use enabled
/// the unit; the first use itself is a trap, and on x64 the trap is XFD.
public struct ThreadRuntimeState: Equatable, Sendable {
  public let isa: TaskISA
  /// Current architectural thread-pointer value. It starts as the creation
  /// contract's TCB and may be replaced only through the execution registry,
  /// which owns the live-thread, geometry and memory-owner proofs.
  public private(set) var tcb: UInt64
  /// Whether the runtime owner replaced the creation-time thread pointer.
  /// Restore composition still proves initial creation/runtime agreement when
  /// this is false; after replacement the current value is authoritative.
  public private(set) var threadPointerWasReplaced = false
  /// Machine evidence supplied at construction. Every thread of one process
  /// must carry the same mask; `ProcessExecutionLifecycle` treats divergence
  /// as inconsistent machine state rather than letting per-thread lazy state
  /// enable different CPU capabilities.
  public let availableUnits: ExtendedVectorUnits
  private var sveEnabled = false
  private var smeEnabled = false
  private var amxEnabled = false

  /// Construct runtime state with explicit machine evidence. Evidence naming
  /// a unit impossible for the ISA, or an unknown bit, is malformed machine
  /// input and fails closed; absent evidence disables the unit, so first use
  /// cannot enable state the target CPUs cannot save or execute.
  public init?(isa: TaskISA, tcb: UInt64, availableUnits: ExtendedVectorUnits) {
    guard tcb != 0, tcb % 64 == 0 else { return nil }
    let architecturallyPossible: ExtendedVectorUnits
    switch isa {
    case .aarch64: architecturallyPossible = [.sve, .sme]
    case .x64: architecturallyPossible = [.amx]
    case .rv64: architecturallyPossible = []
    }
    guard availableUnits.isSubset(of: architecturallyPossible) else { return nil }
    self.isa = isa
    self.tcb = tcb
    self.availableUnits = availableUnits
  }

  /// Install the already validated replacement thread pointer. Validation is
  /// deliberately not repeated here: the replacement is valid only for one
  /// exact generation, outside that thread's stack and guard, and with memory
  /// ownership proved by the registry's caller.
  mutating func installReplacedThreadPointer(_ newValue: UInt64) {
    if newValue != tcb { threadPointerWasReplaced = true }
    tcb = newValue
  }

  private func supports(_ unit: ExtendedVectorUnit) -> Bool {
    switch unit {
    case .sve: availableUnits.contains(.sve)
    case .sme: availableUnits.contains(.sme)
    case .amx: availableUnits.contains(.amx)
    }
  }

  private func enabled(_ unit: ExtendedVectorUnit) -> Bool {
    switch unit {
    case .sve: sveEnabled
    case .sme: smeEnabled
    case .amx: amxEnabled
    }
  }

  /// Whether this exact runtime generation has already used `unit`. This is
  /// the non-mutating ownership truth a first-use trap boundary compares
  /// with the scheduler's switch mask before hardware state is changed.
  public func uses(_ unit: ExtendedVectorUnit) -> Bool {
    enabled(unit)
  }

  public mutating func firstUse(_ unit: ExtendedVectorUnit) -> ExtendedFirstUse {
    guard supports(unit) else { return .unsupported }
    if enabled(unit) { return .alreadyEnabled }
    switch unit {
    case .sve: sveEnabled = true
    case .sme: smeEnabled = true
    case .amx: amxEnabled = true
    }
    return isa == .x64 && unit == .amx ? .trapOnceAndEnableXFD : .trapOnceAndEnable
  }

  /// The architecture must copy the exact mask returned here at every switch.
  /// Enabling an extended unit does not make base FP/vector state lazy.
  public func saveMaskForSwitch() -> ThreadStateSaveMask {
    ThreadStateSaveMask(
      baseFloatingPointAndVector: true,
      sve: sveEnabled,
      sme: smeEnabled,
      amx: amxEnabled)
  }

  /// The TCB value is part of the per-thread register state. A context
  /// switch to this thread restores exactly this value to the thread-pointer
  /// register; it is never inherited from another thread.
  public func threadPointerValue() -> UInt64 { tcb }
}
