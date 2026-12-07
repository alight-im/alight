/// AMD-Vi enhanced peripheral page-request records, page-response commands
/// and exact sixteen-byte log-ring consumption state (Tarwin §18.1, §18.2 and
/// §22.3). These types are the architecture boundary for shared virtual
/// addressing: they decode what the unit wrote and encode the completion the
/// unit consumes. Binding lifetime, process-fault service, PASID policy,
/// device-group recovery and MMIO publication remain composition work.
///
/// The enhanced record format is mandatory in Tarwin's AMD-Vi shared-
/// addressing profile because it carries the nonzero PASID and permission
/// evidence needed to treat the request as a process memory fault. A malformed
/// record is never corrected or serviced speculatively: hardware can report
/// correlation through an invalid-request event when the architecture permits
/// a failure response; otherwise the record remains machine-integrity evidence.

/// Access facts of one enhanced AMD-Vi page request, translated into the
/// architecture-neutral bit order used by Tarwin's shared-addressing fault
/// service. The values are not the AMD record bit positions; construction
/// through `X64AmdViPageRequest` preserves the architectural encoding in one
/// place and gives composition this exact behavioural form.
public struct X64AmdViPageRequestAccess: OptionSet, Equatable, Sendable {
  public let rawValue: UInt8

  @_semantics("tarwin.context.any")
  public init(rawValue: UInt8) { self.rawValue = rawValue }

  public static let read = Self(rawValue: 1)
  public static let write = Self(rawValue: 2)
  public static let execute = Self(rawValue: 4)
}

/// One exact enhanced AMD-Vi peripheral page-request record. The raw qwords
/// stay available because diagnostics and integrity review must not lose
/// machine evidence when a strict shared-addressing validation rejects the
/// record.
public struct X64AmdViPageRequest: Equatable, Sendable {
  /// First qword bits 63...60 for a page-service request. Every other type is
  /// architectural evidence outside Tarwin's current enhanced-PPR service.
  public static let pageServiceRequestType: UInt8 = 1

  /// Known bits of the architectural twelve-bit flag field. The remaining
  /// bits are not silently interpreted: strict validation rejects them as
  /// unsupported machine evidence rather than guessing whether a future or
  /// malformed unit meant to change the request.
  public static let knownFlagMask: UInt64 = 0x1e6

  public let rawFirst: UInt64
  public let rawAddress: UInt64

  @_semantics("tarwin.context.any")
  public init(first: UInt64, address: UInt64) {
    rawFirst = first
    rawAddress = address
  }

  @_semantics("tarwin.context.any")
  public var requestType: UInt8 { UInt8(rawFirst >> 60) }

  /// PCI function/requester identifier in first-qword bits 15...0.
  @_semantics("tarwin.context.any")
  public var device: UInt16 { UInt16(rawFirst & 0xffff) }

  /// Architectural twenty-bit PASID assembled from bits 31...16 and 45...42.
  /// The split is a wire encoding fact; composition never treats either half
  /// as a complete PASID by itself.
  @_semantics("tarwin.context.any")
  public var pasid: UInt32 {
    UInt32((rawFirst >> 16) & 0xffff) | (UInt32((rawFirst >> 42) & 0xf) << 16)
  }

  /// Page-request group index in bits 40...32. Bit 41 is separately the
  /// last-page indication and is not part of the group index.
  @_semantics("tarwin.context.any")
  public var groupIndex: UInt16 { UInt16((rawFirst >> 32) & 0x1ff) }

  /// Whether this is the final request of its page-request group. A group
  /// response is completed only in response to the group's final request;
  /// intermediate requests still carry fault evidence for the service.
  @_semantics("tarwin.context.any")
  public var lastInGroup: Bool { rawFirst & (UInt64(1) << 41) != 0 }

  /// Architectural flag field bits 59...48, before individual decoding.
  @_semantics("tarwin.context.any")
  public var flags: UInt64 { (rawFirst >> 48) & 0xfff }

