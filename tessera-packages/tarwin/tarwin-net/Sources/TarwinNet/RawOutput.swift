import TarwinNetIPv6
/// Raw network-layer and ICMP endpoint output encoding. Raw payloads are
/// transport bytes below one kernel-owned IP header. ICMP payloads carry the
/// ICMP type, code and body with bytes 2-3 kernel-owned checksum space.

/// Why `payloadBytes` of transport cannot be sent on `path` at all; nil
/// when they can.
private func rawRefusal(_ path: IpPath, payloadBytes: Int) -> PacketWrite? {
  guard path.usable else { return .invalid }
  let ip = ipHeaderLength(path.source.family)
  if payloadBytes > 65535 - ip || UInt32(ip + payloadBytes) > path.mtu { return .tooLarge }
  return nil
}

/// Write one IP packet carrying `payload` as `transportProtocol`.
func writeRawPacket(
  _ path: IpPath, transportProtocol: UInt8, payload: PacketBytes, to writer: inout PacketWriter
) -> PacketWrite {
  if let refusal = rawRefusal(path, payloadBytes: payload.count) { return refusal }
  guard writer.remaining >= ipHeaderLength(path.source.family) + payload.count else {
    return .noRoom
  }
  // Room was proved above and the path checked, so nothing below fails.
  _ = writeIpHeader(
    source: path.source, destination: path.destination, transportProtocol: transportProtocol,
    hops: path.hops, dscp: path.dscp, payloadBytes: payload.count, to: &writer)
  _ = writer.append(payload)
  return .written
}

/// The ICMP checksum sum of a message: ICMPv6 includes the pseudo-header
/// of its enclosing packet, ICMPv4 nothing but the message. The result is
/// folded; a message that verifies sums to 0xffff.
func icmpSum(_ message: PacketBytes, source: NetAddress, destination: NetAddress) -> UInt32 {
  let pseudo =
    source.family == .v6
    ? pseudoHeaderSum(
      source: source, destination: destination, transportProtocol: 58, length: message.count)
    : 0
  return sumBytes(message, 0, message.count, pseudo)
}

/// Validate the checksum of one inbound ICMP message of the packet from
/// `source` to `destination`.
func icmpChecksumValid(_ message: PacketBytes, source: NetAddress, destination: NetAddress) -> Bool {
  guard message.count >= 4, source.family == destination.family else { return false }
  return icmpSum(message, source: source, destination: destination) == 0xffff
}

/// Write one endpoint ICMP message as a full IP packet. Bytes 2-3 of the
/// caller's message are ignored and replaced with the checksum the kernel
/// owns, exactly as UDP never exposes its checksum field to endpoints.
func writeIcmpPacket(_ path: IpPath, message: PacketBytes, to writer: inout PacketWriter)
  -> PacketWrite
{
  guard message.count >= 4 else { return .invalid }
  if let refusal = rawRefusal(path, payloadBytes: message.count) { return refusal }
  let ip = ipHeaderLength(path.source.family)
  guard writer.remaining >= ip + message.count else { return .noRoom }
  let at = writer.count + ip
  // Room was proved above and the path checked, so nothing below fails.
  _ = writeIpHeader(
    source: path.source, destination: path.destination,
    transportProtocol: path.source.family == .v6 ? 58 : 1, hops: path.hops, dscp: path.dscp,
    payloadBytes: message.count, to: &writer)
  _ = writer.append(message)
  finishIcmpChecksum(&writer, at: at, source: path.source, destination: path.destination)
  return .written
}

/// Complete the checksum of the ICMP message that runs from `at` to the
/// writer's cursor, whatever its checksum field holds.
func finishIcmpChecksum(
  _ writer: inout PacketWriter, at: Int, source: NetAddress, destination: NetAddress
) {
  writer.set(word: at + 2, 0)
  guard let message = writer.written.suffix(from: at) else { return }
  let sum = icmpSum(message, source: source, destination: destination)
  writer.set(word: at + 2, UInt16(truncatingIfNeeded: 0xffff ^ sum))
}
