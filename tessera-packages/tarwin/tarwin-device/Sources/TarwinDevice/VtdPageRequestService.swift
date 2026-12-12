// Intel VT-d page-request service composition (Tarwin §13.12, §19.4 rule
// 5). `VtdPageRequests` owns the architectural ring and response encoding;
// this owner groups consumed records, applies the live `SvaDomain` binding
// evidence, invokes the process fault service and answers exactly one
// completed group at a time. It is deliberately not an interrupt handler:
// process faulting may take memory-management locks, so composition calls
// `drain` from the fault-service context after the interrupt has made the
// ring evidence visible.

/// Accounting for one bounded drain of a VT-d page-request queue. Counts
/// are exact work performed by this invocation; `responsesPending` means one
/// or more page-group-response descriptors became visible but have uncertain
/// completion. The exact token is polled before newer answers or newer ring
/// consumption in later drains.
public struct VtdPageRequestServiceBatch: Equatable, Sendable {
  /// Present records consumed exactly once from the hardware ring.
  public var consumedRecords: UInt16 = 0
  /// Pages offered to the process fault service with exact process, address
  /// and permission evidence.
  public var servicedPages: UInt16 = 0
  /// Groups whose response descriptor completed definitely in this drain.
  public var answeredGroups: UInt16 = 0
  /// Malformed or architecturally unsupported records consumed by the ring
  /// parser. Unsupported record types cannot be answered; answerable invalid
  /// records are failed through the invalidation queue.
  public var malformedRecords: UInt16 = 0
  /// Records that violated the page-request-group identity rules, including
  /// reuse of one exact `(device, PASID-presence, PASID, tag)` identity while its response
  /// is still uncertain.
  public var conflictingRecords: UInt16 = 0
  /// Architectural stop markers consumed exactly once. They have neither
  /// process-fault service nor a page-group response.
  public var stopMarkers: UInt16 = 0
  /// Hardware overflow was observed after the ring drained. Every collecting
  /// group was conservatively failed; the identities of never-opened lost
  /// groups are unknowable and remain composition diagnostic evidence.
  public var lostRequests = false
  /// The unit or ring itself was not valid serviceable evidence.
  public var invalidQueue = false
  /// At least one exact response remains pending because completion is
  /// uncertain or its pre-visible submission was refused. The same identity
  /// and token are retained; no replacement identity or second copy is
  /// invented.
  public var responsesPending = false
  /// Every group slot is occupied, so one consumed record is being held in
  /// the service rather than being serviced out of ring order. The drain is
  /// retried after currently open groups complete or are failed.
  public var capacityLimited = false

  public init() {}
}

/// Serialized page-request service for one scalable-mode VT-d unit.
///
/// PCIe scopes a page-request group index within its PASID, so the exact
/// key is `(requester, PASID-presence, PASID, tag)`, not the nine-bit tag
/// alone. The service owns 128 group records — the number of descriptor positions of
/// the unit's one-page queue — behind a fixed 256-entry open-addressed
/// index. Finding, opening, closing and retrying a group is a bounded
/// indexed probe rather than a scan of groups, devices, PASIDs or the ring.
/// The circular hardware queue accepts at most 127 records before overflow,
/// so 128 service slots are never normal operation: they exist so one exact
/// consumed record can be held while every other group is open. Correct
/// platform composition sizes PRI's outstanding-request programming so a
/// full service is overload evidence, not normal operation.
///
/// The type is noncopyable because ownership of response retry state is
/// part of the machine: copying it could answer a group twice after
/// uncertain command completion. The `servicePage` closure is the
/// composition's process fault service. It must synchronously establish (or
/// prove already established) the exact requested permissions in the named
/// process and answer true, or answer false without partial-success
/// evidence. It is invoked at most once for each consumed page record, in
/// ring order, even when groups interleave.
public struct VtdPageRequestService: ~Copyable {
  private struct Group {
    var device: UInt16 = 0
    var pasid: UInt32 = 0
    var pasidPresent = false
    var tag: UInt16 = 0
    var response: UInt8 = 0
    var responseToken: UInt32 = 0
    var responseVisible = false
    var answering = false
  }

