// RISC-V IOMMU page-request servicing (Tarwin §13.12, §19.4 rule 5).
// A page request is not a DMA fault and not a driver interrupt: it asks the
// process fault service to establish process pages for one nonzero PASID,
// after which the kernel answers the exact device/page-request-group pair
// through the unit's command queue. The queue consumer here never allocates,
// sleeps or services the fault itself; it turns the architectural ring into
// exact validated records and makes consumption exactly once.

/// The response code of a completed RISC-V page-request group. The values
/// are the architected PRG-response code bits.
public enum RiscvIommuPageResponseStatus: UInt64, Equatable, Sendable {
  /// The process fault service established the requested access.
  case success = 0
  /// The request cannot be satisfied and must not be retried.
  case invalid = 1
  /// Servicing failed or the request was malformed; the device may retry a
  /// later well-formed request but this group is finished as failed.
  case failure = 15
}

/// Why a RISC-V page-service record cannot enter process fault servicing.
public enum RiscvIommuPageRequestDefect: Equatable, Sendable {
  /// Architecture-reserved record bits were nonzero, or privilege/execute
  /// bits were nonzero in a record that did not carry a PASID. The PID bits
  /// themselves are architecturally invalid and ignored when PV is clear.
  case reservedFormat
  /// Tarwin's shared-address composition services only PASID-carrying
  /// requests. A request without PASID-present evidence is never serviced.
  case missingPasid
  /// PASID zero is never a shared-address binding.
  case pasidZero
  /// The PASID is wider than this unit's trusted process-ID support.
  case pasidTooWide
  /// The device ID is wider than the platform ID width routed to this unit.
  /// No trusted response can be encoded for it.
  case deviceTooWide
  /// Neither read, write nor execute access was requested. A last-page
  /// marker with no access is the architectural stop marker instead.
  case noAccess
  /// A supervisor-privilege request can never enter a user process fault
  /// service. Trusted SVA admission excludes privileged requests, so this is
  /// device misbehavior and is failed rather than serviced.
  case privilegedRequest
  /// The address is not aligned to the process faulting page size.
  case misalignedAddress
}

/// One well-formed RISC-V IOMMU device page request. `group` is the device's
/// page-request-group index; `last` is the architected last-page-in-group
/// mark. The composition uses those fields only to order and complete the
/// group, never as proof of process consent: PASID ownership remains
/// `SvaDomain` evidence.
public struct RiscvIommuPageRequest: Equatable, Sendable {
  public let device: UInt32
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

/// A malformed or unserviceable RISC-V page-service record. Enough
/// architectural identity is retained to answer the exact request group
/// when its device ID belongs to this unit; the defect is exact diagnostic
/// evidence.
public struct RiscvIommuInvalidPageRequest: Equatable, Sendable {
  public let device: UInt32
  public let pasid: UInt32
  public let pasidPresent: Bool
  public let group: UInt16
  public let last: Bool
  public let defect: RiscvIommuPageRequestDefect

