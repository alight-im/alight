import Synchronization
import TarwinIPCKernel
import TarwinMM

/// One pin of the table. The composition pins the storage; nothing outside
/// this file reads a field.
@safe
public struct PortRingPinSlot: ~Copyable {
  // The use count of the slot in the high bits and, in the low two, 0 free,
  // 1 pinned, 2 released and waiting for the memory worker. A release is a
  // compare-exchange of this word, so a token of an earlier use, or one
  // released twice, changes nothing.
  fileprivate let state = Atomic<UInt64>(0)
  // The next released slot, plus one; zero ends the list.
  fileprivate let nextReleased = Atomic<Int>(0)
  // Written by the memory worker before the pin's token exists and not
  // again until the pin was released and drained.
  fileprivate var object: MemoryObjectHandle? = nil
  fileprivate var firstPage = 0
  fileprivate var pages = 0
  // The pin's block of the window: its first page and its order.
  fileprivate var block = 0
  fileprivate var order: UInt8 = 0
  fileprivate var nextFree = -1
  @_semantics("tarwin.context.any")
  public init() {}
}

/// One page of the kernel window. The composition pins the storage, one
/// record a window page; nothing outside this file reads a field.
@safe
public struct PortRingWindowPage {
  // The first page of a free block: its order and its neighbours in that
  // order's list.
  fileprivate var free = false
  fileprivate var order: UInt8 = 0
  fileprivate var next: Int32 = -1
  fileprivate var previous: Int32 = -1
  // A page that maps a pinned page: whose (the object's slot and its page)
  // and the next window page of the same bucket.
  fileprivate var object = -1
  fileprivate var page = 0
  fileprivate var chain: Int32 = -1
  @_semantics("tarwin.context.any")
  public init() {}
}

/// The table's own words, pinned by the composition beside the slots.
@safe
public struct PortRingPinIndex: ~Copyable {
  // The first released slot, plus one; zero when none is waiting.
  fileprivate let released = Atomic<Int>(0)
  // The memory worker's alone.
  fileprivate var freeSlot = -1
  fileprivate var live = 0
  fileprivate var windowPagesInUse = 0
  // The first free block of each order.
  fileprivate var freeBlocks = InlineArray<21, Int32>(repeating: -1)
  @_semantics("tarwin.context.any")
  public init() {}
}

/// How the kernel's tables are changed for the window, by the architecture
/// of the composing kernel.
///
/// - `map`: when it returns true, the page at the window address is readable
///   and writable, never executable, on every processor, over the frame at
///   the physical address. False when it needs a table it cannot get;
///   nothing changed then.
/// - `unmap`: when it returns, an access by the calling processor to the
///   range faults. Other processors may keep the old translation until
///   `settle`. A page of the range that was not mapped is left as it is.
/// - `settle`: when it returns, every earlier `unmap` is in effect on every
///   processor. Called in the memory worker, so it may wait for the others.
@safe
public struct PortRingMapping {
  public typealias Map = @convention(c) (UnsafeRawPointer?, UInt, UInt64) -> Bool
  public typealias Unmap = @convention(c) (UnsafeRawPointer?, UInt, UInt) -> Void
  public typealias Settle = @convention(c) (UnsafeRawPointer?) -> Void

  private let context: UnsafeRawPointer?
  private let mapOperation: Map
  private let unmapOperation: Unmap
  private let settleOperation: Settle

  // Invariant: the callbacks and the context word are supplied together by
  // the composition, which keeps the context valid for as long as any
  // callback can run; they are only stored here.
  public init(context: UnsafeRawPointer? = nil, map: Map, unmap: Unmap, settle: Settle) {
    unsafe self.context = context
    unsafe mapOperation = map
    unsafe unmapOperation = unmap
    unsafe settleOperation = settle
  }

  // Invariant: the callback and the context word were supplied together by
  // the composition, which keeps the context valid for as long as the
  // callback can run; the address is passed as a number and not accessed.
  func map(address: UInt, physical: UInt64) -> Bool {
    unsafe mapOperation(context, address, physical)
  }

  // Invariant: as for `map`.
  func unmap(address: UInt, length: Int) {
    unsafe unmapOperation(context, address, UInt(length))
  }

  // Invariant: as for `map`.
  func settle() { unsafe settleOperation(context) }
}

