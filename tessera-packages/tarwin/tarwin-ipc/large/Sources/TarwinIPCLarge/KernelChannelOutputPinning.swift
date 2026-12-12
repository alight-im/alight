import TarwinChannelCalls
import TarwinCallKernel
import TarwinMemoryKernel
import TarwinMM

/// How the kernel's tables are changed for one channel-output pin window,
/// by the architecture of the composing kernel.
///
/// - `map`: when it returns true, the frame-sized page at the window address
///   is readable and writable, never executable, over the frame at the
///   physical address. False when a table cannot be had; nothing changed
///   then.
/// - `unmap`: when it returns, an access by the calling processor to the
///   range faults. Other processors may keep old translations until
///   `settle`.
/// - `settle`: when it returns, every earlier `unmap` is in effect on every
///   processor. Channel-output unpinning runs before the frames are
///   unpinned, so it may wait for those processors.
///
/// The context word and callbacks are supplied together and kept valid by
/// the composition for the life of every primitive that can invoke them.
@safe
public struct LargeChannelOutputWindowMapping {
  public typealias Map = @convention(c) (UnsafeRawPointer?, UInt, UInt64) -> Bool
  public typealias Unmap = @convention(c) (UnsafeRawPointer?, UInt, UInt) -> Void
  public typealias Settle = @convention(c) (UnsafeRawPointer?) -> Void

  private let context: UnsafeRawPointer?
  private let mapOperation: Map
  private let unmapOperation: Unmap
  private let settleOperation: Settle

  // Invariant: the caller's promise in the type documentation, taken once.
  public init(context: UnsafeRawPointer? = nil, map: Map, unmap: Unmap, settle: Settle) {
    unsafe self.context = context
    unsafe mapOperation = map
    unsafe unmapOperation = unmap
    unsafe settleOperation = settle
  }

  // Invariant: as the initializer; the address and physical address are
  // numbers passed to the composition's primitive, never dereferenced here.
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

/// The serialized memory-owner view a channel-output pin needs: the memory
/// composition and the calling process's user address map, together for the
/// whole operation. Returning to the caller between lookup and pin would
/// let an unmap or backing mutation cross the pair, so implementors enter
/// the memory composition's serialization around the whole body rather than
/// around each individual lookup.
public protocol LargeChannelOutputMemory {
  /// Run `body` with the serialized memory composition and the calling
  /// process's live user address space. Nil means the memory-owner
  /// serialization cannot be entered in this context; the body did not run.
  func withOutputMemory<R>(
    _ body: (borrowing MemoryComposition, borrowing UserAddressSpace) -> R
  ) -> R?

  /// Whether the exact user byte span may be read or written under the
  /// architecture's logical allocation-tag discipline. Mapped input copies
  /// have no architecture fault primitive to apply that discipline for them,
  /// and output pinning publishes kernel aliases whose writes do not go
  /// through the user translation's ordinary access path; the memory owner
  /// therefore answers the complete-span question before the first byte is
  /// read or any frame is pinned. An implementation whose memory composition
  /// has no logical allocation tags answers true explicitly; no permissive
  /// default exists for a boundary that merely has not implemented the
  /// discipline.
  func userCopyTagsValid(pointer: UInt64, length: Int, write: Bool) -> Bool
}

/// The production memory-owner boundary of one system-call activation.
/// `KernelMemoryContext` proves that the calling process was created over a
/// live address space of the pinned memory space; `withOutputMemory` then
/// enters the same reentrant memory serialization used by large-message
/// capture. Reentrance matters: a composition may already hold the memory
/// mutex around a nonblocking channel invocation, and this boundary must
/// use that ownership rather than deadlock or skip it.
@safe
public struct KernelLargeChannelOutputMemory<M: MemoryCallMachine>: LargeChannelOutputMemory {
  private let context: KernelMemoryContext<M>
  private let memorySpace: UnsafePointer<KernelMemorySpace<M.MemoryLock>>

