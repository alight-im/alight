// Serialized PCIe L1 PM Substates register programming (DeviceKit.md
// section 10.1). Enumeration owns discovery and the PCI-family power policy
// owns whether a feature may be used; this machine owns the architected
// child/parent ordering of the configuration transition itself.
//
// Firmware-enabled state is never adopted. Every enable operation first
// clears all four substate enable bits at the downstream port and then at
// the upstream port. L1.2 timing is written while both L1.2 enables are
// clear, and enable bits are set upstream first and downstream second.
// Teardown uses the reverse enable ownership: downstream first, upstream
// second. Nothing here allocates, sleeps, changes L0s/L1 ASPM state or
// decides device-class power policy; those are serialized composition
// obligations around this exact register sequence.

/// One topological end of the PCIe link whose two L1 PM Substates
/// capabilities are being programmed. Upstream means the parent port closer
/// to the root complex; downstream means the child function or port below
/// it. These are topology positions used by the architecture's link
/// ordering rules, not the capitalized PCI Express port-type names.
public enum PciL1SubstateLinkPort: UInt8, Equatable, Sendable {
  case upstream = 0
  case downstream = 1
}

/// Mediated configuration access for both ends of one link. Accesses are
/// little endian, naturally aligned and synchronous. Nil/false means the
/// configuration transaction did not complete. The caller's mediation owns
/// hotplug exclusion and serializes both configuration spaces as one link
/// operation; this machine treats a non-completing transaction as hardware
/// failure rather than guessing whether a register changed.
public protocol PciL1SubstateLinkConfigAccess: ~Copyable {
  mutating func read32(port: PciL1SubstateLinkPort, offset: UInt32) -> UInt32?
  mutating func write32(port: PciL1SubstateLinkPort, offset: UInt32, value: UInt32) -> Bool
}

/// The exact enable and timing register content selected by PCI-family
/// power policy for one link. `enableMask` uses the Control 1 bit positions:
/// bit 0 PCI-PM L1.2, bit 1 PCI-PM L1.1, bit 2 ASPM L1.2 and bit 3 ASPM
/// L1.1. Timing is mandatory when either L1.2 bit is selected and is not
/// representable for an L1.1-only program.
public struct PciL1SubstateRegisterProgram: Equatable, Sendable {
  /// Control 1 bits owned by this implementation. Bits 4...7 and 26...28
  /// are reserved; every other architected bit is timing or enable state.
  public static var control1ValidMask: UInt32 { 0xe3ff_ff0f }
  /// Control 1 timing bits without the four enable bits.
  public static var control1TimingMask: UInt32 { 0xe3ff_ff00 }
  /// Control 2 bits owned by this implementation. Bit 2 and bits above 7
  /// are reserved.
  public static var control2ValidMask: UInt32 { 0x0000_00fb }

  public let enableMask: UInt8
  public let control1Timing: UInt32
  public let control2: UInt32

  /// Whether either L1.2 form is enabled by this program.
  public var programsL12: Bool { enableMask & 0x5 != 0 }

  public init?(enableMask: UInt8, control1Timing: UInt32 = 0, control2: UInt32 = 0) {
    guard enableMask != 0, enableMask <= 0x0f else { return nil }
    let needsTiming = enableMask & 0x5 != 0
    if needsTiming {
      guard control1Timing & ~Self.control1TimingMask == 0,
        (control1Timing >> 29) & 0x7 <= 5,
        control2 & ~Self.control2ValidMask == 0,
        control2 & 0x3 != 0x3
      else { return nil }
    } else {
      // The link timing program exists for L1.2. Accepting timing beside an
      // L1.1-only selection would hide a policy composition mistake.
      guard control1Timing == 0, control2 == 0 else { return nil }
    }
    self.enableMask = enableMask
    self.control1Timing = control1Timing
    self.control2 = control2
  }
}

/// One serialized L1 PM Substates register machine for one PCIe link.
/// Construction revalidates that both trusted capability samples carry the
/// architecture's aggregate support bit and that every requested feature is
/// supported at both ends. Dynamic control state is nevertheless reread for
/// every operation: enumeration facts locate and qualify the registers, but
/// are never proof that firmware state remained unchanged.
public struct PciL1SubstateLinkProgrammer<Access: PciL1SubstateLinkConfigAccess & ~Copyable>: ~Copyable {
  private enum EnablePhase: Equatable {
    case fenceDownstream
    case fenceUpstream
    case programPowerOnUpstream
    case programPowerOnDownstream
    case programControl1Upstream
    case programControl1Downstream
    case enableUpstream
    case enableDownstream
  }