  /// Whether a page-group response has meaning for this record. A device
  /// outside the routed width cannot be encoded in a trusted response.
  public var answerable: Bool { defect != .deviceTooWide }
}

public enum RiscvIommuPageRequestPoll: Equatable, Sendable {
  case empty
  /// lost means the unit dropped at least one earlier record because the
  /// queue filled. This record was still present and has been consumed
  /// exactly once.
  case request(RiscvIommuPageRequest, lost: Bool)
  /// A present record was consumed exactly once but must be failed rather
  /// than serviced.
  case invalid(RiscvIommuInvalidPageRequest, lost: Bool)
  /// The architectural stop marker. It is consumed exactly once and has no
  /// process fault or page-group response.
  case stopMarker(lost: Bool)
  /// The drained queue had overflowed; the overflow has been acknowledged
  /// and at least one request was lost. Every affected PASID must be treated
  /// conservatively by composition because a faulting device may still be
  /// waiting.
  case lost
  /// Impossible queue state, queue memory failure or unreadable memory.
  /// Nothing was consumed.
  case invalidQueue
}

extension RiscvIommuUnit {
  /// Route the page-request queue's interrupt to one MSI. The composition
  /// names the vector, the 4-byte-aligned message address inside the
  /// unit's physical width and the message data its interrupt controller
  /// expects; the kernel programs exactly the architectural sequence:
  /// mask the table entry, replace address and data and prove all three
  /// read back, assign the page-request cause to the vector and prove that
  /// WARL field read back, arm the queue's interrupt enable, and only then
  /// unmask the vector. The queue must already be running and not yet
  /// interrupt-enabled: changing a live route would make the old and new
  /// messages indistinguishable evidence. Wire-signaled-only units, and a
  /// unit currently selected for wire signaling, never carry this
  /// configuration. Returns false on any malformed or refused evidence with
  /// no message made visible.
  public func routePageRequestInterrupt<R: RiscvIommuRegisters & ~Copyable>(
    vector: UInt32, address: UInt64, data: UInt32, registers r: inout R
  ) -> Bool {
    // One of sixteen table entries; the message address is exactly the
    // architectural 4-aligned shape inside the unit's physical width. The
    // unit must have a live page-request queue and be selected for message
    // signaling (fctl.WSI clear), not merely be capable of it.
    guard servicesPageRequests, msiInterrupts, vector < 16, address & 3 == 0,
      address >> physicalBits == 0, r.read32(Reg.featureControl) & 2 == 0
    else { return false }
    let queueControl = r.read32(Reg.pageRequestControl)
    guard queueControl != .max, queueControl & 1 != 0, queueControl & (1 << 16) != 0,
      queueControl & (1 << 17) == 0, queueControl & 2 == 0
    else { return false }
    let entry = Reg.msiTable + vector * 16
    let addressLow = UInt32(truncatingIfNeeded: address)
    let addressHigh = UInt32(truncatingIfNeeded: address >> 32)
    // Mask first: the architecture permits a vector to be shared, so an
    // already-live user of the vector never observes a half-replaced message
    // shape. Address/data are WARL; if the unit cannot carry the exact
    // message the interrupt controller needs, the entry stays masked and no
    // cause is assigned.
    r.write32(entry + 12, 1)
    r.write32(entry, addressLow)
    r.write32(entry + 4, addressHigh)
    r.write32(entry + 8, data)
    guard r.read32(entry) == addressLow, r.read32(entry + 4) == addressHigh,
      r.read32(entry + 8) == data, r.read32(entry + 12) & 1 == 1
    else { return false }
    let cause = r.read64(Reg.causeVector)
    guard cause != .max else { return false }
    let wanted = cause & ~(UInt64(0xf) << 12) | UInt64(vector) << 12
    r.write64(Reg.causeVector, wanted)
    let selected = r.read64(Reg.causeVector)
    guard selected != .max, selected & (UInt64(0xf) << 12) == UInt64(vector) << 12
    else { return false }
    // Armed before unmasking: pie joins the already-enabled queue without
    // touching the error evidence bits, which are write-one-to-clear. A
    // pending condition cannot produce a message until the vector mask is
    // cleared in the final step.
    r.write32(Reg.pageRequestControl, queueControl & 1 | 2)
    guard r.read32(Reg.pageRequestControl) & 2 != 0 else {
      // The write may have taken effect even though the proof read failed.
      // Keep the pre-visible route fail-closed rather than leaving an
      // interrupt enable behind a vector this routine never unmasked.
      r.write32(Reg.pageRequestControl, queueControl & 1)
      return false
    }
    r.write32(entry + 12, 0)
    guard r.read32(entry + 12) & 1 == 0 else {
      // The architecture makes this mask writable. If the implementation
      // evidence contradicts that, leave the queue exactly as pollable as it
      // was rather than with an interrupt enable that can never deliver.
      r.write32(Reg.pageRequestControl, queueControl & 1)
      return false
    }
    return true
  }

  /// Consume one page-request interrupt notification: true exactly when
  /// the pending bit was set, cleared by the architectural write of one.
  /// The service still polls the ring; the interrupt is only the prompt.
  public func consumePageRequestInterrupt<R: RiscvIommuRegisters & ~Copyable>(
    registers r: inout R
  ) -> Bool {
    let pending = r.read32(Reg.interruptPending)
    guard servicesPageRequests, pending != .max, pending & (1 << 3) != 0 else {
      return false
    }
    r.write32(Reg.interruptPending, 1 << 3)
    return true
  }