  /// `space` is the pinned memory space of the kernel `calls` belongs to.
  /// Nil when the calling process was not created over a live address space
  /// of that space.
  // Invariant: the initializer's promise above is the same promise
  // `KernelMemoryContext` takes once here.
  @_semantics("tarwin.context.any")
  public init?(
    calls: KernelCallContext<M>, space: UnsafePointer<KernelMemorySpace<M.MemoryLock>>
  ) {
    guard let context = unsafe KernelMemoryContext(calls: calls, space: space) else { return nil }
    self.context = context
    unsafe self.memorySpace = space
  }

  // Invariant: `memorySpace` is pinned for the kernel's life. The memory
  // mutex makes both the composition and the address-space map exclusive for
  // the body; when already held by this thread, `serialized` re-enters it
  // without weakening the outer ordering.
  @_semantics("tarwin.context.sleepable")
  public func withOutputMemory<R>(
    _ body: (borrowing MemoryComposition, borrowing UserAddressSpace) -> R
  ) -> R? {
    let memorySpace = unsafe self.memorySpace
    let context = self.context
    return unsafe memorySpace.pointee.serialized({
      context.withCallerSpace { addressSpace in
        body(unsafe memorySpace.pointee.memory, addressSpace)
      }
    })
  }

  /// Validate the complete logical allocation-tag span of a read or write
  /// of this context's process. The method deliberately serializes through
  /// the same memory space as mapping lookup. A caller invokes it inside
  /// `withOutputMemory`; `serialized` is reentrant, so validation and backing
  /// resolution remain inside the one outer memory-owner serialization rather
  /// than becoming two observations that an unmap or page mutation can cross.
  // Invariant: `pointer` is the tagged user pointer as supplied by the wire,
  // not a canonicalized address. Length is nonnegative because the caller
  // derives it from buffer counts. A process without a live slot cannot pass:
  // its copy context has no valid complete user span.
  @_semantics("tarwin.context.sleepable")
  public func userCopyTagsValid(pointer: UInt64, length: Int, write: Bool) -> Bool {
    let memorySpace = unsafe self.memorySpace
    let context = self.context
    guard unsafe context.calls.machine.userMemoryTaggingActive(for: context.calls.process)
    else { return true }
    guard let initialMap = unsafe context.calls.process.pointee.initialMap,
      let slot = unsafe memorySpace.pointee.slot(ofAddressSpace: initialMap)
    else { return false }
    return unsafe memorySpace.pointee.userCopyTagsValid(
      slot: slot, pointer: pointer, length: length, write: write)
  }
}

/// One frame pinned by `LargeChannelOutputPinning`. The composition pins
/// this storage beside the primitive; nothing outside the primitive reads
/// the fields. `object` is optional because the record must have an empty
/// initial value before any pin owns it.
@safe
public struct LargeChannelOutputPinFrame {
  fileprivate var active = false
  fileprivate var window: UInt = 0
  fileprivate var position = 0
  fileprivate var object: MemoryObjectHandle? = nil
  fileprivate var page = 0
  fileprivate var frameNumber: UInt64 = 0
  fileprivate var mapped = false

  @_semantics("tarwin.context.any")
  public init() {}
}

/// Fixed pin-record storage divided into the same independently leased
/// calling-context slots as a `ChannelOutputSpace`.
///
/// The space initializes every record once when the kernel composition is
/// built. Later activation factories only borrow one slot's already-empty
/// slice: reinitializing records there would erase the evidence of a live
/// pin and make reversal impossible. The output-window lease is the
/// exclusion discipline for a slot, so a composition must borrow records
/// for exactly the slot whose window lease it holds. Distinct slots are
/// disjoint and can pin concurrently.
@safe
public struct LargeChannelOutputPinningSpace: ~Copyable, @unchecked Sendable {
  /// Independently leased record slices in this storage.
  public let slots: Int
  /// Pin records in each slot. A canonical composition uses the sum of the
  /// payload and name worst-case frame counts of its `ChannelOutputGeometry`.
  public let framesPerSlot: Int
  private let frames: UnsafeMutableBufferPointer<LargeChannelOutputPinFrame>

