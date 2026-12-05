// Resource accounting saturates rather than wrapping below the limit.
// The caller takes a consistent snapshot under the job accounting lock.
func addCharge(_ a: UInt64, b: UInt64) -> UInt64 {
  if b > UInt64(0xffff_ffff_ffff_ffff) - a { return 0xffff_ffff_ffff_ffff }
  return a + b
}

public func footprint(
  _ residentPrivate: UInt64, compressedStored: UInt64, gpu: UInt64, kernel: UInt64
) -> UInt64 {
  return addCharge(addCharge(residentPrivate, b: compressedStored), b: addCharge(gpu, b: kernel))
}

// Band 0 = cached and least protected; 1 suspended, 2 background,
// 3 audio/media, 4 visible, 5 foreground, 6 system-critical. koid zero
// denotes no candidate. This numeric order is the job-band contract shared
// with tarwin-task: lower bands are reclaimed and terminated first.
public struct PressureCandidate {
  public internal(set) var koid: UInt64
  public internal(set) var band: UInt8
  public internal(set) var bytes: UInt64

  public init(koid: UInt64, band: UInt8, bytes: UInt64) {
    self.koid = koid
    self.band = band
    self.bytes = bytes
  }
}

public func noCandidate() -> PressureCandidate {
  return PressureCandidate(koid: 0, band: 0, bytes: 0)
}

// Run only after reclamation fails. A caller finding no eligible process
// diagnoses the configuration instead of killing a system-critical service.
public func selectVictim(_ best: PressureCandidate, next: PressureCandidate) -> PressureCandidate {
  if next.koid == 0 || next.band >= 6 { return best }
  if best.koid == 0 || next.band < best.band { return next }
  if next.band == best.band
    && (next.bytes > best.bytes || (next.bytes == best.bytes && next.koid < best.koid)) {
    return next
  }
  return best
}

public func exceedsFootprint(_ band: UInt8, bytes: UInt64, limit: UInt64) -> Bool {
  return band < 6 && bytes > limit
}

// Object-locked purge epoch. noteDiscard is called only after actually
// unmapping and releasing an unpinned volatile page. Multiple losses in
// an epoch cause one "contents lost" at the next nonvolatile transition.
public struct PurgeState {
  public internal(set) var isVolatile: Bool
  public internal(set) var lost: Bool

  public init(isVolatile: Bool, lost: Bool) {
    self.isVolatile = isVolatile
    self.lost = lost
  }
}

public func makeVolatile(_ state: inout PurgeState) { state.isVolatile = true }
public func mayDiscard(_ state: PurgeState, pinCount: UInt64) -> Bool {
  return state.isVolatile && pinCount == 0
}
public func noteDiscard(_ state: inout PurgeState) { if state.isVolatile { state.lost = true } }
public func makeNonvolatile(_ state: inout PurgeState) -> Bool {
  let survived = !state.lost
  state.isVolatile = false
  state.lost = false
  return survived
}

public enum MemoryPressureLevel: UInt8, Equatable, Sendable {
  case warning = 1
  case critical = 2
}

/// Delivery order for one pressure level: cached first, then suspended,
/// background, audio/media, visible and foreground. System-critical processes
/// are outside pressure signalling. The level travels with the notice; this
/// ordering is the kernel-side normative part, while LibTessera performs the
/// user-space delivery.
public func pressureSignalRank(_ band: UInt8) -> UInt8? {
  guard band < 6 else { return nil }
  return band
}

public enum JetsamReason: UInt8, Equatable, Sendable {
  case memoryPressure = 1
  case footprintLimit = 2
}

public enum JetsamAction: Equatable, Sendable {
  case none
  case terminate(UInt64)
  case panicMisconfigured
}

/// Called only after purge/compression/swap reclamation has failed to keep
/// free memory above the critical threshold. System-critical candidates are
/// invisible to selectVictim; therefore no victim at the critical threshold
/// means the memory configuration itself is impossible and must panic.
public func jetsamAction(
  freeMemory: UInt64, criticalThreshold: UInt64, victim: PressureCandidate
) -> JetsamAction {
  guard freeMemory <= criticalThreshold else { return .none }
  if victim.koid != 0 { return .terminate(victim.koid) }
  return .panicMisconfigured
}

