/// Intel VT-d scalable-mode page-request servicing (Tarwin §13.12,
/// §19.4 rule 5). A page request is not a DMA fault and not a driver
/// interrupt: it asks the process fault service to establish process pages
/// for one nonzero PASID, after which the kernel answers the exact
/// requester/page-request-group pair through the unit's invalidation queue.
/// The queue consumer here never allocates, sleeps or services the fault
/// itself; it turns the architectural ring into exact validated records and
/// makes consumption exactly once.

/// The response code of a completed VT-d page-request group. The values are
/// the architected page-group-response code bits.
public enum VtdPageResponseStatus: UInt64, Equatable, Sendable {
  /// The process fault service established the requested access.
  case success = 0
  /// The request cannot be satisfied and must not be retried.
  case invalid = 1
  /// Servicing failed or the request was malformed; the device may retry a
  /// later well-formed request but this group is finished as failed.
  case failure = 15
}

/// The visibility state of one page-group-response submission. A response
/// is not an idempotent invalidation: once it may have become visible to
/// the unit, repeating the descriptor could answer the device twice. The
/// token therefore belongs to the serialized response owner. `.refused`
/// means the inputs or pre-submission queue state were definitely rejected
/// before the tail pointer made this response visible, so the same token
/// and descriptor may be submitted again. `.pending` means visibility is
/// uncertain or already achieved; the owner must poll the exact token and
/// must never submit a second copy.
public enum VtdPageResponseSubmission: Equatable, Sendable {
  /// The response and its completion wait definitely executed.
  case complete
  /// The response may be visible or is visible but unfinished. The token
  /// is the exact completion evidence to poll.
  case pending(token: UInt32)
  /// Nothing belonging to this response became visible; retrying the same
  /// submission cannot duplicate it.
  case refused
}

/// Why a VT-d page-service record cannot enter process fault servicing.
public enum VtdPageRequestDefect: Equatable, Sendable {
  /// The unit wrote a descriptor type other than a page request. This is
  /// integrity evidence about the unit/queue, not a request to answer.
  case unsupportedType
  /// Architecture-reserved descriptor bits or trailing words were nonzero.
  case reservedFormat
  /// Tarwin's shared-address composition services only PASID-carrying
  /// requests. A request without PASID-present evidence is never serviced.
  case missingPasid
  /// PASID zero is never a shared-address binding.
  case pasidZero
  /// The PASID is wider than this unit's trusted PASID support.
  case pasidTooWide
  /// Neither read, write nor execute access was requested. A last-page
  /// marker with no access is the architectural stop marker instead.
  case noAccess
  /// A supervisor-privilege request can never enter a user process fault
  /// service. Trusted SVA admission excludes privileged requests, so this is
  /// device misbehavior and is failed rather than serviced.
  case privilegedRequest
  /// The address is not canonical for the widest first-level translation
  /// format this unit can bind.
  case nonCanonicalAddress
  /// The address is not aligned to the process faulting page size.
  case misalignedAddress
}

/// One well-formed VT-d device page request. `tag` is the device's
/// page-request group index; `last` is the architected last-page-in-group
/// mark. The composition uses those fields only to order and complete the
/// group, never as proof of process consent: PASID ownership remains
/// `SvaDomain` evidence.
public struct VtdPageRequest: Equatable, Sendable {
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

/// A malformed or unserviceable VT-d page-service record. Enough
/// architectural identity is retained to answer the exact request group
/// when the record type is answerable; the defect is exact diagnostic
/// evidence.
public struct VtdInvalidPageRequest: Equatable, Sendable {
  public let device: UInt16
  public let pasid: UInt32
  public let pasidPresent: Bool
  public let tag: UInt16
  public let last: Bool
  public let defect: VtdPageRequestDefect

