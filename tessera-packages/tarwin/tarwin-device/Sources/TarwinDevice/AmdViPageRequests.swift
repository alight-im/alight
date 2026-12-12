/// AMD-Vi peripheral page-request servicing (Tarwin §13.12, §19.4 rule 5,
/// DeviceKit §10.1). A device page request is not a DMA fault and not a
/// driver interrupt: it asks the process fault service to establish process
/// pages for one nonzero PASID, after which the kernel answers the exact
/// device/tag pair through the unit's command queue. The log consumer here
/// never allocates, sleeps or services the fault itself; it turns the
/// architectural ring into exact validated records and makes consumption
/// exactly once.

/// The response status of a completed AMD-Vi page request. The values are
/// the architected response-code low bits used by COMPLETE_PPR_REQUEST.
public enum AmdViPageResponseStatus: UInt64, Equatable, Sendable {
  /// The process fault service established the requested access.
  case success = 0
  /// The request cannot be satisfied and must not be retried.
  case invalid = 1
  /// Servicing failed or the request was malformed; the device may retry a
  /// later well-formed request but this group is finished as failed.
  case failure = 2
}

/// Why a page-service record cannot enter process fault servicing.
public enum AmdViPageRequestDefect: Equatable, Sendable {
  /// The unit wrote a record type other than a page service request. This is
  /// integrity evidence about the unit/log, not a request to answer.
  case unsupportedType
  /// The record's architecture-reserved format bit was set.
  case reservedFormat
  /// The record does not carry a valid guest PASID.
  case missingGuestPasid
  /// PASID zero is never a shared-address binding.
  case pasidZero
  /// The PASID is wider than this unit's trusted PASID support.
  case pasidTooWide
  /// Neither read, write nor execute access was requested.
  case noAccess
  /// A supervisor-privilege request can never enter a user process fault
  /// service. Trusted SVA admission excludes privileged requests, so this is
  /// device misbehavior and is failed rather than serviced.
  case privilegedRequest
  /// The address is not aligned to the process faulting page size.
  case misalignedAddress
}

/// One well-formed device page request. `tag` is the device's page-request
/// group index; `last` is the architected last-page-in-group mark. The
/// composition uses those fields only to order and complete the group, never
/// as proof of process consent: PASID ownership remains `SvaDomain` evidence.
public struct AmdViPageRequest: Equatable, Sendable {
  public let device: UInt16
  public let pasid: UInt32
  public let address: UInt64
  public let access: SvaPagePermissions
  public let last: Bool
  public let tag: UInt16

  /// The portable request to validate against the device's `SvaDomain` for
  /// one process page granule. The granule is repeated here rather than
  /// stored so the architectural record stays exact and immutable.
  public func serviceRequest(page: UInt64) -> SvaPageRequest? {
    SvaPageRequest(pasid: pasid, address: address, access: access, last: last, page: page)
  }
}

/// A malformed or unserviceable page-service record. Enough architectural
/// identity is retained to answer the exact request group when the record
/// type is answerable; the defect is exact diagnostic evidence.
public struct AmdViInvalidPageRequest: Equatable, Sendable {
  public let device: UInt16
  public let pasid: UInt32
  public let tag: UInt16
  public let last: Bool
  public let defect: AmdViPageRequestDefect

  /// Whether COMPLETE_PPR_REQUEST has meaning for this record. Unknown
  /// record types are not page-service groups and must not be answered as if
  /// their bit positions were known-valid request fields.
  public var answerable: Bool { defect != .unsupportedType }
}

public enum AmdViPageRequestPoll: Equatable, Sendable {
  case empty
  /// lost means the unit dropped at least one earlier record because the log
  /// filled. This record was still present and has been consumed exactly once.
  case request(AmdViPageRequest, lost: Bool)
  /// Hardware published the tail before the record reached memory (the
  /// architectural AMD erratum Linux models as erratum 733). Nothing was
  /// consumed; poll again. This is distinct from empty because a record slot
  /// is already outstanding.
  case pending
  /// A present record was consumed exactly once but must be failed rather
  /// than serviced.
  case invalid(AmdViInvalidPageRequest, lost: Bool)
  /// The drained log had overflowed; logging has been restarted and at least
  /// one request was lost. Every affected PASID must be treated conservatively
  /// by composition because a faulting device may still be waiting.
  case lost
  /// Unsupported unit, impossible ring state or unreadable structure memory.
  /// Nothing was consumed.
  case invalidLog
}

extension AmdViCommand {
  /// COMPLETE_PPR_REQUEST. The low command word carries the requester in
  /// bits 15...0, the type in bits 63...60 and the PASID in bits 51...32.
  /// The high word carries the PASID-valid bit, then the tag in
  /// bits 40...32 and response status in bits 47...44. Tarwin uses PASID-
  /// carrying guest translation for every serviced SVA binding, so the
  /// response always carries the PASID.
  static func completePageRequest(
    device: UInt16, pasid: UInt32, tag: UInt16, status: AmdViPageResponseStatus
  ) -> AmdViCommand {
    AmdViCommand(
      low: 7 << 60 | UInt64(pasid) << 32 | UInt64(device),
      high: 1 << 2 | UInt64(tag) << 32 | status.rawValue << 44)
  }
}

