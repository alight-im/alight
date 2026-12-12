/// One invalidation-queue descriptor (256-bit form; the upper half is zero).
struct VtdDescriptor {
  let low: UInt64, high: UInt64
  private static let drain: UInt64 = 1 << 6 | 1 << 7
  static let allContexts = VtdDescriptor(low: 1 | 1 << 4, high: 0)
  static let allProcessEntries = VtdDescriptor(low: 7 | 3 << 4, high: 0)
  static let allTranslations = VtdDescriptor(low: 2 | 1 << 4 | drain, high: 0)
  static func context(_ domain: UInt16, _ requester: UInt16) -> VtdDescriptor {
    VtdDescriptor(low: 1 | 3 << 4 | UInt64(domain) << 16 | UInt64(requester) << 32, high: 0)
  }
  static func domainTranslations(_ domain: UInt16) -> VtdDescriptor {
    VtdDescriptor(low: 2 | 2 << 4 | drain | UInt64(domain) << 16, high: 0)
  }
  static func page(_ domain: UInt16, _ iova: UInt64) -> VtdDescriptor {
    VtdDescriptor(low: 2 | 3 << 4 | drain | UInt64(domain) << 16, high: iova)
  }
  static func domainProcessEntries(_ domain: UInt16) -> VtdDescriptor {
    VtdDescriptor(low: 7 | UInt64(domain) << 16, high: 0)
  }
  static func processEntry(_ domain: UInt16, _ pasid: UInt32) -> VtdDescriptor {
    VtdDescriptor(low: 7 | 1 << 4 | UInt64(domain) << 16 | UInt64(pasid) << 32, high: 0)
  }
  static func processTranslations(_ domain: UInt16, _ pasid: UInt32) -> VtdDescriptor {
    VtdDescriptor(low: 6 | 2 << 4 | UInt64(domain) << 16 | UInt64(pasid) << 32, high: 0)
  }
  static func processPage(_ domain: UInt16, _ pasid: UInt32, _ address: UInt64) -> VtdDescriptor {
    VtdDescriptor(low: 6 | 3 << 4 | UInt64(domain) << 16 | UInt64(pasid) << 32, high: address)
  }
  /// 2^span pages at an address aligned to the span; span 52 is everything.
  private static func range(_ address: UInt64, _ span: UInt8) -> (UInt64, Bool) {
    if span == 0 { return (address, false) }
    if span >= 52 { return (0x7fff_ffff_ffff_f000, true) }
    return (address | ((UInt64(1) << (11 + span)) - 1) & ~UInt64(4095), true)
  }
  private static func function(_ requester: UInt16) -> UInt64 {
    UInt64(requester & 15) << 12 | UInt64(requester >> 4) << 52
  }
  static func device(_ requester: UInt16, _ address: UInt64, _ span: UInt8) -> VtdDescriptor {
    let (encoded, sized) = range(address, span)
    return VtdDescriptor(
      low: 3 | function(requester) | UInt64(requester) << 32, high: encoded | (sized ? 1 : 0))
  }
  static func deviceProcess(_ requester: UInt16, _ pasid: UInt32, _ address: UInt64, _ span: UInt8)
    -> VtdDescriptor
  {
    let (encoded, sized) = range(address, span)
    return VtdDescriptor(
      low: 8 | function(requester) | UInt64(requester) << 16 | UInt64(pasid) << 32,
      high: encoded | (sized ? 1 << 11 : 0))
  }
  static func wait(_ token: UInt32, _ status: UInt64) -> VtdDescriptor {
    VtdDescriptor(low: 5 | 1 << 5 | UInt64(token) << 32, high: status)
  }
  /// The non-writing fence wait that begins the architectural page-request
  /// drain sequence. Its completion is not observed; the final drain wait
  /// behind the invalidations is the completion proof.
  static let pageRequestFence = VtdDescriptor(low: 5 | 1 << 6, high: 0)
  static func waitPageRequestDrain(_ token: UInt32, _ status: UInt64) -> VtdDescriptor {
    VtdDescriptor(low: 5 | 1 << 5 | 1 << 7 | UInt64(token) << 32, high: status)
  }
}

/// One recorded blocked request. The reason is the architectural code, for
/// diagnostics only: attribution uses the requester. A fault of a bound
/// requester is the device reaching outside its domain (TARWIN-D0003, §19.6
/// restart of its group); a fault of an unbound requester is an unassigned
/// device, which stays blocked.
public struct VtdFault: Equatable, Sendable {
  public let requester: UInt16
  public let pasid: UInt32?
  public let address: UInt64
  public let reason: UInt8
  public let write: Bool
}
public enum VtdFaultPoll: Equatable, Sendable {
  case empty
  /// lost: the unit dropped at least one record because every recording
  /// register was full. Treat every requester as suspect.
  case fault(VtdFault, lost: Bool)
  case lost
  /// Unreadable or inconsistent recording state. Nothing was consumed.
  case invalid
}

