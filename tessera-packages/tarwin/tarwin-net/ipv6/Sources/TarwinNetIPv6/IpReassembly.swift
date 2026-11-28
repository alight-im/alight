/// What became of one packet offered to fragment reassembly.
public enum IpFragmentVerdict: Equatable {
  /// A well-formed datagram that was never fragmented; nothing was written.
  case notFragment
  /// A valid fragment; no complete datagram is available yet.
  case fragment
  /// The fragment completed a datagram, which is now in the caller's writer.
  case complete
  /// The packet violates the IP encoding, or contradicts fragments held.
  case invalid
  /// A version or pre-fragment extension outside this profile.
  case unsupported
  /// The cache, or the caller's writer, cannot hold this fragment.
  case full
}

/// IP fragment reassembly before transport demultiplexing (RFC 791, RFC
/// 8200 §4.5). One instance belongs to one interface generation and runs
/// under the network worker lock.
///
/// Allocation-free (decisions NET-036, NET-040). Everything lives in words
/// the owner supplies, sized by `storageWords(maxDatagrams:)`: a keyed
/// index of the datagrams in progress (`FlowTable`) and, per datagram, one
/// record holding the whole payload area and two bitmaps over its 8-byte
/// units. A fragment costs its own length: one keyed lookup, bitmap work
/// over the units it covers and one copy, however many fragments or
/// datagrams are held. Expiry takes the oldest datagrams off a list in
/// arrival order. Copies of this value name the same storage.
///
/// A datagram is IPv4's (source, destination, protocol, identification) or
/// IPv6's (source, destination, identification). Fragments may arrive in
/// any order. An exact repeat of a fragment held changes nothing; any
/// other overlap, a fragment past the end the last fragment set, or a last
/// fragment before bytes already held discards the whole datagram.
/// `maxBytes` bounds the payload bytes held across all datagrams; a
/// fragment that would pass it is refused unless it completes its datagram.
/// A refused fragment changes nothing.
///
/// Storage layout, in 64-bit words:
///   0 payload bytes held, 1 oldest record + 1, 2 newest record + 1,
///   3...7 unused, then the index (`FlowTable` of `maxDatagrams`), then
///   `maxDatagrams` records. A record is 6 words of state (deadline; flags,
///   protocol, next-header field offset and header length; payload limit
///   and end; bytes held and highest end; older and newer record; index
///   id), 128 words marking the units received, 128 marking the units
///   where a fragment began, and the payload area: payload bytes from its
///   start, the first fragment's header at its end.
public struct IpReassembly {
  private let words: UnsafeMutableBufferPointer<UInt64>
  private let flows: FlowTable
  private let records: Int
  public let maxDatagrams: Int, maxBytes: Int, timeout: UInt64

  /// The longest datagram reassembly can produce: a writer with this much
  /// room always takes a completed datagram.
  public static var largestDatagram: Int { 65_575 }
  public static var datagramLimit: Int { 1024 }
  public static var byteLimit: Int { 16 * 1024 * 1024 }

  private static let header = 8
  private static let stateWords = 6
  private static let mapWords = 128
  private static let areaWords = (largestDatagram + 7) / 8
  private static let recordWords = stateWords + 2 * mapWords + areaWords

  private static let hasHeader: UInt64 = 1
  private static let hasEnd: UInt64 = 2

  /// Words of storage for `maxDatagrams` datagrams in progress; nil outside
  /// 1...datagramLimit.
  public static func storageWords(maxDatagrams: Int) -> Int? {
    guard maxDatagrams >= 1, maxDatagrams <= datagramLimit,
      let index = FlowTable.storageWords(capacity: maxDatagrams)
    else { return nil }
    return header + index + maxDatagrams * recordWords
  }