  @_semantics("tarwin.context.any")
  public var executeRequested: Bool { flags & 0x002 != 0 }

  @_semantics("tarwin.context.any")
  public var readRequested: Bool { flags & 0x004 != 0 }

  @_semantics("tarwin.context.any")
  public var writeRequested: Bool { flags & 0x020 != 0 }

  /// The architectural user/supervisor fact: true is a user access and false
  /// is a supervisor access. It is evidence, not permission to reach memory.
  @_semantics("tarwin.context.any")
  public var userAccess: Bool { flags & 0x040 != 0 }

  /// Hardware detected a reserved-format violation in the device's request.
  @_semantics("tarwin.context.any")
  public var reservedFormatViolation: Bool { flags & 0x080 != 0 }

  /// The record's guest-nested evidence bit. In the enhanced form Tarwin uses,
  /// this is the indication that the PASID and guest virtual-address facts are
  /// valid service evidence.
  @_semantics("tarwin.context.any")
  public var pasidAndAddressEvidenceValid: Bool { flags & 0x100 != 0 }

  /// Flag bits outside the architectural subset this implementation can
  /// interpret exactly.
  @_semantics("tarwin.context.any")
  public var unsupportedFlagBits: UInt64 { flags & ~Self.knownFlagMask }

  /// The faulting guest address exactly as the record carries it. Strict
  /// service requires it to be page aligned; the raw value remains here even
  /// when it is not.
  @_semantics("tarwin.context.any")
  public var address: UInt64 { rawAddress }

  @_semantics("tarwin.context.any")
  public var pageAlignedAddress: UInt64? {
    rawAddress & 4095 == 0 ? rawAddress : nil
  }

  /// Access facts in Tarwin's architecture-neutral shared-addressing order.
  /// An empty set is still decoded here; strict validation rejects it below.
  @_semantics("tarwin.context.any")
  public var access: X64AmdViPageRequestAccess {
    var value = X64AmdViPageRequestAccess()
    if readRequested { value.insert(.read) }
    if writeRequested { value.insert(.write) }
    if executeRequested { value.insert(.execute) }
    return value
  }
}

/// Why one enhanced PPR record cannot become a process-fault service request.
/// This is validation evidence only; the composition still decides how much of
/// the malformed record can safely be correlated into a failure response and
/// when the unit itself must be treated as untrustworthy.
public enum X64AmdViPageRequestRejection: UInt8, Equatable, Sendable {
  case unsupportedType = 0
  case missingPASIDAndAddressEvidence = 1
  case reservedFormatViolation = 2
  case unsupportedFlagBits = 3
  case unalignedAddress = 4
  case zeroPASID = 5
  case pasidBeyondMachineWidth = 6
  case noAccess = 7
}

/// A strict enhanced page-service request admitted for Tarwin shared virtual
/// addressing. Admission proves only record shape and machine-width fit. It
/// does not prove that the PASID has a live binding, that the process may
/// access the page or that a group response is due yet.
public struct X64AmdViPageServiceRequest: Equatable, Sendable {
  public let device: UInt16
  public let pasid: UInt32
  public let groupIndex: UInt16
  public let lastInGroup: Bool
  public let userAccess: Bool
  public let access: X64AmdViPageRequestAccess
  public let address: UInt64

  @_semantics("tarwin.context.any")
  fileprivate init(record: X64AmdViPageRequest, address: UInt64) {
    device = record.device
    pasid = record.pasid
    groupIndex = record.groupIndex
    lastInGroup = record.lastInGroup
    userAccess = record.userAccess
    access = record.access
    self.address = address
  }
}

/// Validation result of one raw enhanced PPR record. Keeping the strict value
/// and rejection in one sum makes a caller choose evidence deliberately rather
/// than treating nil as a reason to drop machine state without a response.
public enum X64AmdViPageRequestValidation: Equatable, Sendable {
  case service(X64AmdViPageServiceRequest)
  case reject(X64AmdViPageRequestRejection)
}

