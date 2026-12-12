import TarwinSync

/// One object-process to memory-space registration. The composition pins the
/// storage; nothing outside this file reads a field.
public struct GpuSharedVirtualProcessSpaceEntry {
  fileprivate var process: UInt64 = 0
  fileprivate var memorySpace: UInt64 = 0
  fileprivate var nextFree: Int32 = -1
  @_semantics("tarwin.context.any")
  public init() {}
}

/// Mutable registry index state, pinned beside the entries.
public struct GpuSharedVirtualProcessSpaceState {
  fileprivate var freeHead: Int32 = -1
  fileprivate var live = 0
  @_semantics("tarwin.context.any")
  public init() {}
}

/// The fixed trusted translation between the two process namespaces of
/// shared virtual addressing (Tarwin.md section 13.12 and section 22.1 rule
/// 3).
///
/// Device consent and the `SvaDomain` name the client as an object process.
/// Memory bindings, translations and faults name the same client's
/// generation-checked memory address space (`ProcessCallState.initialMap`).
/// Neither number may be derived from the other. A kernel composition
/// registers the exact pair once when the live process registry establishes
/// it, before any shared-virtual consent of that process is admitted, and
/// withdraws the exact pair at process teardown after the memory owner has
/// dropped the process's device bindings. Device PASID lifetime therefore
/// never controls this table, and one process may hold bindings on several
/// devices without reference-counting device spaces here.
///
/// The table is open addressed in both directions behind one short spin
/// lock. Registration, withdrawal and lookup are indexed probes rather than
/// scans of processes, devices or PASIDs; each index is kept at most half
/// full so a probe always terminates. Re-registering exactly the live pair
/// is idempotent, while the same object process with another memory-space
/// name or the same memory-space name for another object process is
/// composition corruption evidence and is refused. Withdrawal requires the
/// same exact pair so a stale teardown step cannot remove a replacement
/// registration.
@safe
public struct GpuSharedVirtualProcessSpaces: ~Copyable, @unchecked Sendable {
  private let entries: UnsafeMutableBufferPointer<GpuSharedVirtualProcessSpaceEntry>
  private let index: UnsafeMutableBufferPointer<Int32>
  private let memoryIndex: UnsafeMutableBufferPointer<Int32>
  private let state: UnsafeMutablePointer<GpuSharedVirtualProcessSpaceState>
  private let mask: Int
  private let memoryMask: Int
  private let gate = KernelSpinLock()

  /// `entries` and both indexes are uninitialized storage pinned for the
  /// life of the registry; `state` is uninitialized pinned state. Each index
  /// count must be a power of two and at least twice `entries.count`,
  /// keeping probing terminating even when every entry is live. Nil when
  /// the storage cannot provide those bounded indexes.
  // Invariant: the caller's pinned-storage promise is taken once; the lock
  // serializes every mutation and lookup of the storage from here on.
  @_semantics("tarwin.context.any")
  public init?(
    entries: UnsafeMutableBufferPointer<GpuSharedVirtualProcessSpaceEntry>,
    index: UnsafeMutableBufferPointer<Int32>,
    memoryIndex: UnsafeMutableBufferPointer<Int32>,
    state: UnsafeMutablePointer<GpuSharedVirtualProcessSpaceState>
  ) {
    guard entries.count > 0, entries.count <= Int(Int32.max),
      entries.count <= index.count / 2, index.count & (index.count - 1) == 0,
      entries.count <= memoryIndex.count / 2,
      memoryIndex.count & (memoryIndex.count - 1) == 0
    else { return nil }
    unsafe state.initialize(to: GpuSharedVirtualProcessSpaceState())
    unsafe entries.initialize(repeating: GpuSharedVirtualProcessSpaceEntry())
    unsafe index.initialize(repeating: -1)
    unsafe memoryIndex.initialize(repeating: -1)
    for at in 0..<entries.count {
      unsafe entries[at].nextFree = at + 1 == entries.count ? -1 : Int32(at + 1)
    }
    unsafe state.pointee.freeHead = 0
    unsafe self.entries = entries
    unsafe self.index = index
    unsafe self.memoryIndex = memoryIndex
    unsafe self.state = state
    mask = index.count - 1
    memoryMask = memoryIndex.count - 1
  }

  private func mixed(_ value: UInt64) -> UInt64 {
    var mixed = value
    mixed ^= mixed >> 33
    mixed &*= 0xff51_afd7_ed55_8ccd
    mixed ^= mixed >> 33
    mixed &*= 0xc4ce_b9fe_1a85_ec53
    mixed ^= mixed >> 33
    return mixed
  }

  private func hash(_ process: UInt64) -> Int {
    Int(truncatingIfNeeded: mixed(process)) & mask
  }

  private func memoryHash(_ memorySpace: UInt64) -> Int {
    Int(truncatingIfNeeded: mixed(memorySpace)) & memoryMask
  }

  // Caller holds the gate.
  // Invariant: every occupied index entry names an initialized entry whose
  // process and memory-space pair is nonzero.
  private func slotLocked(process: UInt64, hash: Int) -> Int? {
    var at = hash
    while true {
      let indexed = unsafe index[at]
      if indexed < 0 { return nil }
      let slot = Int(indexed)
      if unsafe entries[slot].process == process { return slot }
      at = (at + 1) & mask
    }
  }

  // Caller holds the gate. The reverse index is the exact-memorySpace half
  // of the registration invariant.
  private func memorySlotLocked(memorySpace: UInt64, hash: Int) -> Int? {
    var at = hash
    while true {
      let indexed = unsafe memoryIndex[at]
      if indexed < 0 { return nil }
      let slot = Int(indexed)
      if unsafe entries[slot].memorySpace == memorySpace { return slot }
      at = (at + 1) & memoryMask
    }
  }