public struct JetsamEvent: Equatable, Sendable {
  public internal(set) var serial: UInt64
  public internal(set) var koid: UInt64
  public internal(set) var band: UInt8
  public internal(set) var bytes: UInt64
  public internal(set) var reason: JetsamReason

  public init() {
    serial = 0
    koid = 0
    band = 0
    bytes = 0
    reason = .memoryPressure
  }
}

/// Bounded caller-owned jetsam evidence. Serials are monotonic. An event
/// stays readable until its reader acknowledges it; when every slot holds an
/// unacknowledged event, recording fails explicitly rather than destroying
/// older evidence (MM-190).
public struct JetsamEventLedger: ~Copyable {
  private let entries: RecordTable<JetsamEvent>
  private var used = 0
  private var nextSerial: UInt64 = 1
  /// Every serial up to and including this one has been released.
  private var acknowledged: UInt64 = 0

  // Invariant: the storage passed in is the caller's: initialized for its
  // whole count, kept allocated and reached through nothing else while this
  // structure is used (the initializer's contract). It is kept as given, and
  // anything written to it here is at positions inside its own count.
  public init(entries: UnsafeMutableBufferPointer<JetsamEvent>) {
    for i in entries.indices { unsafe entries[i] = JetsamEvent() }
    self.entries = unsafe RecordTable(entries)
  }

  private func slot(_ serial: UInt64) -> Int {
    Int((serial - 1) % UInt64(entries.count))
  }

  public mutating func record(
    koid: UInt64, band: UInt8, bytes: UInt64, reason: JetsamReason
  ) -> UInt64? {
    guard koid != 0, band < 6, used < entries.count, nextSerial != 0
    else { return nil }
    let serial = nextSerial
    let index = slot(serial)
    entries[index].serial = serial
    entries[index].koid = koid
    entries[index].band = band
    entries[index].bytes = bytes
    entries[index].reason = reason
    used += 1
    nextSerial = serial == .max ? 0 : serial + 1
    return serial
  }

  /// Whether one subsequent `record` for this exact candidate can succeed in
  /// the caller's serialized jetsam operation. Jetsam enforcement uses this
  /// before terminating a process: §13.10 admits no state in which the
  /// process is gone but its required event could not even be represented.
  public borrowing func canRecord(koid: UInt64, band: UInt8) -> Bool {
    koid != 0 && band < 6 && used < entries.count && nextSerial != 0
  }

  public borrowing func event(_ serial: UInt64) -> JetsamEvent? {
    // Retained serials are contiguous, so the slot follows from the serial:
    // lookup is direct rather than a scan through jetsam history.
    guard serial > acknowledged, serial - acknowledged <= UInt64(used) else { return nil }
    let entry = entries[slot(serial)]
    return entry.serial == serial ? entry : nil
  }

  /// The reader of jetsam events (the crash reporter, §28) has taken every
  /// event up to and including `serial`; their slots can hold new events.
  /// Returns the number of events released. A serial beyond the newest
  /// event releases what exists and no more.
  @discardableResult
  public mutating func acknowledge(through serial: UInt64) -> Int {
    let newest = acknowledged + UInt64(used)
    let through = serial < newest ? serial : newest
    guard through > acknowledged else { return 0 }
    let released = Int(through - acknowledged)
    used -= released
    acknowledged = through
    return released
  }

  /// The oldest event not yet acknowledged, where the reader resumes.
  public borrowing func oldestSerial() -> UInt64? {
    used > 0 ? acknowledged + 1 : nil
  }

  /// Events recorded and not yet acknowledged.
  public borrowing func count() -> Int { used }
}

public enum ReclaimMechanism: UInt8, Equatable, Sendable {
  case purgeVolatile = 0
  case evictCleanFile = 1
  case compress = 2
  case swap = 3
  case exhausted = 4
}

/// §13.10.3 reclamation order in depth (RC-001): purging first, clean
/// file-cache pages second, compression third, then swap where the device
/// class allows it. `exhausted` is the exact precondition for jetsam
/// escalation; the caller must not skip ahead while an earlier mechanism can
/// still reclaim memory.
public func reclaimMechanism(
  volatileAvailable: Bool, cleanFileAvailable: Bool, compressibleAvailable: Bool,
  swappableAvailable: Bool, device: SwapDeviceClass
) -> ReclaimMechanism {
  if volatileAvailable { return .purgeVolatile }
  if cleanFileAvailable { return .evictCleanFile }
  if compressibleAvailable { return .compress }
  if swappableAvailable && swapAllowed(device) { return .swap }
  return .exhausted
}

