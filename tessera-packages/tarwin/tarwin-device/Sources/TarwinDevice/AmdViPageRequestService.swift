// AMD-Vi peripheral page-request service composition (Tarwin §13.12,
// §19.4 rule 5). `AmdViPageRequests` owns the architectural ring and command
// encoding; this owner groups consumed records, applies the live `SvaDomain`
// binding evidence, invokes the process fault service and answers exactly one
// completed group at a time. It is deliberately not an interrupt handler:
// process faulting may take memory-management locks, so composition calls
// `drain` from the fault-service context after the interrupt has made the
// ring evidence visible.

/// Accounting for one bounded drain of an AMD-Vi page-request log. Counts
/// are exact work performed by this invocation; `responsesPending` means one
/// or more exact COMPLETE_PPR_REQUEST responses have not completed. A
/// definitely pre-visible response is retried unchanged; a visible one is
/// polled and is never written a second time.
public struct AmdViPageRequestServiceBatch: Equatable, Sendable {
  /// Present records consumed exactly once from the hardware ring.
  public var consumedRecords: UInt16 = 0
  /// Pages offered to the process fault service with exact process, address
  /// and permission evidence.
  public var servicedPages: UInt16 = 0
  /// Groups whose response command completed definitely in this drain.
  public var answeredGroups: UInt16 = 0
  /// Malformed or architecturally unsupported records consumed by the ring
  /// parser. Unsupported record types cannot be answered; answerable invalid
  /// records are failed through the command queue.
  public var malformedRecords: UInt16 = 0
  /// Records that violated the page-request-group identity rules, including
  /// reuse of one exact `(device, PASID, tag)` identity while its response is
  /// still uncertain.
  public var conflictingRecords: UInt16 = 0
  /// Hardware overflow was observed after the ring drained. Every collecting
  /// group was conservatively failed; the identities of never-opened lost
  /// groups are unknowable and remain composition diagnostic evidence.
  public var lostRequests = false
  /// The unit or ring itself was not valid serviceable evidence.
  public var invalidLog = false
  /// At least one exact response remains pending because command completion
  /// was uncertain or pre-visible publication was refused. The same identity
  /// is retained; no replacement identity or second visible copy is invented.
  /// Command-ring recovery can make a visible response permanently
  /// unknowable, in which case its group remains conservatively unresolved
  /// rather than being falsely completed or answered again.
  public var responsesPending = false
  /// Every group slot is occupied, so one consumed record is being held in
  /// the service rather than being serviced out of ring order. The drain is
  /// retried after currently open groups complete or are failed.
  public var capacityLimited = false

  public init() {}
}

/// Serialized page-request service for one AMD-Vi unit.
///
/// PCIe scopes a page-request group index within its PASID, so the exact key
/// is `(requester, PASID, tag)`, not the nine-bit tag alone. The service owns
/// 512 group records — the number of records of the unit's PPR ring — behind
/// a fixed 1,024-entry open-addressed index. Finding, opening, closing and
/// retrying a group is a bounded indexed probe rather than a scan of groups,
/// devices, PASIDs or the ring. When all 512 records are occupied the next
/// record remains inside this service and the drain stops: consuming later
/// records around it would reorder ring evidence, while dropping it would be
/// loss hardware did not cause. Correct platform composition sizes PRI's
/// outstanding-request programming so this is overload evidence, not normal
/// operation.
///
/// The retirement probe is indexed one level above a group, at `(device,
/// PASID)`, so PASID teardown does not scan group storage. The type is
/// noncopyable because ownership of pre-visible retry and visible-completion
/// state is part of the machine: copying it could answer a group twice after
/// uncertain command completion. The `servicePage` closure is the
/// composition's process fault service. It must synchronously establish (or
/// prove already established) the exact requested permissions in the named
/// process and answer true, or answer false without partial-success evidence.
/// It is invoked at most once for each consumed page record, in ring order,
/// even when groups interleave.
public struct AmdViPageRequestService: ~Copyable {
  private struct Group {
    var device: UInt16 = 0
    var pasid: UInt32 = 0
    var tag: UInt16 = 0
    var response: UInt8 = 0
    var answering = false
    /// The response crossed the command-ring tail visibility boundary but its
    /// completion is not yet definite. While this is set the exact command is
    /// polled; writing it again could answer the same group twice.
    var responseVisible = false
    /// The command-ring recovery epoch in which the visible response was
    /// submitted. Meaningful only while `responseVisible` is set; a ring reset
    /// makes its execution unknowable forever, never completion evidence and
    /// never permission to submit another copy.
    var responseRecoveryEpoch: UInt64 = 0
  }