  private enum PendingRecord {
    case valid(VtdPageRequest, lost: Bool)
    case invalid(VtdInvalidPageRequest, lost: Bool)
  }

  private struct Identity {
    var device: UInt16 = 0
    var pasid: UInt32 = 0
    var pasidPresent = false
    var groups: UInt8 = 0
  }

  private var groups = InlineArray<128, Group>(repeating: Group())
  // Invariant: bit s is set exactly when groups[s] owns an open or
  // answering page-request group, and every occupied group is reachable
  // under its exact key hash in `index`.
  private var occupied = InlineArray<2, UInt64>(repeating: 0)
  private var index = InlineArray<256, Int32>(repeating: -1)
  // The retirement probe is keyed one level above a group: device and PASID,
  // without the group index. This fixed open-addressed summary counts the
  // group rows of each such identity, so retirement does not scan the group
  // storage as it fills with unrelated devices.
  private var identities = InlineArray<128, Identity>(repeating: Identity())
  private var identityOccupied = InlineArray<2, UInt64>(repeating: 0)
  private var identityIndex = InlineArray<256, Int32>(repeating: -1)
  private var identityCount = 0
  private var pending: PendingRecord?
  private var nextResponseToken: UInt32 = 1
  // Invariant: this is true exactly while one group owns a response that
  // has not completed. No newer response is started in that state, so the
  // single completion word at status + 8 has exactly one outstanding token.
  private var responseInFlight = false
  public private(set) var openGroupCount: UInt16 = 0

  public init() {}

  private func keyHash(device: UInt16, pasid: UInt32, pasidPresent: Bool, tag: UInt16) -> UInt64 {
    // Sixteen requester bits, twenty PASID bits, nine PRGI bits and the
    // PASID-present bit pack into 46 bits without overlap; the mixer is
    // only for probe distribution.
    mix(
      (UInt64(device) << 30) | (UInt64(pasid) << 10) | (UInt64(tag) << 1)
        | (pasidPresent ? 1 : 0))
  }

  private func hashOf(slot: Int) -> UInt64 {
    let group = groups[slot]
    return keyHash(device: group.device, pasid: group.pasid, pasidPresent: group.pasidPresent, tag: group.tag)
  }

  private func identityHash(device: UInt16, pasid: UInt32, pasidPresent: Bool) -> UInt64 {
    // Sixteen requester bits, twenty PASID bits and the PASID-present bit
    // pack into 37 bits without overlap. The group index is deliberately
    // absent: retirement asks whether any group of this device/PASID remains.
    mix((UInt64(device) << 21) | (UInt64(pasid) << 1) | (pasidPresent ? 1 : 0))
  }

  private func identityHashOf(slot: Int) -> UInt64 {
    let identity = identities[slot]
    return identityHash(
      device: identity.device, pasid: identity.pasid, pasidPresent: identity.pasidPresent)
  }

  private func findIdentitySlot(
    device: UInt16, pasid: UInt32, pasidPresent: Bool, hash: UInt64
  ) -> Int? {
    var at = Int(truncatingIfNeeded: hash) & 255
    while true {
      let entry = identityIndex[at]
      if entry < 0 { return nil }
      let candidate = identities[Int(entry)]
      if candidate.device == device, candidate.pasid == pasid,
        candidate.pasidPresent == pasidPresent
      {
        return Int(entry)
      }
      at = (at + 1) & 255
    }
  }

  private mutating func insertIdentityIndex(_ hash: UInt64, slot: Int) {
    var at = Int(truncatingIfNeeded: hash) & 255
    while identityIndex[at] >= 0 { at = (at + 1) & 255 }
    identityIndex[at] = Int32(slot)
  }

