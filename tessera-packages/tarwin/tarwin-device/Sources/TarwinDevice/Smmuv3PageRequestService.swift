// SMMUv3 page-request service composition (Tarwin §13.12, §19.4 rule 5).
// `Smmuv3PageRequests` owns the architectural queue and fire-and-forget
// response encoding; this owner groups consumed records, applies the live
// `SvaDomain` binding evidence, invokes the process fault service and answers
// exactly one completed group at a time. It is deliberately not an interrupt
// handler: process faulting may take memory-management locks, so composition
// calls `drain` from the fault-service context after the interrupt has made
// the queue evidence visible.

/// Accounting for one bounded drain of an SMMUv3 page-request queue. Counts
/// are exact work performed by this invocation; `responsesPending` means one
/// or more exact responses have been selected but could not yet be published
/// to the command queue. Publication is the fire-and-forget visibility
/// boundary, so a pending response was definitely never visible and is
/// retried unchanged rather than duplicated.
public struct Smmuv3PageRequestServiceBatch: Equatable, Sendable {
  /// Present records consumed exactly once from the hardware queue.
  public var consumedRecords: UInt16 = 0
  /// Pages offered to the process fault service with exact process, address
  /// and permission evidence.
  public var servicedPages: UInt16 = 0
  /// Groups whose response became hardware-visible in this drain.
  public var answeredGroups: UInt16 = 0
  /// Malformed or architecturally unserviceable records consumed by the
  /// queue parser. Records outside the unit's stream width cannot be
  /// answered; other invalid records poison and fail their exact group.
  public var malformedRecords: UInt16 = 0
  /// Records that violated the page-request-group identity rules, including
  /// reuse of one exact `(stream, PASID-presence, PASID, group)` identity
  /// while its response is still waiting for command-queue publication.
  public var conflictingRecords: UInt16 = 0
  /// Hardware overflow was observed after the queue drained. Every
  /// collecting group was conservatively failed; the identities of
  /// never-opened lost groups are unknowable and remain composition
  /// diagnostic evidence.
  public var lostRequests = false
  /// The unit or queue itself was not valid serviceable evidence.
  public var invalidQueue = false
  /// At least one exact response remains pending because the command queue
  /// was full, error-latched or otherwise refused pre-visible publication.
  /// The same response is retried; no replacement identity is invented.
  public var responsesPending = false
  /// Every group slot is occupied, so one consumed record is being held in
  /// the service rather than being serviced out of ring order. The drain is
  /// retried after currently open groups complete or are failed.
  public var capacityLimited = false

  public init() {}
}

/// Serialized page-request service for one SMMUv3 unit.
///
/// PCIe scopes a page-request group index within its PASID, so the exact key
/// is `(stream, PASID-presence, PASID, group)`, not the nine-bit group alone.
/// Absent-PASID evidence canonicalizes the ignored PASID bits to zero for
/// grouping; the raw bits remain diagnostic evidence in the consumed invalid
/// record but cannot name a distinct architectural response identity. The
/// service owns 256 group records — the largest implemented one-page PRI
/// queue — behind a fixed 512-entry open-addressed index. Finding, opening,
/// closing and retrying a group is a bounded indexed probe rather than a scan
/// of groups, streams, PASIDs or the queue. When all 256 records are occupied
/// the next consumed record remains inside this service and the drain stops:
/// consuming later records around it would reorder queue evidence, while
/// dropping it would be loss hardware did not cause. Correct platform
/// composition sizes PRI's outstanding-request programming so this is
/// overload evidence, not normal operation.
///
/// The retirement probe is indexed one level above a group, at `(stream,
/// PASID-presence, PASID)`, so PASID teardown does not scan group storage.
/// The type is noncopyable because ownership of pre-visible retry state is
/// part of the machine. The `servicePage` closure is the composition's
/// process fault service. It must synchronously establish (or prove already
/// established) the exact requested permissions in the named process and
/// answer true, or answer false without partial-success evidence. It is
/// invoked at most once for each consumed page record, in queue order, even
/// when groups interleave.
public struct Smmuv3PageRequestService: ~Copyable {
  private struct Group {
    var stream: UInt32 = 0
    var pasid: UInt32 = 0
    var pasidPresent = false
    var group: UInt16 = 0
    var response = UInt8(Smmuv3PageResponseStatus.success.rawValue)
    var answering = false
  }