  /// Consume one page-request record without blocking. The record is copied
  /// before the head index advances, and the head advance is the
  /// exactly-once consumption boundary. An overflow is not hidden: present
  /// records are returned with `lost` set, and once the ring is drained the
  /// overflow bit is acknowledged with `.lost` as the only possible honest
  /// evidence for records that never became visible.
  ///
  /// `page` is the process page granule whose alignment composition uses
  /// for fault admission. The parser deliberately does not infer a process
  /// translation width: the PASID's installed process context owns that
  /// evidence, and an unserviceable address fails through the ordinary
  /// group response rather than being silently discarded.
  public func nextPageRequest<R: RiscvIommuRegisters & ~Copyable, M: RiscvIommuMemory & ~Copyable>(
    page: UInt64, registers r: inout R, memory: inout M
  ) -> RiscvIommuPageRequestPoll {
    guard servicesPageRequests else { return .invalidQueue }
    let expectedBase = Self.number(pageRequests) | 7
    guard r.read64(Reg.pageRequestBase) == expectedBase else { return .invalidQueue }
    let head = r.read32(Reg.pageRequestHead)
    let tail = r.read32(Reg.pageRequestTail)
    guard head < Self.pageRequestSlots, tail < Self.pageRequestSlots else { return .invalidQueue }
    let control = r.read32(Reg.pageRequestControl)
    guard control != .max, control & 1 != 0, control & (1 << 16) != 0,
      control & (1 << 17) == 0
    else { return .invalidQueue }
    // A queue-memory fault means the IOMMU discarded a store and stopped
    // producing. Unlike overflow, present bytes are not trustworthy as an
    // architectural prefix, so the unit is integrity evidence, not a ring
    // that software may reinterpret and consume.
    guard control & (1 << 8) == 0 else { return .invalidQueue }
    let overflow = control & (1 << 9) != 0

    if head == tail {
      guard overflow else { return .empty }
      // Hardware stops accepting records at overflow. Acknowledge it only
      // after every present record has been consumed; the lost marker makes
      // the gap explicit. The write preserves only the RW enable/interrupt
      // bits and RW1C-clears the overflow bit.
      r.write32(Reg.pageRequestControl, 1 | (control & 2) | 1 << 9)
      let after = r.read32(Reg.pageRequestControl)
      guard after != .max, after & 1 != 0, after & (1 << 16) != 0,
        after & (1 << 9) == 0
      else { return .invalidQueue }
      return .lost
    }

    let slot = pageRequests + UInt64(head) * 16
    guard let low = memory.word(slot), let payload = memory.word(slot + 8) else {
      return .invalidQueue
    }
    // The slot is not hardware-live again until the head passes it on a
    // later wrap. Clear it now so a later partial write or memory-inconsistent
    // snapshot cannot reinterpret this consumed record as a new one.
    guard memory.publish(slot, 0), memory.publish(slot + 8, 0) else { return .invalidQueue }
    r.write32(Reg.pageRequestHead, (head + 1) % Self.pageRequestSlots)

    let pasidPresent = low & (1 << 32) != 0
    // PID is valid only when PV is set. It is ignored, not reinterpreted as
    // reserved format evidence, in a record without PASID.
    let pasid = pasidPresent ? UInt32((low >> 12) & 0xfffff) : 0
    let privileged = low & (1 << 33) != 0
    let execute = low & (1 << 34) != 0
    let device = UInt32((low >> 40) & 0xff_ffff)
    let read = payload & 1 != 0
    let write = payload & 2 != 0
    let last = payload & 4 != 0
    let group = UInt16((payload >> 3) & 0x1ff)
    let address = payload & 0xffff_ffff_ffff_f000
    func invalid(_ defect: RiscvIommuPageRequestDefect) -> RiscvIommuPageRequestPoll {
      .invalid(
        RiscvIommuInvalidPageRequest(
          device: device, pasid: pasid, pasidPresent: pasidPresent, group: group,
          last: last, defect: defect),
        lost: overflow)
    }

    guard low & 0xfff == 0, (low >> 35) & 0x1f == 0 else {
      return invalid(.reservedFormat)
    }
    guard pasidPresent || (!privileged && !execute) else {
      return invalid(.reservedFormat)
    }
    // The architectural stop-marker rule is exactly R=W=0 and L=1 in the
    // message payload. EXEC is outside that payload and cannot turn an
    // execute-only last record into a serviceable page request.
    if last && !read && !write { return .stopMarker(lost: overflow) }
    guard device >> deviceBits == 0 else { return invalid(.deviceTooWide) }
    guard pasidPresent else { return invalid(.missingPasid) }
    guard pasid != 0 else { return invalid(.pasidZero) }
    guard pasid >> min(processBits, 20) == 0 else { return invalid(.pasidTooWide) }

    var access: SvaPagePermissions = []
    if read { access.insert(.read) }
    if write { access.insert(.write) }
    if execute { access.insert(.execute) }
    guard !access.isEmpty else { return invalid(.noAccess) }
    guard !privileged else { return invalid(.privilegedRequest) }
    guard let service = SvaPageRequest(
      pasid: pasid, address: address, access: access, last: last, page: page)
    else { return invalid(.misalignedAddress) }

    return .request(
      RiscvIommuPageRequest(
        device: device, pasid: service.pasid, address: service.address,
        access: service.access, last: service.last, group: group),
      lost: overflow)
  }

