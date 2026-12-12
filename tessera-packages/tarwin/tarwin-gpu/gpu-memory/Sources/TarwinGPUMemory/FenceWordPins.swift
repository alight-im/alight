import Synchronization
import TarwinGPUKernel
import TarwinMM

/// One pin of the table. The composition pins the storage; nothing outside
/// this file reads a field.
@safe
public struct FenceWordPinSlot: ~Copyable {
  // The use count of the slot in the high bits and, in the low two, 0 free,
  // 1 pinned, 2 released and waiting for the memory worker. A release is a
  // compare-exchange of this word, so a token of an earlier use, or one
  // released twice, changes nothing.
  fileprivate let state = Atomic<UInt64>(0)
  // The next released slot, plus one; zero ends the list.
  fileprivate let nextReleased = Atomic<Int>(0)
  // The memory worker's alone.
  fileprivate var object: MemoryObjectHandle? = nil
  fileprivate var page = 0
  fileprivate var nextFree = -1
  @_semantics("tarwin.context.any")
  public init() {}
}

/// The table's own words, pinned by the composition beside the slots.
@safe
public struct FenceWordPinIndex: ~Copyable {
  // The first released slot, plus one; zero when none is waiting.
  fileprivate let released = Atomic<Int>(0)
  // The memory worker's alone.
  fileprivate var freeHead = -1
  fileprivate var live = 0
  @_semantics("tarwin.context.any")
  public init() {}
}

/// The words fences keep their timeline values in (Tarwin §22.2: "a 64-bit
/// value in memory visible to CPUs and devices"), pinned in Memory objects of
/// the memory manager. A composing kernel's `FenceCallMachine.pinFenceWord`
/// is `pin`, run in the memory composition's serialization, and its
/// `unpinFenceWord` is `release`.
///
/// A pin commits the word's page, makes it the object's own (a frame shared
/// copy-on-write is copied first) and pins that frame, so the object cannot
/// decommit, shrink past, compress, swap, move or free it, and destroying the
/// object waits for the release. The word is then at one kernel address for
/// the life of the fence, and every mapping of the object, in the driver and
/// in each client, reaches the same frame.
///
/// `release` may run in any context (a fence is destroyed from wherever its
/// last reference is dropped), where the memory manager's state may not be
/// touched. It only marks the pin and pushes it on a lock-free list; `drain`,
/// in the memory worker, unpins what was released. A pin, a release and a
/// drain cost the same however many pins are live: `drain` visits released
/// pins only.
@safe
public struct FenceWordPins: @unchecked Sendable {
  private let slots: UnsafeMutableBufferPointer<FenceWordPinSlot>
  private let index: UnsafeMutablePointer<FenceWordPinIndex>
  private let frames: UnsafeMutableRawPointer

  /// The status a refused pin carries: the word is not one a fence may use
  /// (`invalid`), or no pin or page is free now (`exhausted`). They are the
  /// codes `KernelGpuFenceContext.createFence` answers with.
  public static let invalid: UInt32 = 1
  public static let exhausted: UInt32 = 30

  /// `slots` and `index` are uninitialized storage the caller keeps pinned
  /// while any copy of this value is used; at most `slots.count` words are
  /// pinned at once. `frames` is the kernel address of frame zero of the
  /// frame memory the object space of every `MemoryComposition` given to
  /// `pin` was made over. Nil when there are no slots or more than 2^32 - 1.
  // Invariant: the storage is the caller's for the life of the value (the
  // initializer's contract); every position used is inside `slots.count`.
  public init?(
    slots: UnsafeMutableBufferPointer<FenceWordPinSlot>,
    index: UnsafeMutablePointer<FenceWordPinIndex>, frames: UnsafeMutableRawPointer
  ) {
    guard let base = slots.baseAddress, slots.count > 0, slots.count < 1 << 32 else {
      return nil
    }
    unsafe index.initialize(to: FenceWordPinIndex())
    for at in 0..<slots.count {
      unsafe (base + at).initialize(to: FenceWordPinSlot())
      unsafe base[at].nextFree = at + 1 == slots.count ? -1 : at + 1
    }
    unsafe index.pointee.freeHead = 0
    unsafe self.slots = slots
    unsafe self.index = index
    unsafe self.frames = frames
  }

  /// Words pinned now, counting those released and not yet drained. Memory
  /// worker only.
  public var liveCount: Int { unsafe index.pointee.live }