  /// `frames` is uninitialized fixed storage pinned for the kernel image's
  /// life. Its count must be exactly `slots * framesPerSlot`. Every element
  /// is initialized empty here; the caller never initializes or reuses the
  /// storage through another path.
  // Invariant: the storage promise above, taken once. The initialization
  // walk is exactly the caller-declared count.
  @_semantics("tarwin.context.any")
  public init?(
    frames: UnsafeMutableBufferPointer<LargeChannelOutputPinFrame>,
    slots: Int, framesPerSlot: Int
  ) {
    let (total, overflow) = slots.multipliedReportingOverflow(by: framesPerSlot)
    guard slots > 0, framesPerSlot > 0, !overflow, total == frames.count
    else { return nil }
    self.slots = slots
    self.framesPerSlot = framesPerSlot
    unsafe self.frames = frames
    for index in frames.indices {
      unsafe frames.initializeElement(at: index, to: LargeChannelOutputPinFrame())
    }
  }

  /// Make record storage exactly matching a channel-output window
  /// directory's geometry: the same slot count, and in each slot the sum of
  /// the payload and name worst-case frame counts. This is the production
  /// shape; the explicit-count initializer remains for compositions with a
  /// deliberately narrower admission policy encoded in their geometry.
  // Invariant: as for the explicit-count initializer. The geometry's own
  // construction already proved this sum representable.
  @_semantics("tarwin.context.any")
  public init?(
    frames: UnsafeMutableBufferPointer<LargeChannelOutputPinFrame>,
    geometry: ChannelOutputGeometry
  ) {
    unsafe self.init(
      frames: frames, slots: geometry.slots,
      framesPerSlot: geometry.byteFramesPerSlot + geometry.nameFramesPerSlot)
  }

  /// The initialized record slice of one output slot, or nil outside the
  /// slot table. Constructing a primitive over the slice changes nothing;
  /// the caller may use it only inside the corresponding output-window
  /// lease. This division provides disjoint storage, not the exclusion
  /// discipline itself.
  // Invariant: arithmetic is exact because the initializer proved the
  // multiplication and equality; slices never overlap for distinct slots.
  @_semantics("tarwin.context.any")
  public func records(slot: Int) -> UnsafeMutableBufferPointer<LargeChannelOutputPinFrame>? {
    guard slot >= 0, slot < slots else { return nil }
    let first = slot * framesPerSlot
    return unsafe UnsafeMutableBufferPointer(
      rebasing: frames[first..<(first + framesPerSlot)])
  }

