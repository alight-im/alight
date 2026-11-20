public enum WaitResult: Equatable {
  case denied
  case ready
  case queued
  case full
  case duplicate
}
public struct FenceWait: Equatable {
  public let key: UInt64
  public let target: UInt64
  public let priority: UInt32

  public init(key: UInt64, target: UInt64, priority: UInt32) {
    self.key = key
    self.target = target
    self.priority = priority
  }
}

/// Caller-owned open-addressed index storage for a fence waiter heap. The
/// buffer is initialized entirely with `FenceWaitIndex()` before the timeline
/// is published and is never shared with another timeline. Its count is a
/// power of two at least twice the waiter capacity, keeping probes below load
/// one half even when every waiter slot is occupied.
public struct FenceWaitIndex: Equatable {
  public var key: UInt64
  public var heap: UInt32
  public var priorityHeap: UInt32
  public var state: UInt8

  public init() {
    key = 0
    heap = 0
    priorityHeap = 0
    state = 0
  }
}

private let fenceIndexEmpty: UInt8 = 0
private let fenceIndexOccupied: UInt8 = 1

// Serialized by the fence lock. Callbacks publish/enqueue only; they must
// not block or re-enter the same fence. Rights come from a resolved handle.
//
// Waiters form a minimum heap keyed by timeline value and a maximum heap keyed
// by QoS, with a fixed-provisioned open-addressed index from ticket to both
// heap positions. Insertion, exact cancellation, removal of the earliest waiter
// and donation calculation are logarithmic or constant in live waiters rather
// than scans of unrelated waiters. Index deletion uses backward-shift removal,
// preserving probe chains without tombstones, rebuilding or allocation.
public struct GpuTimeline: ~Copyable {
  public internal(set) var value: UInt64 = 0
  public internal(set) var count: Int = 0
  private let waiters: UnsafeMutableBufferPointer<FenceWait>
  private let priorities: UnsafeMutableBufferPointer<UInt64>
  private let index: UnsafeMutableBufferPointer<FenceWaitIndex>
  private var priorityCount: Int = 0

  private var mask: UInt64 { UInt64(index.count - 1) }

  public func inheritedPriority() -> UInt32 {
    guard priorityCount != 0 else { return 0 }
    return priorityOf(priorities[0])
  }

  private func priorityOf(_ key: UInt64) -> UInt32 {
    guard let position = findIndex(key) else { return 0 }
    let heap = Int(index[position].heap)
    guard heap < count, waiters[heap].key == key else { return 0 }
    return waiters[heap].priority
  }

  private func home(_ key: UInt64) -> Int {
    var mixed = key &* 0x9e37_79b9_7f4a_7c15
    mixed ^= mixed >> 32
    return Int(mixed & mask)
  }

  private func findIndex(_ key: UInt64) -> Int? {
    var position = home(key)
    for _ in 0..<index.count {
      let entry = index[position]
      if entry.state == fenceIndexEmpty { return nil }
      if entry.state == fenceIndexOccupied && entry.key == key { return position }
      position = (position + 1) & (index.count - 1)
    }
    return nil
  }

  private mutating func insertIndex(_ key: UInt64, heap: Int, priorityHeap: Int) -> Bool {
    var position = home(key)
    for _ in 0..<index.count {
      if index[position].state == fenceIndexEmpty {
        index[position].key = key
        index[position].heap = UInt32(heap)
        index[position].priorityHeap = UInt32(priorityHeap)
        index[position].state = fenceIndexOccupied
        return true
      }
      if index[position].key == key { return false }
      position = (position + 1) & (index.count - 1)
    }
    return false
  }

  private func inCyclicRange(_ value: Int, start: Int, end: Int) -> Bool {
    if start <= end { return value >= start && value <= end }
    return value >= start || value <= end
  }

  /// Linear-probing backward-shift deletion. Every following occupied entry
  /// whose probe path crosses the hole is moved into it; entries whose home
  /// lies after the hole within the cluster stay in place. This keeps every
  /// remaining key reachable without tombstones or a rebuilding allocation.
  private mutating func removeIndex(_ key: UInt64) -> Bool {
    guard var hole = findIndex(key) else { return false }
    index[hole] = FenceWaitIndex()
    var probe = (hole + 1) & (index.count - 1)
    while index[probe].state == fenceIndexOccupied {
      let entry = index[probe]
      let homePosition = home(entry.key)
      let start = (hole + 1) & (index.count - 1)
      if !inCyclicRange(homePosition, start: start, end: probe) {
        index[hole] = entry
        index[probe] = FenceWaitIndex()
        hole = probe
      }
      probe = (probe + 1) & (index.count - 1)
    }
    return true
  }

  private func updateIndex(_ key: UInt64, heap: Int) {
    guard let position = findIndex(key) else { return }
    index[position].heap = UInt32(heap)
  }

  private func updatePriorityIndex(_ key: UInt64, heap: Int) {
    guard let position = findIndex(key) else { return }
    index[position].priorityHeap = UInt32(heap)
  }

  private func precedes(_ a: FenceWait, _ b: FenceWait) -> Bool {
    if a.target != b.target { return a.target < b.target }
    return a.key < b.key
  }

  private mutating func swapWaiters(_ a: Int, _ b: Int) {
    if a == b { return }
    let first = waiters[a]
    waiters[a] = waiters[b]
    waiters[b] = first
    updateIndex(waiters[a].key, heap: a)
    updateIndex(waiters[b].key, heap: b)
  }

  private mutating func siftUp(_ start: Int) {
    var child = start
    while child > 0 {
      let parent = (child - 1) / 2
      if !precedes(waiters[child], waiters[parent]) { break }
      swapWaiters(child, parent)
      child = parent
    }
  }