/// Exact evidence of one bounded memory-worker drain batch.
///
/// `pins` is how many released ranges left the window and had their frames
/// unpinned in the batch. `pages` is the sum of their object-page extents,
/// the evidence a worker needs when its real cost is the unmapping and
/// translation-settlement work rather than the number of ports. `remaining`
/// means the released-pin list was nonempty after the batch; because releases
/// are concurrent with the worker it is an exact observation at that point,
/// never a stable promise that no later release can arrive.
public struct PortRingDrainBatch: Equatable, Sendable {
  public let pins: Int
  public let pages: Int
  public let remaining: Bool

  @_semantics("tarwin.context.any")
  public init(pins: Int, pages: Int, remaining: Bool) {
    self.pins = pins
    self.pages = pages
    self.remaining = remaining
  }

  /// The empty batch. `remaining` is answered separately by the caller when
  /// it needs the list state without entering the memory serialization.
  public static var empty: PortRingDrainBatch {
    @_semantics("tarwin.context.any") get { PortRingDrainBatch(pins: 0, pages: 0, remaining: false) }
  }
}

/// Exact evidence of one bounded memory-worker pass. A pass is one or more
/// serialized drain batches up to its pin and page budgets. `pending` means the
/// released-pin list was still nonempty after the pass. It is exact list
/// evidence, not proof that no release is between its state compare-exchange
/// and its list push: such a release has not yet performed its worker wake,
/// so the worker's ordinary sleep/wake serialization orders that wake as the
/// start of another pass rather than losing it.
public struct PortRingDrainPass: Equatable, Sendable {
  public let pins: Int
  public let pages: Int
  /// Serialized drain batches entered, including one that split off no pin
  /// because a concurrent release was still completing its list push.
  public let batches: Int
  public let pending: Bool

  @_semantics("tarwin.context.any")
  public init(pins: Int, pages: Int, batches: Int, pending: Bool) {
    self.pins = pins
    self.pages = pages
    self.batches = batches
    self.pending = pending
  }
}

/// The ranges ring-backed ports share with their processes (Tarwin §10.5
/// rule 1: the rings are "in a Memory object shared between the process and
/// the kernel"), pinned in Memory objects of the memory manager and mapped
/// in the kernel. A composing kernel's `PortCallMachine.pinPortRing` is
/// `pin`, run in the memory composition's serialization, and its
/// `unpinPortRing` is `release` (`MemoryPortRings` joins the two).
///
/// A pin commits every page of the range, makes each the object's own (a
/// frame shared copy-on-write is copied first) and pins the frames, so the
/// object cannot decommit, shrink past, compress, swap, move or free them,
/// and destroying the object waits for the release. The frames are wherever
/// the memory manager has them; the pin maps them, in order, at consecutive
/// pages of the window, a range of kernel addresses the composition sets
/// aside, so the port reads and writes its rings as one run of bytes at one
/// address for its whole life, and every mapping of the object in the
/// process reaches the same frames.
///
/// `release` may run in any context (a port is destroyed from wherever its
/// last reference is dropped, the timer tick included), where neither the
/// memory manager's state nor the kernel's tables may be touched. It only
/// marks the pin and pushes it on a lock-free list; `drain`, in the memory
/// worker, takes the released ranges out of the window on every processor
/// and only then unpins their frames, so no processor reaches a frame after
/// the memory manager may give it to someone else. A drain may be bounded in
/// pins and object pages: entries outside the batch stay on the list, still
/// mapped and pinned, so a memory worker can yield its serialization without
/// weakening that translation lifetime.
///
/// A pin and its drain cost the pages of the range; a release is constant.
/// None depends on how many pins are live or how large the others are: a
/// block of the window is found through per-order lists of free blocks, a
/// range already pinned through a hash of its pages, and `drain` visits
/// released pins only.
@safe
public struct PortRingPins: @unchecked Sendable {
  private let slots: UnsafeMutableBufferPointer<PortRingPinSlot>
  private let index: UnsafeMutablePointer<PortRingPinIndex>
  private let window: UnsafeMutableRawPointer
  private let pages: UnsafeMutablePointer<PortRingWindowPage>
  private let windowPages: Int
  private let buckets: UnsafeMutablePointer<Int32>
  private let bucketCount: Int
  private let pageSize: Int
  private let frameBase: UInt64
  private let mapping: PortRingMapping