  private enum DisablePhase: Equatable {
    case clearDownstream
    case clearUpstream
  }

  private enum Operation: Equatable {
    case enable(EnablePhase)
    case disable(DisablePhase)
  }

  private enum StepResult: Equatable {
    case advance
    case fault
  }

  public var access: Access
  public let upstreamFacts: PciL1SubstateConfigurationFacts
  public let downstreamFacts: PciL1SubstateConfigurationFacts
  public let program: PciL1SubstateRegisterProgram
  private let upstreamOffset: UInt32
  private let downstreamOffset: UInt32
  private var operation: Operation?

  public init?(
    access: consuming Access,
    upstreamFacts: PciL1SubstateConfigurationFacts,
    downstreamFacts: PciL1SubstateConfigurationFacts,
    program: PciL1SubstateRegisterProgram
  ) {
    guard let upstream = upstreamFacts.capability,
      let downstream = downstreamFacts.capability,
      upstream.l1PmSubstatesSupported,
      downstream.l1PmSubstatesSupported,
      // The fixed capability block occupies the header plus three dwords.
      // These are the architected widths this implementation programs.
      upstream.offset <= 0xff0, downstream.offset <= 0xff0
    else { return nil }

    let commonSupport = (upstream.capabilityRegister & 0x0f)
      & (downstream.capabilityRegister & 0x0f)
    guard UInt32(program.enableMask) & ~commonSupport == 0 else { return nil }

    self.access = access
    self.upstreamFacts = upstreamFacts
    self.downstreamFacts = downstreamFacts
    self.program = program
    upstreamOffset = upstream.offset
    downstreamOffset = downstream.offset
  }

  /// Whether one serialized operation has not reached completion. The
  /// opposite operation is busy while this is true; retrying the same
  /// operation continues exactly where the faulting or interrupted answer
  /// left it.
  public var inProgress: Bool { operation != nil }

  private func control1Offset(port: PciL1SubstateLinkPort) -> UInt32 {
    (port == .upstream ? upstreamOffset : downstreamOffset) + 8
  }

  private func control2Offset(port: PciL1SubstateLinkPort) -> UInt32 {
    (port == .upstream ? upstreamOffset : downstreamOffset) + 12
  }

  /// Read Control 1 with the same malformed-evidence rules as trusted
  /// enumeration. Reserved bits and reserved LTR scale encodings are never
  /// masked into acceptance. Unsupported-but-enabled feature bits
  /// are architected writable state, so they remain exact dynamic evidence.
  private mutating func readControl1(port: PciL1SubstateLinkPort) -> UInt32? {
    guard let control = access.read32(port: port, offset: control1Offset(port: port)),
      control & ~PciL1SubstateRegisterProgram.control1ValidMask == 0,
      (control >> 29) & 0x7 <= 5
    else { return nil }
    return control
  }

  private mutating func readControl2(port: PciL1SubstateLinkPort) -> UInt32? {
    guard let control = access.read32(port: port, offset: control2Offset(port: port)),
      control & ~PciL1SubstateRegisterProgram.control2ValidMask == 0,
      control & 0x3 != 0x3
    else { return nil }
    return control
  }

  /// PCIe configuration writes are synchronous. When their completion
  /// succeeds, a different readback is hardware evidence rather than a
  /// reason to guess at side effects.
  private mutating func write32Exact(
    port: PciL1SubstateLinkPort, offset: UInt32, value: UInt32
  ) -> Bool {
    guard access.write32(port: port, offset: offset, value: value),
      access.read32(port: port, offset: offset) == value
    else { return false }
    return true
  }

  /// Clear all four substate enables while preserving any timing fields
  /// already in the dword. Unsupported-but-enabled state is fenced here too;
  /// it is exact firmware state rather than a reserved-bit malformedness.
  private mutating func fenceEnables(port: PciL1SubstateLinkPort) -> StepResult {
    guard let control = readControl1(port: port) else { return .fault }
    let cleared = control & ~UInt32(0x0f)
    guard control != cleared else { return .advance }
    return write32Exact(
      port: port, offset: control1Offset(port: port), value: cleared)
      ? .advance : .fault
  }

  private mutating func programControl2(port: PciL1SubstateLinkPort) -> StepResult {
    guard program.programsL12 else { return .advance }
    guard readControl2(port: port) != nil else { return .fault }
    let target = program.control2
    return write32Exact(port: port, offset: control2Offset(port: port), value: target)
      ? .advance : .fault
  }

