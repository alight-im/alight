import TarwinNetIPv6
/// The receive side of a message endpoint (a datagram or raw endpoint):
/// the messages held for it, and the destinations registered before input.
///
/// Allocation-free (decisions NET-036, NET-057). Every structure lives in
/// storage the owner supplies; a full one refuses and changes nothing.

public enum DatagramAdmission { case ignored, denied, full, queued, reassembling }

/// Where a message came from and when.
public struct MessageOrigin: Equatable, Sendable {
  public let source: NetAddress
  public let sourcePort: UInt16
  public let receivedAt: UInt64

  public init(source: NetAddress, sourcePort: UInt16, receivedAt: UInt64) {
    self.source = source
    self.sourcePort = sourcePort
    self.receivedAt = receivedAt
  }
}

/// One held message. Its payload is `first` followed by `second`: a
/// message that crosses the end of the ring's bytes is in two pieces. The
/// views are of the ring's storage and stand until the ring changes.
public struct HeldMessage {
  public let origin: MessageOrigin
  public let first: PacketBytes
  public let second: PacketBytes

  public var length: Int { first.count + second.count }

  /// Append the first `length` payload bytes to `writer`. False, writing
  /// nothing, when they do not fit or the message is shorter.
  public func write(prefix length: Int, to writer: inout PacketWriter) -> Bool {
    guard length >= 0, length <= self.length, length <= writer.remaining else { return false }
    let head = min(length, first.count)
    // Both slices lie inside their views: `head <= first.count` and
    // `length - head <= second.count`.
    guard let a = first.slice(0, head), let b = second.slice(0, length - head) else { return false }
    return writer.append(a) && writer.append(b)
  }
}

/// Messages held for an endpoint, oldest first: whole payloads in a ring of
/// bytes, with each message's origin beside it. A message costs one slot
/// whatever its length, and its length in bytes.
///
/// Storage: `words`, sized by `storageWords(packets:)`, and `bytes`, whose
/// length is the most payload the ring holds at once. Layout of the words:
///   0 messages held, 1 slots, 2 the oldest message's slot, 3 where its
///   payload starts in the bytes, 4 payload bytes held, 5 the length of
///   the bytes,
///   then five words a slot: where the payload starts; its length in bits
///   0..<32, the source port in bits 32..<48 and bit 48 set for an IPv6
///   source; the source address's high and low half; the receive time.
/// Copies of this value name the same storage.
public struct MessageRing {
  private let words: UnsafeMutableBufferPointer<UInt64>
  private let bytes: UnsafeMutableRawBufferPointer

  private static let header = 6
  private static let slotWords = 5

  /// The most messages and payload bytes one ring can be formatted for.
  public static var packetLimit: Int { 1 << 24 }
  public static var byteLimit: Int { 1 << 31 }

  /// Words of storage for `packets` messages; nil outside 1...packetLimit.
  public static func storageWords(packets: Int) -> Int? {
    guard packets >= 1, packets <= packetLimit else { return nil }
    return header + packets * slotWords
  }

  /// Format the storage as an empty ring of `packets` messages and
  /// `bytes.count` payload bytes. Nil when `words` is shorter than
  /// `storageWords(packets:)` or `bytes` longer than `byteLimit`.
  public init?(
    formatting words: UnsafeMutableBufferPointer<UInt64>, bytes: UnsafeMutableRawBufferPointer,
    packets: Int
  ) {
    guard let needed = Self.storageWords(packets: packets), words.count >= needed,
      bytes.count <= Self.byteLimit
    else { return nil }
    self.words = words
    self.bytes = bytes
    for i in 0..<Self.header { words[i] = 0 }
    words[1] = UInt64(packets)
    words[5] = UInt64(bytes.count)
  }

  /// Use storage a ring was formatted in. Nil when the header does not
  /// describe a ring that fits it.
  public init?(
    attaching words: UnsafeMutableBufferPointer<UInt64>, bytes: UnsafeMutableRawBufferPointer
  ) {
    guard words.count >= Self.header, words[1] >= 1, words[1] <= UInt64(Self.packetLimit),
      let needed = Self.storageWords(packets: Int(words[1])), words.count >= needed,
      words[5] == UInt64(bytes.count), bytes.count <= Self.byteLimit,
      words[0] <= words[1], words[2] < words[1], words[4] <= words[5],
      words[3] < max(words[5], 1)
    else { return nil }
    self.words = words
    self.bytes = bytes
  }