  /// The status a refused pin carries, which `Port.create` fails with
  /// (LibTessera's codes): InvalidArgument when the range is empty or does
  /// not start at a page, OutOfRange when it is not inside the object,
  /// BadState when the object's pages cannot hold rings, AlreadyExists when
  /// a page of the range already holds a port's rings, OutOfMemory when no
  /// pin, window, table or page is free now.
  public static var invalid: UInt32 { @_semantics("tarwin.context.any") get { 1 } }
  public static var outOfRange: UInt32 { @_semantics("tarwin.context.any") get { 6 } }
  public static var alreadyPinned: UInt32 { @_semantics("tarwin.context.any") get { 21 } }
  public static var badState: UInt32 { @_semantics("tarwin.context.any") get { 23 } }
  public static var exhausted: UInt32 { @_semantics("tarwin.context.any") get { 30 } }

  private static var largestOrder: Int { 20 }

  /// `slots`, `index`, `windowPages` and `buckets` are uninitialized storage
  /// the caller keeps pinned while any copy of this value is used. At most
  /// `slots.count` ranges are pinned at once. `window` is a range of kernel
  /// addresses nothing else uses, `windowPages.count` pages of `pageSize`
  /// bytes starting at a page; nothing is mapped there now, and this value
  /// reaches it only through `mapping`. A pin takes the pages of its range
  /// rounded up to a power of two from it. `buckets` has at least one entry;
  /// one a window page keeps the search of a page to a few steps.
  /// `frameBase` is the physical address of frame zero of the frame memory
  /// the object space of every `MemoryComposition` given to `pin` was made
  /// over, with pages of `pageSize` bytes. Nil when a count is zero or
  /// 2^31 or more, or the window is not those pages.
  // Invariant: the storage is the caller's for the life of the value (the
  // initializer's contract); every position used is inside its counts. The
  // window is never read or written here.
  public init?(
    slots: UnsafeMutableBufferPointer<PortRingPinSlot>,
    index: UnsafeMutablePointer<PortRingPinIndex>,
    window: UnsafeMutableRawBufferPointer,
    windowPages: UnsafeMutableBufferPointer<PortRingWindowPage>,
    buckets: UnsafeMutableBufferPointer<Int32>,
    pageSize: Int, frameBase: UInt64, mapping: PortRingMapping
  ) {
    guard let base = slots.baseAddress, slots.count > 0, slots.count < 1 << 31,
      let records = windowPages.baseAddress, windowPages.count > 0, windowPages.count < 1 << 31,
      let chains = buckets.baseAddress, buckets.count > 0, buckets.count < 1 << 31,
      pageSize == 4096 || pageSize == 16384,
      let start = window.baseAddress, UInt(bitPattern: start) % UInt(pageSize) == 0,
      window.count / pageSize == windowPages.count, window.count % pageSize == 0
    else { return nil }
    unsafe index.initialize(to: PortRingPinIndex())
    for at in 0..<slots.count {
      unsafe (base + at).initialize(to: PortRingPinSlot())
      unsafe base[at].nextFree = at + 1 == slots.count ? -1 : at + 1
    }
    unsafe index.pointee.freeSlot = 0
    unsafe records.initialize(repeating: PortRingWindowPage(), count: windowPages.count)
    unsafe chains.initialize(repeating: -1, count: buckets.count)
    unsafe self.slots = slots
    unsafe self.index = index
    unsafe self.window = start
    unsafe self.pages = records
    self.windowPages = windowPages.count
    unsafe self.buckets = chains
    self.bucketCount = buckets.count
    self.pageSize = pageSize
    self.frameBase = frameBase
    self.mapping = mapping
    // The window as the largest aligned blocks that fit, lowest first.
    var at = 0
    while at < self.windowPages {
      var order = Self.largestOrder
      while order > 0, at & (1 << order - 1) != 0 || at + 1 << order > self.windowPages {
        order -= 1
      }
      pushFree(at, order: order)
      at += 1 << order
    }
  }

  /// Ranges pinned now, counting those released and not yet drained. Memory
  /// worker only.
  public var liveCount: Int { unsafe index.pointee.live }
  /// Pages of the window that belong to a pin now. Memory worker only.
  public var windowPagesInUse: Int { unsafe index.pointee.windowPagesInUse }