  private enum PendingRecord {
    case valid(Smmuv3PageRequest, lost: Bool)
    case invalid(Smmuv3InvalidPageRequest, lost: Bool)
  }

  private struct Identity {
    var stream: UInt32 = 0
    var pasid: UInt32 = 0
    var pasidPresent = false
    var groups: UInt16 = 0
  }

  private var groups = InlineArray<256, Group>(repeating: Group())
  // Invariant: bit s is set exactly when groups[s] owns an open or answering
  // page-request group, and every occupied group is reachable under its exact
  // key hash in `index`.
  private var occupied = InlineArray<4, UInt64>(repeating: 0)
  private var index = InlineArray<512, Int32>(repeating: -1)
  // The retirement probe is keyed one level above a group: stream and PASID,
  // without the group index. This fixed open-addressed summary counts the
  // group rows of each such identity, so retirement does not scan the group
  // storage as it fills with unrelated devices.
  private var identities = InlineArray<256, Identity>(repeating: Identity())
  private var identityOccupied = InlineArray<4, UInt64>(repeating: 0)
  private var identityIndex = InlineArray<512, Int32>(repeating: -1)
  private var identityCount = 0
  private var pending: PendingRecord?
  public private(set) var openGroupCount: UInt16 = 0

  public init() {}

  private func keyPasid(_ pasid: UInt32, present: Bool) -> UInt32 {
    present ? pasid : 0
  }

  private func keyHash(stream: UInt32, pasid: UInt32, pasidPresent: Bool, group: UInt16) -> UInt64
  {
    // Thirty-two stream bits, twenty PASID bits, nine PRG-index bits and the
    // PASID-present bit pack into 62 bits without overlap; the mixer is only
    // for probe distribution.
    let keyPasid = UInt64(self.keyPasid(pasid, present: pasidPresent))
    return mix(
      UInt64(stream) << 30 | keyPasid << 10 | UInt64(group) << 1
        | (pasidPresent ? 1 : 0))
  }

  private func hashOf(slot: Int) -> UInt64 {
    let group = groups[slot]
    return keyHash(
      stream: group.stream, pasid: group.pasid, pasidPresent: group.pasidPresent,
      group: group.group)
  }

  private func identityHash(stream: UInt32, pasid: UInt32, pasidPresent: Bool) -> UInt64 {
    // Thirty-two stream bits, twenty PASID bits and the PASID-present bit
    // pack into 53 bits without overlap. The group index is deliberately
    // absent: retirement asks whether any group of this stream/PASID remains.
    mix(
      UInt64(stream) << 21 | UInt64(keyPasid(pasid, present: pasidPresent)) << 1
        | (pasidPresent ? 1 : 0))
  }

  private func identityHashOf(slot: Int) -> UInt64 {
    let identity = identities[slot]
    return identityHash(
      stream: identity.stream, pasid: identity.pasid, pasidPresent: identity.pasidPresent)
  }

  private func findIdentitySlot(
    stream: UInt32, pasid: UInt32, pasidPresent: Bool, hash: UInt64
  ) -> Int? {
    var at = Int(truncatingIfNeeded: hash) & 511
    while true {
      let entry = identityIndex[at]
      if entry < 0 { return nil }
      let candidate = identities[Int(entry)]
      if candidate.stream == stream, candidate.pasid == keyPasid(pasid, present: pasidPresent),
        candidate.pasidPresent == pasidPresent
      {
        return Int(entry)
      }
      at = (at + 1) & 511
    }
  }

  private mutating func insertIdentityIndex(_ hash: UInt64, slot: Int) {
    var at = Int(truncatingIfNeeded: hash) & 511
    while identityIndex[at] >= 0 { at = (at + 1) & 511 }
    identityIndex[at] = Int32(slot)
  }