  public var count: Int { Int(words[0]) }
  public var packets: Int { Int(words[1]) }
  public var bytesQueued: Int { Int(words[4]) }
  public var byteCapacity: Int { Int(words[5]) }

  // Invariant for the accessors below: the oldest slot is below `packets`
  // and `count <= packets` (kept by every mutation, checked on attach), so
  // a slot computed modulo `packets` lies inside the words.
  private func slot(_ offset: Int) -> Int {
    Self.header + ((Int(words[2]) + offset) % packets) * Self.slotWords
  }

  /// The `length` bytes at `start` in the ring, as the piece up to the
  /// ring's end and the piece from its start. The caller keeps
  /// `start < byteCapacity` and `length <= byteCapacity`.
  private func pieces(_ start: Int, _ length: Int) -> (
    first: UnsafeMutableRawBufferPointer, second: UnsafeMutableRawBufferPointer
  ) {
    let head = min(length, byteCapacity - start)
    // Invariant: `start + head <= byteCapacity` and
    // `length - head <= start`, both inside `bytes`.
    return (
      UnsafeMutableRawBufferPointer(rebasing: bytes[start..<start + head]),
      UnsafeMutableRawBufferPointer(rebasing: bytes[0..<length - head])
    )
  }

  /// Hold `payload` as the newest message. False, changing nothing, when
  /// every slot is taken or the payload does not fit the bytes left.
  public func append(_ payload: PacketBytes, origin: MessageOrigin) -> Bool {
    appendImpl(payload, origin: origin, zeroIcmpChecksum: false)
  }

  /// Hold one ICMP message as the newest message with its checksum field
  /// zeroed as it enters endpoint memory. Raw packet bytes remain immutable;
  /// the checksum is kernel-owned evidence rather than endpoint payload.
  /// False, changing nothing, under exactly the admission rule of `append`.
  public func appendZeroingIcmpChecksum(_ payload: PacketBytes, origin: MessageOrigin) -> Bool {
    appendImpl(payload, origin: origin, zeroIcmpChecksum: true)
  }

  private static func zeroByte(
    _ first: UnsafeMutableRawBufferPointer, _ second: UnsafeMutableRawBufferPointer, at: Int
  ) {
    if at < first.count {
      // Invariant: `at` was just checked inside the first piece.
      first.storeBytes(of: 0, toByteOffset: at, as: UInt8.self)
    } else if at - first.count < second.count {
      // Invariant: the rebased index was just checked inside the second piece.
      second.storeBytes(of: 0, toByteOffset: at - first.count, as: UInt8.self)
    }
  }

  private func appendImpl(
    _ payload: PacketBytes, origin: MessageOrigin, zeroIcmpChecksum: Bool
  ) -> Bool {
    guard count < packets, payload.count <= byteCapacity - bytesQueued else { return false }
    var start = 0
    if payload.count > 0 {
      // `byteCapacity > 0` here, as a nonempty payload fit.
      start = (Int(words[3]) + bytesQueued) % byteCapacity
      let room = pieces(start, payload.count)
      var first = PacketWriter(room.first)
      var second = PacketWriter(room.second)
      // Both appends fit: the pieces are exactly `payload.count` bytes.
      if let a = payload.slice(0, room.first.count), let b = payload.suffix(from: room.first.count) {
        _ = first.append(a)
        _ = second.append(b)
      }
      if zeroIcmpChecksum {
        Self.zeroByte(room.first, room.second, at: 2)
        Self.zeroByte(room.first, room.second, at: 3)
      }
    }
    let s = slot(count)
    words[s] = UInt64(start)
    words[s + 1] =
      UInt64(payload.count) | UInt64(origin.sourcePort) << 32 | (origin.source.isV6 ? 1 << 48 : 0)
    words[s + 2] = origin.source.high
    words[s + 3] = origin.source.low
    words[s + 4] = origin.receivedAt
    words[0] += 1
    words[4] += UInt64(payload.count)
    return true
  }

