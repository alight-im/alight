import TarwinNetIPv6
/// UDP output encoding (Tarwin §21.1).

/// Why a datagram of `payloadBytes` cannot be sent on `path` at all; nil
/// when it can.
private func udpRefusal(_ path: IpPath, destinationPort: UInt16, payloadBytes: Int) -> PacketWrite? {
  guard path.usable, destinationPort != 0, payloadBytes >= 0 else { return .invalid }
  let v4 = path.source.family == .v4
  if payloadBytes > 65527 || (v4 && payloadBytes > 65507) { return .tooLarge }
  if UInt32(ipHeaderLength(path.source.family) + 8 + payloadBytes) > path.mtu { return .tooLarge }
  return nil
}

/// Write only the kernel-owned IP and UDP headers of a datagram whose
/// payload is `payloadBytes` long and lives elsewhere (a scatter datagram).
/// `payloadChecksum` is the folded one's-complement sum of that payload.
///
/// `checksumOffload` encodes for a checksum-capable interface (§21.4): the
/// checksum field carries only the pseudo-header partial sum and the
/// hardware completes it over header and payload, so the payload sum is
/// not needed. The wire format the receiver validates is unchanged, only
/// who finishes it differs. Never set for software paths: a partial frame
/// is invalid wire traffic.
public func writeUdpHeader(
  _ path: IpPath, sourcePort: UInt16, destinationPort: UInt16, payloadBytes: Int,
  payloadChecksum: UInt32?, checksumOffload: Bool, to writer: inout PacketWriter
) -> PacketWrite {
  if let refusal = udpRefusal(path, destinationPort: destinationPort, payloadBytes: payloadBytes) {
    return refusal
  }
  let ip = ipHeaderLength(path.source.family)
  let udp = 8 + payloadBytes
  let pseudo = pseudoHeaderSum(
    source: path.source, destination: path.destination, transportProtocol: 17, length: udp)
  let field: UInt16
  if checksumOffload {
    // Partial contract: the folded pseudo-header sum; hardware adds the
    // header and payload sum and complements. It is never zero, because the
    // sum of a nonzero length and protocol is not.
    field = UInt16(truncatingIfNeeded: pseudo)
  } else {
    guard let payloadChecksum else { return .invalid }
    let sum = foldSum(
      UInt64(pseudo) + UInt64(sourcePort) + UInt64(destinationPort) + UInt64(udp)
        + UInt64(payloadChecksum))
    let checksum = UInt16(truncatingIfNeeded: 0xffff ^ sum)
    // A computed zero is sent as all ones: zero means "no checksum".
    field = checksum == 0 ? 0xffff : checksum
  }
  guard writer.remaining >= ip + 8 else { return .noRoom }
  // Room was proved above and the path checked, so nothing below fails.
  _ = writeIpHeader(
    source: path.source, destination: path.destination, transportProtocol: 17, hops: path.hops,
    dscp: path.dscp, payloadBytes: udp, to: &writer)
  _ = writer.append(word: sourcePort)
  _ = writer.append(word: destinationPort)
  _ = writer.append(word: UInt16(udp))
  _ = writer.append(word: field)
  return .written
}

/// Write one whole UDP packet: headers, then `payload`.
public func writeUdpPacket(
  _ path: IpPath, sourcePort: UInt16, destinationPort: UInt16, payload: PacketBytes,
  checksumOffload: Bool = false, to writer: inout PacketWriter
) -> PacketWrite {
  if let refusal = udpRefusal(path, destinationPort: destinationPort, payloadBytes: payload.count) {
    return refusal
  }
  // Ask for the whole packet's room first, so a refusal writes nothing.
  guard writer.remaining >= ipHeaderLength(path.source.family) + 8 + payload.count else {
    return .noRoom
  }
  let outcome = writeUdpHeader(
    path, sourcePort: sourcePort, destinationPort: destinationPort, payloadBytes: payload.count,
    payloadChecksum: checksumOffload ? nil : sumBytes(payload, 0, payload.count, 0),
    checksumOffload: checksumOffload, to: &writer)
  guard outcome == .written else { return outcome }
  _ = writer.append(payload)
  return .written
}