  /// Format `storage` as an empty cache. `key` keys the datagram index; the
  /// owner draws it from its entropy source, so a sender cannot choose
  /// identifications that share one probe run. Nil when a bound is out of
  /// range or the storage is shorter than `storageWords(maxDatagrams:)`.
  /// Only the index and the list ends are written: a record's contents are
  /// set when a datagram takes it.
  public init?(
    formatting storage: UnsafeMutableBufferPointer<UInt64>, maxDatagrams: Int = 64,
    maxBytes: Int = 1_048_576, timeout: UInt64 = 30_000_000_000, key: (UInt64, UInt64)
  ) {
    guard let needed = Self.storageWords(maxDatagrams: maxDatagrams), storage.count >= needed,
      maxBytes >= 1, maxBytes <= Self.byteLimit, timeout != 0,
      let indexWords = FlowTable.storageWords(capacity: maxDatagrams)
    else { return nil }
    // Invariant: `needed <= storage.count`, and the index and the records
    // are disjoint ranges below `needed`.
    let index = UnsafeMutableBufferPointer(
      rebasing: storage[Self.header..<Self.header + indexWords])
    guard let flows = FlowTable(formatting: index, capacity: maxDatagrams, key: key) else {
      return nil
    }
    words = storage
    self.flows = flows
    records = Self.header + indexWords
    self.maxDatagrams = maxDatagrams
    self.maxBytes = maxBytes
    self.timeout = timeout
    for i in 0..<Self.header { words[i] = 0 }
  }

  public var datagrams: Int { flows.count }
  public var bytesStored: Int { Int(words[0]) }

  // Invariant for the accessors below: `slot < maxDatagrams`, so a record
  // and every word of it lie inside the storage checked at formatting.
  private func record(_ slot: Int) -> Int { records + slot * Self.recordWords }
  private func received(_ slot: Int) -> Int { record(slot) + Self.stateWords }
  private func begun(_ slot: Int) -> Int { received(slot) + Self.mapWords }
  private func area(_ slot: Int) -> UnsafeMutableRawPointer {
    UnsafeMutableRawPointer(words.baseAddress! + begun(slot) + Self.mapWords)
  }

  private func flags(_ slot: Int) -> UInt64 { words[record(slot) + 1] }
  private func proto(_ slot: Int) -> UInt8 { UInt8(truncatingIfNeeded: flags(slot) >> 8) }
  private func nextField(_ slot: Int) -> Int { Int((flags(slot) >> 16) & 0xffff) }
  private func headerLength(_ slot: Int) -> Int { Int(flags(slot) >> 32) }
  private func payloadLimit(_ slot: Int) -> Int { Int(words[record(slot) + 2] & 0xffff_ffff) }
  private func end(_ slot: Int) -> Int { Int(words[record(slot) + 2] >> 32) }
  private func bytes(_ slot: Int) -> Int { Int(words[record(slot) + 3] & 0xffff_ffff) }
  private func highest(_ slot: Int) -> Int { Int(words[record(slot) + 3] >> 32) }

  private static func pair(_ low: Int, _ high: Int) -> UInt64 { UInt64(low) | UInt64(high) << 32 }

  /// Bits `from..<to` of word `index` of a unit bitmap.
  private static func mask(_ index: Int, _ from: Int, _ to: Int) -> UInt64 {
    let low = max(from, index * 64) - index * 64
    let high = min(to, index * 64 + 64) - index * 64
    guard low < high else { return 0 }
    let upTo: UInt64 = high == 64 ? .max : (1 << UInt64(high)) - 1
    return upTo & ~((1 << UInt64(low)) - 1)
  }

  // Invariant for the bitmap operations: `0 <= from <= to <= 8192` units
  // (payload offsets are below 65,536), inside the map's 128 words.
  private func anySet(_ map: Int, _ from: Int, _ to: Int) -> Bool {
    guard from < to else { return false }
    var index = from / 64
    while index <= (to - 1) / 64 {
      if words[map + index] & Self.mask(index, from, to) != 0 { return true }
      index += 1
    }
    return false
  }

  private func allSet(_ map: Int, _ from: Int, _ to: Int) -> Bool {
    guard from < to else { return true }
    var index = from / 64
    while index <= (to - 1) / 64 {
      let mask = Self.mask(index, from, to)
      if words[map + index] & mask != mask { return false }
      index += 1
    }
    return true
  }

  private func set(_ map: Int, _ from: Int, _ to: Int) {
    guard from < to else { return }
    var index = from / 64
    while index <= (to - 1) / 64 {
      words[map + index] |= Self.mask(index, from, to)
      index += 1
    }
  }