/// One VT-d remapping unit in scalable mode with queued invalidation. The
/// caller serializes all use under the unit lock. No pass-through entry is
/// ever written.
public struct VtdScalableUnit {
  public let maxDomain: UInt16
  /// Width of the PASIDs requests may carry; zero when the unit has none.
  public let pasidBits: UInt8
  public let firstLevel: Bool, fiveLevel: Bool, deviceTlb: Bool, pageRequests: Bool
  let physicalBits: UInt8, pageSelective: Bool
  let root: UInt64, queue: UInt64, status: UInt64, pageQueue: UInt64
  let faults: UInt32, faultCount: UInt32
  private static let entries: UInt32 = 128
  static let pageRequestEntries: UInt32 = 128
  static let pageRequestBytes: UInt64 = 4096
  enum Reg {
    static let capability: UInt32 = 0x08, extended: UInt32 = 0x10, command: UInt32 = 0x18
    static let state: UInt32 = 0x1c, rootTable: UInt32 = 0x20, faultStatus: UInt32 = 0x34
    static let head: UInt32 = 0x80, tail: UInt32 = 0x88, queue: UInt32 = 0x90
    static let pageQueueHead: UInt32 = 0xc0, pageQueueTail: UInt32 = 0xc8
    static let pageQueueAddress: UInt32 = 0xd0, pageRequestStatus: UInt32 = 0xdc
    static let pageEventControl: UInt32 = 0xe0, pageEventData: UInt32 = 0xe4
    static let pageEventAddress: UInt32 = 0xe8, pageEventUpperAddress: UInt32 = 0xec
  }
  private static let queueFaults: UInt32 = 1 << 4 | 1 << 5 | 1 << 6
  private static let pageEventPending: UInt32 = 1 << 30
  private static let pageEventMask: UInt32 = 1 << 31
  private static let pageEventValidBits: UInt32 = 0xc000_0000

  /// physicalBits is the firmware-reported host address width.
  public init?<R: VtdRegisters & ~Copyable, M: VtdTableMemory & ~Copyable>(
    registerBytes: UInt32, physicalBits: UInt8, registers r: inout R, memory: inout M
  ) {
    guard registerBytes >= 0x98, (32...52).contains(physicalBits) else { return nil }
    let cap = r.read64(Reg.capability)
    let ecap = r.read64(Reg.extended)
    guard cap != .max, ecap != .max else { return nil }
    let faults = UInt32((cap >> 24) & 1023) * 16
    let faultCount = UInt32((cap >> 40) & 255) + 1
    // Scalable mode with second-level translation and queued invalidation,
    // three-level walks, read/write draining, no write-buffer flushing and
    // no caching of non-present entries.
    guard ecap & (1 << 43) != 0, ecap & (1 << 46) != 0, ecap & 2 != 0, cap & (1 << 9) != 0,
      cap & (3 << 54) == (3 << 54), (cap >> 16) & 63 >= 38, cap & 16 == 0, cap & (1 << 7) == 0,
      (cap & 7) <= 6, faults >= 0x98, faultCount * 16 <= registerBytes,
      faults <= registerBytes - faultCount * 16
    else { return nil }
    let maximum = (UInt64(1) << physicalBits) - 1
    let wantsPageRequests = ecap & (1 << 29) != 0
    guard let root = memory.allocateTable(), VtdDomain.page(root, maximum),
      let queue = memory.allocateTable(), VtdDomain.page(queue, maximum),
      let status = memory.allocateTable(), VtdDomain.page(status, maximum),
      root != queue, root != status, queue != status,
      !wantsPageRequests || registerBytes >= 0xf0
    else { return nil }
    // One page is the architected minimum page-request queue: 128 32-byte
    // descriptors, selected by a zero queue-size field in PQA.
    let pageQueue: UInt64
    if wantsPageRequests {
      guard let allocated = memory.allocateTable(), VtdDomain.page(allocated, maximum),
        allocated != root, allocated != queue, allocated != status
      else { return nil }
      pageQueue = allocated
    } else {
      pageQueue = 0
    }
    maxDomain = UInt16(truncatingIfNeeded: (UInt64(1) << min(16, 4 + 2 * Int(cap & 7))) - 1)
    let pasids = ecap & (1 << 40) != 0
    pasidBits = pasids ? UInt8((ecap >> 35) & 31) + 1 : 0
    firstLevel = pasids && ecap & (1 << 47) != 0
    fiveLevel = cap & (1 << 60) != 0
    deviceTlb = ecap & 4 != 0
    pageRequests = wantsPageRequests
    self.physicalBits = physicalBits
    pageSelective = cap & (1 << 39) != 0
    self.root = root
    self.queue = queue
    self.status = status
    self.pageQueue = pageQueue
    self.faults = faults
    self.faultCount = faultCount
  }

