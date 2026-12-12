import KCore
import TarwinSecurity

// Per-process handle-table roots in protected pages (Tarwin.md section
// 25.2). A handle table's cells may be ordinary pinned kernel memory, but
// the root that chooses which storage they are, how many entries exist and
// which chain heads define live and free entries is authority over every
// capability in that table. It therefore lives beside the process's
// entitlement record in the protected run.
//
// A root is sixteen words and never crosses a protected page. Word zero is
// a publication sequence: zero means empty, odd means a mutation is open
// and an even nonzero value means the remaining words are complete. Word
// one is a slot generation preserved across removal and advanced by every
// installation and mutation, so sequence reuse when a slot is removed and
// installed again cannot authenticate a mixture of two roots. Lock-free
// readers use a bounded seqlock read and revalidate every shape rule after
// copying; writers hold the protected-data store lock, open one page, write
// the sequence edge and data in order, publish the generation only after
// the data it summarizes, and close the same page.
//
// The mutable words are updated as one transaction. The object layer owns
// the table cells and serializes table mutation; this record does not
// replace that lock. It makes the root evidence the lock consumes immune
// to ordinary kernel writes and fail-closed when torn or malformed.
//
// Installation judges the memory the root names as well as the root's own
// shape. Cells are ordinary pinned kernel memory, so storage overlapping
// the protected run would make bytes the gated writer owns readable as
// capability evidence, and storage overlapping the protected-data control
// memory — the lock state, the per-CPU writers and the slot-chain backing
// arrays — would let ordinary cell writes corrupt the very evidence that
// judges protected records. Either shape is a write-nothing refusal proved
// before the first store, never a delegated caller convention.

/// Fixed layout facts of one protected handle-table root. The maximum slot
/// count is the handle-name index width fixed by section 9.3: twenty low
/// index bits, hence 1,048,576 entries.
public enum ProtectedHandleTableRootLayout {
  public static let maximumSlots = 1_048_576
  public static let recordWordCount = 16
}

/// The immutable storage shape and initial ceiling of one process's handle
/// table. `storageBase` is the kernel virtual address of the first handle
/// cell as a naturally word-aligned word so this module neither depends on
/// the object layer's cell type nor forms a pointer it does not own.
/// `storageByteCount` is the byte extent of the pinned allocation the root
/// names: at least one word per entry, because even the chain links no
/// conforming table can do without need that much, and exactly the extent
/// the installation-time memory-shape proof covers. Capacity and salt are
/// fixed for
/// the table's life; `initialLimit` may already be narrower than capacity
/// but can never thereafter widen.
public struct ProtectedHandleTableRootShape: Equatable, Sendable {
  public let storageBase: UInt64
  public let storageByteCount: Int
  public let capacity: Int
  public let salt: UInt8
  public let initialLimit: Int

  public init(
    storageBase: UInt64, storageByteCount: Int, capacity: Int, salt: UInt8,
    initialLimit: Int
  ) {
    self.storageBase = storageBase
    self.storageByteCount = storageByteCount
    self.capacity = capacity
    self.salt = salt
    self.initialLimit = initialLimit
  }

  public var valid: Bool {
    // Capacity is bounded before the multiplication, so `capacity * 8`
    // cannot overflow; a byte count passing that comparison is positive,
    // which makes the widening conversion and the end-of-interval check
    // below exact rather than wrapping.
    guard storageBase != 0, (storageBase & 7) == 0, capacity > 0,
      capacity <= ProtectedHandleTableRootLayout.maximumSlots,
      initialLimit >= 0, initialLimit <= capacity,
      storageByteCount >= capacity * 8, storageByteCount % 8 == 0
    else { return false }
    return storageBase <= UInt64.max - UInt64(storageByteCount)
  }
}

/// The mutable root words of one handle-table mutation transaction.
/// Indexes use `-1` for the end of a chain, exactly as the object layer's
/// intrusive table links do. `firstFree` is the free-chain head,
/// `liveHead` the live-chain head, `unused` the number of entries on the
/// free chain, `count` the number of live entries and `limit` the current
/// process handle ceiling.
public struct ProtectedHandleTableRootMutation: Equatable, Sendable {
  public let firstFree: Int
  public let liveHead: Int
  public let unused: Int
  public let count: Int
  public let limit: Int