/// Compatibility form for callers composed before clean file-cache eviction
/// became an explicit rung: they report no clean-file candidates. New memory
/// pressure composition must use the four-availability form so an empty or
/// absent file cache can never be confused with a cache that has clean pages.
public func reclaimMechanism(
  volatileAvailable: Bool, compressibleAvailable: Bool, swappableAvailable: Bool,
  device: SwapDeviceClass
) -> ReclaimMechanism {
  reclaimMechanism(
    volatileAvailable: volatileAvailable, cleanFileAvailable: false,
    compressibleAvailable: compressibleAvailable, swappableAvailable: swappableAvailable,
    device: device)
}

/// Result of one pressure-signal pass. `firstFailure` is the first process
/// whose LibTessera notification could not be accepted; delivery stops there
/// so a later band never receives pressure evidence before an earlier band
/// that the kernel failed to signal.
public struct PressureSignalReport: Equatable, Sendable {
  public let presented: Int
  public let firstFailure: UInt64

  public init(presented: Int, firstFailure: UInt64) {
    self.presented = presented
    self.firstFailure = firstFailure
  }

  public var completed: Bool { firstFailure == 0 }
}

/// Signal one pressure level in the normative lowest-band-first order. The
/// victim index already excludes system-critical processes. The delivery
/// closure is the LibTessera/job boundary and must not mutate the index during
/// the pass; returning false stops the pass and names that recipient as the
/// first failure.
public func signalMemoryPressure(
  level: MemoryPressureLevel,
  victims: borrowing PressureVictimIndex,
  deliver: (UInt64, MemoryPressureLevel) -> Bool
) -> PressureSignalReport {
  var firstFailure: UInt64 = 0
  let presented = victims.visitPressureOrder { candidate in
    if deliver(candidate.koid, level) { return true }
    firstFailure = candidate.koid
    return false
  }
  return PressureSignalReport(presented: presented, firstFailure: firstFailure)
}

public enum FootprintLimitOutcome: Equatable, Sendable {
  case withinLimit
  case terminated(koid: UInt64, serial: UInt64)
  case terminationDidNotApply(UInt64)
  case eventRecordingFailed(UInt64)
}

/// Enforce §13.10.4 for one process whose current footprint has just been
/// computed. The caller owns process termination; a false termination result
/// means the process independently reached termination before this serialized
/// operation and therefore was not jetsammed. Successful termination must be
/// recorded with reason `FootprintLimit`; ledger exhaustion is explicit rather
/// than silently losing the event.
public func enforceFootprintLimit(
  _ candidate: PressureCandidate, limit: UInt64,
  events: inout JetsamEventLedger,
  terminate: (PressureCandidate) -> Bool
) -> FootprintLimitOutcome {
  guard exceedsFootprint(candidate.band, bytes: candidate.bytes, limit: limit)
  else { return .withinLimit }
  guard events.canRecord(koid: candidate.koid, band: candidate.band)
  else { return .eventRecordingFailed(candidate.koid) }
  guard terminate(candidate) else { return .terminationDidNotApply(candidate.koid) }
  guard let serial = events.record(
    koid: candidate.koid, band: candidate.band, bytes: candidate.bytes,
    reason: .footprintLimit)
  else { return .eventRecordingFailed(candidate.koid) }
  return .terminated(koid: candidate.koid, serial: serial)
}

public enum CriticalPressureOutcome: Equatable, Sendable {
  case aboveCritical
  case terminated(koid: UInt64, serial: UInt64)
  case terminationDidNotApply(UInt64)
  case eventRecordingFailed(UInt64)
  case panicMisconfigured
}