  private mutating func removeIdentityIndex(_ hash: UInt64, slot: Int) {
    var at = Int(truncatingIfNeeded: hash) & 255
    while identityIndex[at] != Int32(slot) {
      if identityIndex[at] < 0 { return }
      at = (at + 1) & 255
    }
    var hole = at
    var next = (hole + 1) & 255
    while identityIndex[next] >= 0 {
      let home = Int(truncatingIfNeeded: identityHashOf(slot: Int(identityIndex[next]))) & 255
      let stays = hole <= next ? (home > hole && home <= next) : (home > hole || home <= next)
      if !stays {
        identityIndex[hole] = identityIndex[next]
        hole = next
      }
      next = (next + 1) & 255
    }
    identityIndex[hole] = -1
  }

  /// Account one additional group of a device/PASID identity. False is
  /// impossible when the group-storage invariant holds because there are as
  /// many identity slots as group slots; returning rather than trapping keeps
  /// corrupted fixed storage fail-closed.
  private mutating func noteIdentity(device: UInt16, pasid: UInt32, pasidPresent: Bool) -> Bool {
    let hash = identityHash(device: device, pasid: pasid, pasidPresent: pasidPresent)
    if let existing = findIdentitySlot(
      device: device, pasid: pasid, pasidPresent: pasidPresent, hash: hash)
    {
      guard identities[existing].groups < .max else { return false }
      identities[existing].groups += 1
      return true
    }
    guard identityCount < 128 else { return false }
    var slot: Int?
    for word in 0..<2 where identityOccupied[word] != .max {
      let bit = (~identityOccupied[word]).trailingZeroBitCount
      let candidate = word * 64 + bit
      if candidate < 128 { slot = candidate }
      break
    }
    guard let fresh = slot else { return false }
    identities[fresh] = Identity(device: device, pasid: pasid, pasidPresent: pasidPresent, groups: 1)
    identityOccupied[fresh >> 6] |= 1 << UInt64(fresh & 63)
    identityCount += 1
    insertIdentityIndex(hash, slot: fresh)
    return true
  }

  private mutating func unnoteIdentity(device: UInt16, pasid: UInt32, pasidPresent: Bool) {
    let hash = identityHash(device: device, pasid: pasid, pasidPresent: pasidPresent)
    guard let slot = findIdentitySlot(
      device: device, pasid: pasid, pasidPresent: pasidPresent, hash: hash)
    else { return }
    if identities[slot].groups > 1 {
      identities[slot].groups -= 1
      return
    }
    removeIdentityIndex(hash, slot: slot)
    identities[slot] = Identity()
    identityOccupied[slot >> 6] &= ~(1 << UInt64(slot & 63))
    identityCount -= 1
  }

  private func findSlot(
    device: UInt16, pasid: UInt32, pasidPresent: Bool, tag: UInt16, hash: UInt64
  ) -> Int? {
    var at = Int(truncatingIfNeeded: hash) & 255
    while true {
      let entry = index[at]
      if entry < 0 { return nil }
      let candidate = groups[Int(entry)]
      if candidate.device == device, candidate.pasid == pasid,
        candidate.pasidPresent == pasidPresent, candidate.tag == tag
      {
        return Int(entry)
      }
      at = (at + 1) & 255
    }
  }

  private mutating func insertIndex(_ hash: UInt64, slot: Int) {
    var at = Int(truncatingIfNeeded: hash) & 255
    while index[at] >= 0 { at = (at + 1) & 255 }
    index[at] = Int32(slot)
  }

  private mutating func removeIndex(_ hash: UInt64, slot: Int) {
    var at = Int(truncatingIfNeeded: hash) & 255
    while index[at] != Int32(slot) {
      if index[at] < 0 { return }
      at = (at + 1) & 255
    }
    var hole = at
    var next = (hole + 1) & 255
    while index[next] >= 0 {
      let home = Int(truncatingIfNeeded: hashOf(slot: Int(index[next]))) & 255
      let stays = hole <= next ? (home > hole && home <= next) : (home > hole || home <= next)
      if !stays {
        index[hole] = index[next]
        hole = next
      }
      next = (next + 1) & 255
    }
    index[hole] = -1
  }

