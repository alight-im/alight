import TarwinNetIPv6
/// The join rejections a listener could not send (decision NET-073).
/// Nothing in this file allocates: a rejection is one inline value, its
/// segment is written when the transmit path takes it, and the table holds
/// the rejections in words its owner supplies.

/// One rejection of an MP_JOIN (RFC 8684 section 3.6): the reset that
/// answers the peer's segment and when the listener gives up sending it.
struct TcpJoinReset {
  let path: TcpPath, sequence: UInt32, acknowledgment: UInt32, flags: UInt8, reason: UInt8,
    expires: UInt64

  /// Write the reset, with its MP_TCPRST option, at the writer's cursor;
  /// false, writing nothing, when the writer has too little room.
  func write(to writer: inout PacketWriter) -> Bool {
    var space = TcpOptionSpace()
    return space.compose { options in
      let wrote = writeMultipathOption(to: &options) {
        MpTcpRst(transient: false, reason: reason).write(to: &$0)
      }
      return wrote == .written ? options.count : 0
    } then: { options in
      options.count > 0
        && path.writeSegment(
          sequence: sequence, acknowledgment: acknowledgment, flags: flags, window: 0,
          options: options, payload: TcpPayload(), to: &writer)
    }
  }
}

/// The unsent join rejections of one listener. A segment finds the one of
/// its own tuple through an index keyed by the peer's address and port and
/// the local address it reached, and nothing reads the others: they are
/// chained by admission, which is the order in which they expire (all are
/// kept equally long) and the order in which they are offered again.
///
/// All state lives in words the owner supplies, sized by
/// `storageWords(capacity:)`. The index is open-addressed, at most half
/// full and closed by backward-shift deletion, and its hash is SipHash-1-3
/// under a key the owner draws, so a peer choosing source addresses and
/// ports cannot aim its segments at one probe run. A full table refuses a
/// rejection of a new tuple; the owner moves it into larger storage with
/// `move(into:)`, which keeps every name. Copies of this value name the
/// same storage.
///
/// A rejection is named by its entry's number plus one; zero names none.
///
/// Storage layout, in 64-bit words:
///   0 live count, 1 capacity, 2 oldest entry, 3 newest entry, 4 first free
///   entry, 5 index slot count, 6...7 hash key, 8 words per record,
///   9...11 unused,
///   then `capacity` link records of eight words (the entries admitted
///   before and after it, zero while it is held and all ones while it is
///   free, and the tuple it is indexed by: the two words of the peer's
///   address, the two of the local address, then the peer's port with the
///   address family above it; a free entry keeps the next free one in its
///   first word), then `capacity` records each holding one `TcpJoinReset`,
///   then the index (one word per slot, an entry's name or zero).
struct TcpJoinResetTable {
  private let words: UnsafeMutableBufferPointer<UInt64>

  private static let header = 12
  private static let linkWords = 8
  private static let free = UInt64.max
  /// The largest capacity one table can be formatted with.
  static var capacityLimit: Int { 1 << 24 }

  private static var recordWords: Int { (MemoryLayout<TcpJoinReset>.stride + 7) / 8 }

  /// The smallest power of two that keeps `capacity` rejections at most
  /// half full, and at least four.
  private static func slots(for capacity: Int) -> Int {
    let wanted = UInt64(max(capacity * 2, 4))
    return 1 << (64 - (wanted - 1).leadingZeroBitCount)
  }

  private static func recordsAt(_ capacity: Int) -> Int { header + capacity * linkWords }
  private static func indexAt(_ capacity: Int) -> Int {
    recordsAt(capacity) + capacity * recordWords
  }

  /// Words of storage a table of `capacity` rejections needs; nil for a
  /// capacity outside 1...capacityLimit.
  static func storageWords(capacity: Int) -> Int? {
    guard capacity >= 1, capacity <= capacityLimit else { return nil }
    return indexAt(capacity) + slots(for: capacity)
  }

  /// Format `storage` as an empty table of `capacity` rejections whose
  /// index hashes under `key`. Nil when the storage is shorter than
  /// `storageWords(capacity:)`.
  init?(formatting storage: UnsafeMutableBufferPointer<UInt64>, capacity: Int, key: (UInt64, UInt64)) {
    guard let needed = Self.storageWords(capacity: capacity), storage.count >= needed,
      MemoryLayout<TcpJoinReset>.alignment <= MemoryLayout<UInt64>.alignment
    else { return nil }
    words = storage
    for i in 0..<needed { words[i] = 0 }
    words[1] = UInt64(capacity)
    words[5] = UInt64(Self.slots(for: capacity))
    words[6] = key.0
    words[7] = key.1
    words[8] = UInt64(Self.recordWords)
    threadFree(from: 0)
  }

