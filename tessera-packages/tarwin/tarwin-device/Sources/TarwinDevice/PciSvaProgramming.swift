// Mediated PCIe ATS/PRI/PASID programming for shared virtual addressing
// (DeviceKit.md section 10.1, Tarwin.md section 13.12). Enumeration owns
// discovery; this machine owns the serialized configuration-register state
// transition after the admission decision has selected exact widths and
// allocation sizes. Nothing here allocates, sleeps or assumes ownership of
// firmware-enabled state: live control is reread, unknown enabled features
// are fenced in reverse use order, and only then is the feature enabled in
// the order DeviceKit mandates.
//
// The caller serializes access to the function's configuration space and to
// the IOMMU binding that consumes the enabled PASID. Methods are idempotent:
// an `uncertain` answer is retried with the same operation, never answered
// by starting the opposite operation.

/// Mediated configuration access for one PCI function. Accesses are little
/// endian, naturally aligned and synchronous. Nil/false means the
/// configuration transaction did not complete. The caller's mediation owns
/// hotplug exclusion; this machine treats a non-completing transaction as
/// hardware failure rather than guessing whether the register changed.
public protocol PciSvaConfigAccess: ~Copyable {
  mutating func read16(_ offset: UInt32) -> UInt16?
  mutating func write16(_ offset: UInt32, _ value: UInt16) -> Bool
  mutating func read32(_ offset: UInt32) -> UInt32?
  mutating func write32(_ offset: UInt32, _ value: UInt32) -> Bool
}

/// Exact programming inputs the PCI family and SVA admission policy select.
/// `pasidWidthBits` is not a device register field: PCIe exposes only the
/// function's maximum width. The selected width is validated here and is the
/// width the IOMMU PASID allocator must use; the device control write itself
/// carries only PASID enable and permission enables.
public struct PciSvaProgrammingParameters: Equatable, Sendable {
  /// Shift of the smallest translation unit the IOMMU programs, 12...43.
  public let translationUnitShift: UInt8
  /// Widest PASID width both the function and platform support, 1...20.
  public let pasidWidthBits: UInt8
  /// Exact nonzero outstanding page-request allocation.
  public let outstandingPageRequests: UInt32
  public let executePermission: Bool
  public let privilegedMode: Bool

  public init?(
    translationUnitShift: UInt8, pasidWidthBits: UInt8,
    outstandingPageRequests: UInt32, executePermission: Bool,
    privilegedMode: Bool
  ) {
    guard translationUnitShift >= 12, translationUnitShift <= 43,
      pasidWidthBits >= 1, pasidWidthBits <= 20,
      outstandingPageRequests != 0
    else { return nil }
    self.translationUnitShift = translationUnitShift
    self.pasidWidthBits = pasidWidthBits
    self.outstandingPageRequests = outstandingPageRequests
    self.executePermission = executePermission
    self.privilegedMode = privilegedMode
  }
}

/// One serialized SVA programming machine for one function. Construction
/// validates the static capabilities and requested permissions. Every live
/// control/status decision is still reread from the function: discovery facts
/// are evidence of capability shape and offsets, never proof that firmware or
/// another agent has not changed dynamic state since enumeration.
public struct PciSvaFeatureProgrammer<Access: PciSvaConfigAccess & ~Copyable>: ~Copyable {
  private enum EnablePhase: Equatable {
    case fenceAts
    case disablePri
    case resetPri
    case awaitPriStopped
    case clearPriStatus
    case fencePasid
    case programAts
    case enablePasid
    case allocatePageRequests
    case enablePri
    case enableAts
  }

  private enum DisablePhase: Equatable {
    case disableAts
    case disablePri
    case resetPri
    case awaitPriStopped
    case clearPriStatus
    case releasePageRequestAllocation
    case disablePasid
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

  public var access: Access
  public let facts: PciSvaConfigurationFacts
  public let parameters: PciSvaProgrammingParameters
  private let atsOffset: UInt32
  private let priOffset: UInt32
  private let pasidOffset: UInt32
  private var operation: Operation?

  public init?(
    access: consuming Access, facts: PciSvaConfigurationFacts,
    parameters: PciSvaProgrammingParameters
  ) {
    guard let ats = facts.ats, let pri = facts.pri, let pasid = facts.pasid,
      pri.outstandingPageRequestCapacity >= parameters.outstandingPageRequests,
      pasid.maximumWidthBits >= parameters.pasidWidthBits,
      !parameters.executePermission || pasid.executePermissionSupported,
      !parameters.privilegedMode || pasid.privilegedModeSupported,
      // The architecture's ATS field is five bits. The parameter initializer
      // already enforces the minimum 4 KiB translation unit.
      parameters.translationUnitShift - 12 <= 31,
      // These are the only architected widths this implementation programs.
      ats.offset <= 0xff8, pri.offset <= 0xff0, pasid.offset <= 0xff8
    else { return nil }
    self.access = access
    self.facts = facts
    self.parameters = parameters
    atsOffset = ats.offset
    priOffset = pri.offset
    pasidOffset = pasid.offset
  }