  // MARK: The window's blocks. Memory worker only.

  // Invariant: `at` is a page of the window and `order` at most
  // `largestOrder`; both come from this file's own arithmetic.
  private func pushFree(_ at: Int, order: Int) {
    let head = unsafe index.pointee.freeBlocks[order]
    unsafe pages[at].free = true
    unsafe pages[at].order = UInt8(order)
    unsafe pages[at].previous = -1
    unsafe pages[at].next = head
    if head >= 0 { unsafe pages[Int(head)].previous = Int32(at) }
    unsafe index.pointee.freeBlocks[order] = Int32(at)
  }

  // Invariant: `at` is the first page of a free block.
  private func removeFree(_ at: Int) {
    let order = unsafe Int(pages[at].order)
    let next = unsafe pages[at].next
    let previous = unsafe pages[at].previous
    if previous >= 0 {
      unsafe pages[Int(previous)].next = next
    } else {
      unsafe index.pointee.freeBlocks[order] = next
    }
    if next >= 0 { unsafe pages[Int(next)].previous = previous }
    unsafe pages[at].free = false
    unsafe pages[at].next = -1
    unsafe pages[at].previous = -1
  }

  // A block of 2^order pages, split from the smallest free block that holds
  // one. The orders are a fixed few; no block is searched for.
  private func takeBlock(order: Int) -> Int? {
    var found = order
    while found <= Self.largestOrder, unsafe index.pointee.freeBlocks[found] < 0 { found += 1 }
    guard found <= Self.largestOrder else { return nil }
    let at = unsafe Int(index.pointee.freeBlocks[found])
    removeFree(at)
    while found > order {
      found -= 1
      pushFree(at + 1 << found, order: found)
    }
    unsafe index.pointee.windowPagesInUse += 1 << order
    return at
  }

  // Give a block back, joined with its buddy for as long as that is free.
  private func giveBlock(_ block: Int, order: Int) {
    unsafe index.pointee.windowPagesInUse -= 1 << order
    var at = block
    var order = order
    while order < Self.largestOrder {
      let buddy = at ^ (1 << order)
      guard buddy + 1 << order <= windowPages, unsafe pages[buddy].free,
        unsafe Int(pages[buddy].order) == order
      else { break }
      removeFree(buddy)
      at = min(at, buddy)
      order += 1
    }
    pushFree(at, order: order)
  }

  // MARK: Which pages hold rings. Memory worker only.

  private func bucket(object: Int, page: Int) -> Int {
    let mixed =
      (UInt64(truncatingIfNeeded: object) &* 0x9e37_79b9_7f4a_7c15)
      ^ (UInt64(truncatingIfNeeded: page) &* 0xc2b2_ae3d_27d4_eb4f)
    return Int((mixed ^ mixed >> 29) % UInt64(bucketCount))
  }

  // Invariant: a chain holds window pages only.
  private func holdsRings(object: Int, page: Int) -> Bool {
    var at = unsafe buckets[bucket(object: object, page: page)]
    while at >= 0 {
      if unsafe pages[Int(at)].object == object, unsafe pages[Int(at)].page == page { return true }
      at = unsafe pages[Int(at)].chain
    }
    return false
  }

  // Invariant: `at` is a window page of a block this pin took.
  private func enter(_ at: Int, object: Int, page: Int) {
    let chain = bucket(object: object, page: page)
    unsafe pages[at].object = object
    unsafe pages[at].page = page
    unsafe pages[at].chain = buckets[chain]
    unsafe buckets[chain] = Int32(at)
  }

  // Invariant: `at` is a window page `enter` was given and that has not
  // left since, so its chain holds it.
  private func leave(_ at: Int) {
    let chain = unsafe bucket(object: pages[at].object, page: pages[at].page)
    var link = unsafe buckets[chain]
    if link == Int32(at) {
      unsafe buckets[chain] = pages[at].chain
    } else {
      while link >= 0, unsafe pages[Int(link)].chain != Int32(at) {
        link = unsafe pages[Int(link)].chain
      }
      if link >= 0 { unsafe pages[Int(link)].chain = pages[at].chain }
    }
    unsafe pages[at].object = -1
    unsafe pages[at].chain = -1
  }