/// Perform the single jetsam action after purge, compression and swap have
/// been exhausted at or below the critical free-memory boundary. Selection is
/// consumed before termination so the same process cannot be selected twice;
/// a false termination result means the process had already exited for another
/// reason. No eligible victim at the boundary means only system-critical
/// memory remains available to reclaim, which is the misconfiguration panic
/// required by §13.10.
public func criticalPressureAction(
  freeMemory: UInt64, criticalThreshold: UInt64,
  victims: inout PressureVictimIndex,
  events: inout JetsamEventLedger,
  terminate: (PressureCandidate) -> Bool
) -> CriticalPressureOutcome {
  guard freeMemory <= criticalThreshold else { return .aboveCritical }
  guard let victim = victims.victim() else { return .panicMisconfigured }
  guard events.canRecord(koid: victim.koid, band: victim.band)
  else { return .eventRecordingFailed(victim.koid) }
  // The victim query and consumption are inside the caller's one serialized
  // step, so this cannot select a different process. Consumption still happens
  // before termination, preventing a second pass from choosing the victim
  // while the termination callback is in progress.
  _ = victims.removeVictim()
  guard terminate(victim) else { return .terminationDidNotApply(victim.koid) }
  guard let serial = events.record(
    koid: victim.koid, band: victim.band, bytes: victim.bytes, reason: .memoryPressure)
  else { return .eventRecordingFailed(victim.koid) }
  return .terminated(koid: victim.koid, serial: serial)
}

/// One bounded service step for the kernel's memory-pressure thread. The
/// caller reruns the step after `.reclaimed` or `.terminated`; the step itself
/// never sits in an unbounded reclaim loop inside allocator or process locks.
/// `reclaim` is the memory-composition boundary. It returns nil when backing
/// ownership was not wired, which is not reclamation exhaustion and therefore
/// must never escalate to jetsam.
public enum MemoryPressureServiceOutcome: Equatable, Sendable {
  case aboveCritical
  case reclaimed(ReclaimMechanism)
  case jetsam(CriticalPressureOutcome)
  case reclamationUnavailable
}

public func memoryPressureServiceStep(
  freeMemory: UInt64, criticalThreshold: UInt64,
  victims: inout PressureVictimIndex,
  events: inout JetsamEventLedger,
  reclaim: () -> ReclaimMechanism?,
  terminate: (PressureCandidate) -> Bool
) -> MemoryPressureServiceOutcome {
  guard freeMemory <= criticalThreshold else { return .aboveCritical }
  guard let mechanism = reclaim() else { return .reclamationUnavailable }
  if mechanism != .exhausted { return .reclaimed(mechanism) }
  return .jetsam(criticalPressureAction(
    freeMemory: freeMemory, criticalThreshold: criticalThreshold,
    victims: &victims, events: &events, terminate: terminate))
}

/// Opaque membership evidence returned by `PressureVictimIndex`. The job or
/// process owner stores the token beside the process and presents it for band
/// or footprint changes; because the token is validated against the fixed
/// slot's generation, a recycled slot can never be mutated through stale
/// membership evidence.
public struct PressureVictimToken: Equatable, Sendable {
  public let slot: Int
  public let koid: UInt64
  let generation: UInt64
}

/// Fixed caller-owned storage for one pressure/jetsam candidate. Payload and
/// all index links live in the same record, so the index never allocates or
/// scans unrelated empty slots while mutating membership.
public struct PressureVictimSlot {
  fileprivate var active = false
  fileprivate var koid: UInt64 = 0
  fileprivate var band: UInt8 = 0
  fileprivate var bytes: UInt64 = 0
  fileprivate var generation: UInt64 = 0

  fileprivate var treeLeft = -1
  fileprivate var treeRight = -1
  fileprivate var treeHeight = 0

  /// One hash bucket head is distributed through every slot and remains index
  /// storage whether that slot is free or active. Active members use the two
  /// chain links; the exact koid chain lets duplicate admission inspect only
  /// kernel-generated collisions rather than every process in the system.
  fileprivate var hashHead = -1
  fileprivate var hashLinked = false
  fileprivate var hashPrevious = -1
  fileprivate var hashNext = -1

  fileprivate var freeNext = -1

  public init() {}
}

/// Bounded exact victim ordering for §13.10. Candidates form one AVL tree per
/// non-system-critical band, ordered by footprint and then koid; victim lookup
/// inspects the six fixed band roots and follows only the right spine of the
/// first nonempty tree. Insert, update and removal are logarithmic in the live
/// membership of one band rather than proportional to accumulated process
/// history. The job owner supplies and locks this storage as part of the same
/// serialized job-table state that publishes band and footprint changes.
///
/// No AVL helper recurses (§8.1 rule 5): each keeps its way down the tree in a
/// `TreePath` in its own frame, so the stack an operation takes is fixed
/// whatever the tree holds (§8.3).
public struct PressureVictimIndex: ~Copyable {
  private let slots: RecordTable<PressureVictimSlot>
  private var freeHead = -1
  private var live = 0
  private var roots = (-1, -1, -1, -1, -1, -1)

