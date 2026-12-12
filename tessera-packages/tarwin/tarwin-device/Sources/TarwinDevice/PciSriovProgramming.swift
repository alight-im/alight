// Serialized PCIe SR-IOV register programming (DeviceKit.md section 10.1).
// Enumeration owns discovery and DeviceKit policy owns whether a VF count may
// be exposed; this machine owns the configuration-space transition itself.
// It does not scan buses, assign VF BAR apertures, publish registry nodes or
// share a physical function with virtual-function drivers: those are the PCI
// family's serialized composition steps around this exact register sequence.
//
// The machine never adopts firmware-enabled VF state. VF Enable and VF
// Memory Space Enable are cleared and the architectural disable interval is
// consumed before NumVFs is programmed. Enablement then writes the selected
// system page size while the feature is off, writes NumVFs, rereads First VF
// Offset and VF Stride because PCIe permits both to depend on NumVFs and the
// ARI hierarchy control, lets the composition validate that exact geometry,
// sets VF Enable and VF Memory Space Enable in one control write, and makes
// the 100 ms no-configuration-access interval part of the operation rather
// than leaving it as a caller habit.
//
// Nothing here allocates or sleeps. The caller serializes configuration
// access with hotplug and function reset, and supplies the monotonic clock.

/// Mediated configuration access and clock for one physical function.
/// Accesses are little endian, naturally aligned and synchronous. Nil/false
/// means the configuration transaction did not complete. The caller's
/// mediation owns hotplug exclusion; this machine treats a non-completing
/// transaction as hardware failure rather than guessing whether a register
/// changed.
public protocol PciSriovConfigAccess: ~Copyable {
  /// Monotonic nanoseconds.
  func now() -> UInt64
  mutating func read16(_ offset: UInt32) -> UInt16?
  mutating func write16(_ offset: UInt32, _ value: UInt16) -> Bool
  mutating func read32(_ offset: UInt32) -> UInt32?
  mutating func write32(_ offset: UInt32, _ value: UInt32) -> Bool
}

/// NumVFs-dependent requester geometry reread after NumVFs is programmed
/// and before VF Enable changes. These fields are not immutable capability
/// facts: they are the exact live sample the PCI family must validate.
public struct PciSriovRereadGeometry: Equatable, Sendable {
  public let firstVFOffset: UInt16
  public let vfStride: UInt16

  public init(firstVFOffset: UInt16, vfStride: UInt16) {
    self.firstVFOffset = firstVFOffset
    self.vfStride = vfStride
  }
}

/// One serialized SR-IOV register machine for one physical function.
///
/// `count` and `systemPageSize` are the exact values selected by the
/// DeviceKit policy after resource, requester and bus-window validation.
/// They are revalidated against immutable capability facts here so a caller
/// cannot connect a policy answer for one function to the register machine
/// of another. The machine deliberately does not know BAR apertures or bus
/// windows: writing registers cannot repair an invalid policy answer, and
/// valid register sequencing cannot substitute for it.
public struct PciSriovFeatureProgrammer<Access: PciSriovConfigAccess & ~Copyable>: ~Copyable {
  /// PCIe SR-IOV: software does not access VF configuration for 100 ms
  /// after VF Enable is set.
  public static var enableNanoseconds: UInt64 { 100_000_000 }
  /// PCIe SR-IOV teardown gives a function one second after VF Enable is
  /// cleared before NumVFs is rewritten or enablement begins again.
  public static var disableNanoseconds: UInt64 { 1_000_000_000 }

  private enum EnablePhase: Equatable {
    case fenceControl
    case awaitFence(until: UInt64)
    case programPageSize
    case programNumVfs
    case validateGeometry
    case enableVfs
    case awaitEnable(until: UInt64)
    case verifyEnabled
  }

  private enum DisablePhase: Equatable {
    case clearControl
    case awaitControl(until: UInt64)
    case clearNumVfs
  }

  private enum Operation: Equatable {
    case enable(EnablePhase)
    case disable(DisablePhase)
  }

  private enum StepResult: Equatable {
    case advance
    case wait
    case fault
  }

  private static var vfEnable: UInt16 { 0x0001 }
  private static var vfMemorySpaceEnable: UInt16 { 0x0008 }
  private static var controlValidMask: UInt16 { 0x001f }
  private static var statusValidMask: UInt16 { 0x0001 }

  public var access: Access
  public let facts: PciSriovConfigurationFacts
  public let count: UInt16
  public let systemPageSize: UInt32
  private let capability: PciSriovCapabilityFacts
  private var operation: Operation?
  /// The exact NumVFs-dependent geometry validated during the current or
  /// last completed enable operation. Nil before NumVFs has been written;
  /// the composition uses it for bus scanning rather than rereading after
  /// VF Memory Space Enable has made the functions visible.
  public private(set) var rereadGeometry: PciSriovRereadGeometry?