  /// Make an activation primitive over this slot's fixed records. The
  /// returned value borrows, never initializes, the storage, so it may be
  /// constructed before the matching `ChannelOutputSpace` lease is taken;
  /// if that lease is refused the unused value is simply discarded. A
  /// correct composition never lets a pinning call escape the lease.
  // Invariant: as for `records(slot:)`; `mapping` and the memory boundary
  // carry the primitive's own pinned-storage promises.
  @_semantics("tarwin.context.any")
  public func pinning<Memory: LargeChannelOutputMemory>(
    slot: Int, memory: Memory, frameBytes: UInt64, frameBase: UInt64,
    mapping: LargeChannelOutputWindowMapping
  ) -> LargeChannelOutputPinning<Memory>? {
    guard let records = unsafe records(slot: slot) else { return nil }
    return unsafe LargeChannelOutputPinning(
      memory: memory, frameBytes: frameBytes, frameBase: frameBase,
      frames: records, mapping: mapping)
  }
}


/// The memory-manager `ChannelOutputPinning` primitive (Tarwin §10.3,
/// §16.1; decision EX-258). One value belongs to one calling context and
/// operates only inside the serialized memory-owner boundary it is given.
///
/// A pin validates that every frame the user span touches is present in a
/// writable user mapping, resolves and pins the backing object page through
/// the memory composition — populating demand-zero pages and resolving
/// copy-on-write into private writable ownership — publishes the resident
/// frame at the next frame of the supplied kernel window, and writes the
/// physical frame number in span order. Frames are pinned one object page
/// at a time, so reversal needs no memory-manager reverse lookup, no
/// allocation and no state outside the fixed record storage.
///
/// A refusal is atomic: every frame already published for the span is
/// unmapped, translations are settled, and every backing-page pin is
/// reversed before nil is returned. An unpin first removes and settles the
/// window translations and only then releases backing pins, so no processor
/// can reach a frame after memory management may reuse it.
@safe
public struct LargeChannelOutputPinning<Memory: LargeChannelOutputMemory>: ChannelOutputPinning {
  public let frameBytes: UInt64
  private let memory: Memory
  private let frameBase: UInt64
  private let mapping: LargeChannelOutputWindowMapping
  private let frames: UnsafeMutableBufferPointer<LargeChannelOutputPinFrame>

  /// `frames` is initialized fixed storage, every record empty, that the
  /// caller keeps pinned for the life of every copy of this value. Its count
  /// bounds the frames of all simultaneous span pins of this calling
  /// context; the canonical output geometry supplies one count covering both
  /// payload and name worst cases. `frameBase` is the physical address of
  /// frame zero of the memory composition's frame memory. Nil when the frame
  /// size is not a nonzero power of two representable as an `Int`, or no
  /// frame record storage exists. `LargeChannelOutputPinningSpace` is the
  /// production owner that performs the one-time initialization; direct
  /// construction is for compositions with equivalent fixed storage.
  // Invariant: the storage promise above, taken once. Every record position
  // used later is inside `frames.count`; emptiness is the caller's
  // composition invariant because reinitialization would erase a live pin.
  @_semantics("tarwin.context.any")
  public init?(
    memory: Memory, frameBytes: UInt64, frameBase: UInt64,
    frames: UnsafeMutableBufferPointer<LargeChannelOutputPinFrame>,
    mapping: LargeChannelOutputWindowMapping
  ) {
    guard frameBytes != 0, frameBytes & (frameBytes - 1) == 0,
      frameBytes <= UInt64(Int.max), frameBase % frameBytes == 0, frames.count > 0
    else { return nil }
    let frameBytesInt = Int(frameBytes)
    let recordBytes = frames.count.multipliedReportingOverflow(by: frameBytesInt)
    guard !recordBytes.overflow else { return nil }
    self.memory = memory
    self.frameBytes = frameBytes
    self.frameBase = frameBase
    unsafe self.frames = frames
    self.mapping = mapping
  }

  // Invariant: `frames` is the initializer's pinned storage. The scan is
  // bounded by its fixed count.
  private func freeFrameRecord() -> Int? {
    for index in unsafe frames.indices {
      let active = unsafe frames[index].active
      if !active { return index }
    }
    return nil
  }

  // Invariant: as for `freeFrameRecord`; window and position are values this
  // file wrote while the pin was active.
  private func frameRecord(window: UInt, position: Int) -> Int? {
    for index in unsafe frames.indices {
      let active = unsafe frames[index].active
      let recordWindow = unsafe frames[index].window
      let recordPosition = unsafe frames[index].position
      if active && recordWindow == window && recordPosition == position { return index }
    }
    return nil
  }

  // Invariant: `at` names a record made active by this pin ownership.
  private func clearFrameRecord(_ at: Int) {
    unsafe frames[at].active = false
    unsafe frames[at].window = 0
    unsafe frames[at].position = 0
    unsafe frames[at].object = nil
    unsafe frames[at].page = 0
    unsafe frames[at].frameNumber = 0
    unsafe frames[at].mapped = false
  }