  public init(firstFree: Int, liveHead: Int, unused: Int, count: Int, limit: Int) {
    self.firstFree = firstFree
    self.liveHead = liveHead
    self.unused = unused
    self.count = count
    self.limit = limit
  }

  /// The root of a newly initialized empty table.
  public static func initial(capacity: Int, limit: Int) -> ProtectedHandleTableRootMutation? {
    guard capacity > 0, limit >= 0, limit <= capacity else { return nil }
    return ProtectedHandleTableRootMutation(
      firstFree: 0, liveHead: -1, unused: capacity, count: 0, limit: limit)
  }
}

/// One coherent live root copied out of protected storage. The snapshot is
/// immutable evidence; retaining it does not pin the process or its table.
public struct ProtectedHandleTableRoot: Equatable, Sendable {
  /// Installation-and-mutation generation of this root slot. It never wraps
  /// and is publication-ordered after the data words it summarizes.
  public let generation: UInt64
  public let owner: UInt64
  public let storageBase: UInt64
  public let capacity: Int
  public let salt: UInt8
  public let mutation: ProtectedHandleTableRootMutation

  public init(
    generation: UInt64, owner: UInt64, storageBase: UInt64, capacity: Int, salt: UInt8,
    mutation: ProtectedHandleTableRootMutation
  ) {
    self.generation = generation
    self.owner = owner
    self.storageBase = storageBase
    self.capacity = capacity
    self.salt = salt
    self.mutation = mutation
  }
}

/// The exact memory-shape admission of the storage one root would name.
/// The described interval is pure input evidence: the protected run is
/// fixed for the machine's life and the control memory is pinned for the
/// kernel's life, so the proof is invariant once made and the mutation and
/// removal paths never repeat it.
enum ProtectedHandleTableStorageAdmission {
  /// The interval is provably disjoint ordinary memory.
  case admitted
  /// The shape itself is malformed.
  case invalid
  /// The port cannot prove its protected run's byte interval, so
  /// disjointness is unprovable and admission fails closed.
  case protectedRunUnprovable
  /// The interval intersects the protected run: bytes the gated writer
  /// owns can never be ordinary handle cells.
  case storageOverlapsProtectedRun
  /// The interval intersects protected-data control memory: ordinary cell
  /// writes there would corrupt the lock state, the per-CPU writers or the
  /// slot-chain backing that judge protected evidence.
  case storageOverlapsControlMemory
}

/// The exact result of one root installation, update or removal. Shape
/// refusals happen before the first protected write. `.storeFailed` after
/// mutation begins is fatal gate evidence; a record left with an open or
/// empty sequence grants nothing.
public enum ProtectedHandleTableRootWrite: Equatable, Sendable {
  case written
  case invalid
  case corruptStore
  /// The port cannot prove its protected run's byte interval, so the
  /// storage disjointness proof cannot be made and installation fails
  /// closed before any write.
  case protectedRunUnprovable
  /// The described table storage intersects the protected run.
  case storageOverlapsProtectedRun
  /// The described table storage intersects protected-data control memory.
  case storageOverlapsControlMemory
  case storeFailed(GatedWriteOutcome)
}

extension ProtectedHandleTableRootWrite: GateRefusable {
  static func gateRefused(_ outcome: GatedWriteOutcome) -> Self { .storeFailed(outcome) }
  func replacingOpenFailureWithCloseFailure() -> Self {
    guard case .storeFailed(.aliasOpenFailed) = self else { return self }
    return .storeFailed(.aliasCloseFailed)
  }
}

/// The exact result of installing a process's entitlement record and
/// handle-table root as one protected-data transition. `.handleRootFailed`
/// after the entitlement record was installed is fatal machine evidence:
/// the partial state is not retried or made visible as a valid process.
public enum ProtectedProcessSecurityInstallation: Equatable, Sendable {
  case installed(slot: UInt32)
  case full
  case invalidOwner
  case invalidHandleTable
  case corruptStore
  /// The port cannot prove its protected run's byte interval. Proved
  /// before allocation, so no entitlement slot is consumed.
  case protectedRunUnprovable
  /// The described table storage intersects the protected run. Proved
  /// before allocation, so no entitlement slot is consumed.
  case storageOverlapsProtectedRun
  /// The described table storage intersects protected-data control memory.
  /// Proved before allocation, so no entitlement slot is consumed.
  case storageOverlapsControlMemory
  case handleRootFailed(ProtectedHandleTableRootWrite)
  case refused(GatedWriteOutcome)
}

