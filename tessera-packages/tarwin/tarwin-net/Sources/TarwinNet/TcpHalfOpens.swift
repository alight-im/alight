import TarwinNetIPv6
/// The handshakes a listener has answered and not seen completed (decision
/// NET-072). Nothing in this file allocates: a half-open handshake is one
/// inline value and the table holds them in words its owner supplies.

/// One half-open handshake: the peer's SYN, the SYN/ACK that answers it and
/// when that answer is due again.
struct TcpHalfOpen {
  let path: TcpPath, peer: TcpPeerSyn, sequence: UInt32, offset: UInt32?, expires: UInt64
  var retryAt: UInt64, rto: UInt64 = 1_000_000_000, sent = false
  var accurate = false
  var fastOpenCookie: TcpOptionBytes?
  var mpResponder: MpResponder?
  var mpJoinResponder: MpJoinResponder?
  /// Whether this half-open currently contributes its MP_CAPABLE receiver
  /// token to the pump-wide reservation index. The flag makes expiry,
  /// reset, promotion and close release exactly the reservation created at
  /// admission, never a fallback or never-negotiated responder.
  var mpTokenReserved = false
  /// The reserved token, kept so release never recomputes its hash.
  var mpToken: UInt32 = 0

  /// Write the SYN/ACK at the writer's cursor; false, writing nothing, when
  /// the writer has too little room. A SYN/ACK sent again carries neither
  /// the Fast Open cookie nor the AccECN option.
  func writeResponse(_ capacity: Int, now: UInt64, to writer: inout PacketWriter) -> Bool {
    let ts = offset.map { $0 &+ UInt32(truncatingIfNeeded: now / 1_000_000) }
    return peer.writeReply(
      path: path, sequence: sequence, capacity: capacity, stamp: ts, accurate: accurate,
      mpResponder: mpResponder, mpJoinResponder: mpJoinResponder,
      fastOpenCookie: fastOpenCookie, omitFastOpen: sent, omitAccEcn: sent, to: &writer)
  }
}

/// The half-open handshakes of one listener. Every segment finds its own
/// through an index keyed by the peer's address and port, and nothing reads
/// the others: they are chained by expiry (all live equally long, so
/// admission order is expiry order) and, per retry level, by retry time (a
/// level's timeout is fixed, so the order in which entries enter it is the
/// order in which they come due).
///
/// All state lives in words the owner supplies, sized by
/// `storageWords(capacity:)`. The index is open-addressed, at most half
/// full and closed by backward-shift deletion, and its hash is SipHash-1-3
/// under a key the owner draws, so a peer choosing source addresses and
/// ports cannot aim its SYNs at one probe run. A full table refuses a new
/// handshake; the owner moves it into larger storage with `move(into:)`,
/// which keeps every name. Copies of this value name the same storage.
///
/// A handshake is named by its entry's number plus one; zero names none.
///
/// Storage layout, in 64-bit words:
///   0 live count, 1 capacity, 2 oldest entry, 3 newest entry, 4 first free
///   entry, 5 index slot count, 6...7 hash key, 8...13 the first entry of
///   each retry level, 14...19 the last, 20 words per record, 21...23
///   unused,
///   then `capacity` link records of eight words (the entries before and
///   after it by expiry, before and after it in its retry level, its
///   level, and the peer it is indexed by: the two words of the address,
///   then the port with the address family above it; a free entry keeps
///   the next free one in its first word and a level of all ones), then `capacity` records each holding one
///   `TcpHalfOpen`, then the index (one word per slot, an entry's name or
///   zero), then the reserved MP_CAPABLE tokens (`WordMap`: token to how
///   many handshakes reserve it).
struct TcpHalfOpenTable {
  private let words: UnsafeMutableBufferPointer<UInt64>
  private let tokens: WordMap

  private static let header = 24
  private static let linkWords = 8
  private static let free = UInt64.max
  /// Retry levels: 0 while the SYN/ACK has never left, then one level per
  /// retransmission timeout.
  static var retryLevels: Int { 6 }
  /// The largest capacity one table can be formatted with.
  static var capacityLimit: Int { 1 << 24 }

  private static var recordWords: Int { (MemoryLayout<TcpHalfOpen>.stride + 7) / 8 }

  /// The smallest power of two that keeps `capacity` handshakes at most
  /// half full, and at least four.
  private static func slots(for capacity: Int) -> Int {
    let wanted = UInt64(max(capacity * 2, 4))
    return 1 << (64 - (wanted - 1).leadingZeroBitCount)
  }

