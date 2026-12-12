import TarwinNetIPv6
/// The send side of a datagram endpoint (Tarwin §21.1, §21.2): the packets
/// it holds until its interface takes them, and the fragments of a datagram
/// the application is still adding to.
///
/// Allocation-free (decisions NET-036, NET-058). Every structure lives in
/// storage the owner supplies; a full one refuses and changes nothing.

public enum DatagramPublish { case empty, blocked, denied, published }

/// Where one datagram goes: the IP path and the two ports.
public struct DatagramPath: Equatable, Sendable {
  public let path: IpPath
  public let sourcePort: UInt16
  public let destinationPort: UInt16

  public init(path: IpPath, sourcePort: UInt16, destinationPort: UInt16) {
    self.path = path
    self.sourcePort = sourcePort
    self.destinationPort = destinationPort
  }

  /// Bytes of the IP and UDP headers on this path.
  public var headerBytes: Int { ipHeaderLength(path.source.family) + 8 }
}

/// One held packet. Its bytes are `first` followed by `second`: a packet
/// that crosses the end of the ring's bytes is in two pieces. The views are
/// of the ring's storage and stand until the ring changes.
public struct HeldPacket {
  public let route: DatagramPath
  /// The sender's transmit time (NET-047); zero for none.
  public let departure: UInt64
  public let first: PacketBytes
  public let second: PacketBytes

  public var length: Int { first.count + second.count }

  /// Append the whole packet to `writer`. False, writing nothing, when it
  /// does not fit.
  public func write(to writer: inout PacketWriter) -> Bool {
    guard length <= writer.remaining else { return false }
    return writer.append(first) && writer.append(second)
  }
}

/// A packet being written into a ring. Nothing of it is held until
/// `DatagramEgressRing.commit`; a reservation that is dropped leaves the
/// ring as it was.
public struct DatagramReservation {
  public let route: DatagramPath
  /// Payload bytes the packet was reserved for, and how many are written.
  public let payloadBytes: Int
  public fileprivate(set) var written = 0
  /// Where the packet starts in the ring's bytes, and the ring's state when
  /// it was reserved: a reservation made before another packet was held or
  /// removed is refused at commit.
  fileprivate let start: Int
  fileprivate let count: Int
  fileprivate let oldest: Int
  /// The folded one's-complement sum of the payload written so far.
  fileprivate var sum: UInt32 = 0

  fileprivate init(route: DatagramPath, payloadBytes: Int, start: Int, count: Int, oldest: Int) {
    self.route = route
    self.payloadBytes = payloadBytes
    self.start = start
    self.count = count
    self.oldest = oldest
  }

  public var length: Int { route.headerBytes + payloadBytes }
}

/// Complete UDP packets held for an endpoint's interface, oldest first: the
/// packets' bytes in a ring, with each packet's path and transmit time
/// beside it. A packet costs one slot whatever its length, and its length
/// in bytes.
///
/// Storage: `words`, sized by `storageWords(packets:)`, and `bytes`, whose
/// length is the most packet bytes the ring holds at once. Layout of the
/// words:
///   0 packets held, 1 slots, 2 the oldest packet's slot, 3 where its
///   bytes start, 4 packet bytes held, 5 the length of the bytes,
///   then eight words a slot: where the packet starts; its length in bits
///   0..<32, the source port in bits 32..<48 and the destination port in
///   bits 48..<64; the hop count in bits 0..<8, the DSCP in bits 8..<16,
///   bit 16 set for IPv6 and the path MTU in bits 32..<64; the source
///   address's high and low half; the destination's; the transmit time.
/// Copies of this value name the same storage.
public struct DatagramEgressRing {
  private let words: UnsafeMutableBufferPointer<UInt64>
  private let bytes: UnsafeMutableRawBufferPointer

  private static let header = 6
  private static let slotWords = 8

  /// The most packets and packet bytes one ring can be formatted for.
  public static var packetLimit: Int { 1 << 24 }
  public static var byteLimit: Int { 1 << 31 }

  /// Words of storage for `packets` packets; nil outside 1...packetLimit.
  public static func storageWords(packets: Int) -> Int? {
    guard packets >= 1, packets <= packetLimit else { return nil }
    return header + packets * slotWords
  }

  /// Format the storage as an empty ring of `packets` packets and
  /// `bytes.count` bytes. Nil when `words` is shorter than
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
  /// Slots not holding a packet.
  public var room: Int { packets - count }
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