  /// Whether one serialized operation has not reached completion. A second
  /// operation is busy while this is true; retrying the same operation
  /// continues exactly where the uncertain answer left it.
  public var inProgress: Bool { operation != nil }

  private var atsControlOffset: UInt32 { atsOffset + 6 }
  private var priControlOffset: UInt32 { priOffset + 4 }
  private var priStatusOffset: UInt32 { priOffset + 6 }
  private var priAllocationOffset: UInt32 { priOffset + 12 }
  private var pasidControlOffset: UInt32 { pasidOffset + 6 }

  private var atsControlValue: UInt16 {
    0x8000 | UInt16(parameters.translationUnitShift - 12)
  }

  private var pasidControlValue: UInt16 {
    var value: UInt16 = 1
    if parameters.executePermission { value |= 2 }
    if parameters.privilegedMode { value |= 4 }
    return value
  }

  /// Write a control word and immediately require the exact architected
  /// writable bits on readback. PCIe configuration writes are synchronous;
  /// when their completion succeeds, a wrong value is hardware evidence.
  /// Reserved bits are checked before and after so a device cannot use a
  /// programming operation as a side channel for unknown behavior.
  private mutating func writeControl16(
    offset: UInt32, value: UInt16, validMask: UInt16
  ) -> Bool {
    guard access.write16(offset, value), let readback = access.read16(offset),
      readback & ~validMask == 0, readback & validMask == value & validMask
    else { return false }
    return true
  }

  private mutating func readAtsControl() -> UInt16? {
    guard let control = access.read16(atsControlOffset), control & ~0x801f == 0
    else { return nil }
    return control
  }

  private mutating func readPriControlStatus() -> (control: UInt16, status: UInt16)? {
    guard let control = access.read16(priControlOffset), control & ~0x0003 == 0,
      let status = access.read16(priStatusOffset), status & ~0x8103 == 0
    else { return nil }
    return (control, status)
  }

  private mutating func readPasidControl() -> UInt16? {
    guard let control = access.read16(pasidControlOffset), control & ~0x0007 == 0
    else { return nil }
    return control
  }

  private mutating func fenceAts() -> StepResult {
    guard let control = readAtsControl() else { return .fault }
    guard control & 0x8000 != 0 else { return .advance }
    let disabled = control & ~0x8000
    return writeControl16(offset: atsControlOffset, value: disabled, validMask: 0x801f)
      ? .advance : .fault
  }

  private mutating func programAts(enabled: Bool) -> StepResult {
    let value = enabled ? atsControlValue : atsControlValue & ~0x8000
    guard let control = readAtsControl() else { return .fault }
    guard control != value else { return .advance }
    return writeControl16(offset: atsControlOffset, value: value, validMask: 0x801f)
      ? .advance : .fault
  }

  private mutating func disablePasid() -> StepResult {
    guard let control = readPasidControl() else { return .fault }
    guard control != 0 else { return .advance }
    return writeControl16(offset: pasidControlOffset, value: 0, validMask: 0x0007)
      ? .advance : .fault
  }

  private mutating func enablePasid() -> StepResult {
    guard let control = readPasidControl() else { return .fault }
    guard control != pasidControlValue else { return .advance }
    return writeControl16(
      offset: pasidControlOffset, value: pasidControlValue, validMask: 0x0007)
      ? .advance : .fault
  }

  private mutating func disablePri() -> StepResult {
    guard let state = readPriControlStatus() else { return .fault }
    guard state.control & 1 != 0 else { return .advance }
    let disabled = state.control & ~UInt16(1)
    return writeControl16(offset: priControlOffset, value: disabled, validMask: 0x0003)
      ? .advance : .fault
  }

  private mutating func resetPri() -> StepResult {
    guard let state = readPriControlStatus() else { return .fault }
    // A stopped PRI has no groups to reset. This is the ordinary quiescent
    // path; no write is needed merely because a later allocation changes.
    guard state.status & 0x0100 == 0 else { return .advance }
    guard state.control & 1 == 0 else { return .fault }
    // A reset already in flight must not be strobed again: rewriting the bit
    // can restart the very quiesce operation fencing is waiting for. Hardware
    // clears Reset when the architected stopped evidence is established.
    guard state.control & 0x0002 == 0 else { return .advance }
    guard access.write16(priControlOffset, state.control | 0x0002) else { return .fault }
    return .advance
  }

  private mutating func awaitPriStopped() -> StepResult {
    guard let state = readPriControlStatus() else { return .fault }
    guard state.control & 1 == 0 else { return .fault }
    return state.control & 0x0002 == 0 && state.status & 0x0100 != 0 ? .advance : .wait
  }