  private static func recordsAt(_ capacity: Int) -> Int { header + capacity * linkWords }
  private static func indexAt(_ capacity: Int) -> Int {
    recordsAt(capacity) + capacity * recordWords
  }
  private static func tokensAt(_ capacity: Int) -> Int { indexAt(capacity) + slots(for: capacity) }

  /// Words of storage a table of `capacity` handshakes needs; nil for a
  /// capacity outside 1...capacityLimit.
  static func storageWords(capacity: Int) -> Int? {
    guard capacity >= 1, capacity <= capacityLimit,
      let tokens = WordMap.storageWords(capacity: capacity, valueWords: 1)
    else { return nil }
    return tokensAt(capacity) + tokens
  }

  /// Format `storage` as an empty table of `capacity` handshakes whose
  /// index hashes under `key`. Nil when the storage is shorter than
  /// `storageWords(capacity:)`.
  init?(formatting storage: UnsafeMutableBufferPointer<UInt64>, capacity: Int, key: (UInt64, UInt64)) {
    guard let needed = Self.storageWords(capacity: capacity), storage.count >= needed,
      MemoryLayout<TcpHalfOpen>.alignment <= MemoryLayout<UInt64>.alignment,
      // Invariant: the range lies inside `needed <= storage.count` words.
      let tokens = WordMap(
        formatting: UnsafeMutableBufferPointer(rebasing: storage[Self.tokensAt(capacity)..<needed]),
        capacity: capacity, valueWords: 1)
    else { return nil }
    words = storage
    self.tokens = tokens
    for i in 0..<Self.tokensAt(capacity) { words[i] = 0 }
    words[1] = UInt64(capacity)
    words[5] = UInt64(Self.slots(for: capacity))
    words[6] = key.0
    words[7] = key.1
    words[20] = UInt64(Self.recordWords)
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
      storage[20] == UInt64(Self.recordWords),
      MemoryLayout<TcpHalfOpen>.alignment <= MemoryLayout<UInt64>.alignment,
      let tokens = WordMap(
        attaching: UnsafeMutableBufferPointer(rebasing: storage[Self.tokensAt(capacity)..<needed])),
      tokens.valueWords == 1, tokens.capacity == capacity
    else { return nil }
    for level in 0..<2 * Self.retryLevels where storage[8 + level] > storage[1] { return nil }
    words = storage
    self.tokens = tokens
  }

  /// Put every entry from `first` on onto the free list, lowest first.
  private func threadFree(from first: Int) {
    for index in first..<capacity {
      let l = link(index + 1)
      words[l] = index + 1 < capacity ? UInt64(index + 2) : 0
      words[l + 4] = Self.free
    }
    words[4] = first < capacity ? UInt64(first + 1) : 0
  }

  var count: Int { Int(words[0]) }
  var capacity: Int { Int(words[1]) }
  private var slotCount: Int { Int(words[5]) }

  // Invariant for the accessors below: a name is 1...capacity, and both
  // initializers proved the storage holds `capacity` link records,
  // `capacity` handshake records and `slotCount` index words after the
  // header.
  private func link(_ name: Int) -> Int { Self.header + (name - 1) * Self.linkWords }
  private func indexWord(_ slot: Int) -> Int { Self.indexAt(capacity) + slot }
  private func holds(_ name: Int) -> Bool {
    name >= 1 && name <= capacity && words[link(name) + 4] != Self.free
  }
  private func record(_ name: Int) -> UnsafeMutableRawPointer {
    // Invariant: the words are the owner's storage, so its base is not nil.
    UnsafeMutableRawPointer(words.baseAddress.unsafelyUnwrapped)
      + (Self.recordsAt(capacity) + (name - 1) * Self.recordWords) * 8
  }
  private func load(_ name: Int) -> TcpHalfOpen { record(name).load(as: TcpHalfOpen.self) }
  private func store(_ entry: TcpHalfOpen, _ name: Int) {
    record(name).storeBytes(of: entry, as: TcpHalfOpen.self)
  }

  /// The handshake `name` names; nil when it names none.
  func entry(_ name: Int) -> TcpHalfOpen? { holds(name) ? load(name) : nil }

  /// Change the handshake `name` names in place. Nil, without running
  /// `body`, when it names none. Its path is not to be replaced: the index
  /// finds it by the peer it was admitted with.
  func update<R>(_ name: Int, _ body: (inout TcpHalfOpen) -> R) -> R? {
    guard holds(name) else { return nil }
    var entry = load(name)
    let result = body(&entry)
    store(entry, name)
    return result
  }

  // MARK: Index