  private func homeLocked(slot: Int, memorySpace: Bool) -> Int {
    memorySpace
      ? memoryHash(unsafe entries[slot].memorySpace)
      : hash(unsafe entries[slot].process)
  }

  // Caller holds the gate. Standard linear-probe backward-shift deletion:
  // every following entry remains reachable from its home probe position.
  private func removeIndexLocked(
    slot: Int, hash: Int, index: UnsafeMutableBufferPointer<Int32>, mask: Int,
    memorySpace: Bool
  ) {
    var at = hash
    while unsafe index[at] != Int32(slot) {
      if unsafe index[at] < 0 { return }
      at = (at + 1) & mask
    }
    var hole = at
    var next = (hole + 1) & mask
    while unsafe index[next] >= 0 {
      let candidate = Int(unsafe index[next])
      let home = homeLocked(slot: candidate, memorySpace: memorySpace)
      let stays = hole <= next ? (home > hole && home <= next) : (home > hole || home <= next)
      if !stays {
        unsafe index[hole] = index[next]
        hole = next
      }
      next = (next + 1) & mask
    }
    unsafe index[hole] = -1
  }

  /// Live process registrations. Any context; the answer is diagnostic
  /// point-in-time state, not authority.
  @_semantics("tarwin.context.any")
  public var liveCount: Int {
    gate.lock()
    defer { gate.unlock() }
    return unsafe state.pointee.live
  }

  /// Register the exact live pair. True means the pair is present at return;
  /// repeating exactly the same live registration is idempotent. False means
  /// either identity is zero, fixed capacity is full, or either half of the
  /// pair is already registered to a different identity. Nothing is changed
  /// in those cases.
  // Invariant: the storage and state are the initializer's pinned storage.
  @_semantics("tarwin.context.any")
  public func register(process: UInt64, memorySpace: UInt64) -> Bool {
    guard process != 0, memorySpace != 0 else { return false }
    let home = hash(process)
    let memoryHome = memoryHash(memorySpace)
    gate.lock()
    if let existing = slotLocked(process: process, hash: home) {
      let same = unsafe entries[existing].memorySpace == memorySpace
      gate.unlock()
      return same
    }
    if memorySlotLocked(memorySpace: memorySpace, hash: memoryHome) != nil {
      gate.unlock()
      return false
    }

    var insertion = home
    while unsafe index[insertion] >= 0 { insertion = (insertion + 1) & mask }
    var memoryInsertion = memoryHome
    while unsafe memoryIndex[memoryInsertion] >= 0 {
      memoryInsertion = (memoryInsertion + 1) & memoryMask
    }
    let free = unsafe state.pointee.freeHead
    guard free >= 0 else {
      gate.unlock()
      return false
    }
    let slot = Int(free)
    unsafe state.pointee.freeHead = entries[slot].nextFree
    unsafe entries[slot].process = process
    unsafe entries[slot].memorySpace = memorySpace
    unsafe entries[slot].nextFree = -1
    unsafe index[insertion] = Int32(slot)
    unsafe memoryIndex[memoryInsertion] = Int32(slot)
    unsafe state.pointee.live += 1
    gate.unlock()
    return true
  }

  /// Withdraw one exact pair at process teardown. False means the pair is
  /// not the live registration; nothing is changed. Successful withdrawal is
  /// complete before the lock is released, so a later lookup cannot service
  /// a device request with the dead process's memory-space name.
  // Invariant: as `register`.
  @_semantics("tarwin.context.any")
  @discardableResult
  public func withdraw(process: UInt64, memorySpace: UInt64) -> Bool {
    guard process != 0, memorySpace != 0 else { return false }
    let home = hash(process)
    let memoryHome = memoryHash(memorySpace)
    gate.lock()
    guard let slot = slotLocked(process: process, hash: home),
      unsafe entries[slot].memorySpace == memorySpace
    else {
      gate.unlock()
      return false
    }
    unsafe removeIndexLocked(slot: slot, hash: home, index: index, mask: mask, memorySpace: false)
    unsafe removeIndexLocked(
      slot: slot, hash: memoryHome, index: memoryIndex, mask: memoryMask, memorySpace: true)
    unsafe entries[slot].process = 0
    unsafe entries[slot].memorySpace = 0
    unsafe entries[slot].nextFree = state.pointee.freeHead
    unsafe state.pointee.freeHead = Int32(slot)
    unsafe state.pointee.live -= 1
    gate.unlock()
    return true
  }

  /// The memory-space name of one live object process, or nil. This is the
  /// exact `GpuSharedVirtualMemorySpaceLookup` witness used by the directed
  /// fault service. Any context; it never sleeps and never allocates.
  // Invariant: as `register`.
  @_semantics("tarwin.context.any")
  public func memorySpace(ofObjectProcess process: UInt64) -> UInt64? {
    guard process != 0 else { return nil }
    let home = hash(process)
    gate.lock()
    defer { gate.unlock() }
    guard let slot = slotLocked(process: process, hash: home) else { return nil }
    return unsafe entries[slot].memorySpace
  }
}

extension GpuSharedVirtualProcessSpaces: GpuSharedVirtualMemorySpaceLookup {
  @_semantics("tarwin.context.any")
  public func gpuSharedMemorySpace(ofObjectProcess process: UInt64) -> UInt64? {
    memorySpace(ofObjectProcess: process)
  }
}