extension X64AmdViPageRequest {
  /// Validate this record for Tarwin's nonzero-PASID shared-addressing fault
  /// service. `maximumPASIDBits` is intersected machine evidence in the range
  /// 1...20, never a policy maximum invented by the caller. PASID zero remains
  /// invalid here even when machine evidence admits it because requests without
  /// a PASID are DMA traffic, not shared-process page requests.
  @_semantics("tarwin.context.any")
  public func validateForSharedAddressing(
    maximumPASIDBits: UInt8
  ) -> X64AmdViPageRequestValidation {
    guard requestType == Self.pageServiceRequestType else { return .reject(.unsupportedType) }
    guard pasidAndAddressEvidenceValid else { return .reject(.missingPASIDAndAddressEvidence) }
    guard !reservedFormatViolation else { return .reject(.reservedFormatViolation) }
    guard unsupportedFlagBits == 0 else { return .reject(.unsupportedFlagBits) }
    guard let address = pageAlignedAddress else { return .reject(.unalignedAddress) }
    guard pasid != 0 else { return .reject(.zeroPASID) }
    guard maximumPASIDBits != 0, maximumPASIDBits <= 20,
      pasid >> maximumPASIDBits == 0
    else { return .reject(.pasidBeyondMachineWidth) }
    guard !access.isEmpty else { return .reject(.noAccess) }
    return .service(X64AmdViPageServiceRequest(record: self, address: address))
  }
}

/// An INVALID_PPR_REQUEST event record. Hardware uses this event form when it
/// cannot accept a peripheral page request as a valid page-service request.
/// The event preserves correlation fields in the enhanced-PPR positions but
/// uses the event-flag meanings: bit zero is the receive-format violation
/// evidence and bit nine says whether the PASID and guest-address facts are
/// valid. Those bits are not the same meanings as the identically positioned
/// fields of a valid PPR record.
public struct X64AmdViInvalidPageRequestEvent: Equatable, Sendable {
  public let rawFirst: UInt64
  public let rawAddress: UInt64

  @_semantics("tarwin.context.any")
  public init?(first: UInt64, address: UInt64) {
    guard UInt8(first >> 60) == X64AmdViEventCode.invalidPageRequest.rawValue else { return nil }
    rawFirst = first
    rawAddress = address
  }

  @_semantics("tarwin.context.any")
  public var device: UInt16 { UInt16(rawFirst & 0xffff) }

  /// PASID correlation facts in the enhanced-PPR split encoding. They are
  /// valid for response construction only when `pasidAndAddressEvidenceValid`
  /// is set; the raw value remains exact machine evidence either way.
  @_semantics("tarwin.context.any")
  public var pasid: UInt32 {
    UInt32((rawFirst >> 16) & 0xffff) | (UInt32((rawFirst >> 42) & 0xf) << 16)
  }

  @_semantics("tarwin.context.any")
  public var groupIndex: UInt16 { UInt16((rawFirst >> 32) & 0x1ff) }

  @_semantics("tarwin.context.any")
  public var lastInGroup: Bool { rawFirst & (UInt64(1) << 41) != 0 }

  /// Event-flag bit zero. When set, hardware must not be sent a page response
  /// for the malformed request.
  @_semantics("tarwin.context.any")
  public var receiveFormatViolation: Bool { rawFirst & (UInt64(1) << 48) != 0 }

  /// Event-flag bit nine: the PASID and guest-address facts are valid.
  @_semantics("tarwin.context.any")
  public var pasidAndAddressEvidenceValid: Bool {
    rawFirst & (UInt64(1) << 57) != 0
  }

  @_semantics("tarwin.context.any")
  public var address: UInt64 { rawAddress }

  /// Whether AMD-Vi permits a COMPLETE_PPR response for this invalid request.
  /// A receive-format violation suppresses the response entirely; no status
  /// can make such a completion valid.
  @_semantics("tarwin.context.any")
  public var completionPermitted: Bool { !receiveFormatViolation }