  private func address(_ block: Int) -> UInt {
    unsafe UInt(bitPattern: window) + UInt(block) * UInt(pageSize)
  }

  // MARK: Pins

  /// Pin `length` bytes at `offset` of the Memory object with this koid and
  /// map them in the window. Memory worker only; it restores and commits
  /// pages through the composition's backing providers, so it may wait for
  /// them.
  ///
  /// Refused as `invalid`: no bytes, or an offset that is not at a page.
  /// Refused as `outOfRange`: a range not inside the object. Refused as
  /// `badState`: an object that is not bound, is device or firmware memory,
  /// may not be written (sealed, or a read-only view), or has a page that is
  /// still a file's cache page once pinned (the kernel writes completions
  /// with no thread of the process running, where a pager cannot be waited
  /// for, and a ring is never a file's contents). Refused as
  /// `alreadyPinned`: a page of the range holds another port's rings.
  /// Refused as `exhausted`: no free pin, no block of the window or table
  /// for it, or pages that cannot be made resident now.
  // Invariant: the storage is what the initializer was promised. A slot and
  // a block taken from the free lists are the worker's alone until the
  // token is returned; the bytes answered are the block's first `length`,
  // every page of which was mapped before they are answered.
  public func pin(
    koid: UInt64, offset: UInt64, length: UInt64, memory: borrowing MemoryComposition
  ) -> PortRingPin {
    let pageBytes = UInt64(pageSize)
    guard length != 0, offset % pageBytes == 0 else { return .refused(Self.invalid) }
    guard memory.objects.pageSize == pageSize, let object = memory.object(forKoid: koid),
      let info = memory.objects.info(object), memory.objects.physicalUse(object) == nil,
      !memory.objects.isDeviceMemory(object)
    else { return .refused(Self.badState) }
    let size = UInt64(info.pages) * pageBytes
    guard offset < size, length <= size - offset else { return .refused(Self.outOfRange) }
    let first = Int(offset / pageBytes)
    let count = Int((length + pageBytes - 1) / pageBytes)
    guard memory.objects.permitsWriting(object, pageRange: first..<first + count) else {
      return .refused(Self.badState)
    }
    for page in first..<first + count where holdsRings(object: object.slot, page: page) {
      return .refused(Self.alreadyPinned)
    }
    var order = 0
    while 1 << order < count, order <= Self.largestOrder { order += 1 }
    let at = unsafe index.pointee.freeSlot
    guard at >= 0, order <= Self.largestOrder, let block = takeBlock(order: order) else {
      return .refused(Self.exhausted)
    }
    guard memory.pinObject(object, pageRange: first..<first + count) else {
      giveBlock(block, order: order)
      return .refused(Self.exhausted)
    }
    var mapped = 0
    var refusal: UInt32? = nil
    while mapped < count {
      guard
        case .frame(let position) = memory.objects.translationFrame(
          object, page: first + mapped)?.location
      else {
        refusal = Self.badState
        break
      }
      let (frameOffset, overflow) = UInt64(position).multipliedReportingOverflow(by: pageBytes)
      guard !overflow, frameOffset <= UInt64.max - frameBase,
        mapping.map(address: address(block + mapped), physical: frameBase + frameOffset)
      else {
        refusal = Self.exhausted
        break
      }
      enter(block + mapped, object: object.slot, page: first + mapped)
      mapped += 1
    }
    if let refusal {
      if mapped > 0 {
        mapping.unmap(address: address(block), length: mapped * pageSize)
        mapping.settle()
        for page in 0..<mapped { leave(block + page) }
      }
      _ = memory.objects.unpin(object, pageRange: first..<first + count)
      giveBlock(block, order: order)
      return .refused(refusal)
    }
    unsafe index.pointee.freeSlot = slots[at].nextFree
    unsafe index.pointee.live += 1
    unsafe slots[at].nextFree = -1
    unsafe slots[at].object = object
    unsafe slots[at].firstPage = first
    unsafe slots[at].pages = count
    unsafe slots[at].block = block
    unsafe slots[at].order = UInt8(order)
    let use = unsafe slots[at].state.load(ordering: .relaxed) >> 2
    unsafe slots[at].state.store(use << 2 | 1, ordering: .releasing)
    return unsafe .pinned(
      UnsafeMutableRawBufferPointer(
        start: UnsafeMutableRawPointer(bitPattern: address(block)), count: Int(length)),
      pin: (use & 0xffff_ffff) << 32 | UInt64(at + 1))
  }