  /// Control 1 timing is written as one dword with all enables clear.
  /// Common_Mode_Restore_Time is architecturally programmed in the upstream
  /// port. LTR_L1.2_THRESHOLD is programmed in both ports; the downstream
  /// dword therefore carries the exact threshold encoding with the
  /// upstream-only common-mode field clear.
  private mutating func programControl1Timing(port: PciL1SubstateLinkPort) -> StepResult {
    guard program.programsL12 else { return .advance }
    guard readControl1(port: port) != nil else { return .fault }
    let target = port == .upstream
      ? program.control1Timing
      : program.control1Timing & UInt32(0xe3ff_0000)
    return write32Exact(port: port, offset: control1Offset(port: port), value: target)
      ? .advance : .fault
  }

  private mutating func enablePort(port: PciL1SubstateLinkPort) -> StepResult {
    guard let control = readControl1(port: port) else { return .fault }
    let selected = UInt32(program.enableMask)
    // Fencing must have removed every enable outside the admitted set. An
    // enabled unsupported or unselected bit is live contradictory evidence,
    // not a bit to preserve silently into the new state.
    guard control & 0x0f & ~selected == 0 else { return .fault }

    if program.programsL12 {
      let expected = port == .upstream
        ? program.control1Timing
        : program.control1Timing & UInt32(0xe3ff_0000)
      guard control & PciL1SubstateRegisterProgram.control1TimingMask == expected
      else { return .fault }
    }

    let target = control | selected
    guard control != target else { return .advance }
    return write32Exact(port: port, offset: control1Offset(port: port), value: target)
      ? .advance : .fault
  }

  /// Continue the serialized enable operation. The ordering is the
  /// architecture's link ordering: clear enables downstream then upstream,
  /// program T_POWER_ON upstream then downstream, program the upstream
  /// common-mode/threshold fields and downstream threshold while L1.2 is
  /// off, then set the selected enables upstream before downstream. Every
  /// write is read back exactly; a non-completing or contradictory register
  /// transaction is fault evidence.
  public mutating func enable() -> DeviceControlCompletion {
    if case .disable = operation { return .busy }
    if operation == nil { operation = .enable(.fenceDownstream) }

    var budget = 16
    while budget > 0 {
      budget -= 1
      guard case .enable(let phase) = operation else { return .fault }
      let result: StepResult
      let next: EnablePhase?
      switch phase {
      case .fenceDownstream:
        result = fenceEnables(port: .downstream)
        next = .fenceUpstream
      case .fenceUpstream:
        result = fenceEnables(port: .upstream)
        next = .programPowerOnUpstream
      case .programPowerOnUpstream:
        result = programControl2(port: .upstream)
        next = .programPowerOnDownstream
      case .programPowerOnDownstream:
        result = programControl2(port: .downstream)
        next = .programControl1Upstream
      case .programControl1Upstream:
        result = programControl1Timing(port: .upstream)
        next = .programControl1Downstream
      case .programControl1Downstream:
        result = programControl1Timing(port: .downstream)
        next = .enableUpstream
      case .enableUpstream:
        result = enablePort(port: .upstream)
        next = .enableDownstream
      case .enableDownstream:
        result = enablePort(port: .downstream)
        next = nil
      }

      guard result != .fault else { return .fault }
      if let next {
        operation = .enable(next)
      } else {
        operation = nil
        return .complete
      }
    }
    return .uncertain
  }

  /// Continue serialized teardown. Every substate enable is cleared at the
  /// downstream port before the upstream port. Timing fields are not
  /// reprogrammed by teardown: they are inert while no L1.2 enable survives,
  /// and a later enable operation writes its exact program before enabling.
  public mutating func disable() -> DeviceControlCompletion {
    if case .enable = operation { return .busy }
    if operation == nil { operation = .disable(.clearDownstream) }

    var budget = 4
    while budget > 0 {
      budget -= 1
      guard case .disable(let phase) = operation else { return .fault }
      let result: StepResult
      let next: DisablePhase?
      switch phase {
      case .clearDownstream:
        result = fenceEnables(port: .downstream)
        next = .clearUpstream
      case .clearUpstream:
        result = fenceEnables(port: .upstream)
        next = nil
      }

      guard result != .fault else { return .fault }
      if let next {
        operation = .disable(next)
      } else {
        operation = nil
        return .complete
      }
    }
    return .uncertain
  }
}
