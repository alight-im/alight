/// Independent packet arithmetic for the oracle and the seeds. Nothing here
/// comes from the stack under test.

func be16(_ b: [UInt8], _ at: Int) -> Int {
  at + 1 < b.count && at >= 0 ? Int(b[at]) << 8 | Int(b[at + 1]) : 0
}
func be32(_ b: [UInt8], _ at: Int) -> UInt32 { UInt32(be16(b, at)) << 16 | UInt32(be16(b, at + 2)) }

/// RFC 1071 sum of `range`, folded, starting from `initial`.
func onesSum(_ b: [UInt8], _ range: Range<Int>, _ initial: UInt32 = 0) -> UInt32 {
  var sum = UInt64(initial)
  var at = range.lowerBound
  while at + 1 < range.upperBound {
    sum += UInt64(b[at]) << 8 | UInt64(b[at + 1])
    at += 2
  }
  if at < range.upperBound { sum += UInt64(b[at]) << 8 }
  while sum >> 16 != 0 { sum = (sum & 0xffff) + (sum >> 16) }
  return UInt32(sum)
}

/// Where the transport header of a plain packet sits: IPv4 by header length,
/// IPv6 only when the fixed header names the transport directly.
struct PlainLayout {
  var v6: Bool, transport: Int, end: Int, proto: UInt8
  var addresses: Range<Int> { v6 ? 8..<40 : 12..<20 }
}
func plainLayout(_ b: [UInt8]) -> PlainLayout? {
  guard let first = b.first else { return nil }
  if first >> 4 == 4 {
    let header = Int(first & 15) * 4
    let total = be16(b, 2)
    guard b.count >= 20, header >= 20, header <= total, total <= b.count else { return nil }
    return PlainLayout(v6: false, transport: header, end: total, proto: b[9])
  }
  if first >> 4 == 6 {
    guard b.count >= 40, 40 + be16(b, 4) <= b.count else { return nil }
    return PlainLayout(v6: true, transport: 40, end: 40 + be16(b, 4), proto: b[6])
  }
  return nil
}
func transportSumValid(_ b: [UInt8], _ layout: PlainLayout) -> Bool {
  let pseudo = onesSum(b, layout.addresses) + UInt32(layout.end - layout.transport)
    + UInt32(layout.proto)
  return onesSum(b, layout.transport..<layout.end, pseudo) == 0xffff
}
func put16(_ b: inout [UInt8], _ at: Int, _ value: UInt32) {
  b[at] = UInt8(truncatingIfNeeded: value >> 8)
  b[at + 1] = UInt8(truncatingIfNeeded: value)
}

/// Rewrites the checksums a sender would have computed, so that a mutated
/// structure is judged on its structure rather than stopped at the checksum.
func repairChecksums(_ b: inout [UInt8]) {
  guard let layout = plainLayout(b) else { return }
  if !layout.v6 {
    put16(&b, 10, 0)
    put16(&b, 10, 0xffff ^ onesSum(b, 0..<layout.transport))
  }
  let field: Int
  switch layout.proto {
  case 6: field = layout.transport + 16
  case 17: field = layout.transport + 6
  default: return
  }
  guard field + 2 <= layout.end else { return }
  put16(&b, field, 0)
  let pseudo = onesSum(b, layout.addresses) + UInt32(layout.end - layout.transport)
    + UInt32(layout.proto)
  let sum = 0xffff ^ onesSum(b, layout.transport..<layout.end, pseudo)
  put16(&b, field, sum == 0 && layout.proto == 17 ? 0xffff : sum)
}