extension ProtectedProcessSecurityInstallation: GateRefusable {
  static func gateRefused(_ outcome: GatedWriteOutcome) -> Self { .refused(outcome) }
  func replacingOpenFailureWithCloseFailure() -> Self {
    switch self {
    case .refused(.aliasOpenFailed):
      return .refused(.aliasCloseFailed)
    case .handleRootFailed(let root):
      return .handleRootFailed(root.replacingOpenFailureWithCloseFailure())
    default:
      return self
    }
  }
}

/// The exact result of removing a drained process's handle-table root and
/// entitlement record as one protected-data transition. A root failure
/// before its first write leaves both records untouched. Once the root has
/// been cleared, an entitlement failure is fatal partial machine evidence,
/// never a rollback that would make the drained table live again.
public enum ProtectedProcessSecurityRemoval: Equatable, Sendable {
  case removed
  case invalid
  case corruptStore
  case handleRootFailed(ProtectedHandleTableRootWrite)
  case entitlementFailed(GatedWriteOutcome)
  case refused(GatedWriteOutcome)
}

extension ProtectedProcessSecurityRemoval: GateRefusable {
  static func gateRefused(_ outcome: GatedWriteOutcome) -> Self { .refused(outcome) }
  func replacingOpenFailureWithCloseFailure() -> Self {
    switch self {
    case .refused(.aliasOpenFailed):
      return .refused(.aliasCloseFailed)
    case .handleRootFailed(let root):
      return .handleRootFailed(root.replacingOpenFailureWithCloseFailure())
    case .entitlementFailed(.aliasOpenFailed):
      return .entitlementFailed(.aliasCloseFailed)
    default:
      return self
    }
  }
}

/// One initial sequence plus three bounded retries. A live writer makes
/// the sequence odd only for one small critical section; persistent
/// interference or a torn fatal write fails closed rather than spinning in
/// a reader.
private let protectedHandleRootReadAttempts = 4

private enum ProtectedHandleRootSlotState {
  case empty(generation: UInt64)
  case live(ProtectedHandleTableRoot)
  case corrupt
}

@inline(__always)
private func handleRootIndexValid(_ index: Int, capacity: Int) -> Bool {
  index == -1 || (index >= 0 && index < capacity)
}

@inline(__always)
private func handleRootMutationValid(
  _ mutation: ProtectedHandleTableRootMutation, capacity: Int
) -> Bool {
  guard capacity > 0, capacity <= ProtectedHandleTableRootLayout.maximumSlots,
    handleRootIndexValid(mutation.firstFree, capacity: capacity),
    handleRootIndexValid(mutation.liveHead, capacity: capacity),
    mutation.unused >= 0, mutation.count >= 0, mutation.limit >= 0,
    mutation.limit <= capacity,
    mutation.unused <= capacity - mutation.count,
    (mutation.firstFree == -1) == (mutation.unused == 0),
    (mutation.liveHead == -1) == (mutation.count == 0),
    mutation.firstFree == -1 || mutation.firstFree != mutation.liveHead
  else { return false }
  return true
}

@inline(__always)
private func handleRootEncodedIndex(_ index: Int) -> UInt64 {
  index == -1 ? 0 : UInt64(index + 1)
}

@inline(__always)
private func handleRootDecodedIndex(_ encoded: UInt64, capacity: Int) -> Int? {
  if encoded == 0 { return -1 }
  guard encoded <= UInt64(capacity) else { return nil }
  return Int(encoded - 1)
}

@inline(__always)
private func handleRootPackedCapacityAndSalt(capacity: Int, salt: UInt8) -> UInt64 {
  UInt64(capacity) | UInt64(salt) << 32
}

extension KernelProtectedData {
  private func handleRootFirstWord(slot: UInt32) -> Int? {
    guard slot > 0, slot <= UInt32(layout.processCapacity) else { return nil }
    let slotCount = layout.processCapacity + 1
    return speculationSafeIndex(Int(slot), bound: slotCount)
      * ProtectedHandleTableRootLayout.recordWordCount
  }

