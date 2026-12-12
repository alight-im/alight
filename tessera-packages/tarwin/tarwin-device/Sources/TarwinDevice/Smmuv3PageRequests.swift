/// SMMUv3 page-request queue servicing (Tarwin §13.12, §19.4 rule 5,
/// DeviceKit §10.1). A page request asks the process fault service to
/// establish process pages for one nonzero PASID, after which the kernel
/// answers the exact stream/substream/page-request-group triple through the
/// unit's command queue. The consumer here never allocates, sleeps or
/// services the fault itself; it turns the architectural queue into exact
/// validated records and makes consumption exactly once.

/// The response code of a completed SMMUv3 page-request group. The values
/// are the architected RESP field of CMD_PRI_RESP.
public enum Smmuv3PageResponseStatus: UInt64, Equatable, Sendable {
  /// The group is denied: no requested access was established.
  case deny = 0
  /// Servicing failed or the request was malformed. The group is finished
  /// as failed; a later well-formed request is independent evidence.
  case failure = 1
  /// The process fault service established the requested access.
  case success = 2
}

/// Why a page-request record cannot enter process fault servicing.
public enum Smmuv3PageRequestDefect: Equatable, Sendable {
  /// Architecture-reserved record bits were nonzero.
  case reservedFormat
  /// Tarwin's shared-address composition services only substream-carrying
  /// requests. A record without substream-valid evidence is never serviced.
  case missingPasid
  /// PASID zero is never a shared-address binding.
  case pasidZero
  /// The PASID is wider than this unit's trusted substream support.
  case pasidTooWide
  /// The stream identifier is outside the width routed to this unit. Such a
  /// record is integrity evidence rather than a genuine device request.
  case streamTooWide
  /// Neither read, write nor execute access was requested.
  case noAccess
  /// A privileged request can never enter a user process fault service.
  /// Trusted SVA admission excludes privileged requests, so this is device
  /// misbehavior and is failed rather than serviced.
  case privilegedRequest
  /// The address is not aligned to the process faulting page size.
  case misalignedAddress
}

/// One well-formed SMMUv3 device page request. `group` is the device's
/// page-request-group index; `last` is the architected last-page-in-group
/// mark. The composition uses those fields only to order and complete the
/// group, never as proof of process consent: PASID ownership remains
/// `SvaDomain` evidence.
public struct Smmuv3PageRequest: Equatable, Sendable {
  public let stream: UInt32
  public let pasid: UInt32
  public let address: UInt64
  public let access: SvaPagePermissions
  public let last: Bool
  public let group: UInt16

  /// The portable request to validate against the device's `SvaDomain` for
  /// one process page granule. The granule is repeated here rather than
  /// stored so the architectural record stays exact and immutable.
  public func serviceRequest(page: UInt64) -> SvaPageRequest? {
    SvaPageRequest(pasid: pasid, address: address, access: access, last: last, page: page)
  }
}

/// A malformed or unserviceable SMMUv3 page-request record. Enough
/// architectural identity is retained to answer the exact request group;
/// the defect is exact diagnostic evidence.
public struct Smmuv3InvalidPageRequest: Equatable, Sendable {
  public let stream: UInt32
  public let pasid: UInt32
  public let pasidPresent: Bool
  public let group: UInt16
  public let last: Bool
  public let defect: Smmuv3PageRequestDefect
}

public enum Smmuv3PageRequestPoll: Equatable, Sendable {
  case empty
  /// lost means the unit dropped at least one earlier record because the
  /// queue filled. This record was still present and has been consumed
  /// exactly once.
  case request(Smmuv3PageRequest, lost: Bool)
  /// A present record was consumed exactly once but must be failed rather
  /// than serviced.
  case invalid(Smmuv3InvalidPageRequest, lost: Bool)
  /// The drained queue had overflowed; the overflow has been acknowledged
  /// and at least one request was lost. Every affected PASID must be treated
  /// conservatively by composition because a faulting device may still be
  /// waiting.
  case lost
  /// Unsupported unit, impossible queue state or unreadable structure
  /// memory. Nothing was consumed.
  case invalidQueue
}

