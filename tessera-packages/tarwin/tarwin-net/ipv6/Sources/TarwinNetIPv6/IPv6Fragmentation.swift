/// Outbound IPv6 fragmentation (RFC 8200 §4.5, updated by RFCs 6946,
/// 7112 and 8021). Reassembly owns the receive side; this file turns one
/// exactly formed source packet into the wire fragments a path MTU
/// requires. Fragmentation is a source-only IPv6 mechanism.
///
/// RFC 8200 divides an original packet into per-fragment headers (the
/// fixed header plus the en-route extension prefix), the remaining
/// extension headers and upper-layer header that must be in the first
/// fragment, and the fragmentable bytes after that upper-layer header.
/// The supported host profile fragments TCP and UDP packets: TCP's data
/// offset and UDP's fixed header are the upper-layer header evidence a
/// fragmenter can prove. Other upper-layer protocols are composition
/// input for a future profile rather than guessed here.
///
/// The composition chooses the identification. RFC 8200 makes uniqueness
/// a per-source/destination state fact whose lifetime depends on the
/// sender's retention policy, so a stateless codec must not guess it.
/// RFC 8021 forbids emitting an atomic fragment; a packet that fits in
/// one fragment is not fragmented at all and this plan refuses it.

private func ipv6UpperHeaderBytes(
  _ proto: UInt8, packet: PacketBytes, start: Int, end: Int
) -> Int? {
  switch proto {
  case 6:
    // TCP's data offset is the upper-layer header length. A first
    // fragment that ends before it does not satisfy RFC 7112.
    guard end - start >= 20 else { return nil }
    let bytes = Int(packet[start + 12] >> 4) * 4
    guard bytes >= 20, bytes <= 60, bytes <= end - start else { return nil }
    return bytes
  case 17:
    return end - start >= 8 ? 8 : nil
  default:
    return nil
  }
}

private struct IPv6FragmentFacts {
  let perFragmentBytes: Int
  let headerChainBytes: Int
  let fragmentableBytes: Int
  let postPerFragmentNextHeader: UInt8
  let perFragmentNextField: Int
}

/// Derive the RFC 8200 packet divisions from a validated chain. The
/// per-fragment prefix is exactly the fixed header plus all headers up to
/// and including the Routing header when one is present, otherwise the
/// Hop-by-Hop header when present, otherwise no extension headers.
private func ipv6FragmentFacts(_ packet: PacketBytes) -> IPv6FragmentFacts? {
  guard let header = IPv6Header(parsing: packet), packet.count == header.payloadEnd else {
    return nil
  }
  let transportOffset: Int
  let transportEnd: Int
  let transportProto: UInt8
  switch parseIpv6Chain(packet) {
  case .transport(let proto, let offset, let end):
    transportProto = proto
    transportOffset = offset
    transportEnd = end
  case .fragment, .noNextHeader, .unsupported, .parameterProblem, .invalid:
    return nil
  }
  guard transportEnd == packet.count,
    let upperBytes = ipv6UpperHeaderBytes(
      transportProto, packet: packet, start: transportOffset, end: transportEnd)
  else { return nil }

  // `parseIpv6Chain` has already proved the lengths and ordering. This
  // scan only classifies the same extension headers into RFC 8200's
  // per-fragment prefix. Destination Options before a Routing header are
  // physically before that Routing header and therefore inside the
  // prefix; without a Routing header they are not en-route headers.
  var next = packet[6]
  var cursor = 40
  var hopByHopEnd: Int?
  var afterHopByHop: UInt8?
  var hopByHopNextField: Int?
  var routingEnd: Int?
  var afterRouting: UInt8?
  var routingNextField: Int?
  while next == 0 || next == 43 || next == 60 {
    let after = cursor + (Int(packet[cursor + 1]) + 1) * 8
    let following = packet[cursor]
    if next == 0 {
      hopByHopEnd = after
      afterHopByHop = following
      hopByHopNextField = cursor
    }
    if next == 43 {
      routingEnd = after
      afterRouting = following
      routingNextField = cursor
      break
    }
    next = following
    cursor = after
  }
  let perFragment = (routingEnd ?? hopByHopEnd ?? 40) - 40
  let postPerFragment = routingEnd != nil ? afterRouting! : (hopByHopEnd != nil ? afterHopByHop! : packet[6])
  let headerChain = transportOffset + upperBytes - 40
  guard headerChain >= perFragment, headerChain < header.payloadBytes else { return nil }
  return IPv6FragmentFacts(
    perFragmentBytes: perFragment, headerChainBytes: headerChain,
    fragmentableBytes: header.payloadBytes - headerChain,
    postPerFragmentNextHeader: postPerFragment,
    perFragmentNextField: routingNextField ?? hopByHopNextField ?? 6)
}