  private mutating func clearPriStatus() -> StepResult {
    guard let state = readPriControlStatus() else { return .fault }
    let sticky = state.status & 0x0003
    guard sticky != 0 else { return .advance }
    // Response Failure and Unexpected PRG Index are RW1C. Writing exactly the
    // set bits clears them without writing one to PASID-required/stopped,
    // which are status evidence rather than events this machine owns.
    guard access.write16(priStatusOffset, sticky) else { return .fault }
    guard let readback = access.read16(priStatusOffset), readback & ~0x8103 == 0,
      readback & 0x0003 == 0
    else { return .fault }
    return .advance
  }

  private mutating func allocatePageRequests(_ count: UInt32) -> StepResult {
    guard let state = readPriControlStatus() else { return .fault }
    guard state.control & 1 == 0, state.status & 0x0100 != 0 else { return .fault }
    guard let existing = access.read32(priAllocationOffset) else { return .fault }
    if existing == count { return .advance }
    guard access.write32(priAllocationOffset, count),
      access.read32(priAllocationOffset) == count
    else { return .fault }
    return .advance
  }

  private mutating func enablePri() -> StepResult {
    guard let state = readPriControlStatus() else { return .fault }
    guard state.status & 0x0100 != 0 else { return .fault }
    guard state.control != 1 else { return .advance }
    return writeControl16(offset: priControlOffset, value: 1, validMask: 0x0003)
      ? .advance : .fault
  }

  /// Continue the serialized enable operation. Enabled firmware state is
  /// never adopted: ATS is disabled first, PRI is disabled and reset until
  /// its architected stopped evidence appears, stale PRI events are cleared,
  /// PASID is disabled, and only then does programming move forward. PASID
  /// and PRI are usable before ATS; ATS is always the final bit set. There is
  /// deliberately no invented timeout for PRI stopped evidence: the composing
  /// kernel owns the bounded wait and the reset/removal escalation when a
  /// function never stops.
  public mutating func enable() -> DeviceControlCompletion {
    if case .disable = operation { return .busy }
    if operation == nil { operation = .enable(.fenceAts) }

    var budget = 16
    while budget > 0 {
      budget -= 1
      guard case .enable(let phase) = operation else { return .fault }
      let result: StepResult
      let next: EnablePhase?
      switch phase {
      case .fenceAts:
        result = fenceAts()
        next = .disablePri
      case .disablePri:
        result = disablePri()
        next = .resetPri
      case .resetPri:
        result = resetPri()
        next = .awaitPriStopped
      case .awaitPriStopped:
        result = awaitPriStopped()
        next = .clearPriStatus
      case .clearPriStatus:
        result = clearPriStatus()
        next = .fencePasid
      case .fencePasid:
        result = disablePasid()
        next = .programAts
      case .programAts:
        result = programAts(enabled: false)
        next = .enablePasid
      case .enablePasid:
        result = enablePasid()
        next = .allocatePageRequests
      case .allocatePageRequests:
        result = allocatePageRequests(parameters.outstandingPageRequests)
        next = .enablePri
      case .enablePri:
        result = enablePri()
        next = .enableAts
      case .enableAts:
        result = programAts(enabled: true)
        next = nil
      }

      switch result {
      case .fault:
        return .fault
      case .wait:
        operation = .enable(phase)
        return .uncertain
      case .advance:
        if let next {
          operation = .enable(next)
        } else {
          operation = nil
          return .complete
        }
      }
    }
    return .uncertain
  }

  /// Continue the serialized teardown operation. ATS is disabled first so
  /// no new translated traffic can be generated. PRI is then disabled,
  /// reset to stopped evidence, its allocation released, and PASID disabled
  /// last; the IOMMU composition must have retired PASID translations before
  /// this final bit is cleared.
  public mutating func disable() -> DeviceControlCompletion {
    if case .enable = operation { return .busy }
    if operation == nil { operation = .disable(.disableAts) }

    var budget = 16
    while budget > 0 {
      budget -= 1
      guard case .disable(let phase) = operation else { return .fault }
      let result: StepResult
      let next: DisablePhase?
      switch phase {
      case .disableAts:
        result = fenceAts()
        next = .disablePri
      case .disablePri:
        result = disablePri()
        next = .resetPri
      case .resetPri:
        result = resetPri()
        next = .awaitPriStopped
      case .awaitPriStopped:
        result = awaitPriStopped()
        next = .clearPriStatus
      case .clearPriStatus:
        result = clearPriStatus()
        next = .releasePageRequestAllocation
      case .releasePageRequestAllocation:
        result = allocatePageRequests(0)
        next = .disablePasid
      case .disablePasid:
        result = disablePasid()
        next = nil
      }

      switch result {
      case .fault:
        return .fault
      case .wait:
        operation = .disable(phase)
        return .uncertain
      case .advance:
        if let next {
          operation = .disable(next)
        } else {
          operation = nil
          return .complete
        }
      }
    }
    return .uncertain
  }
}