extension Smmuv3Unit {
  /// Consume one page-request record without blocking. The record is copied
  /// and its slot cleared before the consumer index advances; that index
  /// write is the exactly-once consumption boundary. Overflow is not hidden:
  /// present records are returned with `lost` set, and once the queue is
  /// drained the overflow position is acknowledged with `.lost` as the only
  /// honest evidence for records that never became visible.
  ///
  /// `page` is the process page granule whose alignment composition uses
  /// for fault admission. Tarwin's current AArch64 shared-address composition
  /// uses 4 KiB process pages; the parameter keeps this parser honest if
  /// that composition grows a larger granule.
  public func nextPageRequest<R: Smmuv3Registers & ~Copyable, M: Smmuv3Memory & ~Copyable>(
    page: UInt64, registers r: inout R, memory: inout M
  ) -> Smmuv3PageRequestPoll {
    guard servicesPageRequests else { return .invalidQueue }
    let base = pageRequestQueue | 1 << 62 | UInt64(pageRequestBits)
    guard r.read64(Smmuv3Reg.pageRequestBase) == base else { return .invalidQueue }
    let producer = r.read32(Smmuv3Reg.pageRequestProd)
    let consumer = r.read32(Smmuv3Reg.pageRequestCons)
    guard producer != .max, consumer != .max else { return .invalidQueue }
    let mask = (UInt32(2) << pageRequestBits) - 1
    let overflow = (producer ^ consumer) >> 31 != 0
    let producerOverflow = producer & (1 << 31)
    let consumerOverflow = consumer & (1 << 31)
    let fill = (producer &- consumer) & mask
    let capacity = UInt32(1) << pageRequestBits
    guard fill <= capacity else { return .invalidQueue }

    if fill == 0 {
      guard overflow else { return .empty }
      // Hardware stops producing at overflow. Acknowledge it only after
      // every present record has been consumed; the lost marker makes the
      // gap explicit.
      r.write32(Smmuv3Reg.pageRequestCons, consumer & mask | producerOverflow)
      return .lost
    }

    let slot = pageRequestQueue + UInt64(consumer & (mask >> 1)) * 16
    guard let low = memory.word(slot), let high = memory.word(slot + 8) else {
      return .invalidQueue
    }
    // The slot is not hardware-live again until the consumer passes it on a
    // later wrap. Clear it now so a later partial write or inconsistent
    // memory snapshot cannot reinterpret this consumed record as a new one.
    guard memory.publish(slot, 0), memory.publish(slot + 8, 0) else {
      return .invalidQueue
    }
    // Preserve the consumer overflow bit until the drain is empty. This is
    // the architectural acknowledgement boundary and keeps loss evidence on
    // every already-present record rather than only the first one consumed.
    r.write32(Smmuv3Reg.pageRequestCons, (consumer &+ 1) & mask | consumerOverflow)

    let stream = UInt32(truncatingIfNeeded: low)
    let pasid = UInt32((low >> 32) & 0xfffff)
    let pasidPresent = low & (1 << 63) != 0
    let last = low & (1 << 62) != 0
    let group = UInt16(high & 0x1ff)
    let address = high & 0xffff_ffff_ffff_f000
    func invalid(_ defect: Smmuv3PageRequestDefect) -> Smmuv3PageRequestPoll {
      .invalid(
        Smmuv3InvalidPageRequest(
          stream: stream, pasid: pasid, pasidPresent: pasidPresent, group: group,
          last: last, defect: defect),
        lost: overflow)
    }

    guard (low >> 52) & 0x3f == 0, (high >> 9) & 7 == 0 else {
      return invalid(.reservedFormat)
    }
    guard valid(stream) else { return invalid(.streamTooWide) }
    guard pasidPresent else { return invalid(.missingPasid) }
    guard pasid != 0 else { return invalid(.pasidZero) }
    guard pasid >> min(substreamBits, 20) == 0 else { return invalid(.pasidTooWide) }

    var access: SvaPagePermissions = []
    if low & (1 << 60) != 0 { access.insert(.read) }
    if low & (1 << 61) != 0 { access.insert(.write) }
    if low & (1 << 59) != 0 { access.insert(.execute) }
    guard !access.isEmpty else { return invalid(.noAccess) }
    guard low & (1 << 58) == 0 else { return invalid(.privilegedRequest) }
    guard let service = SvaPageRequest(
      pasid: pasid, address: address, access: access, last: last, page: page)
    else { return invalid(.misalignedAddress) }

    return .request(
      Smmuv3PageRequest(
        stream: stream, pasid: service.pasid, address: service.address,
        access: service.access, last: service.last, group: group),
      lost: overflow)
  }