  private enum PendingRecord {
    case valid(AmdViPageRequest, lost: Bool)
    case invalid(AmdViInvalidPageRequest, lost: Bool)
  }

  private struct Identity {
    var device: UInt16 = 0
    var pasid: UInt32 = 0
    var groups: UInt16 = 0
  }

  private var groups = InlineArray<512, Group>(repeating: Group())
  // Invariant: bit s is set exactly when groups[s] owns an open or answering
  // page-request group, and every occupied group is reachable under its exact
  // key hash in `index`.
  private var occupied = InlineArray<8, UInt64>(repeating: 0)
  private var index = InlineArray<1024, Int32>(repeating: -1)
  // The retirement probe is keyed one level above a group: device and PASID,
  // without the group tag. This fixed open-addressed summary counts the group
  // rows of each such identity, so retirement does not scan the group storage
  // as it fills with unrelated devices.
  private var identities = InlineArray<512, Identity>(repeating: Identity())
  private var identityOccupied = InlineArray<8, UInt64>(repeating: 0)
  private var identityIndex = InlineArray<1024, Int32>(repeating: -1)
  private var identityCount = 0
  private var pending: PendingRecord?
  public private(set) var openGroupCount: UInt16 = 0

  public init() {}

  private func keyHash(device: UInt16, pasid: UInt32, tag: UInt16) -> UInt64 {
    // Sixteen requester bits, twenty PASID bits and nine PRGI bits pack into
    // 45 bits without overlap; the mixer is only for probe distribution.
    mix((UInt64(device) << 29) | (UInt64(pasid) << 9) | UInt64(tag))
  }

  private func hashOf(slot: Int) -> UInt64 {
    let group = groups[slot]
    return keyHash(device: group.device, pasid: group.pasid, tag: group.tag)
  }

  private func identityHash(device: UInt16, pasid: UInt32) -> UInt64 {
    // Sixteen requester bits and twenty PASID bits pack into thirty-six bits
    // without overlap. The tag is deliberately absent: retirement asks whether
    // any group of this device/PASID remains.
    mix(UInt64(device) << 20 | UInt64(pasid))
  }

  private func identityHashOf(slot: Int) -> UInt64 {
    let identity = identities[slot]
    return identityHash(device: identity.device, pasid: identity.pasid)
  }

  private func findIdentitySlot(device: UInt16, pasid: UInt32, hash: UInt64) -> Int? {
    var at = Int(truncatingIfNeeded: hash) & 1023
    while true {
      let entry = identityIndex[at]
      if entry < 0 { return nil }
      let candidate = identities[Int(entry)]
      if candidate.device == device, candidate.pasid == pasid {
        return Int(entry)
      }
      at = (at + 1) & 1023
    }
  }

  private mutating func insertIdentityIndex(_ hash: UInt64, slot: Int) {
    var at = Int(truncatingIfNeeded: hash) & 1023
    while identityIndex[at] >= 0 { at = (at + 1) & 1023 }
    identityIndex[at] = Int32(slot)
  }

  private mutating func removeIdentityIndex(_ hash: UInt64, slot: Int) {
    var at = Int(truncatingIfNeeded: hash) & 1023
    while identityIndex[at] != Int32(slot) {
      if identityIndex[at] < 0 { return }
      at = (at + 1) & 1023
    }
    var hole = at
    var next = (hole + 1) & 1023
    while identityIndex[next] >= 0 {
      let home = Int(truncatingIfNeeded: identityHashOf(slot: Int(identityIndex[next]))) & 1023
      let stays = hole <= next ? (home > hole && home <= next) : (home > hole || home <= next)
      if !stays {
        identityIndex[hole] = identityIndex[next]
        hole = next
      }
      next = (next + 1) & 1023
    }
    identityIndex[hole] = -1
  }