  private mutating func occupy(
    device: UInt16, pasid: UInt32, pasidPresent: Bool, tag: UInt16
  ) -> Int? {
    guard openGroupCount < 128 else { return nil }
    var slot: Int?
    for word in 0..<2 where occupied[word] != .max {
      let bit = (~occupied[word]).trailingZeroBitCount
      let candidate = word * 64 + bit
      if candidate < 128 { slot = candidate }
      break
    }
    guard let fresh = slot,
      noteIdentity(device: device, pasid: pasid, pasidPresent: pasidPresent)
    else { return nil }
    groups[fresh] = Group(device: device, pasid: pasid, pasidPresent: pasidPresent, tag: tag)
    occupied[fresh >> 6] |= 1 << UInt64(fresh & 63)
    openGroupCount += 1
    insertIndex(keyHash(device: device, pasid: pasid, pasidPresent: pasidPresent, tag: tag), slot: fresh)
    return fresh
  }

  private mutating func clearOccupied(_ slot: Int) {
    removeIndex(hashOf(slot: slot), slot: slot)
    let group = groups[slot]
    unnoteIdentity(device: group.device, pasid: group.pasid, pasidPresent: group.pasidPresent)
    groups[slot] = Group()
    occupied[slot >> 6] &= ~(1 << UInt64(slot & 63))
    openGroupCount -= 1
  }

  private func worseResponse(_ current: UInt8, _ candidate: VtdPageResponseStatus) -> UInt8 {
    // Invalid group evidence is stronger than a process-service failure,
    // and either is stronger than success; encode that precedence
    // explicitly rather than relying on the sparse architectural values.
    let invalid = UInt8(VtdPageResponseStatus.invalid.rawValue)
    let failure = UInt8(VtdPageResponseStatus.failure.rawValue)
    let incoming = UInt8(candidate.rawValue)
    if current == invalid || incoming == invalid { return invalid }
    if current == failure || incoming == failure { return failure }
    return UInt8(VtdPageResponseStatus.success.rawValue)
  }

  private mutating func freshResponseToken() -> UInt32 {
    let token = nextResponseToken
    nextResponseToken = nextResponseToken == .max ? 1 : nextResponseToken + 1
    return token
  }

  private mutating func responseCompleted(
    slot: Int, batch: inout VtdPageRequestServiceBatch
  ) {
    clearOccupied(slot)
    responseInFlight = false
    batch.answeredGroups += 1
  }

  /// Submit or poll the exact response owned by a group slot. Visibility
  /// matters: a `.refused` submission never reached the unit and may be
  /// submitted again with the same token, while a `.pending` submission may
  /// already have answered the device and is only polled. No second copy is
  /// ever written. While one response is unresolved newer responses remain
  /// behind it, preserving both the single completion token and ring-order
  /// fault evidence.
  private mutating func submitResponse<R: VtdRegisters & ~Copyable, M: VtdTableMemory & ~Copyable>(
    slot: Int, unit: VtdScalableUnit, batch: inout VtdPageRequestServiceBatch,
    registers r: inout R, memory: inout M
  ) {
    var group = groups[slot]
    group.answering = true
    groups[slot] = group

    if group.responseVisible {
      if unit.finishedPageResponse(token: group.responseToken, registers: &r, memory: &memory) {
        responseCompleted(slot: slot, batch: &batch)
      } else {
        batch.responsesPending = true
      }
      return
    }

    if responseInFlight, group.responseToken == 0 {
      batch.responsesPending = true
      return
    }

    if group.responseToken == 0 {
      let status = VtdPageResponseStatus(rawValue: UInt64(group.response)) ?? .failure
      if UInt8(status.rawValue) != group.response {
        // The only writers are below and write representable responses. Keep
        // fail-closed behavior for memory corruption rather than
        // manufacturing success evidence.
        group.response = UInt8(status.rawValue)
      }
      group.responseToken = freshResponseToken()
      groups[slot] = group
      let submission = unit.completePageRequest(
        device: group.device, pasid: group.pasid, pasidPresent: group.pasidPresent,
        tag: group.tag, status: status, token: group.responseToken,
        registers: &r, memory: &memory)
      switch submission {
      case .complete:
        responseCompleted(slot: slot, batch: &batch)
      case .pending(let token):
        group.responseToken = token
        group.responseVisible = true
        groups[slot] = group
        responseInFlight = true
        batch.responsesPending = true
      case .refused:
        // Keep the token and answering ownership. The primitive contracts
        // that nothing became visible, so retrying this same submission is
        // safe; a newer response must still not pass it.
        responseInFlight = true
        batch.responsesPending = true
      }
      return
    }

    // A nonzero token without visible evidence is the exact retry of a
    // submission that was previously refused before the tail pointer. The
    // response bits cannot have changed while the group owns them.
    guard let status = VtdPageResponseStatus(rawValue: UInt64(group.response)) else {
      group.response = UInt8(VtdPageResponseStatus.failure.rawValue)
      groups[slot] = group
      batch.responsesPending = true
      return
    }
    switch unit.completePageRequest(
      device: group.device, pasid: group.pasid, pasidPresent: group.pasidPresent,
      tag: group.tag, status: status, token: group.responseToken,
      registers: &r, memory: &memory)
    {
    case .complete:
      responseCompleted(slot: slot, batch: &batch)
    case .pending(let token):
      group.responseToken = token
      group.responseVisible = true
      groups[slot] = group
      responseInFlight = true
      batch.responsesPending = true
    case .refused:
      responseInFlight = true
      batch.responsesPending = true
    }
  }

