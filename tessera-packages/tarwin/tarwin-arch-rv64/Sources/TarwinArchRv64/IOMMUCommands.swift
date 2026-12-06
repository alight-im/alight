/// One architectural sixteen-byte IOMMU command. These constructors make the
/// legal operand combinations explicit; they do not execute ordering. Tarwin's
/// DMA unmap path must place the invalidation in the command ring and then use
/// `iofence` with the read/write ordering required for the memory being
/// reclaimed before any pinned frame is released (Tarwin §19.4 rule 3).
public struct RvIOMMUCommand: Equatable, Sendable {
  public let dword0: UInt64
  public let dword1: UInt64

  @_semantics("tarwin.context.any")
  public init(dword0: UInt64, dword1: UInt64) {
    self.dword0 = dword0
    self.dword1 = dword1
  }

  @_semantics("tarwin.context.any")
  private static func encodedAddress(_ address: UInt64) -> UInt64 { address >> 2 }

  /// IOTINVAL.VMA. Invalid operand forms are refused rather than relying on
  /// hardware's ignored-field rules: when GV, PSCV or AV is clear the matching
  /// operand must be zero, making the exact invalidation scope visible at the
  /// producer.
  @_semantics("tarwin.context.any")
  public static func iotinvalVMA(
    guestSoftContextID: UInt32 = 0,
    processSoftContextID: UInt32 = 0,
    address: UInt64 = 0,
    guestValid: Bool = false,
    processValid: Bool = false,
    addressValid: Bool = false
  ) -> RvIOMMUCommand? {
    guard guestSoftContextID < 1 << 16, processSoftContextID < 1 << 20,
      guestValid || guestSoftContextID == 0,
      processValid || processSoftContextID == 0,
      addressValid || address == 0,
      !addressValid || address & 4095 == 0
    else { return nil }
    let value: UInt64 = 1
      | (addressValid ? UInt64(1) << 10 : 0)
      | (UInt64(processSoftContextID) << 12)
      | (processValid ? UInt64(1) << 32 : 0)
      | (guestValid ? UInt64(1) << 33 : 0)
      | (UInt64(guestSoftContextID) << 44)
    return RvIOMMUCommand(
      dword0: value, dword1: addressValid ? encodedAddress(address) : 0)
  }

  /// IOTINVAL.GVMA. PSCV is architecturally illegal for this function and is
  /// therefore not even a parameter. With GV clear this invalidates every
  /// second-stage cache and the address operand is ignored by architecture.
  @_semantics("tarwin.context.any")
  public static func iotinvalGVMA(
    guestSoftContextID: UInt32 = 0,
    address: UInt64 = 0,
    guestValid: Bool = false,
    addressValid: Bool = false
  ) -> RvIOMMUCommand? {
    guard guestSoftContextID < 1 << 16,
      guestValid || guestSoftContextID == 0,
      addressValid || address == 0,
      !addressValid || address & 4095 == 0
    else { return nil }
    let value: UInt64 = 1 | (UInt64(1) << 7)
      | (addressValid ? UInt64(1) << 10 : 0)
      | (guestValid ? UInt64(1) << 33 : 0)
      | (UInt64(guestSoftContextID) << 44)
    return RvIOMMUCommand(
      dword0: value, dword1: addressValid ? encodedAddress(address) : 0)
  }

  /// IOFENCE.C. Completion of this command proves every earlier fetched
  /// command completed and committed. `orderReads`/`orderWrites` request the
  /// corresponding device traffic reach the global ordering point. With an
  /// address the IOMMU writes `data` as one 32-bit store at completion; the
  /// address is encoded as bits 63:2 in dword1.
  @_semantics("tarwin.context.any")
  public static func iofence(
    orderReads: Bool = true,
    orderWrites: Bool = true,
    wiredInterrupt: Bool = false,
    data: UInt32 = 0,
    address: UInt64 = 0,
    addressValid: Bool = false
  ) -> RvIOMMUCommand? {
    guard addressValid || (address == 0 && data == 0),
      !addressValid || address & 3 == 0
    else { return nil }
    let value: UInt64 = 2
      | (addressValid ? UInt64(1) << 10 : 0)
      | (wiredInterrupt ? UInt64(1) << 11 : 0)
      | (orderReads ? UInt64(1) << 12 : 0)
      | (orderWrites ? UInt64(1) << 13 : 0)
      | (UInt64(data) << 32)
    return RvIOMMUCommand(
      dword0: value, dword1: addressValid ? encodedAddress(address) : 0)
  }

  /// IODIR.INVAL_DDT. Without a valid device this invalidates every cached
  /// DDT and PDT context; with one it invalidates exactly that device and its
  /// associated process contexts. The process-id operand is architecturally
  /// reserved and always zero here.
  @_semantics("tarwin.context.any")
  public static func invalidateDeviceDirectory(
    deviceID: UInt32 = 0,
    deviceValid: Bool = false
  ) -> RvIOMMUCommand? {
    guard deviceID < 1 << 24, deviceValid || deviceID == 0 else { return nil }
    return RvIOMMUCommand(
      dword0: 3 | (deviceValid ? UInt64(1) << 33 : 0) | (UInt64(deviceID) << 40),
      dword1: 0)
  }

  /// IODIR.INVAL_PDT for exactly one process of one device. DV is mandatory
  /// for this architectural function.
  @_semantics("tarwin.context.any")
  public static func invalidateProcessDirectory(
    deviceID: UInt32,
    processID: UInt32
  ) -> RvIOMMUCommand? {
    guard deviceID < 1 << 24, processID < 1 << 20 else { return nil }
    return RvIOMMUCommand(
      dword0: 3 | (UInt64(1) << 7) | (UInt64(processID) << 12)
        | (UInt64(1) << 33) | (UInt64(deviceID) << 40),
      dword1: 0)
  }