  /// Physical address one resident backing frame is published with, or nil
  /// when it cannot be represented exactly. File-cache leases already carry
  /// a physical address; ordinary object frames are positions in the frame
  /// memory whose base the composition supplied.
  // Invariant: purely computational; multiplication and addition are
  // checked before use.
  private func physicalAddress(of location: TranslationFrameLocation) -> UInt64? {
    switch location {
    case .lease(let physical):
      return physical
    case .frame(let position):
      guard position >= 0 else { return nil }
      let (offset, overflow) = UInt64(position).multipliedReportingOverflow(by: frameBytes)
      guard !overflow, offset <= UInt64.max - frameBase else { return nil }
      return frameBase + offset
    }
  }

  /// The object page behind the part of one user frame that belongs to the
  /// span. User mappings are frame-granular, so checking the first and last
  /// touched byte is exact for the whole touched part. They must be the
  /// same writable backing object page: a span fragment that crosses object
  /// pages inside one machine frame cannot be represented as one pinned
  /// frame.
  // Invariant: both lookups run inside the memory-owner serialization the
  // public pin operation established; `frameBytes` equaled the object-space
  // page size before this helper was called.
  private func writableBacking(
    of frameStart: UInt64, in span: Range<UInt64>,
    addressSpace: borrowing UserAddressSpace, objects: borrowing MemoryObjectSpace
  ) -> (object: MemoryObjectHandle, page: Int)? {
    let frameBytes = self.frameBytes
    guard frameStart <= UInt64.max - frameBytes else { return nil }
    let frameEnd = frameStart + frameBytes
    let firstAddress = max(frameStart, span.lowerBound)
    guard firstAddress < span.upperBound, firstAddress < frameEnd else { return nil }
    let lastAddress = min(frameEnd, span.upperBound) - 1
    guard let first = addressSpace.lookup(firstAddress, write: true, execute: false),
      let last = addressSpace.lookup(lastAddress, write: true, execute: false),
      first.object == last.object
    else { return nil }
    let pageBytes = UInt64(objects.pageSize)
    guard pageBytes != 0 else { return nil }
    let firstPage = first.objectOffset / pageBytes
    let lastPage = last.objectOffset / pageBytes
    guard firstPage == lastPage, firstPage <= UInt64(Int.max) else { return nil }
    return (first.object, Int(firstPage))
  }

  /// Reverse `count` active frame records of one window in reverse pin
  /// order. Mappings are removed as one contiguous prefix and settled before
  /// the first backing unpin. Records whose `mapped` bit is false were
  /// pinned but never published, so they are absent from that prefix but
  /// still reversed here.
  // Invariant: the positions are exactly those this file activated for the
  // pin being reversed. Missing or malformed ownership is an internal
  // invariant failure, not a user refusal path.
  private mutating func reversePin(
    window: UInt, count: Int, memory: borrowing MemoryComposition
  ) {
    var published = 0
    for position in 0..<count {
      guard let at = frameRecord(window: window, position: position),
        unsafe frames[at].mapped
      else { break }
      published += 1
    }
    if published != 0 {
      mapping.unmap(address: window, length: published * Int(frameBytes))
      mapping.settle()
    }
    guard count != 0 else { return }
    for position in stride(from: count - 1, through: 0, by: -1) {
      guard let at = frameRecord(window: window, position: position) else {
        preconditionFailure("channel-output pin reversal lost a frame record")
      }
      if let object = unsafe frames[at].object {
        let page = unsafe frames[at].page
        _ = memory.objects.unpin(object, pageRange: page..<page + 1)
      }
      clearFrameRecord(at)
    }
  }

