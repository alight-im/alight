
/// Best-effort recognition of an ICMPv6 error or redirect behind extension
/// headers. Error-origination prohibitions take precedence over extension
/// error reporting, and unlike option semantics this scan needs only header
/// lengths: it never interprets the malformed option that may have caused a
/// Parameter Problem. Truncated or unrecoverable chains are not treated as
/// recognizable errors.
private func icmp6RecognizableErrorOrRedirect(_ packet: [UInt8]) -> Bool {
  guard packet.count >= 41, packet[0] >> 4 == 6 else { return false }
  let end = min(packet.count, 40 + Int(word(packet, 4)))
  var next = packet[6]
  var start = 40
  while next == 0 || next == 43 || next == 44 || next == 60 {
    if next == 44 {
      guard start + 8 <= end else { return false }
      next = packet[start]
      start += 8
    } else {
      guard start + 2 <= end else { return false }
      let after = start + (Int(packet[start + 1]) + 1) * 8
      guard after <= end else { return false }
      next = packet[start]
      start = after
    }
  }
  guard next == 58, start < end else { return false }
  return [1, 2, 3, 4, 137].contains(packet[start])
}

/// ICMP error generation (RFC 1122 §3.2.2 / RFC 4443 §2.4): the originating
/// half of the error machinery, complementing the consumption demux.
///
/// `offending` is the original IP packet exactly as received (wire format,
/// v4 or v6). The reply quotes the original header plus payload — v4 quotes
/// header + 8 bytes minimum, v6 as much as fits the 1280-byte minimum MTU —
/// swaps source and destination, and checksums freshly. Nothing is built
/// for an offending packet that is itself an ICMP error, as both RFCs
/// require; the echo family is answerable by policy, not here.
public func icmpErrorPacket(
  offending: [UInt8], kind: IcmpErrorKind, hops: UInt8, source: [UInt8]? = nil
) -> [UInt8]? {
  guard hops != 0, offending.count >= 20 else { return nil }
  let v4 = offending[0] == 0x45
  guard v4 || offending[0] >> 4 == 6 else { return nil }
  let ip: Int = v4 ? 20 : 40
  guard offending.count >= ip + 8 else { return nil }
  let proto = offending[v4 ? 9 : 6]
  // Never an error in response to an error.
  if !v4, icmp6RecognizableErrorOrRedirect(offending) { return nil }
  if v4, proto == 1, [3, 4, 5, 11, 12].contains(offending[ip]) { return nil }
  let width = v4 ? 4 : 16
  let a0 = v4 ? 12 : 8
  var replySource = Array(offending[(a0 + width)..<(a0 + width * 2)])
  if !v4 {
    // RFC 4443 §2.2/§2.4(e.6): the reply source must be a unicast node
    // address, and a source that cannot identify one node (unspecified or
    // multicast here; anycast membership is composition knowledge) is never
    // answered. Without composition inventory a multicast/unspecified
    // original destination cannot supply a lawful source, so fail closed.
    if let source {
      guard source.count == 16, source[0] != 0xff, !source.allSatisfy({ $0 == 0 })
      else { return nil }
      replySource = source
    }
    guard replySource[0] != 0xff, !replySource.allSatisfy({ $0 == 0 }) else { return nil }
    let originalSource = Array(offending[a0..<(a0 + width)])
    guard originalSource[0] != 0xff, !originalSource.allSatisfy({ $0 == 0 }) else { return nil }
  }
  // Quoted original: v4 header + 8 payload bytes minimum; v6 as much as fits
  // the minimum-MTU envelope. The quote drives demux at the originator, so
  // more is better within the size bound.
  let quote: Int
  if v4 {
    quote = min(ip + 64, offending.count) < ip + 8 ? ip + 8 : min(ip + 64, offending.count)
  } else {
    quote = min(offending.count, 1280 - 40 - 8)
  }
  let icmp = 8 + quote
  let total = ip + icmp
  var bytes = [UInt8](repeating: 0, count: total)
  if v4 {
    bytes[0] = 0x45
    putWord(&bytes, 2, UInt32(total))
    bytes[6] = 0x40
    bytes[8] = hops
    bytes[9] = 1
  } else {
    bytes[0] = 0x60
    putWord(&bytes, 4, UInt32(icmp))
    bytes[6] = 58
    bytes[7] = hops
  }
  // Source is the original destination or composition's lawful substitute;
  // destination the original source.
  for i in 0..<width {
    bytes[a0 + i] = replySource[i]
    bytes[a0 + width + i] = offending[a0 + i]
  }
  let original = offending[0..<quote]
  var v6Source: [UInt8] = [], v6Destination: [UInt8] = []
  if !v4 {
    v6Source = Array(bytes[a0..<a0 + width])
    v6Destination = Array(bytes[a0 + width..<a0 + width * 2])
  }
  guard
    icmpErrorEncode(
      &bytes, at: ip, v6: !v4, kind: kind, original: original,
      v6Source: v6Source, v6Destination: v6Destination) != nil
  else { return nil }
  if v4 { putWord(&bytes, 10, 0xffff ^ sumBytes(bytes, 0, 20, 0)) }
  return bytes
}