  /// Whether a page-group response has meaning for this record. Unknown
  /// descriptor types are not page-service groups and must not be answered
  /// as if their bit positions were known-valid request fields.
  public var answerable: Bool { defect != .unsupportedType }
}

public enum VtdPageRequestPoll: Equatable, Sendable {
  case empty
  /// lost means the unit dropped at least one earlier record because the
  /// queue filled. This record was still present and has been consumed
  /// exactly once.
  case request(VtdPageRequest, lost: Bool)
  /// A present record was consumed exactly once but must be failed rather
  /// than serviced.
  case invalid(VtdInvalidPageRequest, lost: Bool)
  /// The architectural stop marker. It is consumed exactly once and has no
  /// process fault or page-group response.
  case stopMarker(lost: Bool)
  /// The drained queue had overflowed; the overflow has been acknowledged
  /// and at least one request was lost. Every affected PASID must be treated
  /// conservatively by composition because a faulting device may still be
  /// waiting.
  case lost
  /// Unsupported unit, impossible queue state or unreadable structure
  /// memory. Nothing was consumed.
  case invalidQueue
}

extension VtdDescriptor {
  /// Page Group Response descriptor. The low word carries the requester in
  /// bits 31...16, the response code in bits 15...12, PASID-present in bit 4
  /// and the PASID in bits 51...32; the high word carries the group index
  /// from bit 3. The remaining descriptor words are zero.
  static func pageGroupResponse(
    device: UInt16, pasid: UInt32, pasidPresent: Bool, tag: UInt16,
    status: VtdPageResponseStatus
  ) -> VtdDescriptor {
    VtdDescriptor(
      low: 9 | (pasidPresent ? 1 << 4 : 0) | status.rawValue << 12 | UInt64(device) << 16
        | UInt64(pasid) << 32,
      high: UInt64(tag) << 3)
  }
}

extension VtdScalableUnit {
  private func requestOffset(_ value: UInt64) -> UInt64? {
    value != .max && value & 31 == 0 && value < Self.pageRequestBytes ? value : nil
  }

  private static func canonical(_ address: UInt64, fiveLevel: Bool) -> Bool {
    let width: UInt64 = fiveLevel ? 57 : 48
    let sign = (address >> (width - 1)) & 1
    let upper = sign == 0 ? 0 : UInt64.max >> width
    return address >> width == upper
  }

  /// Acknowledge the page-request interrupt without erasing overflow
  /// evidence. PPR is write-one-to-clear; PRO remains for
  /// `nextPageRequest` to drain and acknowledge exactly once.
  public func acknowledgePageRequestInterrupt<R: VtdRegisters & ~Copyable>(
    registers r: inout R
  ) -> Bool {
    guard servicesPageRequests else { return false }
    let status = r.read32(Reg.pageRequestStatus)
    guard status != .max else { return false }
    if status & 1 == 0 { return true }
    r.write32(Reg.pageRequestStatus, 1)
    let after = r.read32(Reg.pageRequestStatus)
    return after != .max && after & 1 == 0
  }

