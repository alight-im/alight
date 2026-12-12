import TarwinNetIPv6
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
///
/// What a reset answers: the fields of the offending segment it is built
/// from.
public struct TcpResetCause {
  public let source: NetAddress, destination: NetAddress
  public let sourcePort: UInt16, destinationPort: UInt16
  public let sequence: UInt32, ack: UInt32, flags: UInt8
  public let payloadCount: Int

  public init(
    source: NetAddress, destination: NetAddress, sourcePort: UInt16, destinationPort: UInt16,
    sequence: UInt32, ack: UInt32, flags: UInt8, payloadCount: Int
  ) {
    self.source = source
    self.destination = destination
    self.sourcePort = sourcePort
    self.destinationPort = destinationPort
    self.sequence = sequence
    self.ack = ack
    self.flags = flags
    self.payloadCount = payloadCount
  }

  public init(_ segment: TcpWireSegment) {
    self.init(
      source: segment.source, destination: segment.destination, sourcePort: segment.sourcePort,
      destinationPort: segment.destinationPort, sequence: segment.sequence, ack: segment.ack,
      flags: segment.flags, payloadCount: segment.payload.count)
  }
}

/// Byte length of the reset packet for `family`.
public func tcpResetLength(_ family: IpFamily) -> Int { family == .v4 ? 40 : 60 }

/// Write the reset answering `cause` at the writer's cursor. False, writing
/// nothing, when no reset is owed (the cause is itself a reset, the hop
/// limit is zero, the addresses are of different families) or it does not
/// fit.
public func writeTcpReset(
  _ cause: TcpResetCause, hops: UInt8, checksumOffload: Bool = false,
  to writer: inout PacketWriter
) -> Bool {
  guard hops != 0, cause.flags & 0x04 == 0 else { return false }  // 0x04 = RST
  guard cause.source.family == cause.destination.family else { return false }
  let total = tcpResetLength(cause.source.family)
  guard writer.remaining >= total else { return false }
  let tcp = 20
  let ip = total - tcp
  let base = writer.count
  // Room for the whole packet was proved above, so no append below fails.
  // Source and destination swapped.
  _ = writeIpHeader(
    source: cause.destination, destination: cause.source, transportProtocol: 6, hops: hops,
    payloadBytes: tcp, to: &writer)
  _ = writer.append(word: cause.destinationPort)
  _ = writer.append(word: cause.sourcePort)
  var seq: UInt32 = 0
  var ack: UInt32 = 0
  var flags: UInt8 = 0x04
  if cause.flags & 0x10 != 0 {  // incoming ACK
    seq = cause.ack
  } else {
    var consume = UInt32(truncatingIfNeeded: cause.payloadCount)
    if cause.flags & 0x02 != 0 { consume &+= 1 }  // SYN
    if cause.flags & 0x01 != 0 { consume &+= 1 }  // FIN
    ack = cause.sequence &+ consume
    flags = 0x14  // RST|ACK
  }
  _ = writer.append(long: seq)
  _ = writer.append(long: ack)
  _ = writer.append(UInt8(tcp / 4) << 4)
  _ = writer.append(flags)
  // Window zero: a reset carries no receive resources. Checksum and urgent
  // pointer follow.
  _ = writer.append(zeros: 6)
  let pseudo = pseudoHeaderSum(
    source: cause.destination, destination: cause.source, transportProtocol: 6, length: tcp)
  if checksumOffload {
    writer.set(word: base + ip + 16, UInt16(truncatingIfNeeded: pseudo))
  } else {
    let sum = sumBytes(writer.written, base + ip, tcp, pseudo)
    writer.set(word: base + ip + 16, UInt16(truncatingIfNeeded: 0xffff ^ sum))
  }
  return true
}