  /// Take `slot` off the arrival list and out of the index.
  private func discard(_ slot: Int) {
    let r = record(slot)
    let older = Int(words[r + 4] & 0xffff_ffff), newer = Int(words[r + 4] >> 32)
    if older == 0 { words[1] = UInt64(newer) } else {
      let o = record(older - 1) + 4
      words[o] = Self.pair(Int(words[o] & 0xffff_ffff), newer)
    }
    if newer == 0 { words[2] = UInt64(older) } else {
      let n = record(newer - 1) + 4
      words[n] = Self.pair(older, Int(words[n] >> 32))
    }
    words[0] -= UInt64(bytes(slot))
    guard flows.remove(words[r + 5]) == slot else {
      preconditionFailure("reassembly index disagrees with its records")
    }
  }

  /// Discard every datagram whose first fragment arrived `timeout` or more
  /// before `now`. Returns how many were discarded.
  @discardableResult
  public func expire(at now: UInt64) -> Int {
    var freed = 0
    // Every datagram waits the same time, so the list is in deadline order.
    while words[1] != 0, now >= words[record(Int(words[1]) - 1)] {
      discard(Int(words[1]) - 1)
      freed += 1
    }
    return freed
  }

  /// Offer one packet. When it completes a datagram, the whole datagram,
  /// header first and ready for transport demultiplexing, is appended to
  /// `out` and the verdict is `.complete`; nothing is written otherwise. A
  /// packet that is not a fragment is neither copied nor retained.
  public func input(_ packet: PacketBytes, at now: UInt64, into out: inout PacketWriter)
    -> IpFragmentVerdict
  {
    expire(at: now)
    guard packet.count > 0 else { return .invalid }
    switch packet[0] >> 4 {
    case 4: return input4(packet, at: now, into: &out)
    case 6: return input6(packet, at: now, into: &out)
    default: return .unsupported
    }
  }

  private func input4(_ packet: PacketBytes, at now: UInt64, into out: inout PacketWriter)
    -> IpFragmentVerdict
  {
    let headerLength: Int
    let total: Int
    switch parseIpv4Packet(packet) {
    case .unfragmented:
      return .notFragment
    case .fragment(let parsedHeaderLength, let totalLength):
      headerLength = parsedHeaderLength
      total = totalLength
    case .invalid:
      return .invalid
    case .unsupported:
      return .unsupported
    }
    let field = word(packet, 6)
    let offset = Int(field & 0x1fff) * 8
    // Until the first fragment proves the original IHL, a non-first
    // fragment cannot tighten the maximum payload extent: option copying
    // makes its own IHL smaller than the original header. The no-options
    // maximum is therefore the safe provisional bound.
    guard let source = NetAddress(packet, at: 12, family: .v4),
      let destination = NetAddress(packet, at: 16, family: .v4),
      let fragment = packet.slice(headerLength, total - headerLength)
    else { return .invalid }
    return insert(
      key: TcpFlow(
        local: destination, remote: source, localPort: UInt16(packet[9]),
        remotePort: UInt16(truncatingIfNeeded: word(packet, 4))),
      packet: packet, proto: packet[9], nextField: 0, headerLength: headerLength,
      headerSplit: headerLength, chain: nil,
      payloadLimit: offset == 0 ? 65_535 - headerLength : 65_535 - 20,
      offset: offset, fragment: fragment, more: field & 0x2000 != 0, now: now, into: &out)
  }

  private enum IPv6FirstChain {
    case chain(bytes: Int)
    case invalid
    case unsupported
  }

  /// Measure the post-fragment-header extension and upper-layer header
  /// chain that RFC 7112 requires in a first fragment. TCP's data offset
  /// and UDP's fixed header are the upper-layer evidence supported by this
  /// host profile. Only Destination Options headers may remain after the
  /// per-fragment prefix; another Hop-by-Hop, Routing or Fragment header is
  /// malformed chain evidence rather than a header to skip.
  private func firstChain6(_ packet: PacketBytes, start: Int, end: Int) -> IPv6FirstChain {
    var proto = packet[start]
    var cursor = start + 8
    while proto == 60 {
      guard end - cursor >= 2 else { return .invalid }
      let after = cursor + (Int(packet[cursor + 1]) + 1) * 8
      guard after <= end else { return .invalid }
      proto = packet[cursor]
      cursor = after
    }
    guard proto != 0, proto != 43, proto != 44, proto != 59 else { return .invalid }
    let upperBytes: Int
    switch proto {
    case 6:
      guard end - cursor >= 20 else { return .invalid }
      upperBytes = Int(packet[cursor + 12] >> 4) * 4
      guard upperBytes >= 20, upperBytes <= 60, upperBytes <= end - cursor else {
        return .invalid
      }
    case 17:
      guard end - cursor >= 8 else { return .invalid }
      upperBytes = 8
    default:
      return .unsupported
    }
    return .chain(bytes: cursor + upperBytes - (start + 8))
  }