  /// Account one additional group of a device/PASID identity. False is
  /// impossible when the group-storage invariant holds because there are as
  /// many identity slots as group slots; returning rather than trapping keeps
  /// corrupted fixed storage fail-closed.
  private mutating func noteIdentity(device: UInt16, pasid: UInt32) -> Bool {
    let hash = identityHash(device: device, pasid: pasid)
    if let existing = findIdentitySlot(device: device, pasid: pasid, hash: hash) {
      guard identities[existing].groups < .max else { return false }
      identities[existing].groups += 1
      return true
    }
    guard identityCount < 512 else { return false }
    var slot: Int?
    for word in 0..<8 where identityOccupied[word] != .max {
      let bit = (~identityOccupied[word]).trailingZeroBitCount
      let candidate = word * 64 + bit
      if candidate < 512 { slot = candidate }
      break
    }
    guard let fresh = slot else { return false }
    identities[fresh] = Identity(device: device, pasid: pasid, groups: 1)
    identityOccupied[fresh >> 6] |= 1 << UInt64(fresh & 63)
    identityCount += 1
    insertIdentityIndex(hash, slot: fresh)
    return true
  }

  private mutating func unnoteIdentity(device: UInt16, pasid: UInt32) {
    let hash = identityHash(device: device, pasid: pasid)
    guard let slot = findIdentitySlot(device: device, pasid: pasid, hash: hash) else { return }
    if identities[slot].groups > 1 {
      identities[slot].groups -= 1
      return
    }
    removeIdentityIndex(hash, slot: slot)
    identities[slot] = Identity()
    identityOccupied[slot >> 6] &= ~(1 << UInt64(slot & 63))
    identityCount -= 1
  }

  private func findSlot(device: UInt16, pasid: UInt32, tag: UInt16, hash: UInt64) -> Int? {
    var at = Int(truncatingIfNeeded: hash) & 1023
    while true {
      let entry = index[at]
      if entry < 0 { return nil }
      let candidate = groups[Int(entry)]
      if candidate.device == device, candidate.pasid == pasid, candidate.tag == tag {
        return Int(entry)
      }
      at = (at + 1) & 1023
    }
  }

  private mutating func insertIndex(_ hash: UInt64, slot: Int) {
    var at = Int(truncatingIfNeeded: hash) & 1023
    while index[at] >= 0 { at = (at + 1) & 1023 }
    index[at] = Int32(slot)
  }

  private mutating func removeIndex(_ hash: UInt64, slot: Int) {
    var at = Int(truncatingIfNeeded: hash) & 1023
    while index[at] != Int32(slot) {
      if index[at] < 0 { return }
      at = (at + 1) & 1023
    }
    var hole = at
    var next = (hole + 1) & 1023
    while index[next] >= 0 {
      let home = Int(truncatingIfNeeded: hashOf(slot: Int(index[next]))) & 1023
      let stays = hole <= next ? (home > hole && home <= next) : (home > hole || home <= next)
      if !stays {
        index[hole] = index[next]
        hole = next
      }
      next = (next + 1) & 1023
    }
    index[hole] = -1
  }

  private mutating func occupy(device: UInt16, pasid: UInt32, tag: UInt16) -> Int? {
    guard openGroupCount < 512 else { return nil }
    var slot: Int?
    for word in 0..<8 where occupied[word] != .max {
      let bit = (~occupied[word]).trailingZeroBitCount
      let candidate = word * 64 + bit
      if candidate < 512 { slot = candidate }
      break
    }
    guard let fresh = slot, noteIdentity(device: device, pasid: pasid) else { return nil }
    groups[fresh] = Group(device: device, pasid: pasid, tag: tag)
    occupied[fresh >> 6] |= 1 << UInt64(fresh & 63)
    openGroupCount += 1
    insertIndex(keyHash(device: device, pasid: pasid, tag: tag), slot: fresh)
    return fresh
  }