  /// Whether this unit has a kernel-owned page-request queue to service.
  /// `pageRequests` is the hardware capability; this is the initialized
  /// kernel queue the rest of the page-request service may consume.
  public var servicesPageRequests: Bool { pageQueue != 0 }

  private func pageEventControlValid<R: VtdRegisters & ~Copyable>(_ r: inout R) -> UInt32? {
    let control = r.read32(Reg.pageEventControl)
    guard control != .max, control & ~Self.pageEventValidBits == 0 else { return nil }
    return control
  }

  /// Mask the page-request event interrupt. The pending bit is hardware
  /// evidence and is deliberately not written: if it survives until a later
  /// unmask, the resulting empty drain is harmless, while fabricating a
  /// clear could hide an event whose vector was never owned by the kernel.
  /// Reserved control bits make the unit malformed rather than writable.
  public func maskPageRequestInterrupt<R: VtdRegisters & ~Copyable>(registers r: inout R) -> Bool {
    guard servicesPageRequests, pageEventControlValid(&r) != nil else { return false }
    r.write32(Reg.pageEventControl, Self.pageEventMask)
    guard let control = pageEventControlValid(&r), control & Self.pageEventMask != 0
    else { return false }
    return true
  }

  /// Program the MSI-style page-request event message while masked. The
  /// caller owns selection and routing of the exact vector; this primitive
  /// only validates and writes the architectural data/address registers in
  /// data, low-address, upper-address order. It leaves the event masked so a
  /// partially routed composition cannot emit to the new vector.
  public func programPageRequestInterrupt<R: VtdRegisters & ~Copyable>(
    address: UInt64, data: UInt16, registers r: inout R
  ) -> Bool {
    guard address & 3 == 0, maskPageRequestInterrupt(registers: &r) else { return false }
    let low = UInt32(truncatingIfNeeded: address)
    let upper = UInt32(truncatingIfNeeded: address >> 32)
    r.write32(Reg.pageEventData, UInt32(data))
    r.write32(Reg.pageEventAddress, low)
    r.write32(Reg.pageEventUpperAddress, upper)
    guard r.read32(Reg.pageEventData) == UInt32(data),
      r.read32(Reg.pageEventAddress) == low,
      r.read32(Reg.pageEventUpperAddress) == upper,
      let control = pageEventControlValid(&r), control & Self.pageEventMask != 0
    else { return false }
    return true
  }

  /// Unmask the programmed page-request event. If pending evidence was
  /// already latched, the architecture emits the message as part of this
  /// unmask and hardware clears that pending bit; software does not clear it
  /// directly. Readback proves the mask is clear and reserved bits remain
  /// zero, not whether asynchronous delivery has completed.
  public func unmaskPageRequestInterrupt<R: VtdRegisters & ~Copyable>(registers r: inout R) -> Bool {
    guard servicesPageRequests, pageEventControlValid(&r) != nil else { return false }
    r.write32(Reg.pageEventControl, 0)
    guard let control = pageEventControlValid(&r), control & Self.pageEventMask == 0
    else { return false }
    return true
  }

  private func state<R: VtdRegisters & ~Copyable>(_ bit: UInt32, _ r: inout R) -> Bool {
    while true {
      let value = r.read32(Reg.state)
      if value == .max { return false }
      if value & bit != 0 { return true }
      if r.expired() { return false }
    }
  }

  /// Cold start only: no takeover of active translation, queued
  /// invalidation, interrupt remapping or firmware-owned roots. The root
  /// table is empty, so every request is blocked until a domain is bound.
  /// On failure keep bus mastering blocked.
  public func start<R: VtdRegisters & ~Copyable, M: VtdTableMemory & ~Copyable>(
    allRequestersBlocked: Bool, registers r: inout R, memory: inout M
  ) -> Bool {
    guard allRequestersBlocked, r.read32(Reg.state) == 0,
      r.read32(Reg.faultStatus) & Self.queueFaults == 0,
      !servicesPageRequests || r.read32(Reg.pageRequestStatus) == 0
    else { return false }
    if servicesPageRequests {
      guard maskPageRequestInterrupt(registers: &r) else { return false }
      r.write64(Reg.pageQueueHead, 0)
      r.write64(Reg.pageQueueTail, 0)
      r.write64(Reg.pageQueueAddress, pageQueue)
      guard r.read64(Reg.pageQueueHead) == 0, r.read64(Reg.pageQueueTail) == 0,
        r.read64(Reg.pageQueueAddress) == pageQueue
      else { return false }
    }
    let queueBase = queue | 1 << 11
    r.write64(Reg.tail, 0)
    r.write64(Reg.queue, queueBase)
    guard r.read64(Reg.queue) == queueBase, r.read64(Reg.head) == 0 else { return false }
    var control: UInt32 = 1 << 26
    r.write32(Reg.command, control)
    guard state(control, &r) else { return false }
    let rootBase = root | 1 << 10
    r.write64(Reg.rootTable, rootBase)
    guard r.read64(Reg.rootTable) == rootBase else { return false }
    r.write32(Reg.command, control | 1 << 30)
    guard state(1 << 30, &r),
      execute(.allContexts, .allProcessEntries, registers: &r, memory: &memory),
      execute(.allTranslations, nil, registers: &r, memory: &memory)
    else { return false }
    control |= 1 << 31
    r.write32(Reg.command, control)
    return state(1 << 31, &r)
  }