  /// Copy `source` to the ring's bytes `offset` bytes after `start`,
  /// going round the end. The caller keeps the destination inside a
  /// region nothing else holds.
  private func store(_ source: PacketBytes, at start: Int, offset: Int) {
    guard source.count > 0 else { return }
    // `byteCapacity > 0`: a nonempty region was reserved in it.
    let room = pieces((start + offset) % byteCapacity, source.count)
    var first = PacketWriter(room.first)
    var second = PacketWriter(room.second)
    // Both appends fit: the pieces are exactly `source.count` bytes.
    if let a = source.slice(0, room.first.count), let b = source.suffix(from: room.first.count) {
      _ = first.append(a)
      _ = second.append(b)
    }
  }

  /// Begin a packet of `payloadBytes` on `route`. `budget` is the most
  /// packet bytes the endpoint may hold (its send buffer), which may be
  /// less than the ring's bytes. `.written` gives a reservation to write
  /// the payload into and commit; anything else changed nothing:
  /// `.invalid` and `.tooLarge` mean the datagram can never be sent on this
  /// path, `.noRoom` that the ring lacks a slot or the bytes now.
  public func reserve(_ route: DatagramPath, payloadBytes: Int, budget: Int) -> (
    outcome: PacketWrite, reservation: DatagramReservation?
  ) {
    let path = route.path
    guard path.usable, route.destinationPort != 0, payloadBytes >= 0 else {
      return (.invalid, nil)
    }
    let v4 = path.source.family == .v4
    guard payloadBytes <= (v4 ? 65507 : 65527) else { return (.tooLarge, nil) }
    let length = route.headerBytes + payloadBytes
    guard UInt32(length) <= path.mtu else { return (.tooLarge, nil) }
    guard count < packets, length <= min(budget, byteCapacity) - bytesQueued else {
      return (.noRoom, nil)
    }
    // `byteCapacity > 0` here, as a packet with a header fit.
    let start = (Int(words[3]) + bytesQueued) % byteCapacity
    return (
      .written,
      DatagramReservation(
        route: route, payloadBytes: payloadBytes, start: start, count: count,
        oldest: Int(words[2]))
    )
  }

  /// True when the ring is as it was when `reservation` was made.
  private func current(_ reservation: DatagramReservation) -> Bool {
    reservation.count == count && reservation.oldest == Int(words[2]) && count < packets
      && reservation.length <= byteCapacity - bytesQueued
      && reservation.start == (Int(words[3]) + bytesQueued) % max(byteCapacity, 1)
  }

  /// Append `payload` to the reserved packet. False, writing nothing, when
  /// it is more than the reservation has left or the ring has changed.
  public func write(_ payload: PacketBytes, to reservation: inout DatagramReservation) -> Bool {
    guard payload.count <= reservation.payloadBytes - reservation.written, current(reservation)
    else { return false }
    store(payload, at: reservation.start, offset: reservation.route.headerBytes + reservation.written)
    // RFC 1071: a piece that starts at an odd offset of the whole adds its
    // sum with the two bytes of every word exchanged.
    var piece = foldSum(UInt64(sumBytes(payload, 0, payload.count, 0)))
    if reservation.written & 1 != 0 { piece = (piece << 8 | piece >> 8) & 0xffff }
    reservation.sum = foldSum(UInt64(reservation.sum) + UInt64(piece))
    reservation.written += payload.count
    return true
  }

  /// Hold the reserved packet as the newest, to leave at `departure` (zero
  /// for no set time): its headers are written before the payload, with
  /// the checksum of what was written. False, holding nothing, when the
  /// payload is not all written or the ring has changed.
  public func commit(_ reservation: DatagramReservation, departure: UInt64) -> Bool {
    guard reservation.written == reservation.payloadBytes, current(reservation) else {
      return false
    }
    let route = reservation.route
    var scratch: (UInt64, UInt64, UInt64, UInt64, UInt64, UInt64) = (0, 0, 0, 0, 0, 0)
    let wrote = withUnsafeMutableBytes(of: &scratch) { room -> Bool in
      var header = PacketWriter(room)
      guard
        writeUdpHeader(
          route.path, sourcePort: route.sourcePort, destinationPort: route.destinationPort,
          payloadBytes: reservation.payloadBytes, payloadChecksum: reservation.sum,
          checksumOffload: false, to: &header) == .written
      else { return false }
      store(header.written, at: reservation.start, offset: 0)
      return true
    }
    guard wrote else { return false }
    let s = slot(count)
    let path = route.path
    words[s] = UInt64(reservation.start)
    words[s + 1] =
      UInt64(reservation.length) | UInt64(route.sourcePort) << 32
      | UInt64(route.destinationPort) << 48
    words[s + 2] =
      UInt64(path.hops) | UInt64(path.dscp) << 8 | (path.source.isV6 ? 1 << 16 : 0)
      | UInt64(path.mtu) << 32
    words[s + 3] = path.source.high
    words[s + 4] = path.source.low
    words[s + 5] = path.destination.high
    words[s + 6] = path.destination.low
    words[s + 7] = departure
    words[0] += 1
    words[4] += UInt64(reservation.length)
    return true
  }