/// A validated fragmentation plan for one TCP or UDP IPv6 packet. The
/// value is metadata only; `write(fragment:from:into:)` rereads the
/// packet the caller supplies, which must be the same packet the plan was
/// made from.
public struct IPv6FragmentationPlan: Equatable, Sendable {
  public let mtu: Int
  /// Bytes after the fixed IPv6 header copied into every fragment.
  public let perFragmentPayloadBytes: Int
  /// Bytes after the fixed header through the upper-layer header. The
  /// part beyond `perFragmentPayloadBytes` is present only in the first
  /// fragment, as RFC 7112 requires.
  public let headerChainPayloadBytes: Int
  /// Upper-layer payload bytes after the header chain; fragment offsets
  /// are relative to this part, not to the transport header.
  public let fragmentableBytes: Int
  /// The most fragmentable bytes in a non-first fragment, a multiple of 8.
  public let maximumFragmentBytes: Int
  /// The most fragmentable bytes in the first fragment after the whole
  /// header chain has been placed there, also a multiple of 8.
  public let firstMaximumFragmentBytes: Int
  public let fragmentCount: Int
  public let identification: UInt32
  /// The Next Header value naming the first header after the per-fragment
  /// prefix; it is the first byte of every Fragment header.
  public let postPerFragmentNextHeader: UInt8
  /// Absolute byte offset of the Next Header field changed to 44 in the
  /// per-fragment prefix (the fixed header's field when there is no prefix).
  public let perFragmentNextField: Int

  private let originalPayloadBytes: Int
  private let originalNextHeader: UInt8
  private let trafficClass: UInt8
  private let flowLabel: UInt32
  private let hopLimit: UInt8
  private let source: NetAddress
  private let destination: NetAddress

  /// Plan fragmentation of `packet`, which must be exactly one valid TCP
  /// or UDP IPv6 packet (no link padding). Nil when the packet or its
  /// upper-layer header is outside the supported profile, the MTU cannot
  /// carry the complete header chain plus one eight-byte fragment unit in
  /// the first fragment, or fragmentation would produce an atomic fragment.
  public init?(packet: PacketBytes, identification: UInt32, mtu: Int) {
    guard let header = IPv6Header(parsing: packet), packet.count == header.payloadEnd,
      mtu >= 1280, packet.count > mtu, let facts = ipv6FragmentFacts(packet)
    else { return nil }
    let nonFirstAvailable = mtu - IPv6Header.byteCount - facts.perFragmentBytes - 8
    let maximum = nonFirstAvailable & ~7
    let firstAvailable = nonFirstAvailable - (facts.headerChainBytes - facts.perFragmentBytes)
    let firstMaximum = firstAvailable & ~7
    guard maximum >= 8, firstMaximum >= 8, facts.fragmentableBytes > firstMaximum else {
      return nil
    }
    self.mtu = mtu
    perFragmentPayloadBytes = facts.perFragmentBytes
    headerChainPayloadBytes = facts.headerChainBytes
    fragmentableBytes = facts.fragmentableBytes
    maximumFragmentBytes = maximum
    firstMaximumFragmentBytes = firstMaximum
    fragmentCount = 1 + (facts.fragmentableBytes - firstMaximum + maximum - 1) / maximum
    self.identification = identification
    postPerFragmentNextHeader = facts.postPerFragmentNextHeader
    perFragmentNextField = facts.perFragmentNextField
    originalPayloadBytes = header.payloadBytes
    originalNextHeader = header.nextHeader
    trafficClass = header.trafficClass
    flowLabel = header.flowLabel
    hopLimit = header.hopLimit
    source = header.source
    destination = header.destination
  }