  private func put<M: VtdTableMemory & ~Copyable>(
    _ d: VtdDescriptor, at tail: inout UInt32, memory: inout M
  ) -> Bool {
    let slot = queue + UInt64(tail) * 32
    guard memory.publish(slot, d.low), memory.publish(slot + 8, d.high),
      memory.publish(slot + 16, 0), memory.publish(slot + 24, 0)
    else { return false }
    tail = (tail + 1) % Self.entries
    return true
  }
  private func index<R: VtdRegisters & ~Copyable>(_ offset: UInt32, _ r: inout R) -> UInt32? {
    let value = r.read64(offset)
    guard value != .max, value & 31 == 0, value >> 5 < UInt64(Self.entries) else { return nil }
    return UInt32(value >> 5)
  }
  /// Acknowledge latched queue errors so processing resumes. A rejected
  /// descriptor is replaced by a wait that completes nothing first. The
  /// failed batch stays failed.
  private func recover<R: VtdRegisters & ~Copyable, M: VtdTableMemory & ~Copyable>(
    _ latched: UInt32, _ r: inout R, _ memory: inout M
  ) {
    if latched & (1 << 4) != 0 {
      guard var head = index(Reg.head, &r), put(.wait(0, status), at: &head, memory: &memory)
      else { return }
    }
    r.write32(Reg.faultStatus, latched)
  }
  /// Run one idempotent descriptor batch and a wait to completion.
  /// Completion of the wait means every earlier descriptor finished,
  /// including a device's answer to a device-TLB invalidation. false is
  /// uncertain: the batch may still execute later, so every caller keeps
  /// what it was invalidating quarantined and retries the same idempotent
  /// batch. `pageRequestDrain` is set only on the final wait of the
  /// architectural page-request drain sequence.
  private func executeBatch<R: VtdRegisters & ~Copyable, M: VtdTableMemory & ~Copyable>(
    _ first: VtdDescriptor, _ second: VtdDescriptor?, _ third: VtdDescriptor?,
    pageRequestDrain: Bool, registers r: inout R, memory: inout M
  ) -> Bool {
    guard var tail = index(Reg.tail, &r) else { return false }
    // The serialized owner starts from a drained, error-free queue.
    while true {
      let latched = r.read32(Reg.faultStatus)
      guard latched != .max, let head = index(Reg.head, &r) else { return false }
      if latched & Self.queueFaults != 0 {
        recover(latched & Self.queueFaults, &r, &memory)
        return false
      }
      if head == tail { break }
      if r.expired() { return false }
    }
    guard put(first, at: &tail, memory: &memory) else { return false }
    if let second { guard put(second, at: &tail, memory: &memory) else { return false } }
    if let third { guard put(third, at: &tail, memory: &memory) else { return false } }
    // The token differs from the one an abandoned earlier batch would store.
    let token = tail + 1
    let completionWait =
      pageRequestDrain ? VtdDescriptor.waitPageRequestDrain(token, status) : .wait(token, status)
    guard memory.publish(status, 0), put(completionWait, at: &tail, memory: &memory) else {
      return false
    }
    r.write64(Reg.tail, UInt64(tail) << 5)
    while true {
      let latched = r.read32(Reg.faultStatus)
      guard latched != .max, let done = memory.word(status) else { return false }
      if latched & Self.queueFaults != 0 {
        recover(latched & Self.queueFaults, &r, &memory)
        return false
      }
      if done == UInt64(token) { return true }
      if r.expired() { return false }
    }
  }

  /// Run up to two descriptors and a normal completion wait.
  func execute<R: VtdRegisters & ~Copyable, M: VtdTableMemory & ~Copyable>(
    _ first: VtdDescriptor, _ second: VtdDescriptor?, registers r: inout R, memory: inout M
  ) -> Bool {
    executeBatch(first, second, nil, pageRequestDrain: false, registers: &r, memory: &memory)
  }