func ipv4(proto: UInt8, id: UInt16 = 7, fragment: UInt16 = 0, options: [UInt8] = [], _ body: [UInt8])
  -> [UInt8]
{
  let header = 20 + options.count
  var b = [UInt8](repeating: 0, count: header)
  b[0] = 0x40 | UInt8(header / 4)
  put16(&b, 2, UInt32(header + body.count))
  put16(&b, 4, UInt32(id))
  put16(&b, 6, UInt32(fragment))
  b[8] = 64
  b[9] = proto
  b.replaceSubrange(12..<20, with: [192, 0, 2, 9, 192, 0, 2, 1])
  b.replaceSubrange(20..<header, with: options)
  put16(&b, 10, 0xffff ^ onesSum(b, 0..<header))
  return b + body
}
func ipv6(next: UInt8, _ body: [UInt8]) -> [UInt8] {
  var b = [UInt8](repeating: 0, count: 40)
  b[0] = 0x60
  put16(&b, 4, UInt32(body.count))
  b[6] = next
  b[7] = 64
  b[8] = 0x20
  b[9] = 0x01
  b[10] = 0x0d
  b[11] = 0xb8
  b[23] = 9
  b[24] = 0x20
  b[25] = 0x01
  b[26] = 0x0d
  b[27] = 0xb8
  b[39] = 1
  return b + body
}

/// One direct-chain IPv6 fragment (RFC 8200 section 4.5): fixed header,
/// fragment header, then this fragment's bytes. `offset` is a byte offset in
/// the fragmented datagram's payload and must be a multiple of eight except
/// for the last fragment's end, which the caller controls by `more`.
func ipv6Fragment(next: UInt8, id: UInt32, offset: Int, more: Bool, _ body: [UInt8]) -> [UInt8] {
  var header = [UInt8](repeating: 0, count: 8)
  header[0] = next
  let field = UInt16((offset / 8) << 3) | (more ? 1 : 0)
  header[2] = UInt8(truncatingIfNeeded: field >> 8)
  header[3] = UInt8(truncatingIfNeeded: field)
  header[4] = UInt8(truncatingIfNeeded: id >> 24)
  header[5] = UInt8(truncatingIfNeeded: id >> 16)
  header[6] = UInt8(truncatingIfNeeded: id >> 8)
  header[7] = UInt8(truncatingIfNeeded: id)
  return ipv6(next: 44, header + body)
}
func tcpHeader(flags: UInt8, options: [UInt8] = [], payload: [UInt8] = []) -> [UInt8] {
  var b = [UInt8](repeating: 0, count: 20)
  put16(&b, 0, 40_000)
  put16(&b, 2, 443)
  put16(&b, 4, 0x0102)
  put16(&b, 6, 0x0304)
  put16(&b, 8, 0x0506)
  put16(&b, 10, 0x0708)
  b[12] = UInt8((20 + options.count) / 4) << 4
  b[13] = flags
  put16(&b, 14, 4096)
  return b + options + payload
}
func udpHeader(_ payload: [UInt8]) -> [UInt8] {
  var b = [UInt8](repeating: 0, count: 8)
  put16(&b, 0, 5353)
  put16(&b, 2, 53)
  put16(&b, 4, UInt32(8 + payload.count))
  return b + payload
}
func repaired(_ packet: [UInt8]) -> [UInt8] {
  var b = packet
  repairChecksums(&b)
  return b
}
/// An ICMP message with its checksum filled in; v6 uses the fixed test
/// addresses the harness passes to the decoder.
func icmp(type: UInt8, code: UInt8, rest: [UInt8], body: [UInt8], v6: Bool) -> [UInt8] {
  var b = [type, code, 0, 0] + rest + body
  var pseudo: UInt32 = 0
  if v6 { pseudo = onesSum(icmpV6Source + icmpV6Destination, 0..<32) + UInt32(b.count) + 58 }
  put16(&b, 2, 0xffff ^ onesSum(b, 0..<b.count, pseudo))
  return b
}
let icmpV6Source: [UInt8] = [0x20, 0x01, 0x0d, 0xb8] + [UInt8](repeating: 0, count: 11) + [9]
let icmpV6Destination: [UInt8] = [0x20, 0x01, 0x0d, 0xb8] + [UInt8](repeating: 0, count: 11) + [1]