  private mutating func removeIdentityIndex(_ hash: UInt64, slot: Int) {
    var at = Int(truncatingIfNeeded: hash) & 511
    while identityIndex[at] != Int32(slot) {
      if identityIndex[at] < 0 { return }
      at = (at + 1) & 511
    }
    var hole = at
    var next = (hole + 1) & 511
    while identityIndex[next] >= 0 {
      let home = Int(truncatingIfNeeded: identityHashOf(slot: Int(identityIndex[next]))) & 511
      let stays = hole <= next ? (home > hole && home <= next) : (home > hole || home <= next)
      if !stays {
        identityIndex[hole] = identityIndex[next]
        hole = next
      }
      next = (next + 1) & 511
    }
    identityIndex[hole] = -1
  }

  /// Account one additional group of a stream/PASID identity. False is
  /// impossible when the group-storage invariant holds because there are as
  /// many identity slots as group slots; returning rather than trapping keeps
  /// corrupted fixed storage fail-closed.
  private mutating func noteIdentity(stream: UInt32, pasid: UInt32, pasidPresent: Bool) -> Bool {
    let pasid = keyPasid(pasid, present: pasidPresent)
    let hash = identityHash(stream: stream, pasid: pasid, pasidPresent: pasidPresent)
    if let existing = findIdentitySlot(
      stream: stream, pasid: pasid, pasidPresent: pasidPresent, hash: hash)
    {
      guard identities[existing].groups < .max else { return false }
      identities[existing].groups += 1
      return true
    }
    guard identityCount < 256 else { return false }
    var slot: Int?
    for word in 0..<4 where identityOccupied[word] != .max {
      let bit = (~identityOccupied[word]).trailingZeroBitCount
      let candidate = word * 64 + bit
      if candidate < 256 { slot = candidate }
      break
    }
    guard let fresh = slot else { return false }
    identities[fresh] = Identity(
      stream: stream, pasid: pasid, pasidPresent: pasidPresent, groups: 1)
    identityOccupied[fresh >> 6] |= 1 << UInt64(fresh & 63)
    identityCount += 1
    insertIdentityIndex(hash, slot: fresh)
    return true
  }

  private mutating func unnoteIdentity(stream: UInt32, pasid: UInt32, pasidPresent: Bool) {
    let pasid = keyPasid(pasid, present: pasidPresent)
    let hash = identityHash(stream: stream, pasid: pasid, pasidPresent: pasidPresent)
    guard let slot = findIdentitySlot(
      stream: stream, pasid: pasid, pasidPresent: pasidPresent, hash: hash)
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
    stream: UInt32, pasid: UInt32, pasidPresent: Bool, group: UInt16, hash: UInt64
  ) -> Int? {
    var at = Int(truncatingIfNeeded: hash) & 511
    while true {
      let entry = index[at]
      if entry < 0 { return nil }
      let candidate = groups[Int(entry)]
      if candidate.stream == stream, candidate.pasid == keyPasid(pasid, present: pasidPresent),
        candidate.pasidPresent == pasidPresent, candidate.group == group
      {
        return Int(entry)
      }
      at = (at + 1) & 511
    }
  }

  private mutating func insertIndex(_ hash: UInt64, slot: Int) {
    var at = Int(truncatingIfNeeded: hash) & 511
    while index[at] >= 0 { at = (at + 1) & 511 }
    index[at] = Int32(slot)
  }

  private mutating func removeIndex(_ hash: UInt64, slot: Int) {
    var at = Int(truncatingIfNeeded: hash) & 511
    while index[at] != Int32(slot) {
      if index[at] < 0 { return }
      at = (at + 1) & 511
    }
    var hole = at
    var next = (hole + 1) & 511
    while index[next] >= 0 {
      let home = Int(truncatingIfNeeded: hashOf(slot: Int(index[next]))) & 511
      let stays = hole <= next ? (home > hole && home <= next) : (home > hole || home <= next)
      if !stays {
        index[hole] = index[next]
        hole = next
      }
      next = (next + 1) & 511
    }
    index[hole] = -1
  }

