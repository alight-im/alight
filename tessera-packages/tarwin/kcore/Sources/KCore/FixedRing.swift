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

  // Invariant: `head` stays below `storage.count` (it only advances modulo the
  // count) and `count` never exceeds it, so every index formed here, reduced
  // modulo `storage.count`, is inside `storage`; slots in the live range were
  // written by `push`. An empty buffer is never indexed: `push` fails when
  // `count == storage.count` and the others return when `count` is zero.
  @_semantics("tarwin.context.any")
  public mutating func push(_ element: Element) -> Bool {
    guard unsafe count < storage.count else { return false }
    unsafe storage[(head + count) % storage.count] = element
    count += 1
    return true
  }

  // Invariant: `head` stays below `storage.count` (it only advances modulo the
  // count) and `count` never exceeds it, so every index formed here, reduced
  // modulo `storage.count`, is inside `storage`; slots in the live range were
  // written by `push`. An empty buffer is never indexed: `push` fails when
  // `count == storage.count` and the others return when `count` is zero.
  @_semantics("tarwin.context.any")
  public mutating func popFirst() -> Element? {
    guard count != 0 else { return nil }
    let value = unsafe storage[head]
    head = unsafe (head + 1) % storage.count
    count -= 1
    return value
  }

  // Invariant: `head` stays below `storage.count` (it only advances modulo the
  // count) and `count` never exceeds it, so every index formed here, reduced
  // modulo `storage.count`, is inside `storage`; slots in the live range were
  // written by `push`. An empty buffer is never indexed: `push` fails when
  // `count == storage.count` and the others return when `count` is zero.
  @_semantics("tarwin.context.any")
  public func peekFirst() -> Element? {
    unsafe count == 0 ? nil : storage[head]
  }
}