  /// Submit one non-idempotent page-group response with a completion token
  /// owned by the serialized response service. Unlike `execute`, uncertainty
  /// after the tail pointer advances is not an invitation to submit another
  /// copy: the result names the exact token that must be polled. The token
  /// waits at `status + 8`; offset zero remains the completion word of the
  /// idempotent invalidation batches above, so overlapping fault-service and
  /// mapping operations cannot erase each other's evidence. Both words lie
  /// in the one table page allocated as the unit's status page.
  public func startPageResponse<R: VtdRegisters & ~Copyable, M: VtdTableMemory & ~Copyable>(
    device: UInt16, pasid: UInt32, pasidPresent: Bool, tag: UInt16,
    status responseStatus: VtdPageResponseStatus, token: UInt32,
    registers r: inout R, memory: inout M
  ) -> VtdPageResponseSubmission {
    guard servicesPageRequests, pasid < 1 << 20, tag <= 0x1ff, token != 0,
      pasidPresent || responseStatus != .success, pasid != 0 || responseStatus != .success,
      responseStatus != .success || pasid >> min(pasidBits, 20) == 0
    else { return .refused }
    guard var tail = index(Reg.tail, &r) else { return .refused }
    while true {
      let latched = r.read32(Reg.faultStatus)
      guard latched != .max, let head = index(Reg.head, &r) else { return .refused }
      if latched & Self.queueFaults != 0 {
        recover(latched & Self.queueFaults, &r, &memory)
        return .refused
      }
      if head == tail { break }
      if r.expired() { return .refused }
    }
    let completion = status + 8
    guard memory.publish(completion, 0),
      put(
        .pageGroupResponse(
          device: device, pasid: pasid, pasidPresent: pasidPresent, tag: tag,
          status: responseStatus),
        at: &tail, memory: &memory),
      put(.wait(token, completion), at: &tail, memory: &memory)
    else { return .refused }
    r.write64(Reg.tail, UInt64(tail) << 5)
    // Once the tail write above is issued the response may be visible even
    // if the register write itself, a later read or the completion word is
    // uncertain. From here the only safe answer is the exact token.
    while true {
      let latched = r.read32(Reg.faultStatus)
      guard latched != .max, let done = memory.word(completion) else {
        return .pending(token: token)
      }
      if latched & Self.queueFaults != 0 {
        recover(latched & Self.queueFaults, &r, &memory)
        return .pending(token: token)
      }
      if done == UInt64(token) { return .complete }
      if r.expired() { return .pending(token: token) }
    }
  }

  /// Poll the exact completion token of a response previously reported as
  /// pending. false is not evidence of loss: it means the owner must keep
  /// the response open and poll again. A token is never reused by the
  /// service, so observing it is proof that the wait behind the response
  /// executed and therefore that the response itself executed exactly once.
  public func finishedPageResponse<R: VtdRegisters & ~Copyable, M: VtdTableMemory & ~Copyable>(
    token: UInt32, registers r: inout R, memory: inout M
  ) -> Bool {
    // Reading the unit is part of the poll on register interfaces whose
    // model or bridge posts completion as a side effect of the access; it
    // also fails closed when the register window itself is absent. A
    // latched queue error is acknowledged through the same recovery path as
    // an invalidation batch so a later well-formed descriptor is not
    // permanently behind it; the response still remains pending unless its
    // own exact token completed.
    let latched = r.read32(Reg.faultStatus)
    guard latched != .max else { return false }
    if latched & Self.queueFaults != 0 {
      recover(latched & Self.queueFaults, &r, &memory)
      return false
    }
    return token != 0 && memory.word(status + 8) == UInt64(token)
  }

  /// Drain hardware page requests and page-group responses for one PASID
  /// after the device has stopped DMA, the PASID entry has been cleared,
  /// the service has consumed every software-visible request for that
  /// PASID. This is the VT-d drain sequence: a non-writing fence wait,
  /// PASID-wide IOTLB invalidation, a PASID-wide device-TLB invalidation
  /// when the binding used ATS, and a final status-writing wait carrying
  /// the page-request-drain bit. false is uncertainty, not permission to
  /// reuse the PASID: retry the same idempotent sequence.
  public func drainPageRequests<R: VtdRegisters & ~Copyable, M: VtdTableMemory & ~Copyable>(
    domain: UInt16, requester: UInt16, pasid: UInt32, deviceTlb: Bool,
    registers r: inout R, memory: inout M
  ) -> Bool {
    guard servicesPageRequests, domain <= maxDomain, pasid != 0,
      pasid >> min(pasidBits, 20) == 0, !deviceTlb || self.deviceTlb
    else { return false }
    let device: VtdDescriptor? = deviceTlb ? .deviceProcess(requester, pasid, 0, 52) : nil
    return executeBatch(
      .pageRequestFence, .processTranslations(domain, pasid), device,
      pageRequestDrain: true, registers: &r, memory: &memory)
  }