  private func decodeHandleRootIndex(_ encoded: UInt64, capacity: Int) -> Int? {
    handleRootDecodedIndex(encoded, capacity: capacity)
  }

  private func handleRootState(atFirst first: Int) -> ProtectedHandleRootSlotState {
    let sequence = handleRootPages.load(first)
    let generation = handleRootPages.load(first + 1)
    if sequence == 0 {
      var word = 2
      while word < ProtectedHandleTableRootLayout.recordWordCount {
        if handleRootPages.load(first + word) != 0 { return .corrupt }
        word += 1
      }
      return .empty(generation: generation)
    }
    guard sequence & 1 == 0, generation != 0 else { return .corrupt }
    for reserved in 10..<ProtectedHandleTableRootLayout.recordWordCount {
      guard handleRootPages.load(first + reserved) == 0 else { return .corrupt }
    }
    let owner = handleRootPages.load(first + 2)
    let storageBase = handleRootPages.load(first + 3)
    let packed = handleRootPages.load(first + 4)
    guard owner != 0, storageBase != 0, (storageBase & 7) == 0, packed >> 40 == 0
    else { return .corrupt }
    let capacityBits = packed & 0xFFFF_FFFF
    guard capacityBits <= UInt64(Int.max) else { return .corrupt }
    let capacity = Int(capacityBits)
    guard capacity > 0, capacity <= ProtectedHandleTableRootLayout.maximumSlots
    else { return .corrupt }
    guard let firstFree = decodeHandleRootIndex(
      handleRootPages.load(first + 5), capacity: capacity),
      let liveHead = decodeHandleRootIndex(
        handleRootPages.load(first + 6), capacity: capacity)
    else { return .corrupt }
    let unusedBits = handleRootPages.load(first + 7)
    let countBits = handleRootPages.load(first + 8)
    let limitBits = handleRootPages.load(first + 9)
    guard unusedBits <= UInt64(Int.max), countBits <= UInt64(Int.max),
      limitBits <= UInt64(Int.max)
    else { return .corrupt }
    let mutation = ProtectedHandleTableRootMutation(
      firstFree: firstFree, liveHead: liveHead, unused: Int(unusedBits),
      count: Int(countBits), limit: Int(limitBits))
    guard handleRootMutationValid(mutation, capacity: capacity) else { return .corrupt }
    return .live(
      ProtectedHandleTableRoot(
        generation: generation, owner: owner, storageBase: storageBase,
        capacity: capacity, salt: UInt8(truncatingIfNeeded: packed >> 32),
        mutation: mutation))
  }

  /// Copy one live root through the publication sequence. The sequence is
  /// reread with a full fence after every word has been copied, the read is
  /// bounded, and malformed words grant nothing. An odd sequence is retried
  /// because it is the visibility edge of one small writer; a zero or
  /// persistently unstable sequence is absence or corruption evidence, never
  /// partial authority.
  private func coherentHandleRoot(atFirst first: Int) -> ProtectedHandleRootSlotState {
    var attempt = 0
    while attempt < protectedHandleRootReadAttempts {
      let sequence = handleRootPages.load(first)
      if sequence == 0 { return handleRootState(atFirst: first) }
      if sequence & 1 != 0 {
        attempt += 1
        continue
      }
      // An accepted even sequence is the read side of the writer's release
      // publication. The data-word copies below must not move before it.
      kernelMemoryFenceAcquire()
      let generation = handleRootPages.load(first + 1)
      // The generation is independently publication-ordered after the words
      // it summarizes. If this copy already belongs to a later incarnation
      // whose sequence number reused the token above, this acquire edge is
      // what orders the following word copies after that incarnation's data.
      kernelMemoryFenceAcquire()
      let owner = handleRootPages.load(first + 2)
      let storageBase = handleRootPages.load(first + 3)
      let packed = handleRootPages.load(first + 4)
      let firstFreeWord = handleRootPages.load(first + 5)
      let liveHeadWord = handleRootPages.load(first + 6)
      let unusedWord = handleRootPages.load(first + 7)
      let countWord = handleRootPages.load(first + 8)
      let limitWord = handleRootPages.load(first + 9)
      var reservedZero = true
      for reserved in 10..<ProtectedHandleTableRootLayout.recordWordCount {
        reservedZero = reservedZero && handleRootPages.load(first + reserved) == 0
      }
      kernelMemoryFenceSeqCst()
      guard handleRootPages.load(first) == sequence,
        handleRootPages.load(first + 1) == generation
      else {
        attempt += 1
        continue
      }
      guard generation != 0, owner != 0, storageBase != 0, (storageBase & 7) == 0,
        reservedZero, packed >> 40 == 0
      else { return .corrupt }
      let capacityBits = packed & 0xFFFF_FFFF
      guard capacityBits <= UInt64(Int.max) else { return .corrupt }
      let capacity = Int(capacityBits)
      guard capacity > 0, capacity <= ProtectedHandleTableRootLayout.maximumSlots,
        let firstFree = handleRootDecodedIndex(firstFreeWord, capacity: capacity),
        let liveHead = handleRootDecodedIndex(liveHeadWord, capacity: capacity),
        unusedWord <= UInt64(Int.max), countWord <= UInt64(Int.max),
        limitWord <= UInt64(Int.max)
      else { return .corrupt }
      let mutation = ProtectedHandleTableRootMutation(
        firstFree: firstFree, liveHead: liveHead, unused: Int(unusedWord),
        count: Int(countWord), limit: Int(limitWord))
      guard handleRootMutationValid(mutation, capacity: capacity) else { return .corrupt }
      return .live(
        ProtectedHandleTableRoot(
          generation: generation, owner: owner, storageBase: storageBase,
          capacity: capacity, salt: UInt8(truncatingIfNeeded: packed >> 32),
          mutation: mutation))
    }
    return .corrupt
  }