extension AmdViUnit {
  /// The exact visibility state of one non-idempotent page-group response.
  /// Unlike invalidation commands, a visible response must never be written
  /// a second time merely because its completion wait timed out.
  enum PageResponseSubmission: Equatable {
    /// The response and its completion wait completed definitely.
    case complete
    /// The response never entered the hardware-visible command ring, so the
    /// same response can be submitted again without duplication.
    case notVisible
    /// The response entered the hardware-visible ring but its completion is
    /// uncertain. Only completion in the same command-ring recovery epoch may
    /// be polled; a reset makes execution permanently unknowable rather than
    /// proof or permission to duplicate.
    case uncertain(recoveryEpoch: UInt64)
  }

  private func requestOffset(_ value: UInt64) -> UInt64? {
    value != .max && value & 15 == 0 && value < Self.requestBytes ? value : nil
  }

  /// Acknowledge the page-request-log interrupt without erasing overflow
  /// evidence. AMD's ERBT1312 erratum can leave the interrupt bit set after a
  /// write-one-to-clear acknowledgement, so the bit is read back and clearing
  /// retried until the platform deadline. Overflow remains for
  /// `nextPageRequest` to drain and restart exactly once.
  public func acknowledgePageRequestInterrupt<R: AmdViRegisters & ~Copyable>(
    registers r: inout R
  ) -> Bool {
    guard servicesPageRequests else { return false }
    while true {
      let before = r.read64(Reg.status)
      guard before != .max else { return false }
      if before & Status.pageRequestInterruptStatus == 0 { return true }
      r.write64(Reg.status, Status.pageRequestInterruptStatus)
      let after = r.read64(Reg.status)
      guard after != .max else { return false }
      if after & Status.pageRequestInterruptStatus == 0 { return true }
      if r.expired() { return false }
    }
  }

  /// Consume one peripheral page-service record without blocking. The record
  /// is copied before the head pointer advances, and the head advance is the
  /// exactly-once consumption boundary. An overflow is not hidden: present
  /// records are still returned with `lost` set, and once the ring is drained
  /// logging is restarted with `.lost` as the only possible honest evidence.
  ///
  /// `page` is the process page granule whose alignment composition uses for
  /// fault admission. Tarwin's current AMD shared-address composition uses
  /// four-level 4 KiB process pages; the parameter keeps this parser honest
  /// if that composition grows a larger granule.
  public func nextPageRequest<R: AmdViRegisters & ~Copyable, M: AmdViMemory & ~Copyable>(
    page: UInt64, registers r: inout R, memory: inout M
  ) -> AmdViPageRequestPoll {
    guard servicesPageRequests else { return .invalidLog }
    let status = r.read64(Reg.status)
    guard status != .max, let head = requestOffset(r.read64(Reg.pageRequestHead)),
      let tail = requestOffset(r.read64(Reg.pageRequestTail))
    else { return .invalidLog }
    let overflow = status & Status.pageRequestOverflow != 0

    if head == tail {
      guard overflow else { return .empty }
      let control = r.read64(Reg.control)
      guard control != .max else { return .invalidLog }
      // A full log stops logging. Restart it only after every present record
      // has been consumed; the lost marker makes the gap explicit.
      r.write64(Reg.control, control & ~Control.pageRequestLog)
      r.write64(Reg.status, Status.pageRequestOverflow)
      r.write64(Reg.control, control | Control.pageRequestLog)
      return .lost
    }

    guard let low = memory.word(requests + head), let high = memory.word(requests + head + 8)
    else { return .invalidLog }
    let type = UInt8(low >> 60)
    if type == 0 && high == 0 { return .pending }
    // The slot is not hardware-live again until the head passes it on a
    // later wrap. Clear it now: otherwise a tail-before-data erratum after
    // wrap would reinterpret this stale record as a new one. Consumption is
    // still exactly once because the head moves only after the clearing
    // stores are definite.
    guard memory.publish(requests + head, 0), memory.publish(requests + head + 8, 0)
    else { return .invalidLog }
    r.write64(Reg.pageRequestHead, (head + 16) % Self.requestBytes)

    let flags = UInt16((low >> 48) & 0xfff)
    let device = UInt16(truncatingIfNeeded: low)
    let pasid = UInt32((low >> 16) & 0xffff) | UInt32((low >> 42) & 0xf) << 16
    let tag = UInt16((low >> 32) & 0x1ff)
    let last = low & (1 << 41) != 0
    func invalid(_ defect: AmdViPageRequestDefect) -> AmdViPageRequestPoll {
      .invalid(
        AmdViInvalidPageRequest(
          device: device, pasid: pasid, tag: tag, last: last, defect: defect),
        lost: overflow)
    }

    guard type == 1 else { return invalid(.unsupportedType) }
    guard flags & 0x0080 == 0 else { return invalid(.reservedFormat) }
    guard flags & 0x0100 != 0 else { return invalid(.missingGuestPasid) }
    guard pasid != 0 else { return invalid(.pasidZero) }
    guard pasid >> min(pasidBits, 20) == 0 else { return invalid(.pasidTooWide) }

    var access: SvaPagePermissions = []
    if flags & 0x0004 != 0 { access.insert(.read) }
    if flags & 0x0020 != 0 { access.insert(.write) }
    if flags & 0x0002 != 0 { access.insert(.execute) }
    guard !access.isEmpty else { return invalid(.noAccess) }
    guard flags & 0x0040 != 0 else { return invalid(.privilegedRequest) }
    guard let service = SvaPageRequest(
      pasid: pasid, address: high, access: access, last: last, page: page)
    else { return invalid(.misalignedAddress) }

    return .request(
      AmdViPageRequest(
        device: device, pasid: service.pasid, address: service.address,
        access: service.access, last: service.last, tag: tag),
      lost: overflow)
  }