  /// Invalidate a device's translation cache for 2^span pages at an address
  /// aligned to that span (span 52 with address 0 is everything), for
  /// requests without a PASID or for one PASID. A device that does not
  /// answer makes this false and the pages stay quarantined.
  public func invalidateDeviceCache<R: VtdRegisters & ~Copyable, M: VtdTableMemory & ~Copyable>(
    requester: UInt16, pasid: UInt32? = nil, address: UInt64, span: UInt8, registers r: inout R,
    memory: inout M
  ) -> Bool {
    guard deviceTlb, span <= 52, address & 4095 == 0, address >> 63 == 0,
      span == 52 ? address == 0 : (address >> 12) & ((UInt64(1) << span) - 1) == 0
    else { return false }
    if let pasid {
      guard pasid != 0, pasid >> pasidBits == 0 else { return false }
      return execute(
        .deviceProcess(requester, pasid, address, span), nil, registers: &r, memory: &memory)
    }
    return execute(.device(requester, address, span), nil, registers: &r, memory: &memory)
  }

  /// Consume one recorded fault; never blocks or allocates.
  public func nextFault<R: VtdRegisters & ~Copyable>(registers r: inout R) -> VtdFaultPoll {
    let latched = r.read32(Reg.faultStatus)
    guard latched != .max else { return .invalid }
    let overflow = latched & 1 != 0
    guard latched & 2 != 0 else {
      guard overflow else { return .empty }
      r.write32(Reg.faultStatus, 1)
      return .lost
    }
    var record = (latched >> 8) & 255
    var scanned: UInt32 = 0
    while scanned < faultCount {
      if record >= faultCount { record = 0 }
      let at = faults + record * 16
      let high = r.read32(at + 12)
      guard high != .max else { return .invalid }
      if high & (1 << 31) != 0 {
        let source = r.read32(at + 8)
        let low = r.read64(at)
        guard source != .max, low != .max else { return .invalid }
        let fault = VtdFault(
          requester: UInt16(truncatingIfNeeded: source),
          pasid: source & (1 << 31) != 0 ? (high >> 8) & 0xfffff : nil,
          address: low & ~UInt64(4095), reason: UInt8(truncatingIfNeeded: high),
          write: high & (1 << 30) == 0 && high & (1 << 28) == 0)
        r.write32(at + 12, 1 << 31)
        if overflow { r.write32(Reg.faultStatus, 1) }
        return .fault(fault, lost: overflow)
      }
      record += 1
      scanned += 1
    }
    return .invalid
  }
}

/// A process address space a device reaches through one PASID, for shared
/// virtual addressing. The table is the process's own CPU page-table root,
/// pinned by the caller for the life of the context.
public struct VtdProcessTables: Equatable, Sendable {
  public let table: UInt64, fiveLevel: Bool
  public init(table: UInt64, fiveLevel: Bool) {
    self.table = table
    self.fiveLevel = fiveLevel
  }
}

/// One slot's DMA address space in scalable mode: the second-level tables of
/// a `VtdDomain` reached by requests without a PASID, plus process address
/// spaces by PASID. The directory is shared by every requester of the group.
public struct VtdScalableDomain: ~Copyable {
  private let tables: VtdDomain
  private let directory: UInt64, size: UInt64
  public let pasidBits: UInt8
  public var id: UInt16 { tables.id }
  public var root: UInt64 { tables.root }

  /// pasidBits is clamped to what the unit carries and to a one-page
  /// directory; zero leaves only the DMA address space.
  public init?<M: VtdTableMemory & ~Copyable>(
    id: UInt16, pasidBits wanted: UInt8, unit: VtdScalableUnit, memory: inout M
  ) {
    guard id <= unit.maxDomain,
      let tables = VtdDomain(id: id, physicalBits: unit.physicalBits, memory: &memory),
      let directory = memory.allocateTable(), VtdDomain.page(directory, tables.maximum),
      let first = memory.allocateTable(), VtdDomain.page(first, tables.maximum),
      directory != first, directory != tables.root, first != tables.root
    else { return nil }
    let bits = unit.firstLevel ? min(min(wanted, unit.pasidBits), 15) : 0
    // Requests without a PASID use entry 0: second-level only, three-level
    // walk. Published present last; nothing references the directory yet.
    guard memory.publish(first + 8, UInt64(id)),
      memory.publish(first, tables.root | 2 << 6 | 1 << 2 | 1),
      memory.publish(directory, first | 1)
    else { return nil }
    self.tables = tables
    self.directory = directory
    size = bits > 13 ? UInt64(bits) - 13 : 0
    pasidBits = bits
  }
  private func entry<M: VtdTableMemory & ~Copyable>(
    _ pasid: UInt32, create: Bool, memory: inout M
  ) -> UInt64? {
    guard pasid != 0, pasid >> pasidBits == 0 else { return nil }
    let slot = directory + UInt64(pasid >> 6) * 8
    guard let old = memory.word(slot) else { return nil }
    let table: UInt64
    if old == 0 {
      guard create, let fresh = memory.allocateTable(), VtdDomain.page(fresh, tables.maximum),
        memory.publish(slot, fresh | 1)
      else { return nil }
      table = fresh
    } else {
      table = old & ~UInt64(4095)
      guard old & 4095 == 1, VtdDomain.page(table, tables.maximum) else { return nil }
    }
    return table + UInt64(pasid & 63) * 64
  }