  private func writeHandleRootWord(
    _ word: Int, _ value: UInt64
  ) -> Bool {
    handleRootPages.store(word, value)
  }

  /// Judge the memory one root would name before any write. The interval
  /// `[storageBase, storageBase + storageByteCount)` must be provably
  /// disjoint ordinary pinned memory: intersecting the protected run would
  /// make bytes the gated writer owns readable as capability cells, and
  /// intersecting protected-data control memory would let ordinary cell
  /// writes corrupt the evidence that judges protected records. Both the
  /// run and the control memory are fixed for the kernel's life and the
  /// storage is pinned for the table's life, so the admission is invariant
  /// once made and mutation or removal never repeats it. The comparison is
  /// integer arithmetic because the described base may be an address no
  /// pointer of this module may be formed to.
  func handleTableStorageAdmission(
    _ storage: ProtectedHandleTableRootShape
  ) -> ProtectedHandleTableStorageAdmission {
    guard storage.valid else { return .invalid }
    let storageBytes = UInt64(storage.storageByteCount)
    guard let run = port.protectedRunBytes, let runBase = run.baseAddress, run.count > 0
    else { return .protectedRunUnprovable }
    // A valid shape cannot wrap the address space, so the interval's end
    // arithmetic is exact.
    let storageEnd = storage.storageBase + storageBytes
    let runStart = UInt64(UInt(bitPattern: runBase))
    guard runStart <= UInt64.max - UInt64(run.count) else {
      return .protectedRunUnprovable
    }
    let runEnd = runStart + UInt64(run.count)
    if storageEnd > runStart, runEnd > storage.storageBase {
      return .storageOverlapsProtectedRun
    }
    if storageOverlapsProtectedControlMemory(base: storage.storageBase, count: storageBytes) {
      return .storageOverlapsControlMemory
    }
    return .admitted
  }