  /// The serialized half of `pinWritable`. The result is nil only before
  /// any state escapes the operation: partial pins and publications are
  /// reversed inside it.
  // Invariant: `window` and `frameNumbers` are the caller's contract-sized
  // slices. Record positions activated below are inside the fixed backing
  // storage; user-frame arithmetic is exact because the frame size is a
  // power of two and the span was already range-validated by the boundary.
  private mutating func pinWritableSerialized(
    span: Range<UInt64>,
    window: UnsafeMutableRawBufferPointer,
    frameNumbers: UnsafeMutableBufferPointer<UInt64>,
    memory: borrowing MemoryComposition,
    addressSpace: borrowing UserAddressSpace
  ) -> Int? {
    guard !span.isEmpty, memory.objects.pageSize == Int(frameBytes),
      let windowBase = window.baseAddress
    else { return nil }
    let firstFrame = span.lowerBound / frameBytes
    let lastFrame = (span.upperBound - 1) / frameBytes
    guard lastFrame >= firstFrame, let count = Int(exactly: lastFrame - firstFrame + 1),
      count <= frameNumbers.count, count <= window.count / Int(frameBytes)
    else { return nil }
    let windowAddress = UInt(bitPattern: windowBase)
    guard windowAddress % UInt(frameBytes) == 0 else { return nil }
    var active = 0
    var failed = false

    for position in 0..<count {
      let frameStart = (firstFrame + UInt64(position)) * frameBytes
      guard
        let backing = writableBacking(
          of: frameStart, in: span, addressSpace: addressSpace, objects: memory.objects),
        let record = freeFrameRecord()
      else {
        failed = true
        break
      }
      let pageRange = backing.page..<(backing.page + 1)
      guard memory.pinObject(backing.object, pageRange: pageRange) else {
        failed = true
        break
      }

      unsafe frames[record].active = true
      unsafe frames[record].window = windowAddress
      unsafe frames[record].position = position
      unsafe frames[record].object = backing.object
      unsafe frames[record].page = backing.page
      unsafe frames[record].frameNumber = 0
      unsafe frames[record].mapped = false
      active += 1

      guard
        let translation = memory.objects.translationFrame(backing.object, page: backing.page),
        let physical = physicalAddress(of: translation.location),
        physical % frameBytes == 0
      else {
        failed = true
        break
      }
      let frameNumber = physical / frameBytes
      unsafe frames[record].frameNumber = frameNumber
      guard windowAddress <= UInt.max - UInt(position) * UInt(frameBytes),
        mapping.map(
          address: windowAddress + UInt(position) * UInt(frameBytes), physical: physical)
      else {
        failed = true
        break
      }
      unsafe frames[record].mapped = true
      unsafe frameNumbers[position] = frameNumber
    }

    guard !failed, active == count else {
      reversePin(window: windowAddress, count: active, memory: memory)
      return nil
    }
    return count
  }

  // Invariant: the memory boundary supplies composition and address space
  // together; when serialization cannot be entered no frame was pinned or
  // published, so nil is exact.
  @_semantics("tarwin.context.sleepable")
  public mutating func pinWritable(
    span: Range<UInt64>,
    window: UnsafeMutableRawBufferPointer,
    frameNumbers: UnsafeMutableBufferPointer<UInt64>
  ) -> Int? {
    let memory = self.memory
    let answer: Int?? = memory.withOutputMemory { composition, addressSpace in
      let length = span.count
      guard memory.userCopyTagsValid(pointer: span.lowerBound, length: length, write: true)
      else { return nil }
      // Logical allocation tags validate the wire pointer but are not part
      // of the architectural virtual address whose mapping is pinned. Keep
      // the byte count of the wire span and canonicalize only its base, the
      // same split the memory manager's copy path uses before machine access.
      let accessLower = UInt64(HeapTags.untag(UInt(span.lowerBound)))
      let (accessUpper, overflow) = accessLower.addingReportingOverflow(UInt64(length))
      guard !overflow else { return nil }
      let accessSpan = accessLower..<accessUpper
      return unsafe pinWritableSerialized(
        span: accessSpan, window: window, frameNumbers: frameNumbers,
        memory: composition, addressSpace: addressSpace)
    }
    guard let answer else { return nil }
    return answer
  }