  /// Exact device read, write or both: second-level entries carry the two
  /// permissions separately. An existing entry cannot be widened.
  public func mapPage<M: VtdTableMemory & ~Copyable>(
    iova: UInt64, frame: UInt64, access: DmaAccess, memory: inout M
  ) -> Bool {
    tables.mapPage(iova: iova, frame: frame, access: access, memory: &memory)
  }
  /// What the domain holds at `iova`, read without changing anything.
  public func leaf<M: VtdTableMemory & ~Copyable>(iova: UInt64, memory: inout M) -> DmaLeaf {
    tables.leaf(iova: iova, memory: &memory)
  }
  public func detach<M: VtdTableMemory & ~Copyable>(iova: UInt64, frame: UInt64, memory: inout M)
    -> Bool
  {
    tables.detach(iova: iova, frame: frame, memory: &memory)
  }
  /// A non-present, nonzero leaf quarantines the IOVA across failed
  /// invalidations; mapping requires a zero slot. The invalidation drains
  /// in-flight reads and writes. Every offered device cache is invalidated
  /// after this unit drain and before `releaseDetached`; reversing that
  /// order lets a device refill its cache from the unit's stale entry.
  public func drainDetached<M: VtdTableMemory & ~Copyable, R: VtdRegisters & ~Copyable>(
    iova: UInt64, frame: UInt64, unit: VtdScalableUnit, memory: inout M, registers: inout R
  ) -> Bool {
    guard VtdDomain.page(frame, tables.maximum),
      let e = tables.leaf(iova, create: false, memory: &memory), memory.word(e) == frame
    else { return false }
    return unit.execute(
      unit.pageSelective ? .page(id, iova) : .domainTranslations(id), nil,
      registers: &registers, memory: &memory)
  }
  /// Complete a detached page's quarantine after the unit and every offered
  /// device cache have been drained. The exact frame proof prevents a lost or
  /// reordered invalidation from becoming an aliased slot.
  public func releaseDetached<M: VtdTableMemory & ~Copyable>(
    iova: UInt64, frame: UInt64, memory: inout M
  ) -> Bool {
    guard VtdDomain.page(frame, tables.maximum),
      let e = tables.leaf(iova, create: false, memory: &memory), memory.word(e) == frame
    else { return false }
    return memory.publish(e, 0)
  }

  /// Bind a process address space to a vacant PASID. The kernel chose the
  /// PASID; its previous occupant was fully retired. Only user-privilege
  /// requests are honoured.
  public func installContext<M: VtdTableMemory & ~Copyable>(
    pasid: UInt32, tables process: VtdProcessTables, unit: VtdScalableUnit, memory: inout M
  ) -> Bool {
    guard unit.firstLevel, !process.fiveLevel || unit.fiveLevel,
      VtdDomain.page(process.table, tables.maximum), process.table != tables.root,
      let e = entry(pasid, create: true, memory: &memory), memory.word(e) == 0,
      memory.word(e + 16) == 0
    else { return false }
    return memory.publish(e + 8, UInt64(id))
      && memory.publish(e + 16, process.table | (process.fiveLevel ? 1 << 2 : 0) | 1 << 5)
      && memory.publish(e, 1 << 6 | 1)
  }
  /// Stop new walks through a process context. The table word stays as the
  /// quarantine marker until `releaseContext`.
  public func detachContext<M: VtdTableMemory & ~Copyable>(pasid: UInt32, memory: inout M) -> Bool {
    guard let e = entry(pasid, create: false, memory: &memory), let present = memory.word(e),
      let table = memory.word(e + 16), table != 0
    else { return false }
    return present == 0 || memory.publish(e, 0)
  }
  /// Drop the unit's cached copy of a detached context and every cached
  /// translation of it. Each bound requester's device cache is the caller's
  /// separate `invalidateDeviceCache(requester:pasid:)` step.
  public func invalidateContext<M: VtdTableMemory & ~Copyable, R: VtdRegisters & ~Copyable>(
    pasid: UInt32, unit: VtdScalableUnit, memory: inout M, registers: inout R
  ) -> Bool {
    guard let e = entry(pasid, create: false, memory: &memory), memory.word(e) == 0,
      let table = memory.word(e + 16), table != 0
    else { return false }
    return unit.execute(
      .processEntry(id, pasid), .processTranslations(id, pasid), registers: &registers,
      memory: &memory)
  }
  /// After the process removed or narrowed one page of a live context: drop
  /// the unit's cached translation of it. The process's own shootdown does
  /// not complete before this and the device-cache step have.
  public func invalidateContextPage<M: VtdTableMemory & ~Copyable, R: VtdRegisters & ~Copyable>(
    pasid: UInt32, address: UInt64, unit: VtdScalableUnit, memory: inout M, registers: inout R
  ) -> Bool {
    guard address & 4095 == 0, let e = entry(pasid, create: false, memory: &memory),
      let table = memory.word(e + 16), table != 0
    else { return false }
    return unit.execute(
      .processPage(id, pasid, address), nil, registers: &registers, memory: &memory)
  }
  /// After `invalidateContext` and every requester's device-cache
  /// invalidation succeeded: make the PASID reusable. The still nonzero table
  /// word is the exact detached-context proof and is cleared last; a vacant
  /// entry is false rather than an idempotently repeated release.
  public func releaseContext<M: VtdTableMemory & ~Copyable>(pasid: UInt32, memory: inout M) -> Bool {
    guard let e = entry(pasid, create: false, memory: &memory), memory.word(e) == 0,
      let table = memory.word(e + 16), table != 0
    else { return false }
    return memory.publish(e + 8, 0) && memory.publish(e + 16, 0)
  }