  /// Install one empty-table root in a slot already chosen by the process
  /// entitlement table. The complete static shape and the empty slot shape
  /// are validated before the first store; the live sequence is the final
  /// store. Input validation is repeated inside the gate because the gate
  /// itself is the authority that judges protected words.
  private func installHandleRootLocked(
    slot: UInt32, owner: UInt64, storage: ProtectedHandleTableRootShape,
    writer: inout GatedWriter
  ) -> ProtectedHandleTableRootWrite {
    guard owner != 0, storage.valid,
      let initial = ProtectedHandleTableRootMutation.initial(
        capacity: storage.capacity, limit: storage.initialLimit),
      let first = handleRootFirstWord(slot: slot)
    else { return .invalid }
    guard case .empty(let generation) = handleRootState(atFirst: first)
    else {
      if case .corrupt = handleRootState(atFirst: first) { return .corruptStore }
      return .invalid
    }
    guard generation != UInt64.max else { return .invalid }
    let nextGeneration = generation + 1
    let outcome = writer.write(
      validate: {
        guard case .empty(let still) = handleRootState(atFirst: first), still == generation
        else { return false }
        return storage.valid && handleRootMutationValid(initial, capacity: storage.capacity)
      },
      maskInterrupts: { handleRootPages.maskInterrupts() },
      openAlias: { handleRootPages.openAlias(forWord: first) },
      writeBytes: {
        if !writeHandleRootWord(first + 2, owner) { return false }
        if !writeHandleRootWord(first + 3, storage.storageBase) { return false }
        if !writeHandleRootWord(
          first + 4,
          handleRootPackedCapacityAndSalt(capacity: storage.capacity, salt: storage.salt))
        { return false }
        if !writeHandleRootWord(first + 5, handleRootEncodedIndex(initial.firstFree)) {
          return false
        }
        if !writeHandleRootWord(first + 6, handleRootEncodedIndex(initial.liveHead)) {
          return false
        }
        if !writeHandleRootWord(first + 7, UInt64(initial.unused)) { return false }
        if !writeHandleRootWord(first + 8, UInt64(initial.count)) { return false }
        if !writeHandleRootWord(first + 9, UInt64(initial.limit)) { return false }
        // The generation is the second publication edge after the sequence
        // number is reused by a later incarnation of this slot. It therefore
        // becomes visible only after every word it summarizes; a reader that
        // copies this generation cannot be reading the new incarnation's
        // identity beside mutation words that predate it.
        kernelMemoryFenceRelease()
        if !writeHandleRootWord(first + 1, nextGeneration) { return false }
        kernelMemoryFenceRelease()
        return writeHandleRootWord(first, 2)
      },
      closeAlias: { handleRootPages.closeAlias() },
      unmaskInterrupts: { handleRootPages.unmaskInterrupts($0) })
    return outcome == .written ? .written : .storeFailed(outcome)
  }

  /// Install a root in the process slot explicitly. New process composition
  /// normally uses `installProcessSecurityState`, which chooses the slot and
  /// installs the entitlement record in the same protected-data transition.
  public func installHandleTableRoot(
    slot: UInt32, owner: UInt64, storage: ProtectedHandleTableRootShape
  ) -> ProtectedHandleTableRootWrite {
    guard owner != 0, storage.valid else { return .invalid }
    switch handleTableStorageAdmission(storage) {
    case .admitted:
      break
    case .invalid:
      return .invalid
    case .protectedRunUnprovable:
      return .protectedRunUnprovable
    case .storageOverlapsProtectedRun:
      return .storageOverlapsProtectedRun
    case .storageOverlapsControlMemory:
      return .storageOverlapsControlMemory
    }
    return store { writer, state in
      guard state.entitlements.contains(slot: slot, owner: owner, pages: entitlementPages)
      else { return .invalid }
      return installHandleRootLocked(
        slot: slot, owner: owner, storage: storage, writer: &writer)
    }
  }

  /// Read one coherent live root for `owner`. Nil means there is no live
  /// root for exactly that owner or the protected words are malformed,
  /// unstable or torn; none of those states grants authority.
  public func handleTableRoot(slot: UInt32, owner: UInt64) -> ProtectedHandleTableRoot? {
    guard owner != 0, let first = handleRootFirstWord(slot: slot) else { return nil }
    guard case .live(let root) = coherentHandleRoot(atFirst: first), root.owner == owner
    else { return nil }
    return root
  }