  /// Consume one page-request descriptor without blocking. The descriptor
  /// is copied before the head pointer advances, and the head advance is
  /// the exactly-once consumption boundary. An overflow is not hidden:
  /// present records are returned with `lost` set, and once the ring is
  /// drained the overflow bit is acknowledged with `.lost` as the only
  /// possible honest evidence for records that never became visible.
  ///
  /// `page` is the process page granule whose alignment composition uses
  /// for fault admission. Tarwin's current x64 shared-address composition
  /// uses 4 KiB process pages; the parameter keeps this parser honest if
  /// that composition grows a larger granule.
  public func nextPageRequest<R: VtdRegisters & ~Copyable, M: VtdTableMemory & ~Copyable>(
    page: UInt64, registers r: inout R, memory: inout M
  ) -> VtdPageRequestPoll {
    guard servicesPageRequests else { return .invalidQueue }
    guard r.read64(Reg.pageQueueAddress) == pageQueue,
      let head = requestOffset(r.read64(Reg.pageQueueHead)),
      let tail = requestOffset(r.read64(Reg.pageQueueTail))
    else { return .invalidQueue }
    let status = r.read32(Reg.pageRequestStatus)
    guard status != .max else { return .invalidQueue }
    let overflow = status & 2 != 0

    if head == tail {
      guard overflow else { return .empty }
      // Hardware stops accepting records at overflow. Acknowledge it only
      // after every present record has been consumed; the lost marker makes
      // the gap explicit.
      r.write32(Reg.pageRequestStatus, 2)
      return .lost
    }

    let slot = pageQueue + head
    guard let low = memory.word(slot), let high = memory.word(slot + 8),
      let trailing = memory.word(slot + 16), let lastWord = memory.word(slot + 24)
    else { return .invalidQueue }
    // The slot is not hardware-live again until the head passes it on a
    // later wrap. Clear it now so a later partial write or memory-inconsistent
    // snapshot cannot reinterpret this consumed record as a new one.
    guard memory.publish(slot, 0), memory.publish(slot + 8, 0),
      memory.publish(slot + 16, 0), memory.publish(slot + 24, 0)
    else { return .invalidQueue }
    r.write64(Reg.pageQueueHead, (head + 32) % Self.pageRequestBytes)

    let type = UInt8(low & 0xff)
    let pasidPresent = low & (1 << 8) != 0
    let device = UInt16(truncatingIfNeeded: low >> 16)
    let pasid = UInt32((low >> 32) & 0xfffff)
    let execute = low & (1 << 52) != 0
    let privileged = low & (1 << 53) != 0
    let read = high & 1 != 0
    let write = high & 2 != 0
    let last = high & 4 != 0
    let tag = UInt16((high >> 3) & 0x1ff)
    let address = high & 0xffff_ffff_ffff_f000
    func invalid(_ defect: VtdPageRequestDefect) -> VtdPageRequestPoll {
      .invalid(
        VtdInvalidPageRequest(
          device: device, pasid: pasid, pasidPresent: pasidPresent, tag: tag,
          last: last, defect: defect),
        lost: overflow)
    }

    guard type == 1 else { return invalid(.unsupportedType) }
    guard low & 0xfe00 == 0, low >> 54 == 0, trailing == 0, lastWord == 0 else {
      return invalid(.reservedFormat)
    }
    if last && !read && !write && !execute { return .stopMarker(lost: overflow) }
    guard pasidPresent else { return invalid(.missingPasid) }
    guard pasid != 0 else { return invalid(.pasidZero) }
    guard pasid >> min(pasidBits, 20) == 0 else { return invalid(.pasidTooWide) }

    var access: SvaPagePermissions = []
    if read { access.insert(.read) }
    if write { access.insert(.write) }
    if execute { access.insert(.execute) }
    guard !access.isEmpty else { return invalid(.noAccess) }
    guard !privileged else { return invalid(.privilegedRequest) }
    guard Self.canonical(address, fiveLevel: fiveLevel) else {
      return invalid(.nonCanonicalAddress)
    }
    guard let service = SvaPageRequest(
      pasid: pasid, address: address, access: access, last: last, page: page)
    else { return invalid(.misalignedAddress) }

    return .request(
      VtdPageRequest(
        device: device, pasid: service.pasid, address: service.address,
        access: service.access, last: service.last, tag: tag),
      lost: overflow)
  }

  /// Fail one consumed malformed or unserviceable request with its exact
  /// architectural identity. Unsupported descriptor types are not
  /// answerable: their bit positions are not a proven page-request group, so
  /// answering them would invent device evidence. The submission result is
  /// exact visibility evidence as described on `VtdPageResponseSubmission`.
  public func failPageRequest<R: VtdRegisters & ~Copyable, M: VtdTableMemory & ~Copyable>(
    _ request: VtdInvalidPageRequest, token: UInt32, registers r: inout R, memory: inout M
  ) -> VtdPageResponseSubmission {
    guard request.answerable else { return .refused }
    return completePageRequest(
      device: request.device, pasid: request.pasid, pasidPresent: request.pasidPresent,
      tag: request.tag, status: .failure, token: token, registers: &r, memory: &memory)
  }

  /// Start one consumed page-request group's answer. `status` must reflect
  /// the whole servicing decision the composition made for the group; this
  /// primitive deliberately does not infer success from a page fault
  /// handler's local outcome. PASID-absent or zero-PASID evidence is admitted
  /// only for failure answers: it is never serviceable shared-address
  /// evidence, but a malformed request still receives its exact architectural
  /// answer rather than leaving the device waiting. A pending result is
  /// completion uncertainty, never permission to submit a second copy.
  public func completePageRequest<R: VtdRegisters & ~Copyable, M: VtdTableMemory & ~Copyable>(
    device: UInt16, pasid: UInt32, pasidPresent: Bool = true, tag: UInt16,
    status: VtdPageResponseStatus, token: UInt32, registers r: inout R, memory: inout M
  ) -> VtdPageResponseSubmission {
    // The response carries PCIe's architected twenty PASID bits regardless
    // of how many of them this unit trusts for translation. A malformed
    // request just beyond the trusted width still needs its exact failure
    // answer; success remains confined to live translation width.
    startPageResponse(
      device: device, pasid: pasid, pasidPresent: pasidPresent, tag: tag,
      status: status, token: token, registers: &r, memory: &memory)
  }

}