  /// The architectural failure response used when hardware permits one. With
  /// valid PASID evidence the response correlates by that PASID. Without it,
  /// the GN-form control is clear and the canonical command carries a zero
  /// PASID field rather than treating ignored correlation bytes as evidence.
  @_semantics("tarwin.context.any")
  public var failureResponse: X64AmdViPageResponse? {
    guard completionPermitted else { return nil }
    return X64AmdViPageResponse(
      device: device,
      pasid: pasidAndAddressEvidenceValid ? pasid : 0,
      groupIndex: groupIndex,
      status: .responseFailure,
      pasidValid: pasidAndAddressEvidenceValid)
  }
}

/// Architectural page-response status in a COMPLETE_PPR command. Values are
/// the PCI page-response meanings carried by AMD-Vi: success asks the device
/// to retry after the fault service populated translation, invalid request
/// means the request itself cannot be serviced, and response failure is the
/// general failure of the group's service. Reserved numeric values are not
/// represented.
public enum X64AmdViPageResponseStatus: UInt8, Equatable, Sendable {
  case success = 0
  case invalidRequest = 1
  case responseFailure = 2
}

/// Canonical COMPLETE_PPR command input. The command is correlated to a
/// device, PASID and nine-bit page-request group. `pasidValid` is the
/// architectural GN-form control: when clear the canonical Tarwin command has
/// a zero PASID field rather than meaningless ignored bytes.
public struct X64AmdViPageResponse: Equatable, Sendable {
  public let device: UInt16
  public let pasid: UInt32
  public let groupIndex: UInt16
  public let status: X64AmdViPageResponseStatus
  public let pasidValid: Bool

  @_semantics("tarwin.context.any")
  public init?(
    device: UInt16,
    pasid: UInt32,
    groupIndex: UInt16,
    status: X64AmdViPageResponseStatus,
    pasidValid: Bool = true
  ) {
    guard pasid < (1 << 20), groupIndex <= 0x1ff else { return nil }
    guard pasidValid || pasid == 0 else { return nil }
    self.device = device
    self.pasid = pasid
    self.groupIndex = groupIndex
    self.status = status
    self.pasidValid = pasidValid
  }

  /// The exact sixteen-byte AMD-Vi command descriptor. Opcode seven occupies
  /// bits 63...60 of the low qword; PASID occupies low-qword bits 51...32;
  /// the GN-form control is high-qword bit two; the group index is high-qword
  /// bits 40...32 and status bits 47...44. All remaining input bits are zero.
  @_semantics("tarwin.context.any")
  public var command: X64AmdViCommand {
    X64AmdViCommand(
      low: UInt64(7) << 60 | UInt64(device) | (pasidValid ? UInt64(pasid) << 32 : 0),
      high: UInt64(groupIndex) << 32 | UInt64(status.rawValue) << 44
        | (pasidValid ? UInt64(1) << 2 : 0))
  }

  /// Decode only the canonical command shape written by this type. Reserved
  /// bits are not ignored because a unit or memory corruption must not be
  /// mistaken for a completion response whose ownership Tarwin understands.
  @_semantics("tarwin.context.any")
  public init?(command: X64AmdViCommand) {
    guard command.low >> 60 == 7 else { return nil }
    guard command.low & 0xffff_0000 == 0,
      command.low & 0x0ff0_0000_0000_0000 == 0
    else { return nil }
    let pasidValid = command.high & 4 != 0
    guard command.high & 3 == 0,
      (command.high >> 3) & 0x1fff_ffff == 0,
      (command.high >> 41) & 7 == 0,
      command.high >> 48 == 0
    else { return nil }
    let pasid = UInt32((command.low >> 32) & 0xf_ffff)
    guard pasidValid || pasid == 0 else { return nil }
    let groupIndex = UInt16((command.high >> 32) & 0x1ff)
    guard let status = X64AmdViPageResponseStatus(
      rawValue: UInt8((command.high >> 44) & 0xf))
    else { return nil }
    self.init(
      device: UInt16(command.low & 0xffff), pasid: pasid, groupIndex: groupIndex,
      status: status, pasidValid: pasidValid)
  }