  /// Replace the mutable root words as one publication. The complete shape
  /// is proved before the opening sequence store; a ceiling may narrow or
  /// stay equal but never widen. The calling object-layer mutation must
  /// already have made the table cells this root describes exact: publishing
  /// the root is the authority edge, never permission to finish cell writes
  /// afterwards. The writer-open sequence is odd while the
  /// mutation words change; those words are release-ordered before the next
  /// mutation generation, and the next even sequence publishes them. The
  /// generation is the edge that also distinguishes a later incarnation when
  /// removal and same-slot installation reuse the sequence value, so a
  /// lock-free reader sees one complete root rather than a mixture.
  public func updateHandleTableRoot(
    slot: UInt32, owner: UInt64, mutation: ProtectedHandleTableRootMutation
  ) -> ProtectedHandleTableRootWrite {
    guard owner != 0 else { return .invalid }
    return store { writer, state in
      guard state.entitlements.contains(slot: slot, owner: owner, pages: entitlementPages)
      else { return .invalid }
      guard let first = handleRootFirstWord(slot: slot) else { return .invalid }
      guard case .live(let current) = handleRootState(atFirst: first), current.owner == owner
      else {
        if case .corrupt = handleRootState(atFirst: first) { return .corruptStore }
        return .invalid
      }
      let currentSequence = handleRootPages.load(first)
      guard handleRootMutationValid(mutation, capacity: current.capacity),
        mutation.limit <= current.mutation.limit,
        currentSequence != 0, currentSequence & 1 == 0,
        currentSequence <= UInt64.max - 3,
        current.generation != UInt64.max
      else { return .invalid }
      let nextGeneration = current.generation + 1
      let outcome = writer.write(
        validate: {
          guard case .live(let still) = handleRootState(atFirst: first), still == current,
            handleRootMutationValid(mutation, capacity: current.capacity),
            mutation.limit <= current.mutation.limit
          else { return false }
          return true
        },
        maskInterrupts: { handleRootPages.maskInterrupts() },
        openAlias: { handleRootPages.openAlias(forWord: first) },
        writeBytes: {
          let sequence = handleRootPages.load(first)
          guard sequence != 0, sequence & 1 == 0, sequence <= UInt64.max - 3
          else { return false }
          if !writeHandleRootWord(first, sequence + 1) { return false }
          // The odd edge must be visible before any data word may be. A
          // reader that observes old data alongside it retries; a reader
          // that still observes the previous even sequence must therefore
          // never observe half of the new mutation.
          kernelMemoryFenceSeqCst()
          if !writeHandleRootWord(first + 5, handleRootEncodedIndex(mutation.firstFree)) {
            return false
          }
          if !writeHandleRootWord(first + 6, handleRootEncodedIndex(mutation.liveHead)) {
            return false
          }
          if !writeHandleRootWord(first + 7, UInt64(mutation.unused)) { return false }
          if !writeHandleRootWord(first + 8, UInt64(mutation.count)) { return false }
          if !writeHandleRootWord(first + 9, UInt64(mutation.limit)) { return false }
          // A mutation is a new generation of the root as well as a new
          // sequence number. Publishing that generation after the mutation
          // words keeps a reader that spans removal and same-slot reuse from
          // accepting words of two incarnations merely because both used the
          // same small even sequence value.
          kernelMemoryFenceRelease()
          if !writeHandleRootWord(first + 1, nextGeneration) { return false }
          kernelMemoryFenceRelease()
          return writeHandleRootWord(first, sequence + 2)
        },
        closeAlias: { handleRootPages.closeAlias() },
        unmaskInterrupts: { handleRootPages.unmaskInterrupts($0) })
      return outcome == .written ? .written : .storeFailed(outcome)
    }
  }

  private func removeHandleRootLocked(
    slot: UInt32, owner: UInt64, writer: inout GatedWriter
  ) -> ProtectedHandleTableRootWrite {
    guard owner != 0, let first = handleRootFirstWord(slot: slot) else { return .invalid }
    guard case .live(let current) = handleRootState(atFirst: first), current.owner == owner
    else {
      if case .corrupt = handleRootState(atFirst: first) { return .corruptStore }
      return .invalid
    }
    guard current.mutation.count == 0, current.mutation.liveHead == -1 else {
      return .invalid
    }
    let outcome = writer.write(
      validate: {
        guard case .live(let still) = handleRootState(atFirst: first), still == current,
          current.mutation.count == 0, current.mutation.liveHead == -1
        else { return false }
        return true
      },
      maskInterrupts: { handleRootPages.maskInterrupts() },
      openAlias: { handleRootPages.openAlias(forWord: first) },
      writeBytes: {
        if !writeHandleRootWord(first, 0) { return false }
        kernelMemoryFenceSeqCst()
        var word = 2
        while word < ProtectedHandleTableRootLayout.recordWordCount {
          if !writeHandleRootWord(first + word, 0) { return false }
          word += 1
        }
        return true
      },
      closeAlias: { handleRootPages.closeAlias() },
      unmaskInterrupts: { handleRootPages.unmaskInterrupts($0) })
    return outcome == .written ? .written : .storeFailed(outcome)
  }