  public private(set) var lastMutationProbes = 0
  public private(set) var lastVictimProbes = 0

  // Invariant: the storage passed in is the caller's: initialized for its
  // whole count, kept allocated and reached through nothing else while this
  // structure is used (the initializer's contract). It is kept as given, and
  // anything written to it here is at positions inside its own count.
  public init(slots: UnsafeMutableBufferPointer<PressureVictimSlot>) {
    self.slots = unsafe RecordTable(slots)
    for i in slots.indices {
      unsafe slots[i] = PressureVictimSlot()
      unsafe slots[i].freeNext = i + 1 == slots.count ? -1 : i + 1
    }
    freeHead = slots.isEmpty ? -1 : 0
  }

  private func root(_ band: UInt8) -> Int {
    switch band {
    case 0: return roots.0
    case 1: return roots.1
    case 2: return roots.2
    case 3: return roots.3
    case 4: return roots.4
    default: return roots.5
    }
  }

  private mutating func setRoot(_ root: Int, band: UInt8) {
    switch band {
    case 0: roots.0 = root
    case 1: roots.1 = root
    case 2: roots.2 = root
    case 3: roots.3 = root
    case 4: roots.4 = root
    default: roots.5 = root
    }
  }

  private func hashBucket(_ koid: UInt64) -> Int {
    var mixed = koid &+ 0x9e37_79b9_7f4a_7c15
    mixed ^= mixed >> 30
    mixed &*= 0xbf58_476d_1ce4_e5b9
    mixed ^= mixed >> 27
    mixed &*= 0x94d0_49bb_1331_11eb
    mixed ^= mixed >> 31
    return Int(mixed % UInt64(slots.count))
  }

  private func keyLess(_ left: Int, _ right: Int) -> Bool {
    if slots[left].bytes != slots[right].bytes {
      return slots[left].bytes < slots[right].bytes
    }
    // Koid order is inverted inside equal footprints: the rightmost node of a
    // band is then both the largest footprint and the lowest koid in that
    // footprint, exactly matching iterative selectVictim's tie rule.
    return slots[left].koid > slots[right].koid
  }

  /// Ordering comparison for one explicit key. Return -1, 0 or 1. Exact koid
  /// tie-breaking keeps equal-footprint victims deterministic and makes every
  /// key unique while koid admission is exact.
  private func compareKey(bytes: UInt64, koid: UInt64, node: Int) -> Int {
    if bytes != slots[node].bytes { return bytes < slots[node].bytes ? -1 : 1 }
    if koid != slots[node].koid { return koid > slots[node].koid ? -1 : 1 }
    return 0
  }

  private func height(_ slot: Int) -> Int {
    slot >= 0 ? slots[slot].treeHeight : 0
  }

  private func updateHeight(_ slot: Int) {
    slots[slot].treeHeight = 1 + max(height(slots[slot].treeLeft), height(slots[slot].treeRight))
  }

  private func rotateLeft(_ root: Int) -> Int {
    let right = slots[root].treeRight
    let moved = slots[right].treeLeft
    slots[root].treeRight = moved
    slots[right].treeLeft = root
    updateHeight(root)
    updateHeight(right)
    return right
  }

  private func rotateRight(_ root: Int) -> Int {
    let left = slots[root].treeLeft
    let moved = slots[left].treeRight
    slots[root].treeLeft = moved
    slots[left].treeRight = root
    updateHeight(root)
    updateHeight(left)
    return left
  }

  private func rebalanced(_ root: Int) -> Int {
    updateHeight(root)
    let balance = height(slots[root].treeLeft) - height(slots[root].treeRight)
    if balance > 1 {
      let left = slots[root].treeLeft
      if height(slots[left].treeLeft) < height(slots[left].treeRight) {
        slots[root].treeLeft = rotateLeft(left)
      }
      return rotateRight(root)
    }
    if balance < -1 {
      let right = slots[root].treeRight
      if height(slots[right].treeRight) < height(slots[right].treeLeft) {
        slots[root].treeRight = rotateRight(right)
      }
      return rotateLeft(root)
    }
    return root
  }

