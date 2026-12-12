import TarwinNetIPv6
/// Write one RFC 7413 Fast Open option, without alignment padding. A nil
/// cookie is the empty-cookie request; nonempty cookies are 4...16 bytes
/// and necessarily even-sized because the enclosing option length is even.
/// False, writing nothing, for another cookie length or when the option
/// does not fit.
public func writeTcpFastOpenOption(cookie: PacketBytes?, to writer: inout PacketWriter) -> Bool {
  guard let cookie else {
    guard writer.remaining >= 2 else { return false }
    _ = writer.append(34)
    _ = writer.append(2)
    return true
  }
  guard cookie.count >= 4, cookie.count <= 16, cookie.count % 2 == 0,
    writer.remaining >= 2 + cookie.count
  else { return false }
  _ = writer.append(34)
  _ = writer.append(UInt8(2 + cookie.count))
  _ = writer.append(cookie)
  return true
}


/// The listener-facing Fast Open authority. Key ownership and rotation are
/// composition business: the authority is two operations over key material
/// the composition keeps, never key storage of the listener's. In the
/// kernel profile those operations close over fixed key memory; the hosted
/// cookie authority in `LegacyArrayForms.swift` adapts its array keys to
/// the same surface.
public struct TcpFastOpenAuthority {
  private let issueCookie: (NetAddress, UInt64) -> TcpOptionBytes?
  private let validCookie: (PacketBytes, NetAddress, UInt64) -> Bool

  public init(
    issue: @escaping (NetAddress, UInt64) -> TcpOptionBytes?,
    valid: @escaping (PacketBytes, NetAddress, UInt64) -> Bool
  ) {
    issueCookie = issue
    validCookie = valid
  }

  /// A cookie to grant `client` at `now`, held inline; nil when the
  /// authority cannot or must not issue one.
  public func issue(client: NetAddress, at now: UInt64) -> TcpOptionBytes? {
    issueCookie(client, now)
  }

  /// Whether `cookie`, read where it lies, is one the authority granted
  /// `client` and has not expired at `now`.
  public func valid(_ cookie: PacketBytes, client: NetAddress, at now: UInt64) -> Bool {
    validCookie(cookie, client, now)
  }
}

/// A client-side Fast Open cookie cache in owner-supplied words (decision
/// NET-132). The key is exact wire identity — address family, every address
/// bit and remote port — so one service's failure or cookie cannot poison
/// another service sharing an address. Lookup is an open-addressed exact-key
/// index kept at most half full; insertion order is an intrusive list, so
/// update, expiry removal and FIFO eviction cost the same at one entry and
/// at capacity. Nothing here allocates, copies a key into Swift collection
/// storage, or grows behind the composition owner's back.
///
/// Storage layout: word 0 live entries, word 1 capacity, word 2 hash-slot
/// count, word 3 oldest entry plus one, word 4 newest entry plus one and
/// word 5 the free-list head plus one. Hash slots follow, each holding an
/// entry index plus one or zero. Entries then use ten words: occupied bit,
/// address high, address low, family/port facts, expiry, cookie byte count,
/// two big-endian cookie words, and previous/next links. A free entry's
/// next word is the free-list link.
public struct TcpFastOpenCookieTable {
  private let words: UnsafeMutableBufferPointer<UInt64>

  private static let header = 6
  private static let entryWords = 10
  private static let state = 0
  private static let keyHigh = 1
  private static let keyLow = 2
  private static let keyFacts = 3
  private static let expiry = 4
  private static let cookieCount = 5
  private static let cookie0 = 6
  private static let cookie1 = 7
  private static let previous = 8
  private static let next = 9

  /// The smallest power of two that keeps `capacity` keys at most half
  /// full, and at least four.
  private static func slots(for capacity: Int) -> Int {
    let wanted = UInt64(max(capacity * 2, 4))
    return 1 << (64 - (wanted - 1).leadingZeroBitCount)
  }

  /// The largest capacity one table can be formatted with. The hosted
  /// worker uses the composition bound of 128; the type bound exists only
  /// to keep arithmetic inside memory words.
  public static var capacityLimit: Int { 1 << 32 }

  /// Words a table of exactly `capacity` cookies needs; nil when capacity
  /// is zero or too large for the indexed layout.
  public static func storageWords(capacity: Int) -> Int? {
    guard capacity > 0, capacity <= capacityLimit else { return nil }
    return header + slots(for: capacity) + capacity * entryWords
  }