  /// Fail one consumed malformed or unserviceable request with its exact
  /// architectural identity. Unsupported record types are not answerable:
  /// their bit positions are not a proven page-request group, so answering
  /// them would invent device evidence. true means the command completed.
  /// For answerable evidence, this stateless compatibility primitive has
  /// discarded the visibility distinction when it returns false; the caller
  /// must therefore treat the response as potentially visible and must not
  /// write another response for the same identity. Production retirement
  /// uses `AmdViPageRequestService`, which retains that distinction.
  public func failPageRequest<R: AmdViRegisters & ~Copyable, M: AmdViMemory & ~Copyable>(
    _ request: AmdViInvalidPageRequest, registers r: inout R, memory: inout M
  ) -> Bool {
    guard request.answerable else { return false }
    return completePageRequest(
      device: request.device, pasid: request.pasid, tag: request.tag, status: .failure,
      registers: &r, memory: &memory)
  }

  /// Submit one response while preserving whether it crossed the command-
  /// ring visibility boundary. Internal because ownership of `.uncertain`
  /// state is part of the serialized page-request service; a stateless caller
  /// cannot safely distinguish a retryable pre-visible refusal from a visible
  /// command whose completion merely timed out.
  func submitPageRequestResponse<R: AmdViRegisters & ~Copyable, M: AmdViMemory & ~Copyable>(
    device: UInt16, pasid: UInt32, tag: UInt16, status: AmdViPageResponseStatus,
    registers r: inout R, memory: inout M
  ) -> PageResponseSubmission {
    guard servicesPageRequests, valid(device), pasid < 1 << 20,
      tag <= 0x1ff, pasid != 0 || status == .failure,
      status != .success || pasid >> min(pasidBits, 20) == 0
    else { return .notVisible }
    // This read happens before any part of the response is written, so its
    // failure is a definite pre-visible refusal rather than uncertainty.
    guard let recoveryEpoch = memory.word(completion + 16) else { return .notVisible }
    switch executeDetailed(
      .completePageRequest(device: device, pasid: pasid, tag: tag, status: status), nil,
      registers: &r, memory: &memory)
    {
    case .complete: return .complete
    case .notVisible: return .notVisible
    case .uncertain: return .uncertain(recoveryEpoch: recoveryEpoch)
    }
  }

  /// Poll completion of the already visible response whose serialized owner
  /// is waiting on the command ring. The shared generation word remains
  /// sufficient proof because no later batch can enter the ring until this
  /// response's wait has been observed; commands before that wait complete in
  /// ring order. A newer batch can delay the proof by replacing the expected
  /// generation, never create it for this response. Polling writes no second
  /// response.
  func settlePageRequestResponse<R: AmdViRegisters & ~Copyable, M: AmdViMemory & ~Copyable>(
    recoveryEpoch: UInt64, registers r: inout R, memory: inout M
  ) -> Bool {
    guard memory.word(completion + 16) == recoveryEpoch else { return false }
    return settled(&r, &memory) != nil
  }

  /// Answer one consumed page-request group. `status` must reflect the whole
  /// servicing decision the composition made for the group; this primitive
  /// deliberately does not infer success from a page fault handler's local
  /// outcome. PASID zero is admitted only for `.failure`: it is never a
  /// serviceable shared-address binding, but a malformed or unbound request
  /// that named zero still receives its exact architectural answer rather
  /// than leaving the device waiting.
  ///
  /// This compatibility primitive reports only definite completion. A false
  /// answer can be uncertain after the command became visible, so production
  /// retirement uses `AmdViPageRequestService`, whose state machine polls a
  /// visible response instead of duplicating it.
  public func completePageRequest<R: AmdViRegisters & ~Copyable, M: AmdViMemory & ~Copyable>(
    device: UInt16, pasid: UInt32, tag: UInt16, status: AmdViPageResponseStatus,
    registers r: inout R, memory: inout M
  ) -> Bool {
    submitPageRequestResponse(
      device: device, pasid: pasid, tag: tag, status: status,
      registers: &r, memory: &memory) == .complete
  }
}
