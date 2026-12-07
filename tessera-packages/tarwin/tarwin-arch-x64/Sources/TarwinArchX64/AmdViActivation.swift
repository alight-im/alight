/// Cold-start activation programming for one AMD-Vi unit (Tarwin §18.1).
///
/// The types here do not perform MMIO and do not allocate or pin memory. They
/// bind the exact architectural register images, disjoint caller-owned memory
/// extents, feature evidence and ordered write/readback/poll steps into one
/// validate-then-execute plan. Boot or device composition supplies the MMIO
/// primitives, proves that devices behind the unit are quiesced and owns the
/// timeout or terminal-machine policy of the final running-state poll.
///
/// The transition is deliberately cold-start only. A unit that is enabled,
/// executing commands or still running a log belongs to firmware or another
/// kernel. Tarwin cannot prove ownership of the memory those machine objects
/// name, so that state is refusal evidence rather than input to be inherited.

/// A validated AMD-Vi device-table base-register image. The architectural
/// low nine bits encode the table size in 4 KiB pages minus one; the largest
/// encodable table is therefore exactly 2 MiB, enough for all 65,536 sixteen
/// byte device identifiers at 32 bytes per entry. Bits 11...9 and every bit
/// above the architectural 52-bit structure address are reserved.
public struct X64AmdViDeviceTableBase: Equatable, Sendable {
  public let physical: UInt64
  public let bytes: UInt64
  public let entries: UInt32
  public let rawValue: UInt64

  private static let sizeMask: UInt64 = 0x1ff
  private static let physicalMask: UInt64 = 0x000f_ffff_ffff_f000

  /// Construct from caller-owned pinned table memory. `bytes` must be a
  /// nonzero whole number of 4 KiB pages and representable in the architectural
  /// size field. The table memory does not have to cover every device
  /// identifier; composition states its required highest identifier separately
  /// so a segment-local table remains exact rather than being padded by policy.
  @_semantics("tarwin.context.any")
  public init?(physical: UInt64, bytes: UInt64) {
    guard bytes != 0, bytes & 4095 == 0, bytes <= 0x20_0000,
      x64AmdViStructureAddressValid(physical, bytes: bytes)
    else { return nil }
    self.physical = physical
    self.bytes = bytes
    entries = UInt32(bytes / 32)
    rawValue = physical | ((bytes >> 12) - 1)
  }

  /// Decode one register image strictly. A nonzero reserved bit, impossible
  /// address or malformed extent has no device-table meaning.
  @_semantics("tarwin.context.any")
  public init?(rawValue: UInt64) {
    guard rawValue & ~(Self.physicalMask | Self.sizeMask) == 0 else { return nil }
    let physical = rawValue & Self.physicalMask
    let bytes = ((rawValue & Self.sizeMask) + 1) << 12
    self.init(physical: physical, bytes: bytes)
  }

  /// Whether this table contains the entry for `device` without indexing
  /// outside the architectural 16-bit requester identifier space.
  @_semantics("tarwin.context.any")
  public func contains(device: UInt16) -> Bool {
    UInt32(device) < entries
  }
}

@_semantics("tarwin.context.any")
private func x64AmdViExtentsOverlap(
  _ firstPhysical: UInt64, _ firstBytes: UInt64,
  _ secondPhysical: UInt64, _ secondBytes: UInt64
) -> Bool {
  let firstEnd = firstPhysical + firstBytes - 1
  let secondEnd = secondPhysical + secondBytes - 1
  return firstPhysical <= secondEnd && secondPhysical <= firstEnd
}

/// One operation in an AMD-Vi cold-activation program. Write and verify are
/// separate states because an MMIO store is not evidence of the machine image.
/// The final status poll is architectural completion evidence, not a fixed
/// delay: composition chooses the bounded polling mechanism and treats timeout
/// as machine failure.
public struct X64AmdViActivationOperation: Equatable, Sendable {
  public enum Kind: Equatable, Sendable {
    /// Write the associated 64-bit value at `register`.
    case write(UInt64)
    /// Read `register` and require exactly the associated image.
    case verify(UInt64)
    /// Read the status register until every bit in the associated mask is
    /// set. Interrupt and overflow bits are irrelevant to this predicate and
    /// are acknowledged separately by the unit owner.
    case pollRunning(UInt64)
  }

  public let register: UInt32
  public let kind: Kind

  @_semantics("tarwin.context.any")
  public init(register: UInt32, kind: Kind) {
    self.register = register
    self.kind = kind
  }
}

