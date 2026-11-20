public struct UdpRoute: Equatable {
  public let family: IpFamily
  public let source: [UInt8]
  public let destination: [UInt8]
  public let sourcePort: UInt16
  public let destinationPort: UInt16
  public let hops: UInt8
  public let mtu: UInt32
  /// DSCP/Traffic-Class marking for the emitted header (§15.2
  /// TypeOfService). Zero default preserves pre-option wire behaviour.
  public let dscp: UInt8

  public init(
    family: IpFamily, source: [UInt8], destination: [UInt8], sourcePort: UInt16,
    destinationPort: UInt16, hops: UInt8, mtu: UInt32, dscp: UInt8 = 0
  ) {
    self.family = family
    self.source = source
    self.destination = destination
    self.sourcePort = sourcePort
    self.destinationPort = destinationPort
    self.hops = hops
    self.mtu = mtu
    self.dscp = dscp
  }
}
public enum OutputResult: Equatable {
  case invalid
  case tooLarge
  case packet([UInt8])
}

func putWord(_ bytes: inout [UInt8], _ offset: Int, _ value: UInt32) {
  bytes[offset] = UInt8((value >> 8) & 255)
  bytes[offset + 1] = UInt8(value & 255)
}

enum UdpHeaderOutput: Equatable {
  case invalid
  case tooLarge
  case header([UInt8])
}

/// Encode only the kernel-owned IP/UDP header for a scatter datagram.
/// `payloadChecksum` is the folded one's-complement sum of the referenced
/// payload bytes. With checksum offload the payload sum is unneeded because
/// hardware completes the partial pseudo-header contract.
func udpOutputHeader(
  _ route: UdpRoute, payloadBytes: Int, payloadChecksum: UInt32?, checksumOffload: Bool
) -> UdpHeaderOutput {
  let v4 = route.family == .v4
  let width: Int = v4 ? 4 : 16
  let ip: Int = v4 ? 20 : 40
  if route.source.count != width || route.destination.count != width || route.destinationPort == 0
    || route.hops == 0
  {
    return .invalid
  }
  if payloadBytes > 65527 || (v4 && payloadBytes > 65507) { return .tooLarge }
  let udp = 8 + payloadBytes
  let total = ip + udp
  if UInt32(total) > route.mtu { return .tooLarge }
  var bytes = [UInt8](repeating: 0, count: ip + 8)
  var start: Int = 8
  // DSCP is the upper six bits of the traffic class; UDP has no ECN
  // machinery here, so the low two bits remain zero.
  let trafficClass = route.dscp << 2
  if v4 {
    bytes[0] = 0x45
    bytes[1] = trafficClass
    putWord(&bytes, 2, UInt32(total))
    bytes[6] = 0x40
    bytes[8] = route.hops
    bytes[9] = 17
    start = 12
  } else {
    bytes[0] = 0x60 | (trafficClass >> 4)
    bytes[1] = (trafficClass & 0x0f) << 4
    putWord(&bytes, 4, UInt32(udp))
    bytes[6] = 17
    bytes[7] = route.hops
  }
  for i in 0..<width {
    bytes[start + i] = route.source[i]
    bytes[start + width + i] = route.destination[i]
  }
  if v4 { putWord(&bytes, 10, 0xffff ^ sumBytes(bytes, 0, 20, 0)) }
  putWord(&bytes, ip, UInt32(route.sourcePort))
  putWord(&bytes, ip + 2, UInt32(route.destinationPort))
  putWord(&bytes, ip + 4, UInt32(udp))
  let pseudo = sumBytes(bytes, start, width * 2, 0) + UInt32(udp) + 17
  if checksumOffload {
    // Partial contract: pseudo-header sum only, folded; hardware adds the
    // header+payload sum and complements. Zero is impossible here — the
    // pseudo sum of a nonzero length plus protocol is never zero.
    let partial = (pseudo & 0xffff) + (pseudo >> 16)
    putWord(&bytes, ip + 6, partial & 0xffff)
  } else {
    guard let payloadChecksum else { return .invalid }
    var sum = sumBytes(bytes, ip, 8, (pseudo & 0xffff) + (pseudo >> 16))
    sum += payloadChecksum
    sum = (sum & 0xffff) + (sum >> 16)
    let checksum = 0xffff ^ sum
    putWord(&bytes, ip + 6, checksum == 0 ? 0xffff : checksum)
  }
  return .header(bytes)
}

/// `checksumOffload` encodes for a checksum-capable interface (§21.4):
/// the checksum field carries only the pseudo-header partial sum and the
/// hardware completes it over header and payload — the wire format the
/// receiver validates is unchanged, only who finishes it differs. Never
/// set for software paths: a partial frame is invalid wire traffic.
public func udpOutput(_ route: UdpRoute, _ payload: [UInt8], checksumOffload: Bool = false) -> OutputResult {
  switch udpOutputHeader(
    route, payloadBytes: payload.count, payloadChecksum: sumBytes(payload, 0, payload.count, 0),
    checksumOffload: checksumOffload)
  {
  case .invalid: return .invalid
  case .tooLarge: return .tooLarge
  case .header(let header): return .packet(header + payload)
  }
}