  /// The message `offset` messages after the oldest one held.
  public func message(at offset: Int) -> HeldMessage {
    precondition(offset >= 0 && offset < count)
    let s = slot(offset)
    let length = Int(words[s + 1] & 0xffff_ffff)
    let source =
      words[s + 1] >> 48 & 1 != 0
      ? NetAddress(v6High: words[s + 2], low: words[s + 3])
      : NetAddress(v4: UInt32(truncatingIfNeeded: words[s + 2] >> 32))
    let origin = MessageOrigin(
      source: source, sourcePort: UInt16(truncatingIfNeeded: words[s + 1] >> 32),
      receivedAt: words[s + 4])
    let held = pieces(length == 0 ? 0 : Int(words[s]), length)
    return HeldMessage(
      origin: origin, first: PacketBytes(UnsafeRawBufferPointer(held.first)),
      second: PacketBytes(UnsafeRawBufferPointer(held.second)))
  }

  /// Drop the oldest message.
  public func removeFirst() {
    precondition(count > 0)
    let length = words[slot(0) + 1] & 0xffff_ffff
    words[2] = UInt64((Int(words[2]) + 1) % packets)
    words[0] -= 1
    words[4] -= length
    // An empty ring starts again at the front, so messages cross the end
    // of the bytes only under sustained load.
    words[3] = words[0] == 0 || byteCapacity == 0 ? 0 : (words[3] + length) % UInt64(byteCapacity)
  }

  /// Drop every message.
  public func removeAll() {
    words[0] = 0
    words[2] = 0
    words[3] = 0
    words[4] = 0
  }

  /// Whether any byte of this ring's payload storage lies inside `other`'s.
  /// Zero-length storage shares nothing.
  func sharesByteStorage(with other: MessageRing) -> Bool {
    guard bytes.count > 0, other.bytes.count > 0,
      let first = bytes.baseAddress, let second = other.bytes.baseAddress
    else { return false }
    let a = UInt(bitPattern: first)
    let b = UInt(bitPattern: second)
    if a <= b { return b - a < UInt(bytes.count) }
    return a - b < UInt(other.bytes.count)
  }

  /// Move every message into `other`, which must be empty, have room for
  /// them and own disjoint byte storage. False, changing nothing,
  /// otherwise. This ring is empty afterwards.
  public func move(into other: MessageRing) -> Bool {
    guard other.count == 0, other.packets >= count, other.byteCapacity >= bytesQueued,
      other.words.baseAddress != words.baseAddress, !sharesByteStorage(with: other)
    else { return false }
    var offset = 0
    while offset < count {
      let held = message(at: offset)
      let s = other.slot(offset)
      let start = other.bytesQueued
      let room = other.pieces(start, held.length)
      // `other` was empty, so its payload starts at the front and never
      // wraps: `room.first` is the whole message.
      var writer = PacketWriter(room.first)
      _ = writer.append(held.first)
      _ = writer.append(held.second)
      let mine = slot(offset)
      other.words[s] = UInt64(start)
      for i in 1..<Self.slotWords { other.words[s + i] = words[mine + i] }
      other.words[0] += 1
      other.words[4] += UInt64(held.length)
      offset += 1
    }
    removeAll()
    return true
  }
}

/// What became of one registered destination.
public struct DirectCompletion: Equatable, Sendable {
  public let token: UInt64
  /// Payload bytes written to the destination; zero after a fault.
  public let bytes: Int
  /// The message was longer than the destination.
  public let truncated: Bool
  /// The destination could not be written. The message is consumed.
  public let fault: Bool
  public let origin: MessageOrigin
}

/// Destinations registered on an endpoint before input, and the outcomes
/// of those input has filled. A registration is one-shot: input takes it
/// out before writing, so a fault can never write twice; it then stands as
/// a completion until its operation takes it. A registration and its
/// completion use one entry, so `capacity` bounds registrations and
/// untaken completions together.
///
/// Posting, withdrawing and taking a completion are one index lookup. Input
/// takes the oldest registration that holds the message whole, walking the
/// registrations in the order they were posted; when none does, the oldest
/// one takes the truncation.
///
/// Storage layout, in 64-bit words:
///   0 capacity, 1 registrations, 2 completions, 3 oldest registration,
///   4 newest registration, 5 first free entry, 6 where the index starts,
///   7 unused,
///   then `capacity` entries of eight words: the token (a free entry keeps
///   the next free one here); the state in bits 0..<2 (0 free, 1
///   registered, 2 completed), truncation in bit 2, a fault in bit 3, an
///   IPv6 source in bit 4 and the source port in bits 16..<32; the
///   destination's capacity, or once completed the bytes written; the
///   registrations before and after it; the source address's high and low
///   half; the receive time;
///   then the index (`WordMap`: token to entry). An entry is named by its
///   number plus one; zero names none.
/// Copies of this value name the same storage.
public struct DirectReceiveList {
  private let words: UnsafeMutableBufferPointer<UInt64>
  private let byToken: WordMap