  private mutating func retryResponses<R: VtdRegisters & ~Copyable, M: VtdTableMemory & ~Copyable>(
    unit: VtdScalableUnit, batch: inout VtdPageRequestServiceBatch,
    registers r: inout R, memory: inout M
  ) {
    for word in 0..<2 {
      var bits = occupied[word]
      while bits != 0 {
        let bit = bits.trailingZeroBitCount
        let slot = word * 64 + bit
        bits &= bits - 1
        if groups[slot].answering {
          submitResponse(slot: slot, unit: unit, batch: &batch, registers: &r, memory: &memory)
          if batch.responsesPending { return }
        }
      }
    }
  }

  /// After hardware overflow, no collecting group can wait for a last
  /// record whose identity may have been lost. Fail every open group that
  /// has not already answered. Never-opened lost groups are unknowable; the
  /// batch's `lostRequests` evidence lets outer SVA composition treat
  /// affected PASIDs conservatively instead of pretending the requests were
  /// serviced.
  private mutating func failCollectingGroupsAfterLoss<
    R: VtdRegisters & ~Copyable, M: VtdTableMemory & ~Copyable
  >(
    unit: VtdScalableUnit, batch: inout VtdPageRequestServiceBatch,
    registers r: inout R, memory: inout M
  ) {
    for word in 0..<2 {
      var bits = occupied[word]
      while bits != 0 {
        let bit = bits.trailingZeroBitCount
        let slot = word * 64 + bit
        bits &= bits - 1
        if !groups[slot].answering {
          var group = groups[slot]
          group.response = UInt8(VtdPageResponseStatus.failure.rawValue)
          groups[slot] = group
          submitResponse(slot: slot, unit: unit, batch: &batch, registers: &r, memory: &memory)
          if batch.responsesPending { return }
        }
      }
    }
  }