  private func insertNode(_ root: Int, slot: Int, probes: inout Int) -> Int {
    var path = TreePath()
    var node = root
    while node >= 0 {
      probes += 1
      path.push(node)
      node = keyLess(slot, node) ? slots[node].treeLeft : slots[node].treeRight
    }
    var subtree = slot
    while let parent = path.pop() {
      if keyLess(slot, parent) {
        slots[parent].treeLeft = subtree
      } else {
        slots[parent].treeRight = subtree
      }
      subtree = rebalanced(parent)
    }
    return subtree
  }

  private func removeMinimum(
    _ root: Int, path: inout TreePath, probes: inout Int
  ) -> (minimum: Int, root: Int) {
    let floor = path.count
    var minimum = root
    probes += 1
    while slots[minimum].treeLeft >= 0 {
      path.push(minimum)
      minimum = slots[minimum].treeLeft
      probes += 1
    }
    var subtree = slots[minimum].treeRight
    while path.count > floor, let parent = path.pop() {
      slots[parent].treeLeft = subtree
      subtree = rebalanced(parent)
    }
    return (minimum, subtree)
  }

  private func removeNode(_ root: Int, bytes: UInt64, koid: UInt64, probes: inout Int) -> Int {
    var path = TreePath()
    var node = root
    while node >= 0 {
      probes += 1
      let ordering = compareKey(bytes: bytes, koid: koid, node: node)
      if ordering == 0 { break }
      path.push(node)
      node = ordering < 0 ? slots[node].treeLeft : slots[node].treeRight
    }
    guard node >= 0 else { return root }
    let left = slots[node].treeLeft
    let right = slots[node].treeRight
    var subtree: Int
    if left < 0 {
      subtree = right
    } else if right < 0 {
      subtree = left
    } else {
      let successor = removeMinimum(right, path: &path, probes: &probes)
      slots[successor.minimum].treeLeft = left
      slots[successor.minimum].treeRight = successor.root
      subtree = rebalanced(successor.minimum)
    }
    while let parent = path.pop() {
      if compareKey(bytes: bytes, koid: koid, node: parent) < 0 {
        slots[parent].treeLeft = subtree
      } else {
        slots[parent].treeRight = subtree
      }
      subtree = rebalanced(parent)
    }
    return subtree
  }

  private func duplicateActiveKoid(_ koid: UInt64, probes: inout Int) -> Bool {
    var node = slots[hashBucket(koid)].hashHead
    while node >= 0 {
      probes += 1
      if slots[node].active && slots[node].koid == koid { return true }
      node = slots[node].hashNext
    }
    return false
  }

  private func linkHash(_ slot: Int) {
    let bucket = hashBucket(slots[slot].koid)
    let oldHead = slots[bucket].hashHead
    slots[slot].hashLinked = true
    slots[slot].hashPrevious = -1
    slots[slot].hashNext = oldHead
    if oldHead >= 0 { slots[oldHead].hashPrevious = slot }
    slots[bucket].hashHead = slot
  }

  private func unlinkHash(_ slot: Int) {
    guard slots[slot].hashLinked else { return }
    let previous = slots[slot].hashPrevious
    let next = slots[slot].hashNext
    if previous >= 0 {
      slots[previous].hashNext = next
    } else {
      slots[hashBucket(slots[slot].koid)].hashHead = next
    }
    if next >= 0 { slots[next].hashPrevious = previous }
    slots[slot].hashLinked = false
    slots[slot].hashPrevious = -1
    slots[slot].hashNext = -1
  }

  private func validToken(_ token: PressureVictimToken) -> Bool {
    token.slot >= 0 && token.slot < slots.count && slots[token.slot].active
      && slots[token.slot].generation == token.generation
      && slots[token.slot].koid == token.koid
  }