  public init?(
    access: consuming Access, facts: PciSriovConfigurationFacts,
    count: UInt16, systemPageSize: UInt32
  ) {
    guard let capability = facts.capability,
      count != 0, count <= capability.totalVFs,
      capability.migrationCapable || count <= capability.initialVFs,
      systemPageSize != 0,
      systemPageSize & (systemPageSize - 1) == 0,
      systemPageSize & ~capability.supportedPageSizes == 0,
      // The fixed capability block occupies the sixteen dwords after its
      // header. These are the architected widths this implementation
      // programs.
      capability.offset <= 0xfc0
    else { return nil }
    self.access = access
    self.facts = facts
    self.count = count
    self.systemPageSize = systemPageSize
    self.capability = capability
  }

  /// Whether one serialized operation has not reached completion. The
  /// opposite operation is busy while this is true; retrying the same
  /// operation continues exactly where the uncertain answer left it.
  public var inProgress: Bool { operation != nil }

  private var controlOffset: UInt32 { capability.offset + 8 }
  private var statusOffset: UInt32 { capability.offset + 10 }
  private var numVfsOffset: UInt32 { capability.offset + 0x10 }
  private var geometryOffset: UInt32 { capability.offset + 0x14 }
  private var systemPageSizeOffset: UInt32 { capability.offset + 0x20 }

  /// Read Control and Status with the same malformed-evidence rules as
  /// trusted enumeration. Reserved bits are never masked into acceptance.
  /// Migration controls are meaningful only on a migration-capable function;
  /// hardware presenting them on a non-migration function contradicts its
  /// immutable capability and is fault evidence.
  private mutating func readControlStatus() -> (control: UInt16, status: UInt16)? {
    guard let control = access.read16(controlOffset),
      let status = access.read16(statusOffset),
      control & ~Self.controlValidMask == 0,
      status & ~Self.statusValidMask == 0
    else { return nil }
    if !capability.migrationCapable {
      guard control & 0x0006 == 0, status == 0 else { return nil }
    }
    return (control, status)
  }

  /// Write Control and require every architected control bit on readback.
  /// PCI configuration writes are synchronous: when their completion
  /// succeeds, a different value is hardware evidence rather than a reason
  /// to guess at side effects.
  private mutating func writeControl(_ value: UInt16) -> Bool {
    guard access.write16(controlOffset, value),
      let state = readControlStatus(),
      state.control == value
    else { return false }
    return true
  }

  private enum FenceResult: Equatable {
    case alreadyClear
    case cleared
    case fault
  }

  /// Disable VF decode and memory-space decode in one control write. The
  /// other control bits belong to ARI hierarchy and migration composition,
  /// not to this transition, and are preserved exactly. The caller must know
  /// whether a bit was actually cleared: only that transition starts the
  /// architectural disable interval.
  private mutating func fenceVfControl() -> FenceResult {
    guard let state = readControlStatus() else { return .fault }
    let enabled = Self.vfEnable | Self.vfMemorySpaceEnable
    guard state.control & enabled != 0 else { return .alreadyClear }
    return writeControl(state.control & ~enabled) ? .cleared : .fault
  }

  private mutating func controlVfsDisabled() -> Bool {
    guard let state = readControlStatus() else { return false }
    return state.control & (Self.vfEnable | Self.vfMemorySpaceEnable) == 0
  }

  /// Write NumVFs while VF Enable is clear and require exact readback. A
  /// direct half-word write leaves the Function Dependency Link half of the
  /// dword untouched.
  private mutating func writeNumVfs(_ value: UInt16) -> StepResult {
    guard controlVfsDisabled() else { return .fault }
    guard access.write16(numVfsOffset, value),
      access.read16(numVfsOffset) == value
    else { return .fault }
    return .advance
  }

  private mutating func programSystemPageSize() -> StepResult {
    guard controlVfsDisabled() else { return .fault }
    guard let existing = access.read32(systemPageSizeOffset) else { return .fault }
    guard existing != systemPageSize else { return .advance }
    guard access.write32(systemPageSizeOffset, systemPageSize),
      access.read32(systemPageSizeOffset) == systemPageSize
    else { return .fault }
    return .advance
  }

  private mutating func readRereadGeometry() -> PciSriovRereadGeometry? {
    guard let word = access.read32(geometryOffset) else { return nil }
    return PciSriovRereadGeometry(
      firstVFOffset: UInt16(truncatingIfNeeded: word),
      vfStride: UInt16(truncatingIfNeeded: word >> 16))
  }

  /// Set VF Enable and VF Memory Space Enable in one Control write. PCIe
  /// permits the memory bit to be meaningful only with VF Enable, so they
  /// are never exposed as independent transitions.
  private mutating func enableVfControl() -> StepResult {
    guard let state = readControlStatus() else { return .fault }
    let bits = Self.vfEnable | Self.vfMemorySpaceEnable
    guard (state.control & bits) == 0 else { return .fault }
    return writeControl(state.control | bits) ? .advance : .fault
  }

