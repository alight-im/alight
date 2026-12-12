/// Fixed first-in-first-out storage of driver-bound egress frames
/// (decision NET-173). Each queued publication occupies one inline
/// NetEgress slot. The frame bytes and pinned payload references remain the
/// transport or caller memory NetEgress already names; what cannot grow
/// here is the queue metadata behind kernel composition. A full queue is
/// honest transmit backpressure.
///
/// Copies of this value name the same storage. Every operation is
/// serialized by the worker that owns the queue.
struct NetEgressQueue {
  private let objects: UnsafeMutableRawBufferPointer
  private let words: UnsafeMutableBufferPointer<UInt64>

  private static let header = 3

  private static var objectStride: Int {
    let stride = MemoryLayout<NetEgress>.stride
    let alignment = MemoryLayout<NetEgress>.alignment
    return (stride + alignment - 1) / alignment * alignment
  }

  static func objectBytes(capacity: Int) -> Int? {
    guard capacity > 0, capacity <= Int.max / objectStride else { return nil }
    return capacity * objectStride
  }

  static func storageWords(capacity: Int) -> Int? {
    capacity > 0 ? header : nil
  }

  init?(
    formatting objects: UnsafeMutableRawBufferPointer,
    words: UnsafeMutableBufferPointer<UInt64>, capacity: Int
  ) {
    guard let objectBytes = Self.objectBytes(capacity: capacity),
      let wordCount = Self.storageWords(capacity: capacity),
      objects.count >= objectBytes, words.count >= wordCount,
      let objectBase = objects.baseAddress,
      UInt(UInt(bitPattern: objectBase)) % UInt(MemoryLayout<NetEgress>.alignment) == 0
    else { return nil }
    self.objects = objects
    self.words = words
    words[0] = UInt64(capacity)
    words[1] = 0
    words[2] = 0
  }

  init?(attaching objects: UnsafeMutableRawBufferPointer, words: UnsafeMutableBufferPointer<UInt64>) {
    guard words.count >= Self.header, words[0] >= 1, words[0] <= UInt64(Int.max),
      words[1] < words[0], words[2] <= words[0]
    else { return nil }
    let capacity = Int(words[0])
    guard let objectBytes = Self.objectBytes(capacity: capacity), objects.count >= objectBytes,
      let objectBase = objects.baseAddress,
      UInt(UInt(bitPattern: objectBase)) % UInt(MemoryLayout<NetEgress>.alignment) == 0
    else { return nil }
    self.objects = objects
    self.words = words
  }

  var capacity: Int { Int(words[0]) }
  private var head: Int { Int(words[1]) }
  var count: Int { Int(words[2]) }
  var isEmpty: Bool { count == 0 }

  private func object(_ slot: Int) -> UnsafeMutablePointer<NetEgress> {
    precondition(slot >= 0 && slot < capacity)
    return objects.baseAddress.unsafelyUnwrapped.advanced(by: slot * Self.objectStride)
      .assumingMemoryBound(to: NetEgress.self)
  }

  /// Append `egress`, or false with the caller retaining it when every
  /// fixed slot is occupied.
  @discardableResult
  func enqueue(_ egress: NetEgress) -> Bool {
    guard count < capacity else { return false }
    let slot = (head + count) % capacity
    object(slot).initialize(to: egress)
    words[2] += 1
    return true
  }

  /// Remove the oldest publication, moving it out. Nil when empty.
  func dequeue() -> NetEgress? {
    guard count != 0 else { return nil }
    let slot = head
    words[1] = UInt64((slot + 1) % capacity)
    words[2] -= 1
    return object(slot).move()
  }

  /// Move every queued publication out, leaving the storage empty before
  /// its memory is released.
  func removeAll() {
    while dequeue() != nil {}
  }
}
