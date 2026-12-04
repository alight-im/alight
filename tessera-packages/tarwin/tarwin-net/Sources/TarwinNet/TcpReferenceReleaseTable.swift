/// The release reports zero-copy stream sources make when a connection no
/// longer needs them (decision NET-080). Nothing in this file allocates:
/// a report is one inline record in words the owner supplies, found by its
/// source through an open-addressed index and linked in reporting order so
/// draining walks only the reports made.

/// One source-release report. `delivered` is true when every byte was
/// acknowledged and false when the connection gave the bytes up.
struct TcpReferenceRelease: Equatable {
  let source: UInt64
  let delivered: Bool
}

/// Reports connections have made and the worker has not drained. A report
/// is named by its entry number plus one; zero names none. The source index
/// is at most half full and closed by backward-shift deletion. The queue is
/// doubly linked, so withdrawing one source retires its report without
/// scanning unrelated reports. A full table refuses; `move(into:)` carries
/// every report, name and queue position into larger storage. Copies of
/// this value name the same storage.
///
/// Storage layout, in 64-bit words:
///   0 live count, 1 capacity, 2 first free entry, 3 oldest report,
///   4 newest report, 5 index slot count, 6...7 unused,
///   then `capacity` records of five words:
///     0 previous report (the next free entry while free),
///     1 next report, 2 one while held, 3 source, 4 delivered,
///   then the source index (one word a slot, a report's name or zero).
struct TcpReferenceReleaseTable {
  private let words: UnsafeMutableBufferPointer<UInt64>

  private static let header = 8
  private static let recordWords = 5

  static var capacityLimit: Int { 1 << 24 }

  private static func slots(for capacity: Int) -> Int {
    let wanted = UInt64(max(capacity * 2, 4))
    return 1 << (64 - (wanted - 1).leadingZeroBitCount)
  }

  static func storageWords(capacity: Int) -> Int? {
    guard capacity >= 1, capacity <= capacityLimit else { return nil }
    return header + capacity * recordWords + slots(for: capacity)
  }

  init?(formatting storage: UnsafeMutableBufferPointer<UInt64>, capacity: Int) {
    guard let needed = Self.storageWords(capacity: capacity), storage.count >= needed
    else { return nil }
    words = storage
    for i in 0..<needed { words[i] = 0 }
    words[1] = UInt64(capacity)
    words[5] = UInt64(Self.slots(for: capacity))
    threadFree(from: 0)
  }

  init?(attaching storage: UnsafeMutableBufferPointer<UInt64>) {
    guard storage.count >= Self.header, storage[1] >= 1, storage[1] <= UInt64(Self.capacityLimit)
    else { return nil }
    let capacity = Int(storage[1])
    guard let needed = Self.storageWords(capacity: capacity), storage.count >= needed,
      storage[0] <= storage[1], storage[2] <= storage[1], storage[3] <= storage[1],
      storage[4] <= storage[1], storage[5] == UInt64(Self.slots(for: capacity))
    else { return nil }
    words = storage
  }

  private func threadFree(from first: Int) {
    for index in first..<capacity {
      let r = record(index + 1)
      words[r] = index + 1 < capacity ? UInt64(index + 2) : 0
      words[r + 1] = 0
      words[r + 2] = 0
    }
    words[2] = first < capacity ? UInt64(first + 1) : 0
  }

  var count: Int { Int(words[0]) }
  var capacity: Int { Int(words[1]) }
  private var slotCount: Int { Int(words[5]) }

  private func record(_ name: Int) -> Int { Self.header + (name - 1) * Self.recordWords }
  private func indexWord(_ slot: Int) -> Int { Self.header + capacity * Self.recordWords + slot }
  private func holds(_ name: Int) -> Bool {
    name >= 1 && name <= capacity && words[record(name) + 2] != 0
  }

  private func home(_ source: UInt64) -> Int {
    var x = source &+ 0x9e37_79b9_7f4a_7c15
    x = (x ^ (x >> 30)) &* 0xbf58_476d_1ce4_e5b9
    x = (x ^ (x >> 27)) &* 0x94d0_49bb_1331_11eb
    return Int((x ^ (x >> 31)) & UInt64(slotCount - 1))
  }
  private func home(ofName name: Int) -> Int { home(words[record(name) + 3]) }

  private func probe(_ source: UInt64) -> (slot: Int, name: Int) {
    var slot = home(source)
    while true {
      let name = Int(words[indexWord(slot)])
      if name == 0 { return (slot, 0) }
      if words[record(name) + 3] == source { return (slot, name) }
      slot = (slot + 1) & (slotCount - 1)
    }
  }