  /// Use `storage` a table was formatted in. Nil when its header does not
  /// describe a table that fits the storage.
  init?(attaching storage: UnsafeMutableBufferPointer<UInt64>) {
    guard storage.count >= Self.header, storage[1] >= 1, storage[1] <= UInt64(Self.capacityLimit)
    else { return nil }
    let capacity = Int(storage[1])
    guard let needed = Self.storageWords(capacity: capacity), storage.count >= needed,
      storage[0] <= storage[1], storage[2] <= storage[1], storage[3] <= storage[1],
      storage[4] <= storage[1], storage[5] == UInt64(Self.slots(for: capacity)),
      storage[8] == UInt64(Self.recordWords),
      MemoryLayout<TcpJoinReset>.alignment <= MemoryLayout<UInt64>.alignment
    else { return nil }
    words = storage
  }

  /// Put every entry from `first` on onto the free list, lowest first.
  private func threadFree(from first: Int) {
    for index in first..<capacity {
      let l = link(index + 1)
      words[l] = index + 1 < capacity ? UInt64(index + 2) : 0
      words[l + 2] = Self.free
    }
    words[4] = first < capacity ? UInt64(first + 1) : 0
  }

  var count: Int { Int(words[0]) }
  var capacity: Int { Int(words[1]) }
  private var slotCount: Int { Int(words[5]) }

  // Invariant for the accessors below: a name is 1...capacity, and both
  // initializers proved the storage holds `capacity` link records,
  // `capacity` rejection records and `slotCount` index words after the
  // header.
  private func link(_ name: Int) -> Int { Self.header + (name - 1) * Self.linkWords }
  private func indexWord(_ slot: Int) -> Int { Self.indexAt(capacity) + slot }
  private func holds(_ name: Int) -> Bool {
    name >= 1 && name <= capacity && words[link(name) + 2] != Self.free
  }
  private func record(_ name: Int) -> UnsafeMutableRawPointer {
    // Invariant: the words are the owner's storage, so its base is not nil.
    UnsafeMutableRawPointer(words.baseAddress.unsafelyUnwrapped)
      + (Self.recordsAt(capacity) + (name - 1) * Self.recordWords) * 8
  }

  /// The rejection `name` names; nil when it names none.
  func entry(_ name: Int) -> TcpJoinReset? {
    holds(name) ? record(name).load(as: TcpJoinReset.self) : nil
  }

  // MARK: Index

  private static func ends(_ path: TcpPath) -> UInt64 {
    UInt64(path.remotePort) | (path.remoteAddress.isV6 ? 1 << 16 : 0)
  }

  /// The index slot the tuple in the link record at `l` starts its probe
  /// run at.
  private func home(_ l: Int, in table: TcpJoinResetTable) -> Int {
    home(table.words[l + 3], table.words[l + 4], table.words[l + 5], table.words[l + 6], table.words[l + 7])
  }
  private func home(_ high: UInt64, _ low: UInt64, _ localHigh: UInt64, _ localLow: UInt64, _ ends: UInt64)
    -> Int
  {
    var sip = FlowTable.Sip(words[6], words[7])
    sip.absorb(high)
    sip.absorb(low)
    sip.absorb(localHigh)
    sip.absorb(localLow)
    sip.absorb(ends)
    // The length block: forty bytes were absorbed.
    sip.absorb(40 << 56)
    return Int(sip.finish() & UInt64(slotCount - 1))
  }

  /// The index slot naming the rejection of this tuple, or the empty one
  /// its probe run ends at. The index is at most half full, so the probe
  /// ends.
  private func probe(_ path: TcpPath) -> (slot: Int, name: Int) {
    let remote = path.remoteAddress, local = path.localAddress, ends = Self.ends(path)
    var slot = home(remote.high, remote.low, local.high, local.low, ends)
    while true {
      let name = Int(words[indexWord(slot)])
      if name == 0 { return (slot, 0) }
      let l = link(name)
      if words[l + 3] == remote.high, words[l + 4] == remote.low, words[l + 5] == local.high,
        words[l + 6] == local.low, words[l + 7] == ends
      {
        return (slot, name)
      }
      slot = (slot + 1) & (slotCount - 1)
    }
  }

  /// The rejection held for the peer and local address of `path`; nil when
  /// none.
  func find(_ path: TcpPath) -> Int? {
    guard count > 0 else { return nil }
    let name = probe(path).name
    return name == 0 ? nil : name
  }

  // MARK: Order