  private mutating func occupy(
    stream: UInt32, pasid: UInt32, pasidPresent: Bool, group: UInt16
  ) -> Int? {
    guard openGroupCount < 256 else { return nil }
    let pasid = keyPasid(pasid, present: pasidPresent)
    var slot: Int?
    for word in 0..<4 where occupied[word] != .max {
      let bit = (~occupied[word]).trailingZeroBitCount
      let candidate = word * 64 + bit
      if candidate < 256 { slot = candidate }
      break
    }
    guard let fresh = slot,
      noteIdentity(stream: stream, pasid: pasid, pasidPresent: pasidPresent)
    else { return nil }
    groups[fresh] = Group(
      stream: stream, pasid: pasid, pasidPresent: pasidPresent, group: group)
    occupied[fresh >> 6] |= 1 << UInt64(fresh & 63)
    openGroupCount += 1
    insertIndex(
      keyHash(stream: stream, pasid: pasid, pasidPresent: pasidPresent, group: group),
      slot: fresh)
    return fresh
  }

  private mutating func clearOccupied(_ slot: Int) {
    removeIndex(hashOf(slot: slot), slot: slot)
    let group = groups[slot]
    unnoteIdentity(stream: group.stream, pasid: group.pasid, pasidPresent: group.pasidPresent)
    groups[slot] = Group()
    occupied[slot >> 6] &= ~(1 << UInt64(slot & 63))
    openGroupCount -= 1
  }

  private func worseResponse(_ current: UInt8, _ candidate: Smmuv3PageResponseStatus) -> UInt8 {
    // Failure is stronger than denial — malformed evidence must not be
    // softened into a mere refusal — and either is stronger than success.
    // Encode that precedence explicitly rather than relying on the sparse
    // architectural values 0, 1 and 2.
    let failure = UInt8(Smmuv3PageResponseStatus.failure.rawValue)
    let deny = UInt8(Smmuv3PageResponseStatus.deny.rawValue)
    let incoming = UInt8(candidate.rawValue)
    if current == failure || incoming == failure { return failure }
    if current == deny || incoming == deny { return deny }
    return UInt8(Smmuv3PageResponseStatus.success.rawValue)
  }

  /// Publish or retry the exact response owned by a group slot. SMMUv3 PRI
  /// responses are fire-and-forget: the primitive's true result is the
  /// producer-publication visibility boundary and its false result is a
  /// definite pre-visible refusal. Retrying the same response therefore
  /// cannot duplicate hardware-visible evidence.
  private mutating func submitResponse<R: Smmuv3Registers & ~Copyable, M: Smmuv3Memory & ~Copyable>(
    slot: Int, unit: Smmuv3Unit, batch: inout Smmuv3PageRequestServiceBatch,
    registers r: inout R, memory: inout M
  ) {
    var group = groups[slot]
    group.answering = true
    groups[slot] = group
    guard let status = Smmuv3PageResponseStatus(rawValue: UInt64(group.response)) else {
      // The only writers are below and write representable responses. Keep a
      // fail-closed behavior for memory corruption rather than manufacturing
      // success evidence.
      group.response = UInt8(Smmuv3PageResponseStatus.failure.rawValue)
      groups[slot] = group
      batch.responsesPending = true
      return
    }
    if unit.completePageRequest(
      stream: group.stream, pasid: group.pasid, pasidPresent: group.pasidPresent,
      group: group.group, status: status, registers: &r, memory: &memory)
    {
      clearOccupied(slot)
      batch.answeredGroups += 1
    } else {
      batch.responsesPending = true
    }
  }