  /// Process one valid request. False means every group slot is occupied by
  /// other exact keys; the caller keeps the record in `pending` rather than
  /// dropping it or servicing later ring evidence first.
  private mutating func processValid<R: VtdRegisters & ~Copyable, M: VtdTableMemory & ~Copyable>(
    _ request: VtdPageRequest, unit: VtdScalableUnit, domain: borrowing SvaDomain,
    page: UInt64, batch: inout VtdPageRequestServiceBatch,
    registers r: inout R, memory: inout M,
    servicePage: (SvaFaultServiceRequest) -> Bool
  ) -> Bool {
    let hash = keyHash(
      device: request.device, pasid: request.pasid, pasidPresent: true, tag: request.tag)
    let slot: Int
    if let existing = findSlot(
      device: request.device, pasid: request.pasid, pasidPresent: true, tag: request.tag,
      hash: hash)
    {
      if groups[existing].answering {
        batch.conflictingRecords += 1
        return true
      }
      slot = existing
    } else {
      guard let fresh = occupy(
        device: request.device, pasid: request.pasid, pasidPresent: true, tag: request.tag)
      else { return false }
      slot = fresh
    }

    var group = groups[slot]
    if group.response == UInt8(VtdPageResponseStatus.success.rawValue) {
      if let serviceRequest = request.serviceRequest(page: page) {
        switch domain.verdict(for: serviceRequest) {
        case .service(let device, let process, let address, let access):
          batch.servicedPages += 1
          let fault = SvaFaultServiceRequest(
            device: device, requester: UInt32(request.device), pasid: request.pasid,
            process: process, address: address, access: access)
          if !servicePage(fault) {
            group.response = worseResponse(group.response, .failure)
          }
        case .noBinding:
          group.response = worseResponse(group.response, .invalid)
        case .malformed:
          // The VT-d parser already validated alignment and access. This
          // branch is memory-corruption defense, not normal device input.
          group.response = worseResponse(group.response, .failure)
        }
      } else {
        group.response = worseResponse(group.response, .failure)
      }
    }
    groups[slot] = group
    if request.last {
      submitResponse(slot: slot, unit: unit, batch: &batch, registers: &r, memory: &memory)
    }
    return true
  }

  /// Process one malformed but answerable record. A malformed record
  /// poisons the exact group it names, but the response still waits for
  /// that group's architected last-page mark: answering early would
  /// fabricate group completion evidence the device never supplied.
  private mutating func processInvalid<R: VtdRegisters & ~Copyable, M: VtdTableMemory & ~Copyable>(
    _ invalid: VtdInvalidPageRequest, unit: VtdScalableUnit,
    batch: inout VtdPageRequestServiceBatch,
    registers r: inout R, memory: inout M
  ) -> Bool {
    guard invalid.answerable else { return true }
    let hash = keyHash(
      device: invalid.device, pasid: invalid.pasid, pasidPresent: invalid.pasidPresent,
      tag: invalid.tag)
    let slot: Int
    if let existing = findSlot(
      device: invalid.device, pasid: invalid.pasid, pasidPresent: invalid.pasidPresent,
      tag: invalid.tag, hash: hash)
    {
      if groups[existing].answering {
        batch.conflictingRecords += 1
        return true
      }
      slot = existing
    } else {
      guard let fresh = occupy(
        device: invalid.device, pasid: invalid.pasid, pasidPresent: invalid.pasidPresent,
        tag: invalid.tag)
      else { return false }
      slot = fresh
    }
    var group = groups[slot]
    group.response = worseResponse(group.response, .failure)
    groups[slot] = group
    if invalid.last {
      submitResponse(slot: slot, unit: unit, batch: &batch, registers: &r, memory: &memory)
    }
    return true
  }

  private mutating func processPending<R: VtdRegisters & ~Copyable, M: VtdTableMemory & ~Copyable>(
    _ record: PendingRecord, unit: VtdScalableUnit, domain: borrowing SvaDomain,
    page: UInt64, batch: inout VtdPageRequestServiceBatch,
    registers r: inout R, memory: inout M,
    servicePage: (SvaFaultServiceRequest) -> Bool
  ) -> Bool {
    switch record {
    case .valid(let request, _):
      return processValid(
        request, unit: unit, domain: domain, page: page, batch: &batch, registers: &r,
        memory: &memory, servicePage: servicePage)
    case .invalid(let invalid, _):
      return processInvalid(invalid, unit: unit, batch: &batch, registers: &r, memory: &memory)
    }
  }