  /// Give back a pin `pin` returned: the kernel no longer reads or writes
  /// the range. Any context; it does not sleep, takes no lock and touches
  /// neither the memory manager nor the kernel's tables. False, and nothing
  /// changed, for a token that is not a live pin's. The range stays mapped
  /// and pinned until the memory worker's next `drain`.
  // Invariant: the position is checked against `slots.count`; the slot's
  // two atomics are the only fields touched outside the memory worker.
  @_semantics("tarwin.context.any")
  @discardableResult
  public func release(_ pin: UInt64) -> Bool {
    let at = Int(pin & 0xffff_ffff) - 1
    guard at >= 0, unsafe at < slots.count else { return false }
    let use = unsafe slots[at].state.load(ordering: .acquiring) >> 2
    guard use & 0xffff_ffff == pin >> 32,
      unsafe slots[at].state.compareExchange(
        expected: use << 2 | 1, desired: use << 2 | 2, ordering: .acquiringAndReleasing
      ).exchanged
    else { return false }
    // Only this call holds the slot between the exchange above and the push:
    // the worker reaches it through the list alone, and takes the whole list
    // at once, so no entry is ever seen at an address it left.
    var head = unsafe index.pointee.released.load(ordering: .relaxed)
    while true {
      unsafe slots[at].nextReleased.store(head, ordering: .relaxed)
      let (exchanged, current) = unsafe index.pointee.released.compareExchange(
        expected: head, desired: at + 1, ordering: .acquiringAndReleasing)
      if exchanged { return true }
      head = current
    }
  }

  /// Whether a release is waiting for `drain`. Any context: the kernel wakes
  /// its memory worker on it.
  @_semantics("tarwin.context.any")
  public var needsDrain: Bool { unsafe index.pointee.released.load(ordering: .relaxed) != 0 }

  /// Atomically split entries off the front of the released list within
  /// `pinLimit` and `pageLimit`. The answer is the first entry, plus one as
  /// the list stores it, the exact number of entries and their exact object
  /// pages; zero entries means no batch. The first entry is always included
  /// when the list is nonempty, even if it alone exceeds `pageLimit`:
  /// otherwise a ring larger than the worker's budget could never drain.
  /// Later entries are included only while the whole batch stays within both
  /// limits.
  ///
  /// Only the memory worker removes entries, and a slot in state 2 cannot be
  /// released again before this worker drains it, so the chain of an observed
  /// head cannot be rewritten underneath the walk. A concurrent release can
  /// only push a new head and lose the compare-exchange here; the retry then
  /// walks the new list. That retry is the same lock-free discipline
  /// `release` itself uses: no waiter is blocked behind this worker, and no
  /// release is ever removed without being drained.
  // Invariant: `slots` and `index` are the initializer's pinned storage. The
  // successful compare-exchange detaches exactly the walked prefix; entries
  // after it remain on the shared list. `pages` never exceeds `pageLimit`
  // except by the one progress-preserving first entry documented above.
  @_semantics("tarwin.context.any")
  private func takeReleased(
    pinLimit: Int, pageLimit: Int
  ) -> (first: Int, count: Int, pages: Int) {
    guard pinLimit > 0, pageLimit > 0 else { return (0, 0, 0) }
    var head = unsafe index.pointee.released.load(ordering: .acquiring)
    while head != 0 {
      var next = head
      var count = 0
      var pages = 0
      while next != 0, count < pinLimit {
        let at = next - 1
        let pinPages = unsafe slots[at].pages
        if count != 0, pinPages > pageLimit - pages { break }
        pages += pinPages
        count += 1
        next = unsafe slots[at].nextReleased.load(ordering: .acquiring)
      }
      let (exchanged, current) = unsafe index.pointee.released.compareExchange(
        expected: head, desired: next, ordering: .acquiringAndReleasing)
      if exchanged { return (head, count, pages) }
      head = current
    }
    return (0, 0, 0)
  }