  /// Install only on an isolated requester with bus mastering blocked. The
  /// platform includes aliases and enforces unique domain IDs. The device
  /// TLB is offered only when asked and implemented; otherwise translation
  /// requests are blocked. Page requests are never implicit: they require an
  /// explicit opt-in, a PASID-carrying domain and the unit's kernel-owned
  /// page-request queue.
  public func bind<M: VtdTableMemory & ~Copyable>(
    requester: UInt16, deviceTlb: Bool, pageRequests: Bool = false, unit: VtdScalableUnit,
    memory: inout M
  ) -> VtdScalableBinding? {
    guard !deviceTlb || unit.deviceTlb,
      !pageRequests || (pasidBits != 0 && unit.servicesPageRequests)
    else { return nil }
    let function = requester & 255
    let re = unit.root + UInt64(requester >> 8) * 16 + (function >= 128 ? 8 : 0)
    guard let old = memory.word(re) else { return nil }
    let ct: UInt64
    if old == 0 {
      guard let page = memory.allocateTable(), VtdDomain.page(page, tables.maximum),
        memory.publish(re, page | 1)
      else { return nil }
      ct = page
    } else {
      ct = old & ~UInt64(4095)
      guard old & 4095 == 1, VtdDomain.page(ct, tables.maximum) else { return nil }
    }
    let ce = ct + UInt64(function & 127) * 32
    guard memory.word(ce) == 0, memory.word(ce + 8) == 0 else { return nil }
    let low =
      directory | 1 | (deviceTlb ? 1 << 2 : 0) | (pasidBits != 0 ? 1 << 3 : 0)
      | (pageRequests ? 1 << 4 : 0) | size << 9
    guard memory.publish(ce, low) else { return nil }
    return VtdScalableBinding(
      requester: requester, entry: ce, low: low, domain: id, deviceTlb: deviceTlb)
  }
}

/// Keep the requester and its domain ID quarantined on failure; retry under
/// the same unit lock. Retire every process context of the domain first. Do
/// not assign the requester or free the tables until every alias binding
/// has completed teardown.
public struct VtdScalableBinding: ~Copyable {
  public let requester: UInt16
  private let entry: UInt64, low: UInt64, domain: UInt16, deviceTlb: Bool
  private enum Phase { case bound, context, translations, device, release, retired }
  private var phase: Phase = .bound
  fileprivate init(requester: UInt16, entry: UInt64, low: UInt64, domain: UInt16, deviceTlb: Bool) {
    self.requester = requester
    self.entry = entry
    self.low = low
    self.domain = domain
    self.deviceTlb = deviceTlb
  }
  public mutating func retire<M: VtdTableMemory & ~Copyable, R: VtdRegisters & ~Copyable>(
    requesterStoppedAndDrained: Bool, unit: VtdScalableUnit, memory: inout M, registers: inout R
  ) -> Bool {
    guard requesterStoppedAndDrained else { return false }
    // The non-present entry keeps its directory pointer as the quarantine
    // marker: binding requires a zero entry.
    let marker = low & ~UInt64(4095)
    if phase == .bound {
      guard memory.word(entry) == low, memory.publish(entry, marker) else { return false }
      phase = .context
    }
    if phase == .context {
      guard
        unit.execute(
          .context(domain, requester), .domainProcessEntries(domain), registers: &registers,
          memory: &memory)
      else { return false }
      phase = .translations
    }
    if phase == .translations {
      guard
        unit.execute(.domainTranslations(domain), nil, registers: &registers, memory: &memory)
      else { return false }
      phase = deviceTlb ? .device : .release
    }
    if phase == .device {
      guard
        unit.invalidateDeviceCache(
          requester: requester, address: 0, span: 52, registers: &registers, memory: &memory)
      else { return false }
      phase = .release
    }
    if phase == .release {
      guard memory.word(entry) == marker, memory.publish(entry, 0) else { return false }
      phase = .retired
    }
    return true
  }
}
