/// A fixed-capacity FIFO over initialized caller-owned storage. The storage
/// must remain pinned and exclusively owned while the ring exists.
public struct FixedRing<Element: BitwiseCopyable>: ~Copyable {
  private let storage: UnsafeMutableBufferPointer<Element>
  private var head = 0
  public private(set) var count = 0
  public var capacity: Int { storage.count }
  public var isEmpty: Bool { count == 0 }
  public var isFull: Bool { count == storage.count }

  @unsafe public init(storage: UnsafeMutableBufferPointer<Element>) {
    self.storage = storage
  }

  public mutating func push(_ element: Element) -> Bool {
    guard count < storage.count else { return false }
    storage[(head + count) % storage.count] = element
    count += 1
    return true
  }

  public mutating func popFirst() -> Element? {
    guard count != 0 else { return nil }
    let value = storage[head]
    head = (head + 1) % storage.count
    count -= 1
    return value
  }

  public func peekFirst() -> Element? {
    count == 0 ? nil : storage[head]
  }
}