/// ICMPv6 Parameter Problem generation (RFC 4443 §2.4 and RFC 8200). The
/// pointer is the invoking-packet byte offset discovered while validating
/// extension headers. Like other ICMP errors, the reply quotes as much of
/// the invoking packet as fits inside the minimum IPv6 MTU and is never a
/// response to a directly recognizable ICMP error.
public func icmp6ParameterProblemPacket(
  offending: [UInt8], code: UInt8, pointer: UInt32, hops: UInt8, source: [UInt8]? = nil
) -> [UInt8]? {
  guard hops != 0, code <= 2, offending.count >= 40, offending[0] >> 4 == 6 else { return nil }
  // Never an error in response to an error. When the offending packet has
  // extension bytes before ICMPv6, the malformed chain is precisely why this
  // error exists; the directly recognizable error case is the unsafe one to
  // answer and is rejected here.
  if icmp6RecognizableErrorOrRedirect(offending) { return nil }
  var replySource = Array(offending[24..<40])
  if let source {
    guard source.count == 16, source[0] != 0xff, !source.allSatisfy({ $0 == 0 })
    else { return nil }
    replySource = source
  }
  guard replySource[0] != 0xff, !replySource.allSatisfy({ $0 == 0 }) else { return nil }
  let originalSource = Array(offending[8..<24])
  guard originalSource[0] != 0xff, !originalSource.allSatisfy({ $0 == 0 }) else { return nil }
  let quote = min(offending.count, 1280 - 40 - 8)
  let icmp = 8 + quote
  var bytes = [UInt8](repeating: 0, count: 40 + icmp)
  bytes[0] = 0x60
  putWord(&bytes, 4, UInt32(icmp))
  bytes[6] = 58
  bytes[7] = hops
  // Source is the original destination or composition's lawful substitute;
  // destination the original source.
  for i in 0..<16 {
    bytes[8 + i] = replySource[i]
    bytes[24 + i] = offending[8 + i]
  }
  bytes[40] = 4
  bytes[41] = code
  bytes[44] = UInt8(truncatingIfNeeded: pointer >> 24)
  bytes[45] = UInt8(truncatingIfNeeded: pointer >> 16)
  bytes[46] = UInt8(truncatingIfNeeded: pointer >> 8)
  bytes[47] = UInt8(truncatingIfNeeded: pointer)
  for i in 0..<quote { bytes[48 + i] = offending[i] }
  var sum = sumBytes(bytes, 40, icmp, 0)
  sum += sumBytes(bytes, 8, 32, 0) + UInt32(icmp) + 58
  sum = (sum & 0xffff) + (sum >> 16)
  sum = (sum & 0xffff) + (sum >> 16)
  putWord(&bytes, 42, 0xffff ^ sum)
  return bytes
}