  /// Fail one consumed malformed or unserviceable request with its exact
  /// architectural identity. true means the fire-and-forget response became
  /// hardware-visible through producer-index publication; false means it was
  /// definitely not published and the same response may be retried.
  public func failPageRequest<R: Smmuv3Registers & ~Copyable, M: Smmuv3Memory & ~Copyable>(
    _ request: Smmuv3InvalidPageRequest, registers r: inout R, memory: inout M
  ) -> Bool {
    completePageRequest(
      stream: request.stream, pasid: request.pasid, pasidPresent: request.pasidPresent,
      group: request.group, status: .failure, registers: &r, memory: &memory)
  }

  /// Answer one consumed page-request group. `status` must reflect the whole
  /// servicing decision the composition made for the group; this primitive
  /// deliberately does not infer success from a page fault handler's local
  /// outcome. PASID-absent or zero-PASID evidence is admitted only for
  /// failure or denial: it is never serviceable shared-address evidence, but
  /// a malformed request still receives its exact architectural answer rather
  /// than leaving the device waiting.
  ///
  /// PRI responses are fire-and-forget commands. Unlike invalidation this
  /// function does not append a completion sync: that sync says nothing extra
  /// about the response and would serialize the fault service behind command
  /// completion unnecessarily. true means the response became hardware-visible
  /// by the producer-index publication. false means it was not published — the
  /// inputs were impossible, the queue was full or latched in error, or
  /// structure memory refused the write — so the same response may be retried;
  /// a half-written invisible slot is overwritten by that retry before the
  /// producer can expose it.
  public func completePageRequest<R: Smmuv3Registers & ~Copyable, M: Smmuv3Memory & ~Copyable>(
    stream: UInt32, pasid: UInt32, pasidPresent: Bool = true, group: UInt16,
    status: Smmuv3PageResponseStatus, registers r: inout R, memory: inout M
  ) -> Bool {
    // The response carries PCIe's architected twenty PASID bits regardless
    // of how many of them this unit trusts for translation. A malformed
    // request just beyond the trusted width still needs its exact failure
    // answer; success remains confined to the translation width.
    guard servicesPageRequests, valid(stream), pasid < 1 << 20, group <= 0x1ff,
      pasidPresent || status != .success, pasid != 0 || status != .success,
      status != .success || pasid >> min(substreamBits, 20) == 0
    else { return false }
    let producer = r.read32(Smmuv3Reg.commandProd)
    let consumer = r.read32(Smmuv3Reg.commandCons)
    guard producer != .max, consumer != .max else { return false }
    let mask = (UInt32(2) << commandBits) - 1
    guard producer & ~mask == 0, consumer & ~mask == 0 else { return false }
    // A latched command error stops architectural consumption until the
    // serialized invalidation owner recovers it. Do not claim visibility for
    // a response queued behind evidence this primitive does not own.
    guard (r.read32(Smmuv3Reg.gerror) ^ r.read32(Smmuv3Reg.gerrorN)) & 1 == 0 else {
      return false
    }
    let fill = (producer &- consumer) & mask
    guard fill < UInt32(1) << commandBits else { return false }
    let slot = commands + UInt64(producer & (mask >> 1)) * 16
    let response = Smmuv3Command.pageResponse(
      stream, pasidPresent ? pasid : nil, group, status.rawValue)
    guard memory.publish(slot, response.low), memory.publish(slot + 8, response.high)
    else { return false }
    r.write32(Smmuv3Reg.commandProd, (producer &+ 1) & mask)
    return true
  }
}
