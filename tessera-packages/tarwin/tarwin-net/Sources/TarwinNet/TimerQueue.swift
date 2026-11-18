/// Deadline registry for the network runtime (COMPOSITION.md §4): one queue
/// per serialized interface generation feeding connection, listener and
/// neighbor deadlines into the pump loop. Binary min-heap with lazy
/// cancellation — entries are re-armed or disarmed by identity and stale
/// heap copies are discarded on inspection, so the structure never searches
/// for removals. The owner supplies ids; nothing here knows what they mean.

public struct TimerQueue: Equatable, Sendable {
  private struct Entry: Equatable, Sendable {
    var deadline: UInt64, serial: UInt64, id: UInt64
  }
  /// Min-heap ordered by (deadline, serial): equal deadlines fire in arming
  /// order, keeping expiry deterministic.
  private var heap: [Entry] = []
  /// Live armings: id -> the deadline it currently means. A heap entry is
  /// valid only while the map agrees with it exactly.
  private var live: [UInt64: UInt64] = [:]
  private var serial: UInt64 = 0

  public init() {}
  public var count: Int { live.count }

  /// Arm or re-arm. Re-arming never touches the heap copy of the previous
  /// deadline — it becomes garbage collected lazily.
  public mutating func arm(_ id: UInt64, at deadline: UInt64) {
    serial &+= 1
    live[id] = deadline
    heap.append(Entry(deadline: deadline, serial: serial, id: id))
    siftUp(heap.count - 1)
  }

  public mutating func disarm(_ id: UInt64) {
    live[id] = nil
  }

  private func valid(_ e: Entry) -> Bool { live[e.id] == e.deadline }

  private mutating func discardStaleHead() {
    while let head = heap.first, !valid(head) {
      popHead()
    }
  }

  /// The earliest live deadline, or nil when nothing is armed.
  public mutating func nextDeadline() -> UInt64? {
    discardStaleHead()
    return heap.first?.deadline
  }

  /// Every id due at `now`, in deadline order, disarmed as returned.
  public mutating func expire(now: UInt64) -> [UInt64] {
    var out: [UInt64] = []
    while true {
      discardStaleHead()
      guard let head = heap.first, head.deadline <= now else { break }
      popHead()
      if valid(head) {
        live[head.id] = nil
        out.append(head.id)
      }
    }
    return out
  }

  private static func before(_ a: Entry, _ b: Entry) -> Bool {
    a.deadline != b.deadline ? a.deadline < b.deadline : a.serial < b.serial
  }

  private mutating func popHead() {
    let last = heap.removeLast()
    guard !heap.isEmpty else { return }
    heap[0] = last
    siftDown(0)
  }

  private mutating func siftUp(_ start: Int) {
    var i = start
    while i > 0 {
      let parent = (i - 1) / 2
      guard TimerQueue.before(heap[i], heap[parent]) else { return }
      heap.swapAt(i, parent)
      i = parent
    }
  }

  private mutating func siftDown(_ start: Int) {
    var i = start
    while true {
      var smallest = i
      for child in [2 * i + 1, 2 * i + 2] where child < heap.count {
        if TimerQueue.before(heap[child], heap[smallest]) { smallest = child }
      }
      guard smallest != i else { return }
      heap.swapAt(i, smallest)
      i = smallest
    }
  }
}
