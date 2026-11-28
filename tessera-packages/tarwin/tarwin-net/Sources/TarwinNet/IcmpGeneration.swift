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
  offending: [UInt8], kind: IcmpErrorKind, hops: UInt8
) -> [UInt8]? {
  guard hops != 0, offending.count >= 20 else { return nil }
  let v4 = offending[0] == 0x45
  guard v4 || offending[0] >> 4 == 6 else { return nil }
  let ip: Int = v4 ? 20 : 40
  guard offending.count >= ip + 8 else { return nil }
  let proto = offending[v4 ? 9 : 6]
  // Never an error in response to an error.
  if !v4, proto == 58, [1, 2, 3, 4].contains(offending[ip]) { return nil }
  if v4, proto == 1, [3, 4, 5, 11, 12].contains(offending[ip]) { return nil }
  let width = v4 ? 4 : 16
  let a0 = v4 ? 12 : 8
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
  // Source is the original destination; destination the original source.
  for i in 0..<width {
    bytes[a0 + i] = offending[a0 + width + i]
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
