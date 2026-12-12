/// A fixed-capacity FIFO over initialized caller-owned storage. The storage
/// must remain pinned and exclusively owned while the ring exists.
@safe
public struct FixedRing<Element: BitwiseCopyable>: ~Copyable {
  private let storage: UnsafeMutableBufferPointer<Element>
  private var head = 0
  public private(set) var count = 0
  // Invariant: Reads only a buffer's count, never the memory behind it.
  @_semantics("tarwin.context.any")
  public var capacity: Int { unsafe storage.count }
  @_semantics("tarwin.context.any")
  public var isEmpty: Bool { count == 0 }
  // Invariant: Reads only a buffer's count, never the memory behind it.
  @_semantics("tarwin.context.any")
  public var isFull: Bool { unsafe count == storage.count }

  // Invariant: The caller of this `@unsafe` initializer vouches that `storage`
  // is pinned for the ring's lifetime and used by nothing else. Nothing is read
  // here.
  @_semantics("tarwin.context.any")
  @unsafe public init(storage: UnsafeMutableBufferPointer<Element>) {
    unsafe self.storage = unsafe storage
  }

  // Invariant: for nonempty storage `head` stays below `storage.count` (it
  // only advances modulo the count) and `count` never exceeds it, so every
  // index formed here, reduced modulo `storage.count`, is inside `storage`;
  // slots in the live range were written by `push` or `pushBatch`. An empty
  // buffer is never indexed: `push` fails when `count == storage.count` and
  // the others return when `count` is zero.
  @_semantics("tarwin.context.any")
  public mutating func push(_ element: Element) -> Bool {
    guard unsafe count < storage.count else { return false }
    unsafe storage[(head + count) % storage.count] = element
    count += 1
    return true
  }

  // Invariant: for nonempty storage `head` stays below `storage.count` (it
  // only advances modulo the count) and `count` never exceeds it, so every
  // index formed here, reduced modulo `storage.count`, is inside `storage`;
  // slots in the live range were written by `push` or `pushBatch`. An empty
  // buffer is never indexed: `push` fails when `count == storage.count` and
  // the others return when `count` is zero.
  @_semantics("tarwin.context.any")
  public mutating func popFirst() -> Element? {
    guard count != 0 else { return nil }
    let value = unsafe storage[head]
    head = unsafe (head + 1) % storage.count
    count -= 1
    return value
  }

  // Invariant: for nonempty storage `head` stays below `storage.count` (it
  // only advances modulo the count) and `count` never exceeds it, so every
  // index formed here, reduced modulo `storage.count`, is inside `storage`;
  // slots in the live range were written by `push` or `pushBatch`. An empty
  // buffer is never indexed: `push` fails when `count == storage.count` and
  // the others return when `count` is zero.
  @_semantics("tarwin.context.any")
  public func peekFirst() -> Element? {
    unsafe count == 0 ? nil : storage[head]
  }

  /// Append as much of `elements` as currently fits, returning the prefix
  /// length accepted. A short result is exact backpressure, not a partially
  /// ordered batch: accepted elements are contiguous FIFO entries behind the
  /// previous tail and elements after the returned prefix are not in the ring.
  /// Because the ring is local serialized state there is no separate cursor
  /// publication; the copies and count update are one mutation under the
  /// caller's serialization.
  ///
  /// The input is read only during this call. It must not overlap the ring's
  /// element storage; overlapping input would make copy order part of the
  /// caller's memory-layout proof rather than a FIFO operation.
  // Invariant: `count <= capacity`; modulo produces a tail slot inside
  // storage whenever a nonzero prefix exists. Input indices below the
  // returned count are inside the input buffer, whose count bounded the copy.
  @discardableResult
  @_semantics("tarwin.context.any")
  public mutating func pushBatch(_ elements: UnsafeBufferPointer<Element>) -> Int {
    let count = Swift.min(capacity - self.count, elements.count)
    if count != 0 {
      // At most one wrap: the accepted prefix is bounded by both capacity
      // and currently free slots. Splitting it avoids a modulo division for
      // every element on device-ring sized transfers.
      let firstSlot = (head + self.count) % capacity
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
      self.count += count
    }
    return count
  }

  /// Copy the oldest elements into as much of `output` as they fill, returning
  /// the prefix length removed. Consumption is FIFO and exact even when the
  /// answer is short. Bytes beyond the returned prefix are not written, so a
  /// caller can distinguish backpressure or an empty ring from data without
  /// pre-clearing its buffer.
  ///
  /// The output is written only during this call and must be initialized
  /// storage disjoint from the ring's slots.
  // Invariant: `count` live entries start at `head`; copying at most `count`
  // of them therefore crosses the end of storage at most once. Output indices
  // below the returned count are inside the output buffer, whose count bounded
  // the copy.
  @discardableResult
  @_semantics("tarwin.context.any")
  public mutating func popBatch(into output: UnsafeMutableBufferPointer<Element>) -> Int {
    let count = Swift.min(self.count, output.count)
    if count != 0 {
      let firstCount = Swift.min(count, capacity - head)
      var offset = 0
      while offset < firstCount {
        unsafe output[offset] = storage[head + offset]
        offset += 1
      }
      let wrappedCount = count - firstCount
      offset = 0
      while offset < wrappedCount {
        unsafe output[firstCount + offset] = storage[offset]
        offset += 1
      }
      head = (head + count) % capacity
      self.count -= count
    }
    return count
  }
}