  private func input6(_ packet: PacketBytes, at now: UInt64, into out: inout PacketWriter)
    -> IpFragmentVerdict
  {
    let start: Int
    let end: Int
    let nextField: Int
    switch parseIpv6Chain(packet) {
    case .fragment(let fragmentOffset, let payloadEnd, let nextFieldOffset):
      start = fragmentOffset
      end = payloadEnd
      nextField = nextFieldOffset
    case .transport, .noNextHeader:
      return .notFragment
    case .unsupported, .parameterProblem:
      return .unsupported
    case .invalid:
      return .invalid
    }
    guard packet[start + 1] == 0 else { return .invalid }
    let field = word(packet, start + 2)
    guard field & 6 == 0 else { return .invalid }
    let id = long(packet, start + 4)
    let first = field & 0xfff8 == 0
    let more = field & 1 != 0

    // RFC 6946: an atomic fragment is a whole datagram with a Fragment
    // header inserted, processed independently of every other fragment
    // rather than mixed into the reassembly cache. Reassembly is exactly
    // removal of those eight bytes and restoration of the preceding Next
    // Header field and payload length.
    if first, !more {
      let length = end - 8
      guard out.remaining >= length, let prefix = packet.slice(0, start),
        let rest = packet.slice(start + 8, end - start - 8)
      else { return out.remaining >= end - 8 ? .invalid : .full }
      let origin = out.count
      _ = out.append(prefix)
      _ = out.append(rest)
      out.set(origin + nextField, packet[start])
      out.set(word: origin + 4, UInt16(length - 40))
      return .complete
    }

    var chain: PacketBytes?
    var chainBytes = 0
    if first {
      switch firstChain6(packet, start: start, end: end) {
      case .chain(let bytes): chainBytes = bytes
      case .invalid: return .invalid
      case .unsupported: return .unsupported
      }
      guard chainBytes < end - start - 8,
        let chainView = packet.slice(start + 8, chainBytes)
      else { return .invalid }
      chain = chainView
    }
    guard let source = NetAddress(packet, at: 8, family: .v6),
      let destination = NetAddress(packet, at: 24, family: .v6),
      let fragment = packet.slice(start + 8 + chainBytes, end - start - 8 - chainBytes)
    else { return .invalid }
    let headerLength = start + chainBytes
    // RFC 8200 §4.5: the identification, not the next header, names the
    // datagram; the next header of the first fragment is the one used.
    // Until that fragment arrives the post-fragment header-chain length is
    // unknown, so a non-first fragment receives the loose bound and the
    // first fragment tightens it for every byte already held.
    return insert(
      key: TcpFlow(
        local: destination, remote: source, localPort: UInt16(truncatingIfNeeded: id >> 16),
        remotePort: UInt16(truncatingIfNeeded: id)),
      packet: packet, proto: packet[start], nextField: nextField,
      headerLength: headerLength, headerSplit: start, chain: chain,
      payloadLimit: first
        ? 65_535 - (headerLength - 40) : 65_535 - (start - 40),
      offset: Int(field >> 3) * 8, fragment: fragment, more: more, now: now, into: &out)
  }