  /// Format `storage` as an empty table. Nil when it is shorter than the
  /// exact layout `capacity` requires.
  public init?(formatting storage: UnsafeMutableBufferPointer<UInt64>, capacity: Int) {
    guard let needed = Self.storageWords(capacity: capacity), storage.count >= needed else {
      return nil
    }
    words = storage
    for i in 0..<needed { words[i] = 0 }
    words[1] = UInt64(capacity)
    words[2] = UInt64(Self.slots(for: capacity))
    if capacity > 0 {
      words[5] = 1
      for entry in 0..<capacity {
        words[entryBase(entry) + Self.next] = entry + 1 < capacity ? UInt64(entry + 2) : 0
      }
    }
  }

  /// Attach `storage` already formatted as a table. Nil when its header is
  /// inconsistent with the storage length. The owner remains responsible
  /// for not aliasing live table memory.
  public init?(attaching storage: UnsafeMutableBufferPointer<UInt64>) {
    guard storage.count >= Self.header, storage[1] > 0, storage[1] <= UInt64(Self.capacityLimit)
    else { return nil }
    let capacity = Int(storage[1])
    guard let needed = Self.storageWords(capacity: capacity), storage.count >= needed,
      storage[2] == UInt64(Self.slots(for: capacity)), storage[0] <= storage[1]
    else { return nil }
    words = storage
  }

  public var count: Int { Int(words[0]) }
  public var capacity: Int { Int(words[1]) }
  private var slotCount: Int { Int(words[2]) }
  private var entriesBegin: Int { Self.header + slotCount }
  private func entryBase(_ entry: Int) -> Int { entriesBegin + entry * Self.entryWords }

  /// Whether the cookie shape is one RFC 7413 can carry: an even 4...16
  /// byte body. Odd and oversized opaque peer data is never cache state.
  public static func validCookieShape(_ cookie: PacketBytes) -> Bool {
    cookie.count >= 4 && cookie.count <= 16 && cookie.count % 2 == 0
  }

  private static func facts(_ remote: NetAddress, _ port: UInt16) -> UInt64 {
    (remote.isV6 ? 1 : 0) | UInt64(port) << 32
  }

  private func matches(_ entry: Int, remote: NetAddress, port: UInt16) -> Bool {
    let at = entryBase(entry)
    return words[at + Self.keyHigh] == remote.high && words[at + Self.keyLow] == remote.low
      && words[at + Self.keyFacts] == Self.facts(remote, port)
  }

  private func home(_ remote: NetAddress, _ port: UInt16) -> Int {
    var x = remote.high &+ (remote.low &* 0x9e37_79b9_7f4a_7c15)
      &+ (Self.facts(remote, port) &* 0xbf58_476d_1ce4_e5b9)
    x = (x ^ (x >> 30)) &* 0xbf58_476d_1ce4_e5b9
    x = (x ^ (x >> 27)) &* 0x94d0_49bb_1331_11eb
    return Int((x ^ (x >> 31)) & UInt64(slotCount - 1))
  }

  /// The hash slot where `remote:port` is found or would be inserted. When
  /// `probes` is passed it counts inspected occupied or empty slots; the
  /// half-full bound keeps this a small constant rather than inventory
  /// growth. Entries themselves never move, only their hash references do.
  private func locate(
    _ remote: NetAddress, _ port: UInt16, probes: UnsafeMutablePointer<Int>? = nil
  ) -> (slot: Int, entry: Int?) {
    var slot = home(remote, port)
    while true {
      probes?.pointee += 1
      let held = words[Self.header + slot]
      if held == 0 { return (slot, nil) }
      let entry = Int(held) - 1
      if matches(entry, remote: remote, port: port) { return (slot, entry) }
      slot = (slot + 1) & (slotCount - 1)
    }
  }

  /// The number of hash slots one lookup for this exact key inspects. This
  /// is scale evidence for tests and benchmarks, not endpoint behavior.
  func probeCount(remote: NetAddress, port: UInt16) -> Int {
    var probes = 0
    _ = locate(remote, port, probes: &probes)
    return probes
  }

  private func unlink(_ entry: Int) {
    let at = entryBase(entry)
    let previous = words[at + Self.previous]
    let next = words[at + Self.next]
    if previous == 0 {
      words[3] = next
    } else {
      words[entryBase(Int(previous) - 1) + Self.next] = next
    }
    if next == 0 {
      words[4] = previous
    } else {
      words[entryBase(Int(next) - 1) + Self.previous] = previous
    }
    words[at + Self.previous] = 0
    words[at + Self.next] = 0
  }

  private func appendNewest(_ entry: Int) {
    let encoded = UInt64(entry + 1)
    let at = entryBase(entry)
    let newest = words[4]
    words[at + Self.previous] = newest
    words[at + Self.next] = 0
    if newest == 0 {
      words[3] = encoded
    } else {
      words[entryBase(Int(newest) - 1) + Self.next] = encoded
    }
    words[4] = encoded
  }