  /// Whether this exact page-request identity still owns software-visible
  /// work: a consumed record held behind full group storage, a collecting
  /// group, or a group whose response has not completed. Besides the one
  /// held record, the probe is an indexed lookup in fixed identity storage,
  /// never a scan of group slots, the hardware ring or an unbounded history.
  /// PASID retirement uses a true answer as proof that
  /// the queue must be drained again before the hardware drain sequence;
  /// a false answer is exact because response completion removes the slot.
  public func unresolvedRequests(device: UInt16, pasid: UInt32, pasidPresent: Bool) -> Bool {
    if let pending {
      switch pending {
      case .valid(let request, _):
        // A valid VT-d request necessarily carried its PASID; only invalid
        // records retain the architecturally distinct absent form.
        if pasidPresent, request.device == device, request.pasid == pasid {
          return true
        }
      case .invalid(let invalid, _):
        if invalid.device == device, invalid.pasid == pasid, invalid.pasidPresent == pasidPresent {
          return true
        }
      }
    }
    let hash = identityHash(device: device, pasid: pasid, pasidPresent: pasidPresent)
    return findIdentitySlot(device: device, pasid: pasid, pasidPresent: pasidPresent, hash: hash)
      != nil
  }

  /// Drain the currently visible bounded suffix of the page-request ring.
  /// Response retries are attempted first because they already own machine
  /// state. Records are then consumed in ring order. `servicePage` is
  /// called only for a request whose PASID is a live bound binding of
  /// `domain`; unbound requests stay grouped until their last record and
  /// are answered invalid, while fault-service failure is answered as
  /// failure.
  ///
  /// A stop marker is consumed without service or response, exactly as the
  /// architecture requires. `.lost` fails every still collecting group
  /// once, as described on the batch. The function's work is bounded by the
  /// 128-position hardware ring plus at most 128 response retries and a
  /// fixed-size index probe for each record.
  public mutating func drain<R: VtdRegisters & ~Copyable, M: VtdTableMemory & ~Copyable>(
    unit: VtdScalableUnit, domain: borrowing SvaDomain, page: UInt64,
    registers r: inout R, memory: inout M,
    servicePage: (SvaFaultServiceRequest) -> Bool
  ) -> VtdPageRequestServiceBatch {
    var batch = VtdPageRequestServiceBatch()
    retryResponses(unit: unit, batch: &batch, registers: &r, memory: &memory)
    if batch.responsesPending { return batch }

    if let record = pending {
      if processPending(
        record, unit: unit, domain: domain, page: page, batch: &batch, registers: &r,
        memory: &memory, servicePage: servicePage)
      {
        pending = nil
      } else {
        batch.capacityLimited = true
        return batch
      }
    }

    while true {
      switch unit.nextPageRequest(page: page, registers: &r, memory: &memory) {
      case .empty:
        return batch
      case .invalidQueue:
        batch.invalidQueue = true
        return batch
      case .lost:
        batch.lostRequests = true
        failCollectingGroupsAfterLoss(
          unit: unit, batch: &batch, registers: &r, memory: &memory)
        return batch
      case .stopMarker(let lost):
        batch.consumedRecords += 1
        batch.stopMarkers += 1
        if lost { batch.lostRequests = true }
      case .invalid(let invalid, let lost):
        batch.consumedRecords += 1
        batch.malformedRecords += 1
        let record = PendingRecord.invalid(invalid, lost: lost)
        if processInvalid(invalid, unit: unit, batch: &batch, registers: &r, memory: &memory) {
          if lost { batch.lostRequests = true }
          if batch.responsesPending { return batch }
        } else {
          pending = record
          batch.capacityLimited = true
          return batch
        }
      case .request(let request, let lost):
        batch.consumedRecords += 1
        let record = PendingRecord.valid(request, lost: lost)
        if processValid(
          request, unit: unit, domain: domain, page: page, batch: &batch, registers: &r,
          memory: &memory, servicePage: servicePage)
        {
          if lost { batch.lostRequests = true }
          if batch.responsesPending { return batch }
        } else {
          pending = record
          batch.capacityLimited = true
          return batch
        }
      }
    }
  }
}