  /// Continue the serialized enable operation. `validateGeometry` is the
  /// PCI family's complete policy check of the exact First VF Offset and VF
  /// Stride reread after NumVFs — including requester distinctness, bus
  /// window and VF BAR capacity. It must answer only from that sample, never
  /// from enumeration's earlier geometry. A false answer unwinds NumVFs to
  /// zero while VF Enable is still clear and reports `.unsupported`; no VF
  /// was made visible.
  public mutating func enable(
    validateGeometry: (PciSriovRereadGeometry) -> Bool
  ) -> DeviceControlCompletion {
    if case .disable = operation { return .busy }
    if operation == nil { operation = .enable(.fenceControl) }

    var budget = 16
    while budget > 0 {
      budget -= 1
      guard case .enable(let phase) = operation else { return .fault }
      let result: StepResult
      let next: EnablePhase?
      switch phase {
      case .fenceControl:
        switch fenceVfControl() {
        case .alreadyClear:
          result = .advance
          next = .programPageSize
        case .cleared:
          operation = .enable(
            .awaitFence(until: access.now() &+ Self.disableNanoseconds))
          return .uncertain
        case .fault:
          return .fault
        }
      case .awaitFence(let until):
        if access.now() < until {
          result = .wait
          next = nil
        } else if controlVfsDisabled() {
          result = .advance
          next = .programPageSize
        } else {
          result = .fault
          next = nil
        }
      case .programPageSize:
        result = programSystemPageSize()
        next = .programNumVfs
      case .programNumVfs:
        result = writeNumVfs(count)
        next = .validateGeometry
      case .validateGeometry:
        guard let geometry = readRereadGeometry() else { return .fault }
        guard validateGeometry(geometry) else {
          // The feature is still off, so restoring NumVFs is one immediate
          // mediated write. If even that write cannot complete the function
          // is fault evidence; otherwise the refusal is exact and no VF was
          // ever visible.
          guard writeNumVfs(0) == .advance else { return .fault }
          operation = nil
          return .unsupported
        }
        rereadGeometry = geometry
        result = .advance
        next = .enableVfs
      case .enableVfs:
        result = enableVfControl()
        if result == .advance {
          operation = .enable(.awaitEnable(until: access.now() &+ Self.enableNanoseconds))
          return .uncertain
        }
        next = nil
      case .awaitEnable(let until):
        if access.now() < until {
          result = .wait
          next = nil
        } else {
          result = .advance
          next = .verifyEnabled
        }
      case .verifyEnabled:
        guard let state = readControlStatus(),
          (state.control & (Self.vfEnable | Self.vfMemorySpaceEnable))
            == (Self.vfEnable | Self.vfMemorySpaceEnable)
        else { return .fault }
        operation = nil
        return .complete
      }

      switch result {
      case .fault:
        return .fault
      case .wait:
        operation = .enable(phase)
        return .uncertain
      case .advance:
        guard let next else { return .fault }
        operation = .enable(next)
      }
    }
    return .uncertain
  }

  /// Continue the serialized disable operation. VF Memory Space Enable and
  /// VF Enable are cleared in one write, the architectural one-second
  /// disable interval is consumed, and NumVFs is then restored to zero. The
  /// selected system page size is retained: while VF Enable is clear it
  /// decodes nothing, and the next enable operation validates and rewrites
  /// its exact selection before use. The PCI family must already have
  /// removed every VF driver and node before invoking this register step;
  /// register teardown cannot make a live client disappear.
  public mutating func disable() -> DeviceControlCompletion {
    if case .enable = operation { return .busy }
    if operation == nil { operation = .disable(.clearControl) }

    var budget = 8
    while budget > 0 {
      budget -= 1
      guard case .disable(let phase) = operation else { return .fault }
      switch phase {
      case .clearControl:
        guard let before = readControlStatus() else { return .fault }
        let bits = Self.vfEnable | Self.vfMemorySpaceEnable
        if (before.control & bits) == 0 {
          operation = .disable(.clearNumVfs)
          continue
        }
        guard writeControl(before.control & ~bits) else { return .fault }
        operation = .disable(
          .awaitControl(until: access.now() &+ Self.disableNanoseconds))
        return .uncertain
      case .awaitControl(let until):
        guard access.now() >= until else { return .uncertain }
        guard controlVfsDisabled() else { return .fault }
        operation = .disable(.clearNumVfs)
      case .clearNumVfs:
        guard let existing = access.read16(numVfsOffset) else { return .fault }
        if existing != 0 {
          guard writeNumVfs(0) == .advance else { return .fault }
        }
        operation = nil
        rereadGeometry = nil
        return .complete
      }
    }
    return .uncertain
  }
}