  /// Whether this response names the exact page-request group of `request`.
  /// The response status is deliberately not part of correlation: success,
  /// invalid request and failure are alternative answers to the same group.
  @_semantics("tarwin.context.any")
  public func correlatesWithGroup(of request: X64AmdViPageServiceRequest) -> Bool {
    device == request.device && pasid == request.pasid && groupIndex == request.groupIndex
      && pasidValid
  }

  /// Whether this response may complete the group at `request`. Architectural
  /// completion waits for the group's last-page indication; matching identity
  /// on an intermediate record is correlation but not yet completion evidence.
  @_semantics("tarwin.context.any")
  public func completes(_ request: X64AmdViPageServiceRequest) -> Bool {
    correlatesWithGroup(of: request) && request.lastInGroup
  }
}

extension X64AmdViCommand {
  /// Construct the command descriptor for one canonical page response.
  @_semantics("tarwin.context.any")
  public static func completePageRequest(_ response: X64AmdViPageResponse) -> Self {
    response.command
  }

  /// Serialize the two little-endian qwords into exactly sixteen bytes of
  /// caller-owned ring memory. A partial or mis-sized destination receives no
  /// bytes; the architectural producer must publish this complete image before
  /// the tail-register write that exposes the command to hardware.
  // Invariant: The guard proved at least sixteen writable bytes at a non-nil
  // base; every fixed byte store below remains within those sixteen bytes.
  @_semantics("tarwin.context.any")
  public func writeImage(
    into storage: UnsafeMutableRawBufferPointer,
    at byteOffset: UInt64
  ) -> Bool {
    guard byteOffset <= UInt64(Int.max), UInt64(storage.count) >= byteOffset + 16,
      let base = storage.baseAddress
    else { return false }
    var value = low.littleEndian
    var offset = Int(byteOffset)
    while offset < Int(byteOffset) + 8 {
      unsafe base.storeBytes(of: UInt8(value & 0xff), toByteOffset: offset, as: UInt8.self)
      value >>= 8
      offset += 1
    }
    value = high.littleEndian
    while offset < Int(byteOffset) + 16 {
      unsafe base.storeBytes(of: UInt8(value & 0xff), toByteOffset: offset, as: UInt8.self)
      value >>= 8
      offset += 1
    }
    return true
  }
}

/// Read one raw sixteen-byte AMD-Vi log record as two little-endian qwords.
/// Returns nil without interpreting anything when the complete record is not
/// inside caller storage. The helper performs no cache, synchronization or
/// overwrite-erratum policy; those are machine and composition facts.
// Invariant: The guard proved sixteen readable bytes at a non-nil base;
// every fixed byte load below remains within those bytes.
@_semantics("tarwin.context.any")
public func x64ReadAmdViLogRecord(
  from storage: UnsafeRawBufferPointer,
  at byteOffset: UInt64
) -> (low: UInt64, high: UInt64)? {
  guard byteOffset <= UInt64(Int.max), UInt64(storage.count) >= byteOffset + 16,
    let base = storage.baseAddress
  else { return nil }
  var low = UInt64(0)
  var high = UInt64(0)
  var index = 0
  while index < 8 {
    low |= UInt64(unsafe base.load(fromByteOffset: Int(byteOffset) + index, as: UInt8.self)) << UInt64(index * 8)
    high |= UInt64(unsafe base.load(fromByteOffset: Int(byteOffset) + 8 + index, as: UInt8.self)) << UInt64(index * 8)
    index += 1
  }
  return (low, high)
}