  /// Fail one consumed malformed or unserviceable request with its exact
  /// architectural identity. A device wider than the routed width is not
  /// answerable: its response ID bits would be truncated rather than exact.
  /// true means the failure response became hardware-visible by the command
  /// tail publication; false means nothing belonging to it was published
  /// and the same response may be retried.
  public func failPageRequest<R: RiscvIommuRegisters & ~Copyable, M: RiscvIommuMemory & ~Copyable>(
    _ request: RiscvIommuInvalidPageRequest, registers r: inout R, memory: inout M
  ) -> Bool {
    guard request.answerable else { return false }
    return completePageRequest(
      device: request.device, pasid: request.pasid, pasidPresent: request.pasidPresent,
      group: request.group, status: .failure, registers: &r, memory: &memory)
  }

  /// Answer one consumed page-request group. `status` must reflect the whole
  /// servicing decision the composition made for the group; this primitive
  /// deliberately does not infer success from a page fault handler's local
  /// outcome. `pasidPresent` is evidence about the request being answered;
  /// `responseIncludesPasid` is the PCIe response-format policy for the
  /// device. PASID-absent or zero-PASID evidence is admitted only when the
  /// answer is failure or invalid-request: it is never serviceable
  /// shared-address evidence, but a malformed request still receives its
  /// exact architectural answer rather than leaving the device waiting.
  ///
  /// PRGR responses are fire-and-forget commands. Unlike invalidation this
  /// function does not append a completion fence: that fence says nothing
  /// extra about the response and would serialize the fault service behind
  /// command completion unnecessarily. true means the response became
  /// hardware-visible by the tail publication. false means it was not
  /// published — the inputs were impossible, the command queue was full,
  /// error-latched or inactive, or structure memory refused the write — so
  /// the same response may be retried; a half-written invisible slot is
  /// overwritten by that retry before the tail can expose it.
  public func completePageRequest<R: RiscvIommuRegisters & ~Copyable, M: RiscvIommuMemory & ~Copyable>(
    device: UInt32, pasid: UInt32, pasidPresent: Bool = true,
    responseIncludesPasid: Bool = true, group: UInt16,
    status: RiscvIommuPageResponseStatus, registers r: inout R, memory: inout M
  ) -> Bool {
    // The command carries PCIe's architected twenty PASID bits regardless
    // of how many of them this unit trusts for translation. A malformed
    // request just beyond the trusted width still needs its exact failure
    // answer; success remains confined to the translation width.
    guard servicesPageRequests, valid(device), pasid < 1 << 20, group <= 0x1ff,
      pasidPresent || status != .success, pasid != 0 || status != .success,
      status != .success || pasid >> min(processBits, 20) == 0
    else { return false }
    let control = r.read32(Reg.commandControl)
    guard control != .max, control & Self.commandErrors == 0,
      control & (1 << 16) != 0, control & (1 << 17) == 0
    else { return false }
    let head = r.read32(Reg.commandHead)
    let tail = r.read32(Reg.commandTail)
    guard head < Self.commandSlots, tail < Self.commandSlots else { return false }
    // One slot is architecturally unused so full can be distinguished from
    // empty: tail equal to head - 1 is full.
    guard (tail + 1) % Self.commandSlots != head else { return false }
    let slot = commands + UInt64(tail) * 16
    let response = RiscvIommuCommand.pageResponse(
      device, pasidPresent && responseIncludesPasid ? pasid : nil, group, status.rawValue)
    guard memory.publish(slot, response.low), memory.publish(slot + 8, response.high)
    else { return false }
    r.write32(Reg.commandTail, (tail + 1) % Self.commandSlots)
    return true
  }
}
