import Synchronization
import TarwinDevice
import TarwinDeviceKernel
import TarwinMM

/// One pin of the table. The composition pins the storage; nothing outside
/// this file reads a field.
@safe
public struct DmaPagePinSlot: ~Copyable {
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
  // The chunk of the pin's frame words: the frames themselves when
  // `direct`, else the chunks that hold them.
  fileprivate var root = -1
  fileprivate var direct = true
  fileprivate var nextFree = -1
  @_semantics("tarwin.context.any")
  public init() {}
}

/// The table's own words, pinned by the composition beside the slots.
@safe
public struct DmaPagePinIndex: ~Copyable {
  // The first released slot, plus one; zero when none is waiting.
  fileprivate let released = Atomic<Int>(0)
  // The memory worker's alone.
  fileprivate var freeSlot = -1
  fileprivate var freeChunk = -1
  fileprivate var live = 0
  fileprivate var chunksInUse = 0
  @_semantics("tarwin.context.any")
  public init() {}
}

/// The pages `DmaBuffer.create` maps for a device (Tarwin §19.4 rule 2: it
/// "pins a Memory object range"), pinned in Memory objects of the memory
/// manager.
///
/// `prepare` runs in the memory composition's serialization, from the
/// calling thread before the device call takes a lock
/// (`DeviceDmaHardware.prepare`). It brings every page of the span back from
/// the compressed pool, swap or its file, makes each the object's own (a
/// frame shared copy-on-write is copied first) and pins it, so the object
/// cannot decommit, shrink past, compress, swap, move or free it, and
/// destroying the object waits for the release. It then writes the physical
/// address of every page into frame words of its own.
///
/// `frame` and `release` run under the device lock, where the memory
/// manager's state may not be touched. `frame` reads the words `prepare`
/// wrote; `release` only marks the pin and pushes it on a lock-free list,
/// and `drain`, in the memory worker, unpins what was released. The device
/// side releases a pin only after the mapping's translations were detached
/// and invalidated and its writes drained (rule 3), so by the time a frame
/// can be reused no device reaches it.
///
/// A pin costs its pages; `frame`, `release` and a drained pin's
/// bookkeeping do not depend on how many pins are live or how large the
/// others are: `drain` visits released pins only.
@safe
public struct DmaPagePins: @unchecked Sendable {
  private let slots: UnsafeMutableBufferPointer<DmaPagePinSlot>
  private let index: UnsafeMutablePointer<DmaPagePinIndex>
  private let words: UnsafeMutablePointer<UInt64>
  private let chunkWords: Int
  private let chunkCount: Int
  private let frameBase: UInt64

  /// The errors a refused pin carries (LibTessera's codes): the span is not
  /// inside the object (`outOfRange`), the object's pages cannot be given to
  /// a device (`badState`), or no pin, frame word or page is free now
  /// (`exhausted`).
  public static var outOfRange: UInt32 { @_semantics("tarwin.context.any") get { 6 } }
  public static var badState: UInt32 { @_semantics("tarwin.context.any") get { 23 } }
  public static var exhausted: UInt32 { @_semantics("tarwin.context.any") get { 30 } }

  /// The pages one pin can hold with chunks of `chunkWords` words.
  public var largestPin: Int { chunkWords * chunkWords }

  /// `slots`, `index` and `frameWords` are uninitialized storage the caller
  /// keeps pinned while any copy of this value is used. At most
  /// `slots.count` pins are live at once. `frameWords` is cut into chunks of
  /// `chunkWords` words: a pin of up to `chunkWords` pages takes one chunk,
  /// a larger one a chunk more for every `chunkWords` pages, and none can
  /// hold more than `chunkWords` squared. `frameBase` is the physical
  /// address of frame zero of the frame memory the object space of every
  /// `MemoryComposition` given to `prepare` was made over. Nil when there
  /// are no slots or more than 2^32 - 1, when `chunkWords` is less than two
  /// or when `frameWords` holds no whole chunk.
  // Invariant: the storage is the caller's for the life of the value (the
  // initializer's contract); every position used is inside its counts.
  public init?(
    slots: UnsafeMutableBufferPointer<DmaPagePinSlot>,
    index: UnsafeMutablePointer<DmaPagePinIndex>,
    frameWords: UnsafeMutableBufferPointer<UInt64>, chunkWords: Int, frameBase: UInt64
  ) {
    guard let base = slots.baseAddress, slots.count > 0, slots.count < 1 << 32,
      chunkWords >= 2, chunkWords <= 1 << 30, let words = frameWords.baseAddress,
      frameWords.count >= chunkWords
    else { return nil }
    let chunks = frameWords.count / chunkWords
    unsafe index.initialize(to: DmaPagePinIndex())
    for at in 0..<slots.count {
      unsafe (base + at).initialize(to: DmaPagePinSlot())
      unsafe base[at].nextFree = at + 1 == slots.count ? -1 : at + 1
    }
    // A free chunk's first word is the next free chunk, plus one.
    for chunk in 0..<chunks {
      unsafe (words + chunk * chunkWords).initialize(
        to: chunk + 1 == chunks ? 0 : UInt64(chunk + 2))
    }
    unsafe index.pointee.freeSlot = 0
    unsafe index.pointee.freeChunk = 0
    unsafe self.slots = slots
    unsafe self.index = index
    unsafe self.words = words
    self.chunkWords = chunkWords
    self.chunkCount = chunks
    self.frameBase = frameBase
  }