/// Read one raw enhanced peripheral page-request record. This is byte decoding
/// only; call `validateForSharedAddressing` before treating it as a process
/// fault request.
@_semantics("tarwin.context.any")
public func x64ReadAmdViPageRequest(
  from storage: UnsafeRawBufferPointer,
  at byteOffset: UInt64
) -> X64AmdViPageRequest? {
  guard let record = unsafe x64ReadAmdViLogRecord(from: storage, at: byteOffset) else { return nil }
  return X64AmdViPageRequest(first: record.low, address: record.high)
}

/// Exact software-consumer state of one AMD-Vi sixteen-byte record ring.
/// Event logs and enhanced PPR logs share the same architectural head/tail
/// ring discipline: hardware owns tail, software owns head, offsets are byte
/// offsets and head equal to tail means empty. Hardware stops rather than
/// overwriting a full ring, so the representable producer distance never uses
/// the final nominal position. The cursor validates every register image and
/// changes no state when the image is malformed.
public struct X64AmdViLogCursor: Equatable, Sendable {
  public let capacityEntries: UInt32
  public let byteCapacity: UInt64
  /// Current software-owned byte offset, not yet necessarily published to the
  /// hardware head register after each consumption.
  public private(set) var softwareHeadOffset: UInt64
  private var hardwareTailOffset: UInt64
  private var observedPending: UInt32

  /// Construct the initial architectural state after the ring base and zero
  /// head/tail registers have been programmed. Firmware state is not adopted:
  /// ownership of records already in a firmware ring cannot be proved.
  @_semantics("tarwin.context.any")
  public init(ring: X64AmdViRingBase) {
    capacityEntries = ring.entries
    byteCapacity = UInt64(ring.entries) * 16
    softwareHeadOffset = 0
    hardwareTailOffset = 0
    observedPending = 0
  }

  /// Number of records observed behind the software head after the most
  /// recent valid tail read. New hardware production does not alter this count
  /// until composition deliberately observes another tail image.
  @_semantics("tarwin.context.any")
  public var pendingRecords: UInt32 { observedPending }

  @_semantics("tarwin.context.any")
  public var isEmpty: Bool { observedPending == 0 }

  /// Offset of the oldest unconsumed observed record, or nil when no validly
  /// observed record is pending.
  @_semantics("tarwin.context.any")
  public var nextRecordOffset: UInt64? {
    observedPending == 0 ? nil : softwareHeadOffset
  }

  /// Validate and adopt one hardware tail-register image. The answer is the
  /// exact number of records behind the software head. Nil means malformed
  /// alignment, an offset outside this ring or low reserved bits in the
  /// register; every cursor field is then unchanged so machine corruption is
  /// not laundered into consumption progress.
  @_semantics("tarwin.context.any")
  public mutating func observeTail(_ registerValue: UInt64) -> UInt32? {
    guard registerValue & 15 == 0, registerValue < byteCapacity else { return nil }
    hardwareTailOffset = registerValue
    let byteDistance = (registerValue + byteCapacity - softwareHeadOffset) % byteCapacity
    observedPending = UInt32(byteDistance / 16)
    return observedPending
  }

  /// Consume the oldest observed record and answer the value composition must
  /// publish to the hardware head register. The record bytes must already have
  /// been copied or decoded by the caller. A failed MMIO publication is an
  /// ownership failure: the cursor has advanced exactly once and cannot
  /// reconstruct the prepublication machine state, so composition must repair
  /// or reset the ring rather than consume the record again silently.
  @_semantics("tarwin.context.any")
  public mutating func consumeRecord() -> UInt64? {
    guard observedPending != 0 else { return nil }
    softwareHeadOffset = (softwareHeadOffset + 16) % byteCapacity
    observedPending -= 1
    return softwareHeadOffset
  }

  /// Hardware tail offset accepted by the most recent successful observation.
  /// It is evidence for diagnostics and recovery, never a software-owned
  /// consumption position.
  @_semantics("tarwin.context.any")
  public var observedTailOffset: UInt64 { hardwareTailOffset }
}