  private static let header = 8
  private static let entryWords = 8

  /// The largest capacity one list can be formatted with.
  public static var capacityLimit: Int { 1 << 24 }

  /// Words of storage for `capacity` entries; nil outside 1...capacityLimit.
  public static func storageWords(capacity: Int) -> Int? {
    guard capacity >= 1, capacity <= capacityLimit,
      let index = WordMap.storageWords(capacity: capacity, valueWords: 1)
    else { return nil }
    return header + capacity * entryWords + index
  }

  /// Format `storage` as an empty list. Nil when it is shorter than
  /// `storageWords(capacity:)`.
  public init?(formatting storage: UnsafeMutableBufferPointer<UInt64>, capacity: Int) {
    guard let needed = Self.storageWords(capacity: capacity), storage.count >= needed else {
      return nil
    }
    let indexAt = Self.header + capacity * Self.entryWords
    // Invariant: the range lies inside `needed <= storage.count` words.
    guard
      let byToken = WordMap(
        formatting: UnsafeMutableBufferPointer(rebasing: storage[indexAt..<needed]),
        capacity: capacity, valueWords: 1)
    else { return nil }
    words = storage
    self.byToken = byToken
    for i in 0..<Self.header { words[i] = 0 }
    words[0] = UInt64(capacity)
    words[6] = UInt64(indexAt)
    for index in 0..<capacity {
      let e = Self.header + index * Self.entryWords
      for i in 0..<Self.entryWords { words[e + i] = 0 }
      words[e] = index + 1 < capacity ? UInt64(index + 2) : 0
    }
    words[5] = 1
  }

  /// Use `storage` a list was formatted in. Nil when its header does not
  /// describe a list that fits the storage.
  public init?(attaching storage: UnsafeMutableBufferPointer<UInt64>) {
    guard storage.count >= Self.header, storage[0] >= 1, storage[0] <= UInt64(Self.capacityLimit),
      let needed = Self.storageWords(capacity: Int(storage[0])), storage.count >= needed,
      storage[6] == UInt64(Self.header + Int(storage[0]) * Self.entryWords),
      storage[1] <= storage[0], storage[2] <= storage[0] - storage[1],
      storage[3] <= storage[0], storage[4] <= storage[0], storage[5] <= storage[0],
      let byToken = WordMap(
        attaching: UnsafeMutableBufferPointer(rebasing: storage[Int(storage[6])..<needed])),
      byToken.capacity == Int(storage[0]), byToken.valueWords == 1
    else { return nil }
    words = storage
    self.byToken = byToken
  }

  public var capacity: Int { Int(words[0]) }
  /// Destinations input has not filled.
  public var registered: Int { Int(words[1]) }
  /// Outcomes no operation has taken.
  public var completed: Int { Int(words[2]) }

  // Invariant for the accessors below: an entry name is 1...capacity (the
  // free list, the registration list and the index hold nothing else), so
  // its words lie inside the storage.
  private func entry(_ name: UInt64) -> Int {
    precondition(name >= 1 && name <= words[0])
    return Self.header + (Int(name) - 1) * Self.entryWords
  }

  private func name(of token: UInt64) -> UInt64? {
    guard let position = byToken.position(of: token) else { return nil }
    return byToken[position, 0]
  }

  private func unlink(_ name: UInt64) {
    let e = entry(name)
    let before = words[e + 3]
    let after = words[e + 4]
    if before == 0 { words[3] = after } else { words[entry(before) + 4] = after }
    if after == 0 { words[4] = before } else { words[entry(after) + 3] = before }
    words[1] -= 1
  }

  private func free(_ name: UInt64, token: UInt64) {
    _ = byToken.remove(token)
    let e = entry(name)
    words[e] = words[5]
    words[e + 1] = 0
    words[5] = name
  }

  /// Register a destination of `capacity` bytes under `token`. False,
  /// changing nothing, for a zero token, a negative capacity, a token
  /// already registered or completed, or a full list.
  public func post(token: UInt64, capacity: Int) -> Bool {
    guard token != 0, capacity >= 0, words[5] != 0, !byToken.contains(token),
      let position = byToken.insert(token)
    else { return false }
    let name = words[5]
    let e = entry(name)
    words[5] = words[e]
    byToken[position, 0] = name
    words[e] = token
    words[e + 1] = 1
    words[e + 2] = UInt64(capacity)
    words[e + 3] = words[4]
    words[e + 4] = 0
    if words[4] == 0 { words[3] = name } else { words[entry(words[4]) + 4] = name }
    words[4] = name
    words[1] += 1
    return true
  }

