/// One outstanding asynchronous worker operation in fixed owner memory
/// (decision NET-174). `poll` returns true once the operation completed —
/// the worker drops it then. Completion posting is inside the closure: the
/// port ring types stay at the submission seam. The type stands outside the
/// worker class so the fixed table below can hold it without naming the
/// class; the worker's public `Operation` name aliases this exact layout.
public struct WorkerOperation {
  public var poll: (UInt64) -> Bool
  /// Endpoint koid the operation belongs to — close cancellation keys off
  /// it. nil for worker-internal operations.
  public var endpoint: UInt64?
  /// Completion target, when the operation serves a syscall — §2.4
  /// Port.cancel(port, key) cancellation keys off these.
  public var port: UInt64?, key: UInt64?
  /// Invoked once when the endpoint object closes mid-flight: posts the
  /// Cancelled completion §2.4 mandates. nil for uncancellable work.
  public var cancel: (() -> Void)?
  public init(
    endpoint: UInt64? = nil, port: UInt64? = nil, key: UInt64? = nil,
    cancel: (() -> Void)? = nil, poll: @escaping (UInt64) -> Bool
  ) {
    self.poll = poll
    self.endpoint = endpoint
    self.port = port
    self.key = key
    self.cancel = cancel
  }
}

/// Fixed first-in-first-out storage of one worker's outstanding operations
/// (decision NET-174). A live operation occupies one inline record in
/// submission order; polling once per pass and endpoint cancellation are
/// compaction walks over exactly the live records, so their cost is the
/// outstanding work itself rather than any unrelated geometry. A full
/// table refuses the append; the hosted owner moves the operations into
/// storage twice the size at that admission boundary, exactly the ring
/// table's growth rule of decision NET-079, and a kernel composition sizes
/// the storage once so no pass ever allocates.
///
/// Copies of this value name the same storage. Every operation is
/// serialized by the worker that owns the table. The poll and cancel
/// closures run inside the walk, so they must not append to or cancel from
/// the same table: the worker's serialization already keeps submission on
/// the syscall seam outside the pass.
///
/// Storage layout: `capacity` stride-aligned inline `WorkerOperation`
/// records in the object bytes, and two header words in the words —
/// word 0 capacity, word 1 live count. Live records occupy slots 0..<count
/// compactly; a drop moves every later survivor down one slot, preserving
/// exact submission order.
struct OperationTable {
  private let objects: UnsafeMutableRawBufferPointer
  private let words: UnsafeMutableBufferPointer<UInt64>

  private static let header = 2

  private static var objectStride: Int {
    let stride = MemoryLayout<WorkerOperation>.stride
    let alignment = MemoryLayout<WorkerOperation>.alignment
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
      UInt(UInt(bitPattern: objectBase)) % UInt(MemoryLayout<WorkerOperation>.alignment) == 0
    else { return nil }
    self.objects = objects
    self.words = words
    words[0] = UInt64(capacity)
    words[1] = 0
  }

  init?(attaching objects: UnsafeMutableRawBufferPointer, words: UnsafeMutableBufferPointer<UInt64>) {
    guard words.count >= Self.header, words[0] >= 1, words[0] <= UInt64(Int.max),
      words[1] <= words[0]
    else { return nil }
    let capacity = Int(words[0])
    guard let objectBytes = Self.objectBytes(capacity: capacity), objects.count >= objectBytes,
      let objectBase = objects.baseAddress,
      UInt(UInt(bitPattern: objectBase)) % UInt(MemoryLayout<WorkerOperation>.alignment) == 0
    else { return nil }
    self.objects = objects
    self.words = words
  }

  var capacity: Int { Int(words[0]) }
  var count: Int { Int(words[1]) }
  var isEmpty: Bool { count == 0 }

  private func object(_ slot: Int) -> UnsafeMutablePointer<WorkerOperation> {
    precondition(slot >= 0 && slot < capacity)
    return objects.baseAddress.unsafelyUnwrapped.advanced(by: slot * Self.objectStride)
      .assumingMemoryBound(to: WorkerOperation.self)
  }

  /// Append `operation` after every live operation, or false with the
  /// caller retaining it when every fixed slot is occupied.
  @discardableResult
  func append(_ operation: WorkerOperation) -> Bool {
    guard count < capacity else { return false }
    object(count).initialize(to: operation)
    words[1] += 1
    return true
  }

  /// Poll every live operation once in submission order at `now`, dropping
  /// the completed. `dirty` hears each operation's endpoint before its
  /// poll, exactly the pass's readiness-invalidation order.
  func service(at now: UInt64, dirty: (UInt64) -> Void) {
    var write = 0
    var index = 0
    let total = count
    while index < total {
      let operation = object(index).move()
      index += 1
      if let endpoint = operation.endpoint { dirty(endpoint) }
      if !operation.poll(now) {
        object(write).initialize(to: operation)
        write += 1
      }
    }
    words[1] = UInt64(write)
  }

  /// Complete every operation `match` selects, in submission order: the
  /// operation's cancel closure runs exactly once and the survivors keep
  /// their order. The result is how many operations were cancelled.
  @discardableResult
  func cancel(where match: (WorkerOperation) -> Bool) -> Int {
    var write = 0
    var index = 0
    var cancelled = 0
    let total = count
    while index < total {
      let operation = object(index).move()
      index += 1
      if match(operation) {
        cancelled += 1
        operation.cancel?()
      } else {
        object(write).initialize(to: operation)
        write += 1
      }
    }
    words[1] = UInt64(write)
    return cancelled
  }

  /// Move every live operation, in submission order, into empty storage
  /// `into` of at least the live count. False leaves both tables unchanged
  /// when the destination is smaller than the live count or not empty.
  @discardableResult
  func moveContents(into other: OperationTable) -> Bool {
    guard other.isEmpty, other.capacity >= count else { return false }
    var write = 0
    var index = 0
    let total = count
    while index < total {
      let operation = object(index).move()
      index += 1
      other.object(write).initialize(to: operation)
      write += 1
    }
    other.words[1] = UInt64(write)
    words[1] = 0
    return true
  }

  /// Move every live operation out, leaving the storage empty before its
  /// memory is released.
  func removeAll() {
    while count != 0 {
      words[1] -= 1
      _ = object(count).move()
    }
  }
}