  /// True when the bytes held at `offset` of `slot` equal `fragment`.
  private func holds(_ slot: Int, _ offset: Int, _ fragment: PacketBytes) -> Bool {
    // Invariant: the caller found every unit of the range received, so the
    // bytes were written and lie inside the payload area.
    let held = PacketBytes(UnsafeRawBufferPointer(start: area(slot) + offset, count: fragment.count))
    return held.equals(fragment)
  }
  /// True when the first fragment's two header pieces equal the header
  /// already stored for `slot`. The pieces are contiguous in reassembled
  /// form but separated by the Fragment header on the wire.
  private func headerMatches(
    _ slot: Int, packet: PacketBytes, split: Int, chain: PacketBytes?
  ) -> Bool {
    let chainBytes = chain?.count ?? 0
    let length = headerLength(slot)
    guard length == split + chainBytes else { return false }
    // Invariant: the first fragment stored exactly `length` bytes at the
    // end of the payload area, and `split + chainBytes` is that length.
    let stored = area(slot).advanced(by: Self.largestDatagram - length)
    var index = 0
    while index < split {
      if stored.load(fromByteOffset: index, as: UInt8.self) != packet[index] { return false }
      index += 1
    }
    if let chain {
      var at = 0
      while at < chain.count {
        if stored.load(fromByteOffset: split + at, as: UInt8.self) != chain[at] { return false }
        at += 1
      }
    }
    return true
  }