  /// The packet `offset` packets after the oldest one held.
  public func packet(at offset: Int) -> HeldPacket {
    precondition(offset >= 0 && offset < count)
    let s = slot(offset)
    let length = Int(words[s + 1] & 0xffff_ffff)
    let v6 = words[s + 2] >> 16 & 1 != 0
    func address(_ at: Int) -> NetAddress {
      v6
        ? NetAddress(v6High: words[at], low: words[at + 1])
        : NetAddress(v4: UInt32(truncatingIfNeeded: words[at] >> 32))
    }
    let route = DatagramPath(
      path: IpPath(
        source: address(s + 3), destination: address(s + 5),
        hops: UInt8(truncatingIfNeeded: words[s + 2]),
        mtu: UInt32(truncatingIfNeeded: words[s + 2] >> 32),
        dscp: UInt8(truncatingIfNeeded: words[s + 2] >> 8)),
      sourcePort: UInt16(truncatingIfNeeded: words[s + 1] >> 32),
      destinationPort: UInt16(truncatingIfNeeded: words[s + 1] >> 48))
    // A held packet has headers, so `byteCapacity > 0` and its start lies
    // inside the bytes.
    let held = pieces(Int(words[s]), length)
    return HeldPacket(
      route: route, departure: words[s + 7], first: PacketBytes(UnsafeRawBufferPointer(held.first)),
      second: PacketBytes(UnsafeRawBufferPointer(held.second)))
  }

  /// The oldest packet held; nil when there is none.
  public var next: HeldPacket? { count == 0 ? nil : packet(at: 0) }

  /// Drop the oldest packet.
  public func removeFirst() {
    precondition(count > 0)
    let length = words[slot(0) + 1] & 0xffff_ffff
    words[2] = UInt64((Int(words[2]) + 1) % packets)
    words[0] -= 1
    words[4] -= length
    // An empty ring starts again at the front, so packets cross the end of
    // the bytes only under sustained load.
    words[3] = words[0] == 0 ? 0 : (words[3] + length) % UInt64(byteCapacity)
  }

  /// Drop every packet.
  public func removeAll() {
    words[0] = 0
    words[2] = 0
    words[3] = 0
    words[4] = 0
  }

  /// Move every packet into `other`, which must be empty and have room
  /// for them; this ring is then empty. False, changing nothing, otherwise.
  public func move(into other: DatagramEgressRing) -> Bool {
    guard other.count == 0, other.packets >= count, other.byteCapacity >= bytesQueued else {
      return false
    }
    var offset = 0
    var at = 0
    while offset < count {
      let from = slot(offset)
      let length = Int(words[from + 1] & 0xffff_ffff)
      let held = pieces(Int(words[from]), length)
      other.store(PacketBytes(UnsafeRawBufferPointer(held.first)), at: at, offset: 0)
      other.store(PacketBytes(UnsafeRawBufferPointer(held.second)), at: at, offset: held.first.count)
      let to = Self.header + offset * Self.slotWords
      other.words[to] = UInt64(at)
      var word = 1
      while word < Self.slotWords {
        other.words[to + word] = words[from + word]
        word += 1
      }
      at += length
      offset += 1
    }
    other.words[0] = words[0]
    other.words[4] = words[4]
    removeAll()
    return true
  }

  /// Offer the oldest packet to the interface. `permit` is asked about the
  /// packet's path first: a refused packet is dropped (`denied`). `send`
  /// takes the packet or leaves it held (`blocked`).
  public func publish(permit: (DatagramPath) -> Bool, send: (HeldPacket) -> Bool) -> DatagramPublish {
    guard let packet = next else { return .empty }
    guard permit(packet.route) else {
      removeFirst()
      return .denied
    }
    guard send(packet) else { return .blocked }
    removeFirst()
    return .published
  }
}

