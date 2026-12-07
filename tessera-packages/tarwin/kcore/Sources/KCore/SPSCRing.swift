/// Shared control cursors for one single-producer/single-consumer ring.
/// The producer cursor is written only by the producer endpoint and read by
/// the consumer; the consumer cursor is written only by the consumer endpoint
/// and read by the producer. Both are monotonically increasing positions,
/// deliberately wrapping as unsigned machine words. Equality, subtraction and
/// the fixed capacity are the protocol; there is no separate count word that
/// two endpoints would have to update atomically.
@safe
public struct KernelSPSCRingControl: @unchecked Sendable {
  public let producer: UnsafeMutablePointer<KernelAtomicUInt64>
  public let consumer: UnsafeMutablePointer<KernelAtomicUInt64>

  // Invariant: The caller of this `@unsafe` initializer vouches that both
  // cursors are initialized atomic words pinned for the ring's lifetime and
  // that no unrelated writer aliases them. Distinctness is checked here.
  @_semantics("tarwin.context.any")
  @unsafe public init?(
    producer: UnsafeMutablePointer<KernelAtomicUInt64>,
    consumer: UnsafeMutablePointer<KernelAtomicUInt64>
  ) {
    guard unsafe producer != consumer else { return nil }
    unsafe self.producer = producer
    unsafe self.consumer = consumer
  }
}

/// A fixed-capacity single-producer/single-consumer FIFO over pinned storage.
/// It is the kernel standard-library ring for interrupt, device, IPC and
/// trace lanes with exactly one writer role and one reader role. The element
/// type must be bitwise-copyable: slots carry no object ownership and no
/// destructor is run when a slot is overwritten or the ring is abandoned.
///
/// The type is a view, not the owner of the memory. A composition normally
/// constructs one view in the producer endpoint and one in the consumer
/// endpoint over the same control and slot storage. More than one producer,
/// more than one consumer, or reuse before both roles have stopped is outside
/// the contract. Ordering is exact: publication of an element is the release
/// store of the advanced producer cursor, acquisition of that cursor proves
/// the element to the consumer, and release/acquire of the consumer cursor
/// proves a slot may be reused.
@safe
public struct KernelSPSCRing<Element: BitwiseCopyable>: ~Copyable, @unchecked Sendable {
  /// Bytes of raw control storage required by `initializeControl`.
  public static var controlBytes: Int { 256 }
  /// Alignment required by `initializeControl`. The two cursor words are 128
  /// bytes apart so producer and consumer progress do not share the usual
  /// 64- or 128-byte cache-line granularities of Tarwin's targets.
  public static var controlAlignment: Int { 128 }
  private static var consumerCursorByte: Int { 128 }

  private let storage: UnsafeMutableBufferPointer<Element>
  private let control: KernelSPSCRingControl

  /// Initialize the two control cursors to zero in raw pinned storage.
  /// Control storage may be much larger than two machine words; the padding
  /// exists to keep the two cache lines independent. It must remain unaliased
  /// and pinned for every ring view's lifetime.
  // Invariant: The caller of this `@unsafe` function vouches that `storage`
  // is unaliased raw memory. Capacity and alignment are checked before either
  // atomic word is initialized, and only the two cursor words are written.
  @_semantics("tarwin.context.any")
  @unsafe public static func initializeControl(
    _ storage: UnsafeMutableRawBufferPointer
  ) -> KernelSPSCRingControl? {
    guard storage.count >= controlBytes, let base = storage.baseAddress,
      UInt(bitPattern: base) & UInt(controlAlignment - 1) == 0
    else { return nil }
    let producerRaw = unsafe base
    let consumerRaw = unsafe base.advanced(by: consumerCursorByte)
    let producer = unsafe UnsafeMutablePointer<KernelAtomicUInt64>(
      bitPattern: UInt(bitPattern: producerRaw))
    let consumer = unsafe UnsafeMutablePointer<KernelAtomicUInt64>(
      bitPattern: UInt(bitPattern: consumerRaw))
    guard let producer = unsafe producer, let consumer = unsafe consumer else { return nil }
    unsafe producer.initialize(to: KernelAtomicUInt64(0))
    unsafe consumer.initialize(to: KernelAtomicUInt64(0))
    return unsafe KernelSPSCRingControl(producer: producer, consumer: consumer)
  }