  private static func ends(_ address: NetAddress, _ port: UInt16) -> UInt64 {
    UInt64(port) | (address.isV6 ? 1 << 16 : 0)
  }

  private func home(_ high: UInt64, _ low: UInt64, _ ends: UInt64) -> Int {
    var sip = FlowTable.Sip(words[6], words[7])
    sip.absorb(high)
    sip.absorb(low)
    sip.absorb(ends)
    // The length block: twenty-four bytes were absorbed.
    sip.absorb(24 << 56)
    return Int(sip.finish() & UInt64(slotCount - 1))
  }

  /// The index slot naming the handshake of this peer, or the empty one its
  /// probe run ends at. The index is at most half full, so the probe ends.
  private func probe(_ address: NetAddress, _ port: UInt16) -> (slot: Int, name: Int) {
    let ends = Self.ends(address, port)
    var slot = home(address.high, address.low, ends)
    while true {
      let name = Int(words[indexWord(slot)])
      if name == 0 { return (slot, 0) }
      let l = link(name)
      if words[l + 5] == address.high, words[l + 6] == address.low, words[l + 7] == ends {
        return (slot, name)
      }
      slot = (slot + 1) & (slotCount - 1)
    }
  }

  /// The handshake of the peer at `address` and `port`; nil when none.
  func find(_ address: NetAddress, _ port: UInt16) -> Int? {
    guard count > 0 else { return nil }
    let name = probe(address, port).name
    return name == 0 ? nil : name
  }

  // MARK: Orders

  /// The handshake that expires first; nil when the table is empty.
  var oldest: Int? { words[2] == 0 ? nil : Int(words[2]) }
  /// The handshake admitted after `name`; nil when it is the newest.
  func newer(than name: Int) -> Int? {
    guard holds(name), words[link(name) + 1] != 0 else { return nil }
    return Int(words[link(name) + 1])
  }
  /// The handshake of retry level `level` that comes due first.
  func firstRetry(level: Int) -> Int? {
    guard level >= 0, level < Self.retryLevels, words[8 + level] != 0 else { return nil }
    return Int(words[8 + level])
  }
  /// The handshake that comes due after `name` in its retry level.
  func laterRetry(than name: Int) -> Int? {
    guard holds(name), words[link(name) + 3] != 0 else { return nil }
    return Int(words[link(name) + 3])
  }
  /// The retry level of `name`; nil when it names none.
  func level(of name: Int) -> Int? { holds(name) ? Int(words[link(name) + 4]) : nil }

  private func linkRetry(_ name: Int, level: Int) {
    let l = link(name)
    let last = Int(words[14 + level])
    words[l + 2] = UInt64(last)
    words[l + 3] = 0
    words[l + 4] = UInt64(level)
    if last != 0 { words[link(last) + 3] = UInt64(name) } else { words[8 + level] = UInt64(name) }
    words[14 + level] = UInt64(name)
  }
  private func unlinkRetry(_ name: Int) {
    let l = link(name)
    let earlier = Int(words[l + 2]), later = Int(words[l + 3]), level = Int(words[l + 4])
    if earlier != 0 { words[link(earlier) + 3] = UInt64(later) } else { words[8 + level] = UInt64(later) }
    if later != 0 { words[link(later) + 2] = UInt64(earlier) } else { words[14 + level] = UInt64(earlier) }
  }

  /// Make `name` the latest of retry level `level`. False when it names no
  /// handshake or there is no such level.
  func enterRetry(_ name: Int, level: Int) -> Bool {
    guard holds(name), level >= 0, level < Self.retryLevels else { return false }
    unlinkRetry(name)
    linkRetry(name, level: level)
    return true
  }

  // MARK: Admission and retirement

  /// Admit a handshake as the newest and the latest of retry level 0, and
  /// count its token when it reserves one. Nil, changing nothing, when the
  /// table is full or already holds a handshake of the same peer.
  func insert(_ entry: TcpHalfOpen) -> Int? {
    let found = probe(entry.path.remoteAddress, entry.path.remotePort)
    guard found.name == 0, words[4] != 0 else { return nil }
    let name = Int(words[4])
    let l = link(name)
    words[4] = words[l]
    store(entry, name)
    words[l + 5] = entry.path.remoteAddress.high
    words[l + 6] = entry.path.remoteAddress.low
    words[l + 7] = Self.ends(entry.path.remoteAddress, entry.path.remotePort)
    words[indexWord(found.slot)] = UInt64(name)
    words[0] += 1
    let newest = Int(words[3])
    words[l] = UInt64(newest)
    words[l + 1] = 0
    if newest != 0 { words[link(newest) + 1] = UInt64(name) } else { words[2] = UInt64(name) }
    words[3] = UInt64(name)
    linkRetry(name, level: 0)
    if entry.mpTokenReserved, let position = tokens.insert(UInt64(entry.mpToken)) {
      // The map holds as many tokens as the table handshakes, so it has
      // room for this one.
      tokens[position, 0] += 1
    }
    return name
  }