/// A complete validated cold-start activation program for one AMD-Vi unit.
///
/// The operation order is exact: program and prove the device-table base;
/// program and prove each ring base before zeroing and proving that ring's
/// head and tail; write and prove the complete not-yet-unit-enabled control
/// image; then perform the separate unit-enable write, prove it and poll the
/// architectural running bits. No step skips readback merely because the write
/// was accepted by the interconnect. Optional enhanced page-request registers
/// are present in the sequence exactly when the validated profile includes
/// that service.
public struct X64AmdViColdActivationPlan: Equatable, Sendable {
  public let deviceTable: X64AmdViDeviceTableBase
  public let commandRing: X64AmdViRingBase
  public let eventRing: X64AmdViRingBase
  public let pageRequestRing: X64AmdViRingBase?
  public let control: X64AmdViControl
  public let runningMask: UInt64

  private static let runningBaseMask = X64AmdViStatus.eventLogRunning
    | X64AmdViStatus.commandBufferRunning
  private static let inactiveRunningMask = runningBaseMask
    | X64AmdViStatus.pageRequestsRunning | X64AmdViStatus.guestAPICLogRunning

  /// Validate one cold-start composition.
  ///
  /// Nil means refusal before any register write. The initial control image
  /// must not show unit enablement, command execution, page-request or event
  /// ownership; the initial status image must not show any log or command
  /// engine still running. All caller-owned table and ring extents must be
  /// disjoint. The device table must cover the highest requester identifier
  /// composition can route to this unit. Feature evidence must cover the
  /// mandatory invalidation command and every optional control the image
  /// selects; selecting 2K interrupt-table mode without intersected EFR2
  /// evidence is malformed composition, not a machine variation.
  ///
  /// The control image must be the separate pre-enable image (`unitEnabled`
  /// clear). Activation itself performs the final unit-enable transition after
  /// all memory-object programming has read back exactly.
  @_semantics("tarwin.context.any")
  public init?(
    initialControl: UInt64,
    initialStatus: UInt64,
    registerExtentBytes: UInt32,
    features: X64AmdViFeatures,
    extendedFeatures2: X64AmdViExtendedFeatures2?,
    deviceTable: X64AmdViDeviceTableBase,
    highestDeviceID: UInt16,
    commandRing: X64AmdViRingBase,
    eventRing: X64AmdViRingBase,
    pageRequestRing: X64AmdViRingBase?,
    control: X64AmdViControl
  ) {
    guard initialControl & X64AmdViControl.firmwareDynamicState == 0,
      initialStatus & Self.inactiveRunningMask == 0,
      X64AmdViRegister.extentCoversCommandEventInterface(bytes: registerExtentBytes),
      deviceTable.contains(device: highestDeviceID),
      features.invalidateAll,
      !control.unitEnabled,
      control.commandBufferEnabled,
      control.eventLogEnabled
    else { return nil }

    let anyPageRequestControl = control.pageRequestLogEnabled
      || control.pageRequestInterruptEnabled || control.pageRequestsEnabled
    let allPageRequestControls = control.pageRequestLogEnabled
      && control.pageRequestInterruptEnabled && control.pageRequestsEnabled
    guard anyPageRequestControl == allPageRequestControls,
      allPageRequestControls == (pageRequestRing != nil),
      pageRequestRing != nil || !control.enhancedPageRequestHandlingEnabled
    else { return nil }
    if pageRequestRing != nil {
      guard X64AmdViRegister.extentCoversPageRequests(bytes: registerExtentBytes),
        features.usableEnhancedPageRequests,
        control.enhancedPageRequestHandlingEnabled
      else { return nil }
    }
    if control.guestTranslationEnabled {
      // GTEn is not a decorative mode bit. Tarwin's guest/PASID translation
      // use requires the conjunctive PASID, PASID-zero and guest-I/O evidence
      // already intersected into `pasidBits`; a unit without that evidence
      // cannot execute the device-table form this control image selects.
      guard features.pasidBits != 0 else { return nil }
    }
    if control.x2APICInterruptsEnabled {
      guard features.x2APICInterruptRemapping else { return nil }
    }
    if control.interruptTables2KModeEnabled {
      guard let extendedFeatures2,
        extendedFeatures2.admitsInterruptTableLength(indexBits: 11, control: control)
      else { return nil }
    }

    let commandBytes = UInt64(commandRing.entries) * 16
    let eventBytes = UInt64(eventRing.entries) * 16
    guard !x64AmdViExtentsOverlap(
      deviceTable.physical, deviceTable.bytes, commandRing.physical, commandBytes),
      !x64AmdViExtentsOverlap(
        deviceTable.physical, deviceTable.bytes, eventRing.physical, eventBytes),
      !x64AmdViExtentsOverlap(
        commandRing.physical, commandBytes, eventRing.physical, eventBytes)
    else { return nil }
    if let pageRequestRing {
      let pageRequestBytes = UInt64(pageRequestRing.entries) * 16
      guard !x64AmdViExtentsOverlap(
        deviceTable.physical, deviceTable.bytes, pageRequestRing.physical, pageRequestBytes),
        !x64AmdViExtentsOverlap(
          commandRing.physical, commandBytes, pageRequestRing.physical, pageRequestBytes),
        !x64AmdViExtentsOverlap(
          eventRing.physical, eventBytes, pageRequestRing.physical, pageRequestBytes)
      else { return nil }
    }

    self.deviceTable = deviceTable
    self.commandRing = commandRing
    self.eventRing = eventRing
    self.pageRequestRing = pageRequestRing
    self.control = control
    runningMask = Self.runningBaseMask
      | (pageRequestRing == nil ? 0 : X64AmdViStatus.pageRequestsRunning)
  }