  /// Remove an emptied table root. Word zero is cleared first, so the root
  /// stops being live before its immutable storage evidence and mutable
  /// chains are erased. The slot generation is preserved for the next
  /// installation. Removal of a table that still has live entries is invalid.
  public func removeHandleTableRoot(
    slot: UInt32, owner: UInt64
  ) -> ProtectedHandleTableRootWrite {
    guard owner != 0 else { return .invalid }
    return store { writer, state in
      guard state.entitlements.contains(slot: slot, owner: owner, pages: entitlementPages)
      else { return .invalid }
      return removeHandleRootLocked(slot: slot, owner: owner, writer: &writer)
    }
  }

  /// Install a starting process's entitlement record and empty handle-table
  /// root in one protected-data transition. Static handle-table shape is
  /// proved before the entitlement allocator runs, so malformed input never
  /// consumes a process slot. Once the entitlement write has landed, a root
  /// gate failure is fatal partial machine evidence and is reported exactly;
  /// there is no rollback that would pretend the slot had never been used.
  public func installProcessSecurityState(
    owner: UInt64, signed: KernelEntitlements, jobCeiling: UInt64,
    handleTable storage: ProtectedHandleTableRootShape
  ) -> ProtectedProcessSecurityInstallation {
    guard owner != 0 else { return .invalidOwner }
    guard storage.valid,
      ProtectedHandleTableRootMutation.initial(
        capacity: storage.capacity, limit: storage.initialLimit) != nil
    else { return .invalidHandleTable }
    // The storage memory-shape proof is static input evidence, judged
    // before the entitlement allocator runs exactly like the shape proof
    // above: malformed or condemned storage consumes no process slot.
    switch handleTableStorageAdmission(storage) {
    case .admitted:
      break
    case .invalid:
      return .invalidHandleTable
    case .protectedRunUnprovable:
      return .protectedRunUnprovable
    case .storageOverlapsProtectedRun:
      return .storageOverlapsProtectedRun
    case .storageOverlapsControlMemory:
      return .storageOverlapsControlMemory
    }
    return store { writer, state in
      switch state.entitlements.install(
        owner: owner, signed: signed, jobCeiling: jobCeiling,
        writer: &writer, pages: entitlementPages)
      {
      case .installed(let slot):
        let root = installHandleRootLocked(
          slot: slot, owner: owner, storage: storage, writer: &writer)
        guard root == .written else {
          if root == .corruptStore { return .corruptStore }
          return .handleRootFailed(root)
        }
        return .installed(slot: slot)
      case .full:
        return .full
      case .invalidOwner:
        return .invalidOwner
      case .refused(let outcome):
        return .refused(outcome)
      }
    }
  }

  /// Remove a drained process's handle-table root and entitlement record in
  /// one protected-data transition. The object layer must already have closed
  /// every handle and drained every read epoch: a nonzero root population is
  /// an invalid input and writes nothing. The root is cleared first so table
  /// authority is withdrawn before the process's entitlement evidence; the
  /// store lock prevents another protected-data writer from interleaving,
  /// while lock-free readers may observe that ordered pair as two small
  /// transitions during teardown of an already dead process.
  public func removeProcessSecurityState(
    slot: UInt32, owner: UInt64
  ) -> ProtectedProcessSecurityRemoval {
    guard owner != 0 else { return .invalid }
    return store { writer, state in
      let root = removeHandleRootLocked(slot: slot, owner: owner, writer: &writer)
      guard root == .written else {
        switch root {
        case .invalid:
          return .invalid
        case .corruptStore:
          return .corruptStore
        case .written:
          return .invalid
        case .protectedRunUnprovable, .storageOverlapsProtectedRun,
          .storageOverlapsControlMemory:
          // Removal admits no storage, so its locked operation cannot
          // produce a memory-shape refusal; treat the unreachable case as
          // invalid input rather than fatal evidence.
          return .invalid
        case .storeFailed:
          return .handleRootFailed(root)
        }
      }
      let outcome = state.entitlements.remove(
        slot: slot, owner: owner, writer: &writer, pages: entitlementPages)
      guard outcome == .written else { return .entitlementFailed(outcome) }
      return .removed
    }
  }
}