  /// Remove the hash reference to `entry`, closing the open-addressed probe
  /// run by backward-shift deletion exactly as `WordMap` does. Entry memory
  /// itself is owned separately, so only the one-word references move.
  private static func storedRemote(high: UInt64, low: UInt64, facts: UInt64) -> NetAddress {
    facts & 1 == 0
      ? NetAddress(v4: UInt32(truncatingIfNeeded: high >> 32))
      : NetAddress(v6High: high, low: low)
  }

  private func removeHashReference(_ entry: Int, remote: NetAddress, port: UInt16) {
    let found = locate(remote, port)
    precondition(found.entry == entry)
    var gap = found.slot
    var slot = (gap + 1) & (slotCount - 1)
    while true {
      let held = words[Self.header + slot]
      if held == 0 { break }
      let candidate = Int(held) - 1
      let at = entryBase(candidate)
      let facts = words[at + Self.keyFacts]
      let keyHome = home(
        Self.storedRemote(high: words[at + Self.keyHigh], low: words[at + Self.keyLow], facts: facts),
        UInt16(truncatingIfNeeded: facts >> 32))
      let distance = (slot &- keyHome) & (slotCount - 1)
      if distance >= ((slot &- gap) & (slotCount - 1)) {
        words[Self.header + gap] = held
        gap = slot
      }
      slot = (slot + 1) & (slotCount - 1)
    }
    words[Self.header + gap] = 0
  }

  /// Remove one live entry from the index, order list and count, returning
  /// its memory to the free list. This is both expiry removal and FIFO
  /// eviction; callers never see a partially cleared cookie.
  private func removeEntry(_ entry: Int, remote: NetAddress, port: UInt16) {
    removeHashReference(entry, remote: remote, port: port)
    unlink(entry)
    let at = entryBase(entry)
    words[at + Self.state] = 0
    words[at + Self.next] = words[5]
    words[5] = UInt64(entry + 1)
    words[0] -= 1
  }

  private static func packedCookie(_ cookie: PacketBytes) -> (UInt64, UInt64) {
    var first: UInt64 = 0
    var second: UInt64 = 0
    for i in 0..<cookie.count {
      let byte = UInt64(cookie[i])
      if i < 8 {
        first |= byte << UInt64(56 - 8 * i)
      } else {
        second |= byte << UInt64(120 - 8 * i)
      }
    }
    return (first, second)
  }

  private func writeCookie(_ entry: Int, cookie: TcpOptionBytes, expiry: UInt64) {
    let at = entryBase(entry)
    cookie.with { bytes in
      let packed = Self.packedCookie(bytes)
      words[at + Self.cookieCount] = UInt64(bytes.count)
      words[at + Self.cookie0] = packed.0
      words[at + Self.cookie1] = packed.1
    }
    words[at + Self.expiry] = expiry
  }

  private func readCookie(_ entry: Int) -> TcpOptionBytes? {
    let at = entryBase(entry)
    let count = Int(words[at + Self.cookieCount])
    guard count >= 4, count <= 16 else { return nil }
    let first = words[at + Self.cookie0]
    let second = words[at + Self.cookie1]
    var pair = (first, second)
    return withUnsafeMutableBytes(of: &pair) { raw in
      for i in 0..<count {
        if i < 8 {
          raw[i] = UInt8(truncatingIfNeeded: first >> UInt64(56 - 8 * i))
        } else {
          raw[i] = UInt8(truncatingIfNeeded: second >> UInt64(120 - 8 * i))
        }
      }
      return TcpOptionBytes(PacketBytes(UnsafeRawBufferPointer(rebasing: raw[0..<count])))
    }
  }

  /// The unexpired cookie cached for one exact remote, or nil. An expired
  /// entry is removed in the same lookup, so stale memory cannot be reused
  /// after the owner has once observed its deadline.
  public func cookie(remote: NetAddress, port: UInt16, at now: UInt64) -> TcpOptionBytes? {
    guard let entry = locate(remote, port).entry else { return nil }
    let at = entryBase(entry)
    if now >= words[at + Self.expiry] {
      removeEntry(entry, remote: remote, port: port)
      return nil
    }
    return readCookie(entry)
  }