  private mutating func clearOccupied(_ slot: Int) {
    removeIndex(hashOf(slot: slot), slot: slot)
    let group = groups[slot]
    unnoteIdentity(device: group.device, pasid: group.pasid)
    groups[slot] = Group()
    occupied[slot >> 6] &= ~(1 << UInt64(slot & 63))
    openGroupCount -= 1
  }

  private func worseResponse(_ current: UInt8, _ candidate: AmdViPageResponseStatus) -> UInt8 {
    // Invalid group evidence is stronger than a process-service failure, and
    // either is stronger than success; encode that precedence explicitly.
    let incoming = UInt8(candidate.rawValue)
    if current == 1 || incoming == 1 { return 1 }
    if current == 2 || incoming == 2 { return 2 }
    return 0
  }

  /// Submit, retry or poll the exact response owned by a group slot. The
  /// visibility boundary is explicit: a pre-visible response may be submitted
  /// again because it definitely never entered the ring, while a visible one
  /// is only polled to completion. Rewriting a visible COMPLETE_PPR_REQUEST
  /// could answer the same page-request group twice.
  private mutating func submitResponse<R: AmdViRegisters & ~Copyable, M: AmdViMemory & ~Copyable>(
    slot: Int, unit: AmdViUnit, batch: inout AmdViPageRequestServiceBatch,
    registers r: inout R, memory: inout M
  ) {
    var group = groups[slot]
    group.answering = true
    groups[slot] = group
    guard let status = AmdViPageResponseStatus(rawValue: UInt64(group.response)) else {
      // The only writers are below and write representable responses. Keep a
      // fail-closed behavior for memory corruption rather than manufacturing
      // success evidence.
      group.response = UInt8(AmdViPageResponseStatus.failure.rawValue)
      groups[slot] = group
      batch.responsesPending = true
      return
    }
    if group.responseVisible {
      if unit.settlePageRequestResponse(
        recoveryEpoch: group.responseRecoveryEpoch, registers: &r, memory: &memory)
      {
        clearOccupied(slot)
        batch.answeredGroups += 1
      } else {
        batch.responsesPending = true
      }
      return
    }
    switch unit.submitPageRequestResponse(
      device: group.device, pasid: group.pasid, tag: group.tag, status: status,
      registers: &r, memory: &memory)
    {
    case .complete:
      clearOccupied(slot)
      batch.answeredGroups += 1
    case .notVisible:
      batch.responsesPending = true
    case .uncertain(let recoveryEpoch):
      group.responseVisible = true
      group.responseRecoveryEpoch = recoveryEpoch
      groups[slot] = group
      batch.responsesPending = true
    }
  }