  /// Pins live now, counting those released and not yet drained. Memory
  /// worker only.
  public var liveCount: Int { unsafe index.pointee.live }
  /// Chunks of frame words in use now. Memory worker only.
  public var chunksInUse: Int { unsafe index.pointee.chunksInUse }

  // Memory worker only.
  private func takeChunk() -> Int? {
    let chunk = unsafe index.pointee.freeChunk
    guard chunk >= 0 else { return nil }
    unsafe index.pointee.freeChunk = Int(words[chunk * chunkWords]) - 1
    unsafe index.pointee.chunksInUse += 1
    return chunk
  }

  private func giveChunk(_ chunk: Int) {
    unsafe words[chunk * chunkWords] = UInt64(index.pointee.freeChunk + 1)
    unsafe index.pointee.freeChunk = chunk
    unsafe index.pointee.chunksInUse -= 1
  }

  // Give back the chunks of a pin that holds `leaves` leaf chunks.
  private func giveChunks(root: Int, direct: Bool, leaves: Int) {
    guard root >= 0 else { return }
    if !direct {
      for leaf in 0..<leaves { unsafe giveChunk(Int(words[root * chunkWords + leaf])) }
    }
    giveChunk(root)
  }

  /// Pin the pages of `span` of the Memory object with this koid and
  /// answer the pin with the object's size. Memory worker only; it restores
  /// and commits pages through the composition's backing providers, so it
  /// may wait for them.
  ///
  /// Refused as `outOfRange`: a span that is empty, not whole pages of the
  /// memory manager or not inside the object. Refused as `badState`: an
  /// object that is not bound, is device or firmware memory, or whose pages
  /// may not be written (sealed, or a read-only view): the memory manager
  /// pins for a device that may write, whatever the span's access. Refused
  /// as `exhausted`: no free pin or frame words, a span of more pages than
  /// one pin holds, or pages that cannot be made resident now.
  // Invariant: `slots`, `index` and `words` are what the initializer was
  // promised. A slot and the chunks taken from the free lists are the
  // worker's alone until the token is returned; every word written is
  // inside a chunk taken for this pin.
  public func prepare(koid: UInt64, span: DmaSpan, memory: borrowing MemoryComposition)
    -> DmaPrepared
  {
    let pageBytes = UInt64(memory.objects.pageSize)
    guard let object = memory.object(forKoid: koid), let info = memory.objects.info(object),
      memory.objects.physicalUse(object) == nil, !memory.objects.isDeviceMemory(object)
    else { return DmaPrepared(refusal: Self.badState) }
    let size = UInt64(info.pages) * pageBytes
    guard span.bytes != 0, span.offset % pageBytes == 0, span.bytes % pageBytes == 0,
      span.offset < size, span.bytes <= size - span.offset
    else { return DmaPrepared(refusal: Self.outOfRange) }
    let first = Int(span.offset / pageBytes)
    let count = Int(span.bytes / pageBytes)
    guard memory.objects.permitsWriting(object, pageRange: first..<first + count) else {
      return DmaPrepared(refusal: Self.badState)
    }
    let at = unsafe index.pointee.freeSlot
    let direct = count <= chunkWords
    let leaves = direct ? 0 : (count + chunkWords - 1) / chunkWords
    guard at >= 0, leaves <= chunkWords,
      unsafe chunkCount - index.pointee.chunksInUse >= leaves + 1,
      memory.pinObject(object, pageRange: first..<first + count)
    else { return DmaPrepared(refusal: Self.exhausted) }

    // The chunk count was checked, so none of these is refused.
    let root = takeChunk()!
    var leaf = root
    for page in 0..<count {
      if !direct, page % chunkWords == 0 {
        leaf = takeChunk()!
        unsafe words[root * chunkWords + page / chunkWords] = UInt64(leaf)
      }
      var physical: UInt64? = nil
      switch memory.objects.translationFrame(object, page: first + page)?.location {
      case .frame(let position):
        let (offset, overflow) = UInt64(position).multipliedReportingOverflow(by: pageBytes)
        if !overflow, offset <= UInt64.max - frameBase { physical = frameBase + offset }
      case .lease(let leased): physical = leased
      case nil: break
      }
      guard let physical else {
        // A pinned page without a frame: the memory manager's state is not
        // what a pin promises. Nothing of it reaches a device.
        giveChunks(root: root, direct: direct, leaves: direct ? 0 : page / chunkWords + 1)
        _ = memory.objects.unpin(object, pageRange: first..<first + count)
        return DmaPrepared(refusal: 90)
      }
      unsafe words[leaf * chunkWords + page % chunkWords] = physical
    }

    unsafe index.pointee.freeSlot = slots[at].nextFree
    unsafe index.pointee.live += 1
    unsafe slots[at].nextFree = -1
    unsafe slots[at].object = object
    unsafe slots[at].firstPage = first
    unsafe slots[at].pages = count
    unsafe slots[at].root = root
    unsafe slots[at].direct = direct
    let use = unsafe slots[at].state.load(ordering: .relaxed) >> 2
    unsafe slots[at].state.store(use << 2 | 1, ordering: .releasing)
    return DmaPrepared(pin: (use & 0xffff_ffff) << 32 | UInt64(at + 1), bytes: size)
  }