  /// Pin the word at `offset` of the Memory object with this koid. Memory
  /// worker only; it restores and commits the page through the composition's
  /// backing providers, so it may wait for them.
  ///
  /// Refused as `invalid`: an offset that is not a multiple of eight or does
  /// not lie in the object, an object that is not bound, cannot be written
  /// (sealed, or a read-only view), or is device or firmware memory, and a
  /// page whose frame belongs to a file's pager. A shared window is judged by
  /// the backing object it writes through to, so the window cannot launder
  /// file-backed, firmware or device memory into a fence. Refused as
  /// `exhausted`: no free pin, or the page cannot be made resident now.
  // Invariant: `slots`, `index` and `frames` are what the initializer was
  // promised. A slot taken from the free list is the worker's alone until
  // its token is returned; the address formed is inside the frame the
  // object space reported for a page it has just pinned.
  public func pin(koid: UInt64, offset: UInt64, memory: borrowing MemoryComposition)
    -> FenceWordPin
  {
    let pageBytes = UInt64(memory.objects.pageSize)
    guard offset & 7 == 0, let object = memory.object(forKoid: koid),
      let info = memory.objects.info(object), offset / pageBytes < UInt64(info.pages),
      let backing = memory.objects.cachePolicyDomain(object)?.object,
      memory.objects.physicalUse(backing) == nil, !memory.objects.isDeviceMemory(object),
      !memory.objects.namesFile(backing)
    else { return .refused(Self.invalid) }
    let page = Int(offset / pageBytes)
    guard memory.objects.permitsWriting(object, pageRange: page..<page + 1) else {
      return .refused(Self.invalid)
    }
    let at = unsafe index.pointee.freeHead
    guard at >= 0, memory.pinObject(object, pageRange: page..<page + 1) else {
      return .refused(Self.exhausted)
    }
    guard let frame = memory.objects.translationFrame(object, page: page),
      case .frame(let position) = frame.location
    else {
      _ = memory.objects.unpin(object, pageRange: page..<page + 1)
      return .refused(Self.invalid)
    }
    unsafe index.pointee.freeHead = slots[at].nextFree
    unsafe index.pointee.live += 1
    unsafe slots[at].nextFree = -1
    unsafe slots[at].object = object
    unsafe slots[at].page = page
    let use = unsafe slots[at].state.load(ordering: .relaxed) >> 2
    unsafe slots[at].state.store(use << 2 | 1, ordering: .releasing)
    let address = unsafe frames + position * Int(pageBytes) + Int(offset % pageBytes)
    return unsafe .pinned(
      address.assumingMemoryBound(to: Atomic<UInt64>.self),
      pin: (use & 0xffff_ffff) << 32 | UInt64(at + 1))
  }

  /// Give back a pin `pin` returned: the kernel no longer reads or writes the
  /// word. Any context; it does not sleep, takes no lock and does not touch
  /// the memory manager. A token that is not a live pin's changes nothing.
  /// The page stays pinned until the memory worker's next `drain`.
  // Invariant: the position is checked against `slots.count`; the slot's
  // two atomics are the only fields touched outside the memory worker.
  @_semantics("tarwin.context.any")
  public func release(_ pin: UInt64) {
    let at = Int(pin & 0xffff_ffff) - 1
    guard at >= 0, unsafe at < slots.count else { return }
    let use = unsafe slots[at].state.load(ordering: .acquiring) >> 2
    guard use & 0xffff_ffff == pin >> 32,
      unsafe slots[at].state.compareExchange(
        expected: use << 2 | 1, desired: use << 2 | 2, ordering: .acquiringAndReleasing
      ).exchanged
    else { return }
    // Only this call holds the slot between the exchange above and the push:
    // the worker reaches it through the list alone, and takes the whole list
    // at once, so no entry is ever seen at an address it left.
    var head = unsafe index.pointee.released.load(ordering: .relaxed)
    while true {
      unsafe slots[at].nextReleased.store(head, ordering: .relaxed)
      let (exchanged, current) = unsafe index.pointee.released.compareExchange(
        expected: head, desired: at + 1, ordering: .acquiringAndReleasing)
      if exchanged { return }
      head = current
    }
  }

  /// Whether a release is waiting for `drain`. Any context: the kernel wakes
  /// its memory worker on it.
  @_semantics("tarwin.context.any")
  public var needsDrain: Bool { unsafe index.pointee.released.load(ordering: .relaxed) != 0 }

  /// Unpin every word released since the last drain and return how many.
  /// Memory worker only. An object whose destruction waited for its pin can
  /// be destroyed after this (`MemoryComposition.reclaimRetiredBindings`).
  // Invariant: a slot on the released list is in state 2 and was pinned by
  // `pin` with the object and page it still records; the list is this
  // call's alone once exchanged out.
  @discardableResult
  public func drain(memory: borrowing MemoryComposition) -> Int {
    var next = unsafe index.pointee.released.exchange(0, ordering: .acquiringAndReleasing)
    var drained = 0
    while next != 0 {
      let at = next - 1
      next = unsafe slots[at].nextReleased.load(ordering: .relaxed)
      if let object = unsafe slots[at].object {
        let page = unsafe slots[at].page
        _ = memory.objects.unpin(object, pageRange: page..<page + 1)
      }
      unsafe slots[at].object = nil
      unsafe slots[at].nextReleased.store(0, ordering: .relaxed)
      let use = unsafe slots[at].state.load(ordering: .relaxed) >> 2
      unsafe slots[at].state.store((use &+ 1) << 2, ordering: .releasing)
      unsafe slots[at].nextFree = index.pointee.freeHead
      unsafe index.pointee.freeHead = at
      unsafe index.pointee.live -= 1
      drained += 1
    }
    return drained
  }
}