  private mutating func retryResponses<R: Smmuv3Registers & ~Copyable, M: Smmuv3Memory & ~Copyable>(
    unit: Smmuv3Unit, batch: inout Smmuv3PageRequestServiceBatch,
    registers r: inout R, memory: inout M
  ) {
    for word in 0..<4 {
      var bits = occupied[word]
      while bits != 0 {
        let bit = bits.trailingZeroBitCount
        let slot = word * 64 + bit
        bits &= bits - 1
        if groups[slot].answering {
          submitResponse(slot: slot, unit: unit, batch: &batch, registers: &r, memory: &memory)
        }
      }
    }
  }

  /// After hardware overflow, no collecting group can wait for a last record
  /// whose identity may have been lost. Fail every open group that has not
  /// already selected its response. Never-opened lost groups are unknowable;
  /// the batch's `lostRequests` evidence lets outer SVA composition treat
  /// affected PASIDs conservatively instead of pretending they were serviced.
  private mutating func failCollectingGroupsAfterLoss<
    R: Smmuv3Registers & ~Copyable, M: Smmuv3Memory & ~Copyable
  >(
    unit: Smmuv3Unit, batch: inout Smmuv3PageRequestServiceBatch,
    registers r: inout R, memory: inout M
  ) {
    for word in 0..<4 {
      var bits = occupied[word]
      while bits != 0 {
        let bit = bits.trailingZeroBitCount
        let slot = word * 64 + bit
        bits &= bits - 1
        if !groups[slot].answering {
          var group = groups[slot]
          group.response = UInt8(Smmuv3PageResponseStatus.failure.rawValue)
          groups[slot] = group
          submitResponse(slot: slot, unit: unit, batch: &batch, registers: &r, memory: &memory)
        }
      }
    }
  }