  /// The rejection that expires first; nil when the table is empty.
  var oldest: Int? { words[2] == 0 ? nil : Int(words[2]) }
  /// The rejection admitted after `name`; nil when it is the newest.
  func newer(than name: Int) -> Int? {
    guard holds(name), words[link(name) + 1] != 0 else { return nil }
    return Int(words[link(name) + 1])
  }

  // MARK: Admission and retirement

  /// Admit a rejection as the newest; one held for the same tuple is
  /// retired first. Nil, changing nothing, when the table is full and
  /// holds none for that tuple.
  func insert(_ entry: TcpJoinReset) -> Int? {
    var found = probe(entry.path)
    if found.name != 0 {
      _ = remove(found.name)
      found = probe(entry.path)
    }
    guard words[4] != 0 else { return nil }
    let name = Int(words[4])
    let l = link(name)
    words[4] = words[l]
    record(name).storeBytes(of: entry, as: TcpJoinReset.self)
    words[l + 2] = 0
    words[l + 3] = entry.path.remoteAddress.high
    words[l + 4] = entry.path.remoteAddress.low
    words[l + 5] = entry.path.localAddress.high
    words[l + 6] = entry.path.localAddress.low
    words[l + 7] = Self.ends(entry.path)
    words[indexWord(found.slot)] = UInt64(name)
    words[0] += 1
    let newest = Int(words[3])
    words[l] = UInt64(newest)
    words[l + 1] = 0
    if newest != 0 { words[link(newest) + 1] = UInt64(name) } else { words[2] = UInt64(name) }
    words[3] = UInt64(name)
    return name
  }

  /// Retire the rejection `name` names. Nil when it names none.
  func remove(_ name: Int) -> TcpJoinReset? {
    guard holds(name) else { return nil }
    let entry = record(name).load(as: TcpJoinReset.self)
    // Close the index's gap: every later name of the same probe run moves
    // back when its home lies at or before the gap.
    var gap = probe(entry.path).slot
    var slot = (gap + 1) & (slotCount - 1)
    while true {
      let other = Int(words[indexWord(slot)])
      if other == 0 { break }
      let distance = (slot &- home(link(other), in: self)) & (slotCount - 1)
      if distance >= ((slot &- gap) & (slotCount - 1)) {
        words[indexWord(gap)] = UInt64(other)
        gap = slot
      }
      slot = (slot + 1) & (slotCount - 1)
    }
    words[indexWord(gap)] = 0
    let l = link(name)
    let older = Int(words[l]), newer = Int(words[l + 1])
    if older != 0 { words[link(older) + 1] = UInt64(newer) } else { words[2] = UInt64(newer) }
    if newer != 0 { words[link(newer)] = UInt64(older) } else { words[3] = UInt64(older) }
    words[l] = words[4]
    words[l + 2] = Self.free
    words[4] = UInt64(name)
    words[0] -= 1
    return entry
  }

  /// Move every rejection into `other`, which must be empty, hold at least
  /// this table's capacity and not share its storage. Names and the order
  /// are kept; `other` keeps its own hash key. False, changing nothing,
  /// otherwise. This table is empty afterwards.
  func move(into other: TcpJoinResetTable) -> Bool {
    guard other.count == 0, other.capacity >= capacity,
      other.words.baseAddress != words.baseAddress
    else { return false }
    // Entries keep their numbers, so the links are copied as they are.
    for i in 0..<capacity * Self.linkWords { other.words[Self.header + i] = words[Self.header + i] }
    for i in 0..<capacity * Self.recordWords {
      other.words[Self.recordsAt(other.capacity) + i] = words[Self.recordsAt(capacity) + i]
    }
    other.words[0] = words[0]
    other.words[2] = words[2]
    other.words[3] = words[3]
    // The free entries: those this table had, then the ones `other` adds.
    other.threadFree(from: capacity)
    var free = other.words[4]
    var index = capacity
    while index > 0 {
      if words[link(index) + 2] == Self.free {
        other.words[other.link(index)] = free
        free = UInt64(index)
      }
      index -= 1
    }
    other.words[4] = free
    var name = Int(words[2])
    while name != 0 {
      // `other` is empty of names but for those placed here, each of a
      // different tuple, so the probe ends at an empty slot.
      var slot = other.home(other.link(name), in: other)
      while other.words[other.indexWord(slot)] != 0 { slot = (slot + 1) & (other.slotCount - 1) }
      other.words[other.indexWord(slot)] = UInt64(name)
      name = Int(words[link(name) + 1])
    }
    removeAll()
    return true
  }

  /// Retire every rejection.
  func removeAll() {
    words[0] = 0
    words[2] = 0
    words[3] = 0
    for slot in 0..<slotCount { words[indexWord(slot)] = 0 }
    threadFree(from: 0)
  }
}