  private func closeGap(_ gap: Int) {
    var gap = gap
    var slot = (gap + 1) & (slotCount - 1)
    while true {
      let other = Int(words[indexWord(slot)])
      if other == 0 { break }
      let distance = (slot &- home(ofName: other)) & (slotCount - 1)
      if distance >= ((slot &- gap) & (slotCount - 1)) {
        words[indexWord(gap)] = UInt64(other)
        gap = slot
      }
      slot = (slot + 1) & (slotCount - 1)
    }
    words[indexWord(gap)] = 0
  }

  /// The report held for `source`; nil when none is.
  func number(of source: UInt64) -> Int? {
    guard count > 0 else { return nil }
    let name = probe(source).name
    return name == 0 ? nil : name
  }

  /// The oldest report; nil when the table is empty.
  var first: Int? {
    let name = Int(words[3])
    return holds(name) ? name : nil
  }

  /// The report made after `name`; nil when it is the newest.
  func next(after name: Int) -> Int? {
    guard holds(name), words[record(name) + 1] != 0 else { return nil }
    return Int(words[record(name) + 1])
  }

  /// The report `name` names; nil when it names none.
  func entry(_ name: Int) -> TcpReferenceRelease? {
    guard holds(name) else { return nil }
    let r = record(name)
    return TcpReferenceRelease(source: words[r + 3], delivered: words[r + 4] != 0)
  }

  /// Report `source`, oldest last. Nil, changing nothing, when full.
  @discardableResult
  func append(source: UInt64, delivered: Bool) -> Int? {
    precondition(number(of: source) == nil, "reference source reported twice")
    guard words[2] != 0 else { return nil }
    let name = Int(words[2])
    let r = record(name)
    words[2] = words[r]
    words[r] = 0
    words[r + 1] = 0
    words[r + 2] = 1
    words[r + 3] = source
    words[r + 4] = delivered ? 1 : 0
    words[0] += 1
    let found = probe(source)
    words[indexWord(found.slot)] = UInt64(name)
    let tail = Int(words[4])
    words[r] = UInt64(tail)
    if tail != 0 {
      words[record(tail) + 1] = UInt64(name)
    } else {
      words[3] = UInt64(name)
    }
    words[4] = UInt64(name)
    return name
  }

  /// Retire the report `name` names. Nil when it names none.
  func remove(_ name: Int) -> TcpReferenceRelease? {
    guard let entry = entry(name) else { return nil }
    let r = record(name)
    closeGap(probe(entry.source).slot)
    let previous = Int(words[r]), next = Int(words[r + 1])
    if previous != 0 {
      words[record(previous) + 1] = UInt64(next)
    } else {
      words[3] = UInt64(next)
    }
    if next != 0 {
      words[record(next)] = UInt64(previous)
    } else {
      words[4] = UInt64(previous)
    }
    words[r] = words[2]
    words[r + 1] = 0
    words[r + 2] = 0
    words[2] = UInt64(name)
    words[0] -= 1
    return entry
  }

  /// Move every report into empty `other`, keeping names and order. False,
  /// changing nothing, when it is not empty, is smaller or shares storage.
  func move(into other: TcpReferenceReleaseTable) -> Bool {
    guard other.count == 0, other.capacity >= capacity,
      other.words.baseAddress != words.baseAddress
    else { return false }
    for i in 0..<capacity * Self.recordWords {
      other.words[Self.header + i] = words[Self.header + i]
    }
    other.words[0] = words[0]
    other.words[3] = words[3]
    other.words[4] = words[4]
    other.threadFree(from: capacity)
    var free = other.words[2]
    var index = capacity
    while index > 0 {
      if words[record(index) + 2] == 0 {
        other.words[other.record(index)] = free
        free = UInt64(index)
      }
      index -= 1
    }
    other.words[2] = free
    for name in 1...capacity where words[record(name) + 2] != 0 {
      var slot = other.home(words[record(name) + 3])
      while other.words[other.indexWord(slot)] != 0 { slot = (slot + 1) & (other.slotCount - 1) }
      other.words[other.indexWord(slot)] = UInt64(name)
    }
    removeAll()
    return true
  }

  func removeAll() {
    threadFree(from: 0)
    for slot in 0..<slotCount { words[indexWord(slot)] = 0 }
    words[0] = 0
    words[3] = 0
    words[4] = 0
  }
}