  /// Process one valid request. False means every group slot is occupied by
  /// other exact keys; the caller keeps the record in `pending` rather than
  /// dropping it or servicing later queue evidence first.
  private mutating func processValid<R: Smmuv3Registers & ~Copyable, M: Smmuv3Memory & ~Copyable>(
    _ request: Smmuv3PageRequest, unit: Smmuv3Unit, domain: borrowing SvaDomain,
    page: UInt64, batch: inout Smmuv3PageRequestServiceBatch,
    registers r: inout R, memory: inout M,
    servicePage: (SvaFaultServiceRequest) -> Bool
  ) -> Bool {
    let hash = keyHash(
      stream: request.stream, pasid: request.pasid, pasidPresent: true, group: request.group)
    let slot: Int
    if let existing = findSlot(
      stream: request.stream, pasid: request.pasid, pasidPresent: true, group: request.group,
      hash: hash)
    {
      if groups[existing].answering {
        batch.conflictingRecords += 1
        return true
      }
      slot = existing
    } else {
      guard let fresh = occupy(
        stream: request.stream, pasid: request.pasid, pasidPresent: true, group: request.group)
      else { return false }
      slot = fresh
    }

    var group = groups[slot]
    if group.response == UInt8(Smmuv3PageResponseStatus.success.rawValue) {
      if let serviceRequest = request.serviceRequest(page: page) {
        switch domain.verdict(for: serviceRequest) {
        case .service(let device, let process, let address, let access):
          batch.servicedPages += 1
          let fault = SvaFaultServiceRequest(
            device: device, requester: request.stream, pasid: request.pasid,
            process: process, address: address, access: access)
          if !servicePage(fault) {
            group.response = worseResponse(group.response, .failure)
          }
        case .noBinding:
          group.response = worseResponse(group.response, .deny)
        case .malformed:
          // The SMMU parser already validated alignment and access. This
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

  /// Process one malformed but answerable record. A malformed record poisons
  /// the exact group it names, but the response still waits for that group's
  /// architected last-page mark: answering early would fabricate group
  /// completion evidence the device never supplied. A stream outside the
  /// width routed to this unit cannot be encoded as a trusted response and
  /// remains unanswerable integrity evidence.
  private mutating func processInvalid<R: Smmuv3Registers & ~Copyable, M: Smmuv3Memory & ~Copyable>(
    _ invalid: Smmuv3InvalidPageRequest, unit: Smmuv3Unit,
    batch: inout Smmuv3PageRequestServiceBatch,
    registers r: inout R, memory: inout M
  ) -> Bool {
    guard invalid.defect != .streamTooWide else { return true }
    let pasid = keyPasid(invalid.pasid, present: invalid.pasidPresent)
    let hash = keyHash(
      stream: invalid.stream, pasid: pasid, pasidPresent: invalid.pasidPresent,
      group: invalid.group)
    let slot: Int
    if let existing = findSlot(
      stream: invalid.stream, pasid: pasid, pasidPresent: invalid.pasidPresent,
      group: invalid.group, hash: hash)
    {
      if groups[existing].answering {
        batch.conflictingRecords += 1
        return true
      }
      slot = existing
    } else {
      guard let fresh = occupy(
        stream: invalid.stream, pasid: pasid, pasidPresent: invalid.pasidPresent,
        group: invalid.group)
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

  private mutating func processPending<R: Smmuv3Registers & ~Copyable, M: Smmuv3Memory & ~Copyable>(
    _ record: PendingRecord, unit: Smmuv3Unit, domain: borrowing SvaDomain, page: UInt64,
    batch: inout Smmuv3PageRequestServiceBatch,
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
  /// group, or a group whose response is waiting for pre-visible command
  /// publication. Besides the one held record, the probe is an indexed lookup
  /// in fixed identity storage, never a scan of group slots, the hardware
  /// queue or an unbounded history. PASID retirement uses a true answer as
  /// proof that the queue must be drained again before the hardware detach
  /// sequence; a false answer is exact because response publication removes
  /// the slot.
  public func unresolvedRequests(stream: UInt32, pasid: UInt32, pasidPresent: Bool) -> Bool {
    let pasid = keyPasid(pasid, present: pasidPresent)
    if let pending {
      switch pending {
      case .valid(let request, _):
        // A valid SMMU request necessarily carried its PASID; only invalid
        // records retain the architecturally distinct absent form.
        if pasidPresent, request.stream == stream, request.pasid == pasid {
          return true
        }
      case .invalid(let invalid, _):
        if invalid.stream == stream,
          keyPasid(invalid.pasid, present: invalid.pasidPresent) == pasid,
          invalid.pasidPresent == pasidPresent
        {
          return true
        }
      }
    }
    let hash = identityHash(stream: stream, pasid: pasid, pasidPresent: pasidPresent)
    return findIdentitySlot(stream: stream, pasid: pasid, pasidPresent: pasidPresent, hash: hash)
      != nil
  }

  /// Drain the currently visible bounded suffix of the page-request queue.
  /// Response publication retries are attempted first because they already
  /// own machine state. Records are then consumed in queue order.
  /// `servicePage` is called only for a request whose PASID is a live bound
  /// binding of `domain`; unbound requests stay grouped until their last
  /// record and are denied, malformed group evidence is failed, and
  /// fault-service failure is answered as failure.
  ///
  /// `.lost` fails every still collecting group once, as described on the
  /// batch. The function's work is bounded by the implemented 256-record
  /// hardware queue plus at most 256 response retries and a fixed-size index
  /// probe for each record.
  public mutating func drain<R: Smmuv3Registers & ~Copyable, M: Smmuv3Memory & ~Copyable>(
    unit: Smmuv3Unit, domain: borrowing SvaDomain, page: UInt64,
    registers r: inout R, memory: inout M,
    servicePage: (SvaFaultServiceRequest) -> Bool
  ) -> Smmuv3PageRequestServiceBatch {
    var batch = Smmuv3PageRequestServiceBatch()
    retryResponses(unit: unit, batch: &batch, registers: &r, memory: &memory)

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
      case .invalid(let invalid, let lost):
        batch.consumedRecords += 1
        batch.malformedRecords += 1
        let record = PendingRecord.invalid(invalid, lost: lost)
        if processInvalid(invalid, unit: unit, batch: &batch, registers: &r, memory: &memory) {
          if lost { batch.lostRequests = true }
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
        } else {
          pending = record
          batch.capacityLimited = true
          return batch
        }
      }
    }
  }
}