  /// Insert or replace a cookie. Replacement moves the key to the newest
  /// end of eviction order. A new key at capacity evicts the oldest key
  /// first; the insertion then always has memory. False, changing nothing,
  /// means the cookie is not an RFC-valid wire shape. `expiry` is strict:
  /// at that instant the cookie is already unusable, and `UInt64.max` is
  /// the explicit opaque-cookie no-deadline value.
  @discardableResult
  public func insert(
    remote: NetAddress, port: UInt16, cookie: TcpOptionBytes, expiry: UInt64
  ) -> Bool {
    var shape = false
    cookie.with { shape = Self.validCookieShape($0) }
    guard shape else { return false }
    if let entry = locate(remote, port).entry {
      writeCookie(entry, cookie: cookie, expiry: expiry)
      unlink(entry)
      appendNewest(entry)
      return true
    }
    if count >= capacity {
      precondition(words[3] != 0)
      let oldest = Int(words[3]) - 1
      let at = entryBase(oldest)
      let high = words[at + Self.keyHigh]
      let low = words[at + Self.keyLow]
      let facts = words[at + Self.keyFacts]
      removeEntry(
        oldest,
        remote: Self.storedRemote(high: high, low: low, facts: facts),
        port: UInt16(truncatingIfNeeded: facts >> 32))
    }
    precondition(words[5] != 0)
    let entry = Int(words[5]) - 1
    let at = entryBase(entry)
    words[5] = words[at + Self.next]
    let location = locate(remote, port)
    precondition(location.entry == nil)
    words[Self.header + location.slot] = UInt64(entry + 1)
    words[at + Self.state] = 1
    words[at + Self.keyHigh] = remote.high
    words[at + Self.keyLow] = remote.low
    words[at + Self.keyFacts] = Self.facts(remote, port)
    writeCookie(entry, cookie: cookie, expiry: expiry)
    appendNewest(entry)
    words[0] += 1
    return true
  }
}

/// A server Fast Open cookie (RFC 7413). The format is private to this
/// implementation: eight bytes of monotonic expiry followed by eight bytes
/// of HMAC-SHA256 over a dedicated domain, the client IP address and that
/// expiry. Sixteen bytes is the maximum wire cookie size and gives rotation
/// state without exposing key material or depending on wall-clock time.
public struct TcpFastOpenCookie: Sendable {
  public let expiry: UInt64
  public let tag: UInt64

  public static var byteCount: Int { 16 }

  /// The cookie sixteen wire bytes spell; nil for any other length.
  public init?(_ bytes: PacketBytes) {
    guard bytes.count == 16 else { return nil }
    expiry = UInt64(long(bytes, 0)) << 32 | UInt64(long(bytes, 4))
    tag = UInt64(long(bytes, 8)) << 32 | UInt64(long(bytes, 12))
  }

  private init(expiry: UInt64, tag: UInt64) {
    self.expiry = expiry
    self.tag = tag
  }

  /// False, writing nothing, when sixteen bytes do not fit.
  public func write(to writer: inout PacketWriter) -> Bool {
    guard writer.remaining >= 16 else { return false }
    _ = writer.append(long: UInt32(truncatingIfNeeded: expiry >> 32))
    _ = writer.append(long: UInt32(truncatingIfNeeded: expiry))
    _ = writer.append(long: UInt32(truncatingIfNeeded: tag >> 32))
    _ = writer.append(long: UInt32(truncatingIfNeeded: tag))
    return true
  }

  private static let domain: InlineArray<11, UInt8> = [
    84, 97, 114, 119, 105, 110, 84, 70, 79, 118, 49,
  ]

  private static func tag(key: PacketBytes, client: NetAddress, expiry: UInt64) -> UInt64 {
    var mac = HmacSha256(key: key)
    for i in 0..<11 { mac.update(domain[i]) }
    mac.update(UInt8(client.count))
    mac.update(client)
    mac.update(quad: expiry)
    return mac.finish().quad(at: 0)
  }

  /// A fresh cookie for one exact client address, valid for `lifetime`.
  /// Nil when the lifetime is zero or would overflow the monotonic clock,
  /// or the key is empty.
  public static func issue(
    client: NetAddress, at now: UInt64, lifetime: UInt64, key: PacketBytes
  ) -> TcpFastOpenCookie? {
    guard lifetime > 0, now <= UInt64.max - lifetime, !key.isEmpty else { return nil }
    let expiry = now + lifetime
    return TcpFastOpenCookie(expiry: expiry, tag: tag(key: key, client: client, expiry: expiry))
  }

  /// Validate in constant time with respect to tag bytes. Expiry is strict:
  /// at the expiry instant the cookie is already invalid. Both rotation keys
  /// are tried because a cookie carries no key identifier; the expiry still
  /// bounds how long a previous-key cookie can survive. An empty key
  /// matches nothing.
  public func valid(
    client: NetAddress, at now: UInt64, current: PacketBytes, previous: PacketBytes?
  ) -> Bool {
    guard now < expiry else { return false }
    var matches = false
    if !current.isEmpty {
      matches = (Self.tag(key: current, client: client, expiry: expiry) ^ tag) == 0
    }
    if let previous, !previous.isEmpty {
      matches = (Self.tag(key: previous, client: client, expiry: expiry) ^ tag) == 0 || matches
    }
    return matches
  }
}