  /// Withdraw a registration input has not filled. False when `token`
  /// names none: a filled one reports through `takeCompletion`.
  public func withdraw(token: UInt64) -> Bool {
    guard let name = name(of: token), words[entry(name) + 1] & 3 == 1 else { return false }
    unlink(name)
    free(name, token: token)
    return true
  }

  /// Hand a message of `length` bytes to a registration: the oldest whose
  /// destination holds it whole, or the oldest of all, which truncates.
  /// `fill(token, count)` writes the first `count` payload bytes to that
  /// destination; false is a fault, which consumes the message with the
  /// registration. False, calling nothing, when nothing is registered.
  public func complete(
    length: Int, origin: MessageOrigin, fill: (UInt64, Int) -> Bool
  ) -> Bool {
    var name = words[3]
    guard name != 0 else { return false }
    var cursor = name
    while cursor != 0 {
      let e = entry(cursor)
      if words[e + 2] >= UInt64(length) {
        name = cursor
        break
      }
      cursor = words[e + 4]
    }
    let e = entry(name)
    let count = min(Int(words[e + 2]), length)
    unlink(name)
    let copied = fill(words[e], count)
    words[e + 1] =
      2 | (count < length ? 4 : 0) | (copied ? 0 : 8) | (origin.source.isV6 ? 16 : 0)
      | UInt64(origin.sourcePort) << 16
    words[e + 2] = copied ? UInt64(count) : 0
    words[e + 5] = origin.source.high
    words[e + 6] = origin.source.low
    words[e + 7] = origin.receivedAt
    words[2] += 1
    return true
  }

  /// Take the outcome of the registration `token`; nil while it is
  /// unfilled or when `token` names none.
  public func takeCompletion(token: UInt64) -> DirectCompletion? {
    guard let name = name(of: token) else { return nil }
    let e = entry(name)
    let state = words[e + 1]
    guard state & 3 == 2 else { return nil }
    let source =
      state & 16 != 0
      ? NetAddress(v6High: words[e + 5], low: words[e + 6])
      : NetAddress(v4: UInt32(truncatingIfNeeded: words[e + 5] >> 32))
    let completion = DirectCompletion(
      token: token, bytes: Int(words[e + 2]), truncated: state & 4 != 0, fault: state & 8 != 0,
      origin: MessageOrigin(
        source: source, sourcePort: UInt16(truncatingIfNeeded: state >> 16),
        receivedAt: words[e + 7]))
    words[2] -= 1
    free(name, token: token)
    return completion
  }

  /// Forget every registration and completion.
  public func removeAll() {
    var name = words[3]
    while name != 0 {
      let e = entry(name)
      let next = words[e + 4]
      unlink(name)
      free(name, token: words[e])
      name = next
    }
    // Completions are on no list: find them in the entries.
    var index: UInt64 = 1
    while words[2] != 0 && index <= words[0] {
      let e = entry(index)
      if words[e + 1] & 3 == 2 {
        words[2] -= 1
        free(index, token: words[e])
      }
      index += 1
    }
  }
}

/// Admit one validated message to an endpoint's receive side. `budget` is
/// the endpoint's receive buffer: the message is refused (`full`) when its
/// payload exceeds what the budget leaves beside the bytes already held,
/// also when a registered destination would take it, since a direct fill
/// changes where bytes land, never which messages the endpoint admits. A
/// registered destination is filled through `fill(token, bytes)`;
/// otherwise the message is held in `ring`, or refused when the ring has
/// no slot or bytes for it.
public func admitMessage(
  _ payload: PacketBytes, origin: MessageOrigin, budget: Int, ring: MessageRing,
  direct: DirectReceiveList?, fill: (UInt64, PacketBytes) -> Bool
) -> DatagramAdmission {
  guard payload.count <= budget - ring.bytesQueued else { return .full }
  if let direct,
    direct.complete(
      length: payload.count, origin: origin,
      fill: { token, count in payload.slice(0, count).map { fill(token, $0) } ?? false })
  {
    return .queued
  }
  return ring.append(payload, origin: origin) ? .queued : .full
}