  /// ATS.INVAL. The payload is the PCIe Invalidation Request message body;
  /// PCIe owns that format. This constructor validates the IOMMU destination
  /// fields without reinterpreting the payload.
  @_semantics("tarwin.context.any")
  public static func atsInvalidate(
    requesterID: UInt16,
    processID: UInt32 = 0,
    processValid: Bool = false,
    segment: UInt8 = 0,
    segmentValid: Bool = false,
    payload: UInt64
  ) -> RvIOMMUCommand? {
    guard processID < 1 << 20, processValid || processID == 0,
      segmentValid || segment == 0
    else { return nil }
    return RvIOMMUCommand(
      dword0: 4 | (UInt64(processID) << 12)
        | (processValid ? UInt64(1) << 32 : 0)
        | (segmentValid ? UInt64(1) << 33 : 0)
        | (UInt64(requesterID) << 40) | (UInt64(segment) << 56),
      dword1: payload)
  }

  /// ATS.PRGR. The payload fields are the architectural Page Request Group
  /// index, response code and destination requester id. A zero response code
  /// is the PCIe success response; nonzero is failure evidence interpreted by
  /// the page-request owner, not by this encoder. All other payload bits are
  /// architectural zero.
  @_semantics("tarwin.context.any")
  public static func atsPageGroupResponse(
    requesterID: UInt16,
    processID: UInt32 = 0,
    processValid: Bool = false,
    segment: UInt8 = 0,
    segmentValid: Bool = false,
    pageRequestGroupIndex: UInt16,
    responseCode: UInt8,
    destinationID: UInt16
  ) -> RvIOMMUCommand? {
    guard processID < 1 << 20, processValid || processID == 0,
      segmentValid || segment == 0, responseCode < 16,
      pageRequestGroupIndex < 512
    else { return nil }
    let body = (UInt64(pageRequestGroupIndex) << 32)
      | (UInt64(responseCode) << 44) | (UInt64(destinationID) << 48)
    return RvIOMMUCommand(
      dword0: 4 | (UInt64(1) << 7) | (UInt64(processID) << 12)
        | (processValid ? UInt64(1) << 32 : 0)
        | (segmentValid ? UInt64(1) << 33 : 0)
        | (UInt64(requesterID) << 40) | (UInt64(segment) << 56),
      dword1: body)
  }
}

/// Architectural fault-queue transaction type. These are the v1.0 defined
/// values; unknown values are preserved in `other` rather than normalized.
public enum RvIOMMUFaultTransactionType: Equatable, Sendable {
  case none
  case untranslatedInstructionFetch
  case untranslatedRead
  case untranslatedWrite
  case translatedInstructionFetch
  case translatedRead
  case translatedWrite
  case pcieATSRequest
  case pcieMessageRequest
  case other(UInt8)

  @_semantics("tarwin.context.any")
  init(rawValue: UInt64) {
    switch rawValue {
    case 0: self = .none
    case 1: self = .untranslatedInstructionFetch
    case 2: self = .untranslatedRead
    case 3: self = .untranslatedWrite
    case 5: self = .translatedInstructionFetch
    case 6: self = .translatedRead
    case 7: self = .translatedWrite
    case 8: self = .pcieATSRequest
    case 9: self = .pcieMessageRequest
    default: self = .other(UInt8(rawValue))
    }
  }
}

/// One validated 32-byte fault/event record. Word one is architecturally
/// reserved and must be zero in the canonical record. The cause field is not
/// limited to today's table because future standard causes may exist, but its
/// twelve-bit architectural width is enforced.
public struct RvIOMMUFaultRecord: Equatable, Sendable {
  public let cause: UInt16
  public let processID: UInt32
  public let processValid: Bool
  public let transactionType: RvIOMMUFaultTransactionType
  public let deviceID: UInt32
  public let iotval: UInt64
  public let iotval2: UInt64

  @_semantics("tarwin.context.any")
  public init?(header: UInt64, reserved: UInt64, iotval: UInt64, iotval2: UInt64) {
    guard reserved == 0 else { return nil }
    let cause = header & 0xfff
    let processID = UInt32((header >> 12) & 0xfffff)
    let processValid = header & (UInt64(1) << 32) != 0
    guard processValid || processID == 0,
      let device = UInt32(exactly: (header >> 40) & 0xffffff)
    else { return nil }
    self.cause = UInt16(cause)
    self.processID = processID
    self.processValid = processValid
    transactionType = RvIOMMUFaultTransactionType(rawValue: (header >> 34) & 0x3f)
    deviceID = device
    self.iotval = iotval
    self.iotval2 = iotval2
  }

  @_semantics("tarwin.context.any")
  public var header: UInt64 {
    UInt64(cause) | (UInt64(processID) << 12)
      | (processValid ? UInt64(1) << 32 : 0)
      | (transactionType.rawValue << 34) | (UInt64(deviceID) << 40)
  }
}

private extension RvIOMMUFaultTransactionType {
  var rawValue: UInt64 {
    switch self {
    case .none: return 0
    case .untranslatedInstructionFetch: return 1
    case .untranslatedRead: return 2
    case .untranslatedWrite: return 3
    case .translatedInstructionFetch: return 5
    case .translatedRead: return 6
    case .translatedWrite: return 7
    case .pcieATSRequest: return 8
    case .pcieMessageRequest: return 9
    case .other(let value): return UInt64(value)
    }
  }
}