  private func insert(
    key: TcpFlow, packet: PacketBytes, proto: UInt8, nextField: Int, headerLength: Int,
    headerSplit: Int, chain: PacketBytes?, payloadLimit: Int, offset start: Int,
    fragment: PacketBytes, more: Bool, now: UInt64, into out: inout PacketWriter
  ) -> IpFragmentVerdict {
    let v6 = key.local.isV6
    let first = start == 0
    guard headerLength == headerSplit + (chain?.count ?? 0),
      fragment.count > 0, start <= payloadLimit, fragment.count <= payloadLimit - start
    else { return .invalid }
    if more, fragment.count % 8 != 0 { return .invalid }
    let end = start + fragment.count
    let slot = flows.find(key).flatMap { flows.slot(of: $0) }
    var held = 0, highest = 0
    var final = more ? -1 : end
    var haveHeader = first
    if let slot {
      // Once the first fragment has supplied the authoritative header,
      // later fragments are checked against that tighter bound rather
      // than the one their own, selectively copied, header allows.
      guard start <= self.payloadLimit(slot), fragment.count <= self.payloadLimit(slot) - start
      else { return .invalid }
      let ended = flags(slot) & Self.hasEnd != 0
      let unit = start / 8, unitEnd = (end + 7) / 8
      if anySet(received(slot), unit, unitEnd) {
        // An exact repeat covers one held fragment from its first unit to
        // its last; anything else overlaps differently.
        let lastUnit = ended && (self.end(slot) + 7) / 8 == unitEnd
        let heldEnd = lastUnit ? self.end(slot) : unitEnd * 8
        let exact =
          allSet(received(slot), unit, unitEnd) && anySet(begun(slot), unit, unit + 1)
          && !anySet(begun(slot), unit + 1, unitEnd) && end == heldEnd
          && (lastUnit || unitEnd == Self.mapWords * 64
            || !anySet(received(slot), unitEnd, unitEnd + 1)
            || anySet(begun(slot), unitEnd, unitEnd + 1))
        if exact, more != lastUnit, holds(slot, start, fragment) {
          // A repeated first fragment is exact only when the header-chain
          // bytes outside the fragmentable payload match too; those bytes
          // are not part of the overlap bitmap.
          if first, haveHeader, !headerMatches(slot, packet: packet, split: headerSplit, chain: chain) {
            discard(slot)
            return .invalid
          }
          return .fragment
        }
        discard(slot)
        return .invalid
      }
      if ended, end > self.end(slot) || !more {
        discard(slot)
        return .invalid
      }
      // A last fragment cannot end before bytes already held.
      if !more, end < self.highest(slot) {
        discard(slot)
        return .invalid
      }
      held = bytes(slot)
      highest = self.highest(slot)
      if ended { final = self.end(slot) }
      if flags(slot) & Self.hasHeader != 0 { haveHeader = true }
    }
    if first {
      // IPv4 fragmentation selectively copies options, so a non-first
      // fragment can legally arrive with a smaller IHL than the first
      // fragment. The first fragment is the only authority for the
      // reassembled header and therefore for the payload bytes the
      // original datagram may occupy. A non-first fragment may have been
      // admitted before that tighter bound was known; prove every retained
      // range against it once the first header arrives.
      if highest > payloadLimit || final > payloadLimit {
        if let slot { discard(slot) }
        return .invalid
      }
    }
    let total = held + fragment.count
    let top = max(highest, end)
    // Fragments never overlap, so bytes equal to the end and nothing past
    // it means every byte up to the end is held.
    if haveHeader, final >= 0, total == final, top == final {
      let length = (first ? headerLength : self.headerLength(slot!)) + final
      guard out.remaining >= length else { return .full }
      let origin = out.count
      if first {
        // The reassembled header is the bytes before the Fragment header
        // followed immediately by the post-fragment extension and
        // upper-layer header chain; the Fragment header itself vanishes.
        _ = out.append(packet.slice(0, headerSplit)!)
        if let chain { _ = out.append(chain) }
      } else {
        // Invariant: the header was stored at the end of the payload area
        // when the first fragment arrived.
        let stored = self.headerLength(slot!)
        _ = out.append(
          PacketBytes(
            UnsafeRawBufferPointer(
              start: area(slot!) + (Self.largestDatagram - stored), count: stored)))
      }
      if v6 {
        let field = first ? nextField : self.nextField(slot!)
        out.set(origin + field, first ? proto : self.proto(slot!))
        out.set(word: origin + 4, UInt16(length - 40))
      } else {
        let size = length - final
        out.set(word: origin + 2, UInt16(length))
        out.set(origin + 6, out.written[origin + 6] & 0x40)
        out.set(origin + 7, 0)
        out.set(word: origin + 10, 0)
        let sum = sumBytes(out.written, origin, size, 0)
        out.set(word: origin + 10, UInt16(truncatingIfNeeded: 0xffff ^ sum))
      }
      if let slot {
        // Invariant: every byte outside this fragment is held (above).
        _ = out.append(PacketBytes(UnsafeRawBufferPointer(start: area(slot), count: start)))
        _ = out.append(fragment)
        _ = out.append(
          PacketBytes(UnsafeRawBufferPointer(start: area(slot) + end, count: final - end)))
        discard(slot)
      } else {
        _ = out.append(fragment)
      }
      return .complete
    }
    guard fragment.count <= maxBytes - bytesStored else { return .full }
    let target: Int
    if let slot { target = slot } else {
      guard let id = flows.insert(key), let made = flows.slot(of: id) else { return .full }
      target = made
      let r = record(made)
      words[r] = now > UInt64.max - timeout ? UInt64.max : now + timeout
      words[r + 1] = 0
      words[r + 2] = Self.pair(payloadLimit, 0)
      words[r + 3] = 0
      words[r + 4] = Self.pair(Int(words[2]), 0)
      words[r + 5] = id
      if words[2] == 0 { words[1] = UInt64(made + 1) } else {
        let newest = record(Int(words[2]) - 1) + 4
        words[newest] = Self.pair(Int(words[newest] & 0xffff_ffff), made + 1)
      }
      words[2] = UInt64(made + 1)
      for i in 0..<2 * Self.mapWords { words[received(made) + i] = 0 }
    }
    let r = record(target)
    // Invariant: `end <= payloadLimit <= 65,535`, inside the payload area
    // and, once a header is stored, below it (the limit checks above).
    area(target).advanced(by: start).copyMemory(
      from: fragment.base.baseAddress!, byteCount: fragment.count)
    set(received(target), start / 8, (end + 7) / 8)
    set(begun(target), start / 8, start / 8 + 1)
    var state = words[r + 1]
    var limit = self.payloadLimit(target)
    if first {
      // Invariant: `headerLength + top <= largestDatagram`: the limit
      // checks above bound every held byte by the first fragment's limit.
      let storedHeader = area(target).advanced(by: Self.largestDatagram - headerLength)
      storedHeader.copyMemory(from: packet.base.baseAddress!, byteCount: headerSplit)
      if let chain {
        storedHeader.advanced(by: headerSplit).copyMemory(
          from: chain.base.baseAddress!, byteCount: chain.count)
      }
      state =
        (state & Self.hasEnd) | Self.hasHeader | UInt64(proto) << 8 | UInt64(nextField) << 16
        | UInt64(headerLength) << 32
      limit = payloadLimit
    }
    if !more { state |= Self.hasEnd }
    words[r + 1] = state
    words[r + 2] = Self.pair(limit, final >= 0 ? final : 0)
    words[r + 3] = Self.pair(total, top)
    words[0] += UInt64(fragment.count)
    return .fragment
  }
}