  private mutating func siftDown(_ start: Int) {
    var parent = start
    while true {
      let left = parent * 2 + 1
      let right = left + 1
      var least = parent
      if left < count && precedes(waiters[left], waiters[least]) { least = left }
      if right < count && precedes(waiters[right], waiters[least]) { least = right }
      if least == parent { return }
      swapWaiters(parent, least)
      parent = least
    }
  }

  private func priorityPrecedes(_ a: UInt64, _ b: UInt64) -> Bool {
    let ap = priorityOf(a)
    let bp = priorityOf(b)
    if ap != bp { return ap > bp }
    return a < b
  }

  private mutating func swapPriorities(_ a: Int, _ b: Int) {
    if a == b { return }
    let first = priorities[a]
    priorities[a] = priorities[b]
    priorities[b] = first
    updatePriorityIndex(priorities[a], heap: a)
    updatePriorityIndex(priorities[b], heap: b)
  }

  private mutating func siftPriorityUp(_ start: Int) {
    var child = start
    while child > 0 {
      let parent = (child - 1) / 2
      if !priorityPrecedes(priorities[child], priorities[parent]) { break }
      swapPriorities(child, parent)
      child = parent
    }
  }

  private mutating func siftPriorityDown(_ start: Int) {
    var parent = start
    while true {
      let left = parent * 2 + 1
      let right = left + 1
      var greatest = parent
      if left < priorityCount && priorityPrecedes(priorities[left], priorities[greatest]) { greatest = left }
      if right < priorityCount && priorityPrecedes(priorities[right], priorities[greatest]) { greatest = right }
      if greatest == parent { return }
      swapPriorities(parent, greatest)
      parent = greatest
    }
  }

  private mutating func removePriorityAt(_ position: Int) {
    let last = priorityCount - 1
    if position != last {
      priorities[position] = priorities[last]
      updatePriorityIndex(priorities[position], heap: position)
    }
    priorities[last] = 0
    priorityCount = last
    if position < priorityCount {
      if position > 0 && priorityPrecedes(priorities[position], priorities[(position - 1) / 2]) {
        siftPriorityUp(position)
      } else {
        siftPriorityDown(position)
      }
    }
  }

  private mutating func removeAt(_ position: Int) -> FenceWait {
    let removed = waiters[position]
    var priorityPosition = position
    if let indexPosition = findIndex(removed.key) {
      priorityPosition = Int(index[indexPosition].priorityHeap)
    }
    if priorityPosition < priorityCount { removePriorityAt(priorityPosition) }
    let last = count - 1
    if position != last {
      waiters[position] = waiters[last]
      updateIndex(waiters[position].key, heap: position)
    }
    waiters[last] = FenceWait(key: 0, target: 0, priority: 0)
    count = last
    _ = removeIndex(removed.key)
    if position < count {
      if position > 0 && precedes(waiters[position], waiters[(position - 1) / 2]) {
        siftUp(position)
      } else {
        siftDown(position)
      }
    }
    return removed
  }

  public mutating func waitFor(_ canWait: Bool, _ w: FenceWait, _ inherit: (UInt32) -> Void)
    -> WaitResult
  {
    if !canWait { return .denied }
    if w.target <= value { return .ready }
    if findIndex(w.key) != nil { return .duplicate }
    if count >= waiters.count { return .full }
    guard insertIndex(w.key, heap: count, priorityHeap: priorityCount) else { return .full }
    waiters[count] = w
    priorities[priorityCount] = w.key
    count += 1
    priorityCount += 1
    siftUp(count - 1)
    siftPriorityUp(priorityCount - 1)
    inherit(inheritedPriority())
    return .queued
  }

  public mutating func cancel(_ key: UInt64, _ inherit: (UInt32) -> Void) -> Bool {
    guard let position = findIndex(key) else { return false }
    let heap = Int(index[position].heap)
    guard heap < count, waiters[heap].key == key else { return false }
    _ = removeAt(heap)
    inherit(inheritedPriority())
    return true
  }

  public mutating func advance(
    _ canSignal: Bool, _ target: UInt64, _ publishRelease: (UInt64) -> Void,
    _ wake: (UInt64) -> Void, _ inherit: (UInt32) -> Void
  ) -> Bool {
    if !canSignal || target < value { return false }
    if target == value { return true }
    publishRelease(target)
    value = target
    while count != 0 && waiters[0].target <= target {
      let waiter = removeAt(0)
      wake(waiter.key)
    }
    inherit(inheritedPriority())
    return true
  }

  mutating func drain(_ wake: (UInt64) -> Void) {
    while count != 0 {
      let waiter = removeAt(0)
      wake(waiter.key)
    }
  }

  /// Exclusive, initialized storage must outlive the fence, including the
  /// final interrupt and wake. Signalling never allocates or copies a buffer.
  /// Returns nil when the index is not empty power-of-two storage of at least
  /// twice the waiter capacity; composition must fail object creation rather
  /// than silently falling back to a linear wait queue.
  public init?(
    storage: UnsafeMutableBufferPointer<FenceWait>,
    priorities priorityHeap: UnsafeMutableBufferPointer<UInt64>,
    index waiterIndex: UnsafeMutableBufferPointer<FenceWaitIndex>,
    initialValue: UInt64 = 0
  ) {
    guard !storage.isEmpty, priorityHeap.count == storage.count,
      waiterIndex.count >= storage.count * 2,
      waiterIndex.count & (waiterIndex.count - 1) == 0,
      storage.count <= Int(UInt32.max)
    else { return nil }
    for i in 0..<waiterIndex.count {
      guard waiterIndex[i].state == fenceIndexEmpty else { return nil }
    }
    value = initialValue
    waiters = storage
    priorities = priorityHeap
    index = waiterIndex
  }
}