  /// Retire the handshake `name` names and the token reservation it holds.
  /// Nil when it names none.
  func remove(_ name: Int) -> TcpHalfOpen? {
    guard holds(name) else { return nil }
    let entry = load(name)
    if entry.mpTokenReserved, let position = tokens.position(of: UInt64(entry.mpToken)) {
      if tokens[position, 0] > 1 { tokens[position, 0] -= 1 } else { _ = tokens.remove(UInt64(entry.mpToken)) }
    }
    // Close the index's gap: every later name of the same probe run moves
    // back when its home lies at or before the gap.
    var gap = probe(entry.path.remoteAddress, entry.path.remotePort).slot
    var slot = (gap + 1) & (slotCount - 1)
    while true {
      let other = Int(words[indexWord(slot)])
      if other == 0 { break }
      let o = link(other)
      let distance = (slot &- home(words[o + 5], words[o + 6], words[o + 7])) & (slotCount - 1)
      if distance >= ((slot &- gap) & (slotCount - 1)) {
        words[indexWord(gap)] = UInt64(other)
        gap = slot
      }
      slot = (slot + 1) & (slotCount - 1)
    }
    words[indexWord(gap)] = 0
    unlinkRetry(name)
    let l = link(name)
    let older = Int(words[l]), newer = Int(words[l + 1])
    if older != 0 { words[link(older) + 1] = UInt64(newer) } else { words[2] = UInt64(newer) }
    if newer != 0 { words[link(newer)] = UInt64(older) } else { words[3] = UInt64(older) }
    words[l] = words[4]
    words[l + 4] = Self.free
    words[4] = UInt64(name)
    words[0] -= 1
    return entry
  }

  /// Whether a handshake held here reserves `token`.
  func reserves(_ token: UInt32) -> Bool { tokens.contains(UInt64(token)) }

  /// Move every handshake into `other`, which must be empty, hold at least
  /// this table's capacity and not share its storage. Names, both orders
  /// and the reserved tokens are kept; `other` keeps its own hash key.
  /// False, changing nothing, otherwise. This table is empty afterwards.
  func move(into other: TcpHalfOpenTable) -> Bool {
    guard other.count == 0, other.capacity >= capacity,
      other.words.baseAddress != words.baseAddress, tokens.move(into: other.tokens)
    else { return false }
    // Entries keep their numbers, so the links are copied as they are.
    for i in 0..<capacity * Self.linkWords { other.words[Self.header + i] = words[Self.header + i] }
    for i in 0..<capacity * Self.recordWords {
      other.words[Self.recordsAt(other.capacity) + i] = words[Self.recordsAt(capacity) + i]
    }
    other.words[0] = words[0]
    other.words[2] = words[2]
    other.words[3] = words[3]
    for i in 8..<8 + 2 * Self.retryLevels { other.words[i] = words[i] }
    // The free entries: those this table had, then the ones `other` adds.
    other.threadFree(from: capacity)
    var free = other.words[4]
    var index = capacity
    while index > 0 {
      if words[link(index) + 4] == Self.free {
        other.words[other.link(index)] = free
        free = UInt64(index)
      }
      index -= 1
    }
    other.words[4] = free
    var name = Int(words[2])
    while name != 0 {
      let path = other.load(name).path
      other.words[other.indexWord(other.probe(path.remoteAddress, path.remotePort).slot)] = UInt64(name)
      name = Int(words[link(name) + 1])
    }
    clear()
    return true
  }

  /// Retire every handshake. The reserved tokens go with them.
  func removeAll() {
    var name = Int(words[2])
    while name != 0 {
      let next = Int(words[link(name) + 1])
      let entry = load(name)
      if entry.mpTokenReserved { _ = tokens.remove(UInt64(entry.mpToken)) }
      name = next
    }
    clear()
  }

  /// Forget every entry without touching the token map.
  private func clear() {
    words[0] = 0
    words[2] = 0
    words[3] = 0
    for i in 8..<8 + 2 * Self.retryLevels { words[i] = 0 }
    for slot in 0..<slotCount { words[indexWord(slot)] = 0 }
    threadFree(from: 0)
  }
}