  // The slot of a live pin's token, or nil.
  // Invariant: the position is checked against `slots.count`.
  @_semantics("tarwin.context.any")
  private func liveSlot(_ pin: UInt64) -> Int? {
    let at = Int(pin & 0xffff_ffff) - 1
    guard at >= 0, unsafe at < slots.count else { return nil }
    let state = unsafe slots[at].state.load(ordering: .acquiring)
    guard state & 3 == 1, (state >> 2) & 0xffff_ffff == pin >> 32 else { return nil }
    return at
  }

  /// The physical address of page `page` of a pin, counted from the start
  /// of its span; nil when the token names no live pin or the page is
  /// outside it. Any context, for the holder of the pin: it reads only what
  /// `prepare` wrote before it returned the token.
  // Invariant: a live pin's slot fields and chunks do not change until the
  // pin was released, which its holder has not done; the page is checked
  // against the pin's count, and each position is inside the pin's chunks.
  @_semantics("tarwin.context.any")
  public func frame(pin: UInt64, page: UInt64) -> UInt64? {
    guard let at = liveSlot(pin), unsafe page < UInt64(slots[at].pages) else { return nil }
    let page = Int(page)
    let root = unsafe slots[at].root
    if unsafe slots[at].direct { return unsafe words[root * chunkWords + page] }
    let leaf = unsafe Int(words[root * chunkWords + page / chunkWords])
    return unsafe words[leaf * chunkWords + page % chunkWords]
  }

  /// Give back a pin `prepare` returned: no device reaches its pages any
  /// more. Any context; it does not sleep, takes no lock and does not touch
  /// the memory manager. False, and nothing changed, for a token that is not
  /// a live pin's. The pages stay pinned until the memory worker's next
  /// `drain`.
  // Invariant: the position is checked against `slots.count`; the slot's
  // two atomics are the only fields touched outside the memory worker.
  @_semantics("tarwin.context.any")
  @discardableResult
  public func release(_ pin: UInt64) -> Bool {
    guard let at = liveSlot(pin) else { return false }
    let use = pin >> 32
    guard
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

  /// Unpin the pages of every pin released since the last drain and return
  /// how many pins that was. Memory worker only. An object whose destruction
  /// waited for its pins can be destroyed after this
  /// (`MemoryComposition.reclaimRetiredBindings`).
  // Invariant: a slot on the released list is in state 2 and was pinned by
  // `prepare` with the object, pages and chunks it still records; the list
  // is this call's alone once exchanged out.
  @discardableResult
  public func drain(memory: borrowing MemoryComposition) -> Int {
    var next = unsafe index.pointee.released.exchange(0, ordering: .acquiringAndReleasing)
    var drained = 0
    while next != 0 {
      let at = next - 1
      next = unsafe slots[at].nextReleased.load(ordering: .relaxed)
      let first = unsafe slots[at].firstPage
      let count = unsafe slots[at].pages
      if let object = unsafe slots[at].object {
        _ = memory.objects.unpin(object, pageRange: first..<first + count)
      }
      unsafe giveChunks(
        root: slots[at].root, direct: slots[at].direct,
        leaves: (count + chunkWords - 1) / chunkWords)
      unsafe slots[at].object = nil
      unsafe slots[at].root = -1
      unsafe slots[at].pages = 0
      unsafe slots[at].nextReleased.store(0, ordering: .relaxed)
      let use = unsafe slots[at].state.load(ordering: .relaxed) >> 2
      unsafe slots[at].state.store((use &+ 1) << 2, ordering: .releasing)
      unsafe slots[at].nextFree = index.pointee.freeSlot
      unsafe index.pointee.freeSlot = at
      unsafe index.pointee.live -= 1
      drained += 1
    }
    return drained
  }
}