  /// The fragmentable-payload byte range and More Fragments bit of one
  /// fragment. Every non-final fragment is a multiple of eight bytes as
  /// RFC 8200 requires. The first fragment's range excludes the extension
  /// and upper-layer headers that precede it in that fragment packet.
  public func fragment(_ index: Int) -> (offset: Int, bytes: Int, more: Bool)? {
    guard index >= 0, index < fragmentCount else { return nil }
    let offset = index == 0 ? 0 : firstMaximumFragmentBytes + (index - 1) * maximumFragmentBytes
    let maximum = index == 0 ? firstMaximumFragmentBytes : maximumFragmentBytes
    let bytes = min(maximum, fragmentableBytes - offset)
    return (offset, bytes, offset + bytes < fragmentableBytes)
  }

  /// Write one wire fragment. False writes nothing when the packet no
  /// longer has the planned fixed-header facts, the index is outside the
  /// plan or the writer lacks room for the whole fragment. The function
  /// preflights the exact byte count, so failure never leaves a partial
  /// packet behind.
  public func write(
    fragment index: Int, from packet: PacketBytes, into writer: inout PacketWriter
  ) -> Bool {
    guard let piece = fragment(index), let header = IPv6Header(parsing: packet),
      packet.count == header.payloadEnd, header.payloadBytes == originalPayloadBytes,
      header.nextHeader == originalNextHeader, header.trafficClass == trafficClass, header.flowLabel == flowLabel,
      header.hopLimit == hopLimit, header.source == source,
      header.destination == destination
    else { return false }
    let prefixBytes = perFragmentPayloadBytes
    let middleBytes = headerChainPayloadBytes - perFragmentPayloadBytes
    let firstChainBytes = index == 0 ? middleBytes : 0
    let payloadBytes = prefixBytes + 8 + firstChainBytes + piece.bytes
    let dataStart = IPv6Header.byteCount + headerChainPayloadBytes + piece.offset
    guard writer.remaining >= IPv6Header.byteCount + payloadBytes,
      let replyHeader = IPv6Header(
        trafficClass: trafficClass, flowLabel: flowLabel, payloadBytes: payloadBytes,
        nextHeader: prefixBytes == 0 ? 44 : originalNextHeader,
        hopLimit: hopLimit, source: source, destination: destination),
      let prefix = packet.slice(IPv6Header.byteCount, prefixBytes),
      let middle = packet.slice(IPv6Header.byteCount + prefixBytes, middleBytes),
      let data = packet.slice(dataStart, piece.bytes)
    else { return false }
    let origin = writer.count
    guard replyHeader.write(into: &writer), writer.append(prefix) else { return false }
    if prefixBytes != 0 { writer.set(origin + perFragmentNextField, 44) }
    // Invariant: every append after the preflight has enough room. The
    // reserved byte and reserved fragment field bits are zero; the offset
    // field is the fragmentable byte offset in eight-byte units.
    let units = piece.offset / 8
    let field = UInt16(units << 3) | (piece.more ? 1 : 0)
    _ = writer.append(postPerFragmentNextHeader)
    _ = writer.append(0)
    _ = writer.append(word: field)
    _ = writer.append(long: identification)
    if index == 0 { _ = writer.append(middle) }
    _ = writer.append(data)
    return true
  }
}