  private mutating func retryResponses<R: AmdViRegisters & ~Copyable, M: AmdViMemory & ~Copyable>(
    unit: AmdViUnit, batch: inout AmdViPageRequestServiceBatch,
    registers r: inout R, memory: inout M
  ) {
    for word in 0..<8 {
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
  /// already answered. Never-opened lost groups are unknowable; the batch's
  /// `lostRequests` evidence lets outer SVA composition treat affected
  /// PASIDs conservatively instead of pretending the requests were serviced.
  private mutating func failCollectingGroupsAfterLoss<
    R: AmdViRegisters & ~Copyable, M: AmdViMemory & ~Copyable
  >(
    unit: AmdViUnit, batch: inout AmdViPageRequestServiceBatch,
    registers r: inout R, memory: inout M
  ) {
    for word in 0..<8 {
      var bits = occupied[word]
      while bits != 0 {
        let bit = bits.trailingZeroBitCount
        let slot = word * 64 + bit
        bits &= bits - 1
        if !groups[slot].answering {
          var group = groups[slot]
          group.response = UInt8(AmdViPageResponseStatus.failure.rawValue)
          groups[slot] = group
          submitResponse(slot: slot, unit: unit, batch: &batch, registers: &r, memory: &memory)
        }
      }
    }
  }

  /// Process one valid request. False means every group slot is occupied by
  /// other exact keys; the caller keeps the record in `pending` rather than
  /// dropping it or servicing later ring evidence first.
  private mutating func processValid<R: AmdViRegisters & ~Copyable, M: AmdViMemory & ~Copyable>(
    _ request: AmdViPageRequest, unit: AmdViUnit, domain: borrowing SvaDomain,
    page: UInt64, batch: inout AmdViPageRequestServiceBatch,
    registers r: inout R, memory: inout M,
    servicePage: (SvaFaultServiceRequest) -> Bool
  ) -> Bool {
    let hash = keyHash(device: request.device, pasid: request.pasid, tag: request.tag)
    let slot: Int
    if let existing = findSlot(
      device: request.device, pasid: request.pasid, tag: request.tag, hash: hash)
    {
      if groups[existing].answering {
        batch.conflictingRecords += 1
        return true
      }
      slot = existing
    } else {
      guard let fresh = occupy(device: request.device, pasid: request.pasid, tag: request.tag)
      else { return false }
      slot = fresh
    }

    var group = groups[slot]
    if group.response == UInt8(AmdViPageResponseStatus.success.rawValue) {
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
          // The AMD parser already validated alignment and access. This branch
          // is memory-corruption defense, not normal device input.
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
  /// completion evidence the device never supplied.
  private mutating func processInvalid<R: AmdViRegisters & ~Copyable, M: AmdViMemory & ~Copyable>(
    _ invalid: AmdViInvalidPageRequest, unit: AmdViUnit,
    batch: inout AmdViPageRequestServiceBatch,
    registers r: inout R, memory: inout M
  ) -> Bool {
    guard invalid.answerable else { return true }
    let hash = keyHash(device: invalid.device, pasid: invalid.pasid, tag: invalid.tag)
    let slot: Int
    if let existing = findSlot(
      device: invalid.device, pasid: invalid.pasid, tag: invalid.tag, hash: hash)
    {
      if groups[existing].answering {
        batch.conflictingRecords += 1
        return true
      }
      slot = existing
    } else {
      guard let fresh = occupy(device: invalid.device, pasid: invalid.pasid, tag: invalid.tag)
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

  private mutating func processPending<R: AmdViRegisters & ~Copyable, M: AmdViMemory & ~Copyable>(
    _ record: PendingRecord, unit: AmdViUnit, domain: borrowing SvaDomain, page: UInt64,
    batch: inout AmdViPageRequestServiceBatch,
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
  /// group, or a group whose response is still uncertain. Besides the one held
  /// record, the probe is an indexed lookup in fixed identity storage, never a
  /// scan of group slots, the hardware ring or an unbounded history. PASID
  /// retirement uses a true answer as proof that the ring must be drained
  /// again before the hardware detach sequence; a false answer is exact
  /// because definite response completion removes the slot.
  public func unresolvedRequests(device: UInt16, pasid: UInt32) -> Bool {
    if let pending {
      switch pending {
      case .valid(let request, _):
        if request.device == device, request.pasid == pasid { return true }
      case .invalid(let invalid, _):
        if invalid.device == device, invalid.pasid == pasid { return true }
      }
    }
    let hash = identityHash(device: device, pasid: pasid)
    return findIdentitySlot(device: device, pasid: pasid, hash: hash) != nil
  }

  /// Drain the currently visible bounded suffix of the page-request ring.
  /// Response retries are attempted first because they already own machine
  /// state. Records are then consumed in ring order. `servicePage` is called
  /// only for a request whose PASID is a live bound binding of `domain`;
  /// unbound requests stay grouped until their last record and are answered
  /// invalid, while fault-service failure is answered as failure.
  ///
  /// A `.pending` ring slot stops the drain without consumption, preserving
  /// the AMD tail-before-data erratum distinction. `.lost` fails every still
  /// collecting group once, as described on the batch. The function's work is
  /// bounded by the 512-record hardware ring plus at most 512 response
  /// retries and a fixed-size index probe for each record.
  public mutating func drain<R: AmdViRegisters & ~Copyable, M: AmdViMemory & ~Copyable>(
    unit: AmdViUnit, domain: borrowing SvaDomain, page: UInt64,
    registers r: inout R, memory: inout M,
    servicePage: (SvaFaultServiceRequest) -> Bool
  ) -> AmdViPageRequestServiceBatch {
    var batch = AmdViPageRequestServiceBatch()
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
      case .empty, .pending:
        return batch
      case .invalidLog:
        batch.invalidLog = true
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
