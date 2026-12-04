import Synchronization

/// The kernel message-buffer bytes one process has queued in channels
/// (Tarwin §13.13: IPC buffers are kernel memory charged to a process).
public struct ChannelBufferAccount: ~Copyable {
  // Bit 0 is the account's lock; the rest is its generation, which changes
  // each time the slot starts or stops standing for a process.
  fileprivate let state = Atomic<UInt64>(0)
  // Written under the lock, read without it.
  fileprivate let bytes = Atomic<UInt64>(0)
  public init() {}
}

/// The accounts of every process slot (Tarwin §13.13, §14.5).
///
/// A message copied into a channel's kernel buffer is charged to the process
/// that wrote it, from the write until the message leaves the queue: read,
/// discarded, or destroyed when the receiving end closes. The queue keeps,
/// beside each message, the stamp of the account that was charged, and gives
/// the bytes back to exactly that account. A stamp names one use of a slot,
/// so bytes a process left queued when it exited are never taken from the
/// process that has the slot next.
///
/// Every operation touches one account: its cost does not depend on how many
/// processes, channels or messages exist. An account's lock is a leaf, held
/// for a few instructions; callers run with preemption disabled, as every
/// holder of a channel pair's lock does.
@safe
public struct ChannelBufferAccounts: @unchecked Sendable {
  /// The most process slots a table can have, and the uses of one slot that
  /// can be told apart; a stamp holds both.
  public static var maxSlots: Int { 1 << 24 }
  private static var maxGeneration: UInt64 { (1 << 40) - 1 }

  private let accounts: UnsafeMutablePointer<ChannelBufferAccount>
  public let count: Int

  /// `storage` is the caller's, pinned for as long as any copy of this value
  /// or any queue made with one exists, and reached only through them. It
  /// may be uninitialized.
  public init?(storage: UnsafeMutableBufferPointer<ChannelBufferAccount>) {
    guard let base = storage.baseAddress, (1...Self.maxSlots).contains(storage.count) else {
      return nil
    }
    for slot in 0..<storage.count { unsafe (base + slot).initialize(to: ChannelBufferAccount()) }
    unsafe accounts = unsafe base
    count = storage.count
  }

  // Take the lock of the account `stamp` names, or return nil when the slot
  // no longer stands for that use. The result is the generation held.
  private func lock(_ stamp: UInt64) -> UInt64? {
    let slot = Int(truncatingIfNeeded: stamp & 0xff_ffff)
    let generation = stamp >> 24
    guard generation != 0, slot < count else { return nil }
    while true {
      let seen = unsafe accounts[slot].state.load(ordering: .relaxed)
      guard seen >> 1 == generation else { return nil }
      if seen & 1 == 0,
        unsafe accounts[slot].state.compareExchange(
          expected: seen, desired: seen | 1, successOrdering: .acquiring,
          failureOrdering: .relaxed
        ).exchanged
      {
        return generation
      }
    }
  }

  // Take the lock of a slot whatever it stands for.
  private func lockSlot(_ slot: Int) -> UInt64 {
    while true {
      let seen = unsafe accounts[slot].state.load(ordering: .relaxed)
      if seen & 1 == 0,
        unsafe accounts[slot].state.compareExchange(
          expected: seen, desired: seen | 1, successOrdering: .acquiring,
          failureOrdering: .relaxed
        ).exchanged
      {
        return seen >> 1
      }
    }
  }

  private func unlock(_ slot: Int, generation: UInt64) {
    unsafe accounts[slot].state.store(generation << 1, ordering: .releasing)
  }

  /// Start the account of the process that now has `slot`, with nothing
  /// charged, and return its stamp. Whatever the slot's earlier process left
  /// queued no longer counts for the slot. Nil when `slot` is not one of the
  /// table's, or has been used more often than a stamp can tell apart; such
  /// a process is not charged.
  public func open(_ slot: Int) -> UInt64? {
    guard UInt(bitPattern: slot) < UInt(bitPattern: count) else { return nil }
    let generation = lockSlot(slot)
    guard generation < Self.maxGeneration else {
      unlock(slot, generation: generation)
      return nil
    }
    unsafe accounts[slot].bytes.store(0, ordering: .relaxed)
    unlock(slot, generation: generation + 1)
    return (generation + 1) << 24 | UInt64(slot)
  }

  /// The process `stamp` was opened for has gone: its account ends, and the
  /// messages it left queued are charged to nobody. A stamp that is no
  /// longer the slot's changes nothing.
  public func close(_ stamp: UInt64) {
    guard let generation = lock(stamp) else { return }
    let slot = Int(truncatingIfNeeded: stamp & 0xff_ffff)
    unsafe accounts[slot].bytes.store(0, ordering: .relaxed)
    // The generation of a closed slot differs from every stamp given out; an
    // exhausted slot stays closed for good.
    unlock(slot, generation: min(generation + 1, Self.maxGeneration))
  }

  /// The bytes charged to the account `stamp` names; zero once it ended.
  public func bytes(_ stamp: UInt64) -> UInt64 {
    let slot = Int(truncatingIfNeeded: stamp & 0xff_ffff)
    guard stamp >> 24 != 0, slot < count else { return 0 }
    // The byte count is loaded between two looks at the generation, so a
    // count of another use of the slot is never reported.
    let before = unsafe accounts[slot].state.load(ordering: .acquiring) >> 1
    let bytes = unsafe accounts[slot].bytes.load(ordering: .acquiring)
    let after = unsafe accounts[slot].state.load(ordering: .acquiring) >> 1
    return before == stamp >> 24 && after == before ? bytes : 0
  }

  /// Charge `amount` bytes. False, with nothing charged, when the account
  /// has ended.
  func charge(_ stamp: UInt64, _ amount: Int) -> Bool {
    guard let generation = lock(stamp) else { return false }
    let slot = Int(truncatingIfNeeded: stamp & 0xff_ffff)
    unsafe accounts[slot].bytes.store(
      accounts[slot].bytes.load(ordering: .relaxed) &+ UInt64(amount), ordering: .releasing)
    unlock(slot, generation: generation)
    return true
  }

  /// Give back `amount` bytes `charge` took for this stamp. An account that
  /// has ended is left alone.
  func release(_ stamp: UInt64, _ amount: Int) {
    guard let generation = lock(stamp) else { return }
    let slot = Int(truncatingIfNeeded: stamp & 0xff_ffff)
    let held = unsafe accounts[slot].bytes.load(ordering: .relaxed)
    assert(held >= UInt64(amount))
    unsafe accounts[slot].bytes.store(held &- min(held, UInt64(amount)), ordering: .releasing)
    unlock(slot, generation: generation)
  }
}