  /// Publish a process as jetsam-eligible. Band 6 is deliberately outside the
  /// index: system-critical processes are never victims, and making them
  /// unrepresentable prevents a policy caller from selecting one by mistake.
  public mutating func insert(koid: UInt64, band: UInt8, bytes: UInt64)
    -> PressureVictimToken? {
    lastMutationProbes = 0
    guard koid != 0, band < 6, !slots.isEmpty else { return nil }
    var probes = 0
    guard !duplicateActiveKoid(koid, probes: &probes), freeHead >= 0 else {
      lastMutationProbes = probes
      return nil
    }
    let slot = freeHead
    freeHead = slots[slot].freeNext
    slots[slot].freeNext = -1
    guard slots[slot].generation != UInt64.max else {
      // A slot whose generation reached the watermark is permanently retired;
      // it is never pushed back to the free list, so this branch is defensive
      // fail-closed evidence rather than normal operation.
      lastMutationProbes = probes
      return nil
    }
    slots[slot].generation &+= 1
    slots[slot].active = true
    slots[slot].koid = koid
    slots[slot].band = band
    slots[slot].bytes = bytes
    slots[slot].treeLeft = -1
    slots[slot].treeRight = -1
    slots[slot].treeHeight = 1
    linkHash(slot)
    setRoot(insertNode(root(band), slot: slot, probes: &probes), band: band)
    live += 1
    lastMutationProbes = probes
    return PressureVictimToken(slot: slot, koid: koid, generation: slots[slot].generation)
  }

  private mutating func removeTreeMembership(_ slot: Int, probes: inout Int) {
    let band = slots[slot].band
    setRoot(
      removeNode(
        root(band), bytes: slots[slot].bytes, koid: slots[slot].koid, probes: &probes),
      band: band)
    slots[slot].treeLeft = -1
    slots[slot].treeRight = -1
    slots[slot].treeHeight = 0
  }

  /// Change the owner's band or footprint. Removal and reinsertion are exact
  /// tree-key maintenance; the payload itself is never copied to another slot
  /// and failure is impossible after token validation.
  @discardableResult
  public mutating func update(
    _ token: PressureVictimToken, band: UInt8, bytes: UInt64
  ) -> Bool {
    lastMutationProbes = 0
    guard band < 6, validToken(token) else { return false }
    let slot = token.slot
    var probes = 0
    removeTreeMembership(slot, probes: &probes)
    slots[slot].band = band
    slots[slot].bytes = bytes
    slots[slot].treeLeft = -1
    slots[slot].treeRight = -1
    slots[slot].treeHeight = 1
    setRoot(insertNode(root(band), slot: slot, probes: &probes), band: band)
    lastMutationProbes = probes
    return true
  }

  /// Remove a terminated process. The returned candidate is the exact payload
  /// that was removed, allowing the job owner to record the jetsam event after
  /// termination without consulting another table.
  @discardableResult
  public mutating func remove(_ token: PressureVictimToken) -> PressureCandidate? {
    lastMutationProbes = 0
    guard validToken(token) else { return nil }
    let slot = token.slot
    let removed = PressureCandidate(
      koid: slots[slot].koid, band: slots[slot].band, bytes: slots[slot].bytes)
    var probes = 0
    removeTreeMembership(slot, probes: &probes)
    unlinkHash(slot)
    slots[slot].active = false
    slots[slot].koid = 0
    slots[slot].band = 0
    slots[slot].bytes = 0
    if slots[slot].generation != UInt64.max {
      slots[slot].freeNext = freeHead
      freeHead = slot
    }
    live -= 1
    lastMutationProbes = probes
    return removed
  }

  private func candidate(_ slot: Int) -> PressureCandidate {
    PressureCandidate(koid: slots[slot].koid, band: slots[slot].band, bytes: slots[slot].bytes)
  }

  private func rightmost(in band: UInt8, probes: inout Int) -> Int? {
    var node = root(band)
    guard node >= 0 else { return nil }
    while node >= 0 {
      probes += 1
      if slots[node].treeRight < 0 { break }
      node = slots[node].treeRight
    }
    return node
  }

  private func victimSlot(probes: inout Int) -> Int? {
    var band: UInt8 = 0
    while band < 6 {
      if let node = rightmost(in: band, probes: &probes) { return node }
      band += 1
    }
    return nil
  }

  /// The largest-footprint candidate of one band, lowest koid on an exact
  /// footprint tie. The fixed six-band lookup is how footprint-limit policy
  /// proves whether any member of a band crosses the limit without scanning
  /// the process population.
  public borrowing func largest(in band: UInt8) -> PressureCandidate? {
    guard band < 6 else { return nil }
    var probes = 0
    guard let slot = rightmost(in: band, probes: &probes) else { return nil }
    return candidate(slot)
  }