  /// Take released ranges within `pinLimit` and `pageLimit` out of the
  /// window, wait until no processor reaches one, then unpin their pages.
  /// Memory worker only. Entries beyond the budgets stay mapped, pinned and
  /// on the released list; nothing in the batch is unpinned before every one
  /// of its window translations has been settled, exactly as for an
  /// unbounded drain. An object whose destruction waited for a pin drained
  /// here can be destroyed after this
  /// (`MemoryComposition.reclaimRetiredBindings`).
  ///
  /// The page budget is exact for every entry after the first. A first entry
  /// larger than the budget is still drained so a large ring cannot become
  /// undrainable; its overrun is explicit in the returned `pages`.
  // Invariant: a slot of the detached prefix is in state 2 and was pinned by
  // `pin` with the object, pages and block it still records; the prefix is
  // this call's alone once split off. `count` is exact, so a processed
  // entry's stale link to the first still-shared entry is never followed.
  @discardableResult
  public func drain(
    memory: borrowing MemoryComposition, pinLimit: Int, pageLimit: Int
  ) -> PortRingDrainBatch {
    let (taken, batchCount, batchPages) = takeReleased(
      pinLimit: pinLimit, pageLimit: pageLimit)
    guard taken != 0 else {
      return PortRingDrainBatch(pins: 0, pages: 0, remaining: needsDrain)
    }
    var next = taken
    var considered = 0
    var pagesDrained = 0
    while next != 0, considered < batchCount {
      let at = next - 1
      next = unsafe slots[at].nextReleased.load(ordering: .relaxed)
      let count = unsafe slots[at].pages
      pagesDrained += count
      unsafe mapping.unmap(address: address(slots[at].block), length: count * pageSize)
      considered += 1
    }
    precondition(pagesDrained == batchPages, "a detached released-pin prefix changed geometry")
    mapping.settle()
    next = taken
    var drained = 0
    while next != 0, drained < batchCount {
      let at = next - 1
      next = unsafe slots[at].nextReleased.load(ordering: .relaxed)
      let first = unsafe slots[at].firstPage
      let count = unsafe slots[at].pages
      let block = unsafe slots[at].block
      for page in 0..<count { leave(block + page) }
      if let object = unsafe slots[at].object {
        _ = memory.objects.unpin(object, pageRange: first..<first + count)
      }
      unsafe giveBlock(block, order: Int(slots[at].order))
      unsafe slots[at].object = nil
      unsafe slots[at].pages = 0
      unsafe slots[at].nextReleased.store(0, ordering: .relaxed)
      let use = unsafe slots[at].state.load(ordering: .relaxed) >> 2
      unsafe slots[at].state.store((use &+ 1) << 2, ordering: .releasing)
      unsafe slots[at].nextFree = index.pointee.freeSlot
      unsafe index.pointee.freeSlot = at
      unsafe index.pointee.live -= 1
      drained += 1
    }
    precondition(drained == batchCount, "a detached released-pin prefix changed length")
    return PortRingDrainBatch(
      pins: drained, pages: pagesDrained, remaining: needsDrain)
  }

  /// Take every range released since the last drain out of the window, wait
  /// until no processor reaches one, then unpin their pages; answers how
  /// many pins that was. Memory worker only. An object whose destruction
  /// waited for its pin can be destroyed after this
  /// (`MemoryComposition.reclaimRetiredBindings`).
  /// `drain(memory:pinLimit:pageLimit:)` with pages bounded only by the
  /// pins themselves. The pin-only form is for workers whose budget is a
  /// count of port destructions rather than translation work.
  // Invariant: as the pin-and-page form with an unlimited page budget.
  @discardableResult
  public func drain(memory: borrowing MemoryComposition, limit: Int) -> PortRingDrainBatch {
    drain(memory: memory, pinLimit: limit, pageLimit: .max)
  }

  /// Take every range released since the last drain out of the window, wait
  /// until no processor reaches one, then unpin their pages; answers how
  /// many pins that was. Memory worker only. An object whose destruction
  /// waited for its pin can be destroyed after this
  /// (`MemoryComposition.reclaimRetiredBindings`).
  // Invariant: as `drain(memory:pinLimit:pageLimit:)` with unlimited budgets.
  @discardableResult
  public func drain(memory: borrowing MemoryComposition) -> Int {
    drain(memory: memory, pinLimit: .max, pageLimit: .max).pins
  }
}