/// The fragments of one datagram an application is still adding to
/// (`More`): they share one destination and leave as one datagram with the
/// first fragment sent without `More`. The value holds what the fragments
/// are for and how long they are; their bytes are in storage the owner
/// passes to each call, always the same.
public struct DatagramCork: Sendable {
  public private(set) var destination: NetAddress?
  public private(set) var port: UInt16 = 0
  /// Payload bytes held. Zero with `isHeld` true is an empty fragment.
  public private(set) var length = 0

  public init() {}

  /// A fragment is held, even an empty one.
  public var isHeld: Bool { destination != nil }

  public enum Append: Equatable, Sendable {
    /// The fragment is held.
    case held
    /// Fragments for another destination are held.
    case mismatch
    /// The datagram would be longer than UDP carries.
    case tooLong
    /// The storage does not hold the fragment.
    case noRoom
    /// The synchronous fragment writer could not supply the exact bytes.
    /// Admission itself had room, but no fragment length or destination is
    /// committed in this case either.
    case writeFailed
  }

  /// The most payload one UDP datagram carries.
  public static var payloadLimit: Int { 65527 }

  /// Why `length` more bytes for `destination` cannot be added; `.held`
  /// when they can. `capacity` is the length of the storage.
  public func admits(
    _ length: Int, destination: NetAddress, port: UInt16, capacity: Int
  ) -> Append {
    if let held = self.destination, held != destination || self.port != port { return .mismatch }
    guard length >= 0, length <= Self.payloadLimit - self.length else { return .tooLong }
    return length <= capacity - self.length ? .held : .noRoom
  }

  /// Add `fragment` after the fragments held. Anything but `.held`
  /// changed nothing.
  public mutating func append(
    _ fragment: PacketBytes, destination: NetAddress, port: UInt16,
    in storage: UnsafeMutableRawBufferPointer
  ) -> Append {
    append(
      payloadBytes: fragment.count, destination: destination, port: port, in: storage
    ) { writer in
      _ = writer.append(fragment)
    }
  }

  /// Add exactly `payloadBytes` after the fragments held, written by
  /// `write` in one atomic admission decision. The decision is made before
  /// any byte is copied, so a mismatch, overflow or full cork never leaves
  /// a prefix behind. `write` must fill the whole writer it is given; the
  /// fragments and their total are caller-owned exact evidence, and an
  /// incomplete writer is an owner-invariant violation.
  public mutating func append(
    payloadBytes: Int, destination: NetAddress, port: UInt16,
    in storage: UnsafeMutableRawBufferPointer,
    write: (inout PacketWriter) -> Void
  ) -> Append {
    let outcome = admits(payloadBytes, destination: destination, port: port, capacity: storage.count)
    guard outcome == .held else { return outcome }
    // Invariant: `length + payloadBytes <= storage.count` (just checked).
    var writer = PacketWriter(
      UnsafeMutableRawBufferPointer(rebasing: storage[length..<length + payloadBytes]))
    write(&writer)
    precondition(writer.count == payloadBytes)
    self.destination = destination
    self.port = port
    length += payloadBytes
    return .held
  }

  /// Add exactly `payloadBytes` whose bytes are copied synchronously by
  /// `write`, which returns false on a fault or short copy. Admission is
  /// decided before the first byte copies; a false or short writer returns
  /// `.writeFailed` without committing destination, port or length. The
  /// uncommitted bytes may occupy storage after the held prefix, but they
  /// are unreachable and will be overwritten by the next admitted fragment.
  public mutating func appendIfWritten(
    payloadBytes: Int, destination: NetAddress, port: UInt16,
    in storage: UnsafeMutableRawBufferPointer,
    write: (inout PacketWriter) -> Bool
  ) -> Append {
    let outcome = admits(payloadBytes, destination: destination, port: port, capacity: storage.count)
    guard outcome == .held else { return outcome }
    // Invariant: `length + payloadBytes <= storage.count` (just checked).
    var writer = PacketWriter(
      UnsafeMutableRawBufferPointer(rebasing: storage[length..<length + payloadBytes]))
    guard write(&writer), writer.count == payloadBytes else { return .writeFailed }
    self.destination = destination
    self.port = port
    length += payloadBytes
    return .held
  }

  /// The fragments held, in the storage every `append` was given; nil when
  /// the storage is shorter than what is held.
  public func payload(in storage: UnsafeRawBufferPointer) -> PacketBytes? {
    PacketBytes(storage).slice(0, length)
  }

  /// Forget the fragments held.
  public mutating func clear() {
    destination = nil
    port = 0
    length = 0
  }
}