  /// Remove the largest-footprint candidate of one band in one serialized
  /// policy operation. Unlike `removeVictim`, which is jetsam's whole-system
  /// priority choice, this is exact band membership maintenance for the
  /// footprint limit: a lower band's small processes must not be consumed
  /// when the process over the limit is in a later band.
  @discardableResult
  public mutating func removeLargest(in band: UInt8) -> PressureCandidate? {
    lastMutationProbes = 0
    guard band < 6 else { return nil }
    var victimProbes = 0
    guard let slot = rightmost(in: band, probes: &victimProbes) else { return nil }
    let removed = candidate(slot)
    var probes = victimProbes
    removeTreeMembership(slot, probes: &probes)
    unlinkHash(slot)
    slots[slot].active = false
    slots[slot].koid = 0
    slots[slot].band = 0
    slots[slot].bytes = 0
    if slots[slot].generation != UInt64.max {
      slots[slot].freeNext = freeHead
      freeHead = slot
    }
    live -= 1
    lastMutationProbes = probes
    return removed
  }

  private func victimCandidate(probes: inout Int) -> PressureCandidate? {
    guard let slot = victimSlot(probes: &probes) else { return nil }
    return candidate(slot)
  }

  /// Lowest-band victim, largest footprint first and lowest koid on an exact
  /// footprint tie — the same ordering as iterative `selectVictim`, produced
  /// without scanning the process population.
  public borrowing func victim() -> PressureCandidate? {
    var probes = 0
    return victimCandidate(probes: &probes)
  }

  /// Mutating victim query used by composition code that publishes scale
  /// evidence. It performs exactly the same bounded search as `victim` and
  /// records the number of tree nodes inspected.
  public mutating func victimWithEvidence() -> PressureCandidate? {
    var probes = 0
    let candidate = victimCandidate(probes: &probes)
    lastVictimProbes = probes
    return candidate
  }

  /// Select and consume the current victim in one serialized jetsam step.
  /// The returned process is no longer in the index, so a subsequent pressure
  /// pass cannot select it again while termination and event recording are in
  /// progress. A termination callback that reports false means the process had
  /// already exited for another reason; it is not a jetsam termination and no
  /// event is fabricated for it.
  @discardableResult
  public mutating func removeVictim() -> PressureCandidate? {
    var victimProbes = 0
    guard let slot = victimSlot(probes: &victimProbes) else {
      lastVictimProbes = 0
      return nil
    }
    lastVictimProbes = victimProbes
    let removed = candidate(slot)
    var probes = 0
    removeTreeMembership(slot, probes: &probes)
    unlinkHash(slot)
    slots[slot].active = false
    slots[slot].koid = 0
    slots[slot].band = 0
    slots[slot].bytes = 0
    if slots[slot].generation != UInt64.max {
      slots[slot].freeNext = freeHead
      freeHead = slot
    }
    live -= 1
    lastMutationProbes = probes
    return removed
  }

  private func visitReverseTree(
    _ root: Int, presented: inout Int, visit: (PressureCandidate) -> Bool
  ) -> Bool {
    var path = TreePath()
    var node = root
    while true {
      while node >= 0 {
        path.push(node)
        node = slots[node].treeRight
      }
      guard let current = path.pop() else { return true }
      presented += 1
      guard visit(PressureCandidate(
        koid: slots[current].koid, band: slots[current].band, bytes: slots[current].bytes))
      else { return false }
      node = slots[current].treeLeft
    }
  }

  /// Present pressure candidates in the kernel's signal order: cached through
  /// foreground bands, and inside each band the same largest-footprint then
  /// lowest-koid priority used for jetsam. Work is proportional to presented
  /// recipients, never to empty fixed slots or system-critical processes.
  /// Returning false stops the traversal early. The visitor records or sends
  /// notices but must not mutate the index during the traversal; band and
  /// footprint changes are serialized before or after one signal pass.
  @discardableResult
  public borrowing func visitPressureOrder(_ visit: (PressureCandidate) -> Bool) -> Int {
    var presented = 0
    var band: UInt8 = 0
    while band < 6 {
      guard visitReverseTree(root(band), presented: &presented, visit: visit)
      else { return presented }
      band += 1
    }
    return presented
  }

  public borrowing func liveCount() -> Int { live }
}