  // Invariant: `frameNumbers` is the exact prefix returned by one
  // successful pin of `window`, as the protocol requires. Every lookup is
  // validated before the window is torn down; reversal then follows the
  // same translation-before-backing order as a failed pin.
  private mutating func unpinWritableSerialized(
    window: UnsafeMutableRawBufferPointer,
    frameNumbers: UnsafeBufferPointer<UInt64>,
    memory: borrowing MemoryComposition
  ) {
    guard let base = window.baseAddress else {
      precondition(frameNumbers.count == 0, "an empty channel-output pin has no window")
      return
    }
    let windowAddress = UInt(bitPattern: base)
    let count = frameNumbers.count
    guard count != 0 else { return }
    precondition(count <= window.count / Int(frameBytes), "channel-output unpin exceeds its window")
    for position in 0..<count {
      guard let at = frameRecord(window: windowAddress, position: position),
        unsafe frames[at].mapped,
        unsafe frames[at].frameNumber == frameNumbers[position]
      else {
        preconditionFailure("channel-output unpin does not match its pin")
      }
    }
    mapping.unmap(address: windowAddress, length: count * Int(frameBytes))
    mapping.settle()
    for position in stride(from: count - 1, through: 0, by: -1) {
      guard let at = frameRecord(window: windowAddress, position: position) else {
        preconditionFailure("channel-output unpin reversal lost a frame record")
      }
      if let object = unsafe frames[at].object {
        let page = unsafe frames[at].page
        _ = memory.objects.unpin(object, pageRange: page..<page + 1)
      }
      clearFrameRecord(at)
    }
  }

  // Invariant: reversal cannot be refused user-visibly once a pin exists.
  // Failure to enter the memory owner is kernel integrity failure because
  // the translations and frame pins would otherwise remain owned forever.
  @_semantics("tarwin.context.sleepable")
  public mutating func unpinWritable(
    window: UnsafeMutableRawBufferPointer,
    frameNumbers: UnsafeBufferPointer<UInt64>
  ) {
    let memory = self.memory
    let answer: Void? = memory.withOutputMemory { composition, _ in
      unsafe unpinWritableSerialized(window: window, frameNumbers: frameNumbers, memory: composition)
    }
    guard case .some = answer else {
      preconditionFailure("channel-output unpin cannot enter memory ownership")
    }
  }
}

/// Make the production channel-output pinning primitive of one system-call
/// activation for one output slot. `slot` must be exactly the slot whose
/// `ChannelOutputSpace` lease supplies the windows the activation will use:
/// the window lease and this record slice are separate fixed stores whose
/// matching indexes are the composition's exclusion discipline. Nil when
/// the calling process has no live memory-manager address space, the slot
/// is outside the pinned record table, or the primitive geometry is
/// invalid.
// Invariant: `space` is the pinned memory space of the kernel `calls`
// belongs to; `pinSpace` is pinned beside it. The mapping callbacks and
// frame-memory base carry the primitive's architecture promises.
@_semantics("tarwin.context.any")
public func kernelLargeChannelOutputPinning<M: MemoryCallMachine>(
  calls: KernelCallContext<M>, space: UnsafePointer<KernelMemorySpace<M.MemoryLock>>,
  pinSpace: borrowing LargeChannelOutputPinningSpace, slot: Int,
  frameBytes: UInt64, frameBase: UInt64,
  mapping: LargeChannelOutputWindowMapping
) -> LargeChannelOutputPinning<KernelLargeChannelOutputMemory<M>>? {
  guard let memory = unsafe KernelLargeChannelOutputMemory(calls: calls, space: space) else {
    return nil
  }
  return pinSpace.pinning(
    slot: slot, memory: memory, frameBytes: frameBytes, frameBase: frameBase,
    mapping: mapping)
}
