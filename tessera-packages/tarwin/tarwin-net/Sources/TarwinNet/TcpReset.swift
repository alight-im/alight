/// TCP reset generation (RFC 793 §3.4, RFC 5961): the reply to a segment
/// that matches no connection and no listener. Never a reset in response to
/// a reset. Sequence values follow the RFC exactly: an incoming ACK's
/// acknowledgement number becomes the reset's sequence; otherwise the
/// reset acknowledges the incoming sequence space (data plus SYN/FIN)
/// with sequence zero.
/// `checksumOffload` is the transmitting interface's checksum-offload
/// capability: with it, the checksum field carries the pseudo-header sum
/// partial exactly as connection output does (TcpConnection.encode), and
/// the hardware finishes the sum; without it the full checksum is completed
/// in software.
public func tcpResetPacket(_ segment: TcpSegment, hops: UInt8, checksumOffload: Bool = false)
  -> [UInt8]?
{
  guard hops != 0, segment.flags & 0x04 == 0 else { return nil } // 0x04 = RST
  let v4 = segment.family == .v4
  let width = v4 ? 4 : 16
  guard segment.source.count == width, segment.destination.count == width else { return nil }
  let ip = v4 ? 20 : 40
  let tcp = 20
  let total = ip + tcp
  var b = [UInt8](repeating: 0, count: total)
  let addr = v4 ? 12 : 8
  if v4 {
    b[0] = 0x45
    putWord(&b, 2, UInt32(total))
    b[6] = 0x40
    b[8] = hops
    b[9] = 6
  } else {
    b[0] = 0x60
    putWord(&b, 4, UInt32(tcp))
    b[6] = 6
    b[7] = hops
  }
  // source/destination swapped
  b.replaceSubrange(addr..<addr + width, with: segment.destination)
  b.replaceSubrange(addr + width..<addr + width * 2, with: segment.source)
  if v4 { putWord(&b, 10, 0xffff ^ sumBytes(b, 0, 20, 0)) }
  putWord(&b, ip, UInt32(segment.destinationPort))
  putWord(&b, ip + 2, UInt32(segment.sourcePort))
  var seq: UInt32 = 0, ack: UInt32 = 0, flags: UInt8 = 0x04
  if segment.flags & 0x10 != 0 { // incoming ACK
    seq = segment.ack
  } else {
    var consume = UInt32(segment.payload.count)
    if segment.flags & 0x02 != 0 { consume &+= 1 } // SYN
    if segment.flags & 0x01 != 0 { consume &+= 1 } // FIN
    ack = segment.sequence &+ consume
    flags = 0x14 // RST|ACK
  }
  putWord(&b, ip + 4, seq >> 16)
  putWord(&b, ip + 6, seq)
  putWord(&b, ip + 8, ack >> 16)
  putWord(&b, ip + 10, ack)
  b[ip + 12] = UInt8(tcp / 4) << 4
  b[ip + 13] = flags
  // window zero: a reset carries no receive resources
  let pseudo = sumBytes(b, addr, width * 2, 0) + UInt32(tcp) + 6
  if checksumOffload {
    putWord(&b, ip + 16, (pseudo & 0xffff) + (pseudo >> 16) & 0xffff)
  } else {
    putWord(&b, ip + 16, 0xffff ^ sumBytes(b, ip, tcp, (pseudo & 0xffff) + (pseudo >> 16)))
  }
  return b
}