  /// Number of operations in the exact activation program. The count is fixed
  /// for one plan and does not grow with the size of any table or ring.
  @_semantics("tarwin.context.any")
  public var operationCount: Int {
    // Nine write/verify pairs plus the final running-state poll, with three
    // more write/verify pairs for the optional page-request base, head and
    // tail registers.
    pageRequestRing == nil ? 19 : 25
  }

  private func pair(
    _ index: Int, register: UInt32, value: UInt64
  ) -> X64AmdViActivationOperation {
    if index & 1 == 0 {
      return X64AmdViActivationOperation(register: register, kind: .write(value))
    }
    return X64AmdViActivationOperation(register: register, kind: .verify(value))
  }

  /// Operation at a program index, or nil outside `0..<operationCount`.
  /// Even indices are writes and odd indices exact readback verification,
  /// except the final index, which is the asynchronous running-state poll.
  @_semantics("tarwin.context.any")
  public func operation(at index: Int) -> X64AmdViActivationOperation? {
    guard index >= 0, index < operationCount else { return nil }
    if index == operationCount - 1 {
      return X64AmdViActivationOperation(
        register: X64AmdViRegister.status, kind: .pollRunning(runningMask))
    }

    var pairIndex = index / 2
    if pairIndex == 0 {
      return pair(index, register: X64AmdViRegister.deviceTableBase, value: deviceTable.rawValue)
    }
    pairIndex -= 1
    if pairIndex == 0 {
      return pair(index, register: X64AmdViRegister.commandBufferBase, value: commandRing.rawValue)
    }
    pairIndex -= 1
    if pairIndex == 0 {
      return pair(index, register: X64AmdViRegister.commandHead, value: 0)
    }
    pairIndex -= 1
    if pairIndex == 0 {
      return pair(index, register: X64AmdViRegister.commandTail, value: 0)
    }
    pairIndex -= 1
    if pairIndex == 0 {
      return pair(index, register: X64AmdViRegister.eventLogBase, value: eventRing.rawValue)
    }
    pairIndex -= 1
    if pairIndex == 0 {
      return pair(index, register: X64AmdViRegister.eventHead, value: 0)
    }
    pairIndex -= 1
    if pairIndex == 0 {
      return pair(index, register: X64AmdViRegister.eventTail, value: 0)
    }
    pairIndex -= 1

    if let pageRequestRing {
      if pairIndex == 0 {
        return pair(
          index, register: X64AmdViRegister.pageRequestLogBase,
          value: pageRequestRing.rawValue)
      }
      pairIndex -= 1
      if pairIndex == 0 {
        return pair(index, register: X64AmdViRegister.pageRequestHead, value: 0)
      }
      pairIndex -= 1
      if pairIndex == 0 {
        return pair(index, register: X64AmdViRegister.pageRequestTail, value: 0)
      }
      pairIndex -= 1
    }

    if pairIndex == 0 {
      return pair(index, register: X64AmdViRegister.control, value: control.rawValue)
    }
    pairIndex -= 1
    if pairIndex == 0 {
      return pair(
        index, register: X64AmdViRegister.control,
        value: control.withUnitEnabled().rawValue)
    }
    return nil
  }
}