  /// Deinitialize control cursors made by `initializeControl`. Every ring
  /// view must have stopped first; deinitialization does not drain elements
  /// because bitwise-copyable slots have no destruction ownership.
  // Invariant: The caller of this `@unsafe` function vouches that `control`
  // came from `initializeControl` and no ring view still uses it.
  @_semantics("tarwin.context.any")
  @unsafe public static func deinitializeControl(_ control: KernelSPSCRingControl) {
    unsafe control.producer.deinitialize(count: 1)
    unsafe control.consumer.deinitialize(count: 1)
  }

  /// Form one endpoint view. `storage` must be initialized element storage,
  /// pinned and not elementwise aliased outside the ring protocol. The
  /// control cursors must belong to the same ring and must start or resume
  /// from positions satisfying `producer - consumer <= capacity` under
  /// wrapping subtraction.
  // Invariant: The caller of this `@unsafe` initializer vouches for the
  // pinned lifetime, single-producer/single-consumer role separation and
  // cursor invariant above. This initializer validates only nonempty local
  // shape; nothing is dereferenced.
  @_semantics("tarwin.context.any")
  @unsafe public init?(
    storage: UnsafeMutableBufferPointer<Element>, control: KernelSPSCRingControl
  ) {
    guard !storage.isEmpty else { return nil }
    unsafe self.storage = storage
    self.control = control
  }

  /// Fixed number of element slots.
  // Invariant: Reads only the buffer count, never the memory behind it.
  @_semantics("tarwin.context.any")
  public var capacity: Int { unsafe storage.count }

  /// Elements available to consume at the instant the cursors were read.
  /// The answer is a snapshot and may be stale as soon as the peer runs.
  // Invariant: Both cursor loads are atomic; unsigned subtraction is exact
  // under the ring invariant stated at initialization.
  @_semantics("tarwin.context.any")
  public borrowing func availableToConsume() -> Int {
    let producer = unsafe control.producer.pointee.loadAcquire()
    let consumer = unsafe control.consumer.pointee.loadRelaxed()
    return Int(producer &- consumer)
  }

  /// Slots available to produce at the instant the cursors were read. The
  /// answer is a snapshot and may be stale as soon as the peer runs.
  // Invariant: Both cursor loads are atomic; unsigned subtraction is exact
  // under the ring invariant stated at initialization.
  @_semantics("tarwin.context.any")
  public borrowing func availableToProduce() -> Int {
    let producer = unsafe control.producer.pointee.loadRelaxed()
    let consumer = unsafe control.consumer.pointee.loadAcquire()
    return capacity - Int(producer &- consumer)
  }

  // Invariant: `position` is reduced modulo `capacity`, a positive `Int`, so
  // the result is inside `storage`.
  @_semantics("tarwin.context.any")
  private func slotIndex(_ position: UInt64) -> Int {
    Int(position % UInt64(capacity))
  }

  /// Append one element unless every slot is full. Only the one producer may
  /// call this operation for a ring. Publication is the release store of the
  /// advanced cursor after the element itself has been written.
  // Invariant: The slot index is reduced modulo capacity; the element write
  // is ordered before the atomic release publication, and cursors are atomic.
  @discardableResult
  @_semantics("tarwin.context.any")
  public borrowing func produce(_ element: Element) -> Bool {
    let producer = unsafe control.producer.pointee.loadRelaxed()
    let consumer = unsafe control.consumer.pointee.loadAcquire()
    guard producer &- consumer < UInt64(capacity) else { return false }
    unsafe storage[slotIndex(producer)] = element
    unsafe control.producer.pointee.storeRelease(producer &+ 1)
    return true
  }

  /// Append as much of `elements` as currently fits, returning the prefix
  /// length published. Only the one producer may call this operation for a
  /// ring. A short result is exact backpressure, never a partially ordered
  /// publication: no element of the batch is visible to the consumer until
  /// every copied element of the prefix is covered by one release store of
  /// the advanced producer cursor. Batch publication therefore costs one
  /// cursor publication for the whole prefix rather than one per element.
  ///
  /// The input is read only during this call. It must not overlap the ring's
  /// element storage; overlapping input would make the copy order part of the
  /// caller's memory-layout proof rather than a FIFO transport operation.
  // Invariant: Every slot index is reduced modulo capacity. The consumer
  // cannot observe unwritten slots because the producer cursor remains at its
  // old value until after all prefix copies complete; input indices below the
  // returned count are inside the input buffer, whose count bounded `count`.
  @discardableResult
  @_semantics("tarwin.context.any")
  public borrowing func produceBatch(_ elements: UnsafeBufferPointer<Element>) -> Int {
    let producer = unsafe control.producer.pointee.loadRelaxed()
    let consumer = unsafe control.consumer.pointee.loadAcquire()
    let room = capacity - Int(producer &- consumer)
    let count = Swift.min(room, elements.count)
    if count != 0 {
      // At most one wrap: the copied prefix is bounded by both capacity and
      // currently free slots. Splitting it avoids a modulo division for every
      // element on device-ring sized transfers.
      let firstSlot = slotIndex(producer)
      let firstCount = Swift.min(count, capacity - firstSlot)
      var offset = 0
      while offset < firstCount {
        unsafe storage[firstSlot + offset] = elements[offset]
        offset += 1
      }
      let wrappedCount = count - firstCount
      offset = 0
      while offset < wrappedCount {
        unsafe storage[offset] = elements[firstCount + offset]
        offset += 1
      }
      unsafe control.producer.pointee.storeRelease(producer &+ UInt64(count))
    }
    return count
  }

  /// Remove the oldest published element, or nil when the ring is empty at
  /// the observed producer cursor. Only the one consumer may call this
  /// operation for a ring. The slot's bit pattern is copied out before the
  /// consumer cursor releases it for reuse.
  // Invariant: Acquire of the producer cursor pairs with the producer's
  // release publication before the slot is read; the slot read completes
  // before the release store that lets the producer reuse it.
  @_semantics("tarwin.context.any")
  public borrowing func consume() -> Element? {
    let consumer = unsafe control.consumer.pointee.loadRelaxed()
    let producer = unsafe control.producer.pointee.loadAcquire()
    guard producer != consumer else { return nil }
    let value = unsafe storage[slotIndex(consumer)]
    unsafe control.consumer.pointee.storeRelease(consumer &+ 1)
    return value
  }

  /// Copy the oldest published elements into as much of `output` as they fill,
  /// returning the prefix length consumed. Only the one consumer may call this
  /// operation for a ring. Consumption is FIFO and exact even when the answer
  /// is short: every copied slot is read before one release store advances the
  /// consumer cursor, so no slot is offered for reuse before its value has
  /// left ring storage. Batch consumption costs one cursor release for the
  /// whole prefix rather than one per element.
  ///
  /// Bytes beyond the returned prefix are not written. The output is written
  /// only during this call and must be initialized storage disjoint from the
  /// ring's slots.
  // Invariant: Acquire of the producer cursor proves every slot below the
  // copied prefix was published. Output indices below the returned count are
  // inside the output buffer, whose count bounded `count`; all slot reads
  // finish before the atomic release that permits reuse.
  @discardableResult
  @_semantics("tarwin.context.any")
  public borrowing func consumeBatch(into output: UnsafeMutableBufferPointer<Element>) -> Int {
    let consumer = unsafe control.consumer.pointee.loadRelaxed()
    let producer = unsafe control.producer.pointee.loadAcquire()
    let available = Int(producer &- consumer)
    let count = Swift.min(available, output.count)
    if count != 0 {
      // The consumed prefix is bounded by the published population and is
      // therefore contiguous except for at most one wrap of the slot array.
      let firstSlot = slotIndex(consumer)
      let firstCount = Swift.min(count, capacity - firstSlot)
      var offset = 0
      while offset < firstCount {
        unsafe output[offset] = storage[firstSlot + offset]
        offset += 1
      }
      let wrappedCount = count - firstCount
      offset = 0
      while offset < wrappedCount {
        unsafe output[firstCount + offset] = storage[offset]
        offset += 1
      }
      unsafe control.consumer.pointee.storeRelease(consumer &+ UInt64(count))
    }
    return count
  }
}
