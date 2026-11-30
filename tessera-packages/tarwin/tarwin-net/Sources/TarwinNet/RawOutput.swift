/// Raw network-layer and ICMP endpoint output encoding. Raw payloads are
/// transport bytes below one kernel-owned IP header; the NetAddress port is
/// the IP protocol number at this endpoint layer. ICMP payloads carry the
/// ICMP type, code and body with bytes 2-3 kernel-owned checksum space.
public struct RawRoute {
  public let family: IpFamily
  public let source: [UInt8]
  public let destination: [UInt8]
  public let transportProtocol: UInt8
  public let hops: UInt8
  public let mtu: UInt32
  public let dscp: UInt8

  public init(
    family: IpFamily, source: [UInt8], destination: [UInt8], transportProtocol: UInt8,
    hops: UInt8, mtu: UInt32, dscp: UInt8 = 0
  ) {
    self.family = family
    self.source = source
    self.destination = destination
    self.transportProtocol = transportProtocol
    self.hops = hops
    self.mtu = mtu
    self.dscp = dscp
  }
}

func rawOutput(_ route: RawRoute, _ payload: [UInt8]) -> OutputResult {
  let v4 = route.family == .v4
  let width = v4 ? 4 : 16
  let ip = v4 ? 20 : 40
  guard route.source.count == width, route.destination.count == width, route.hops != 0
  else { return .invalid }
  if payload.count > 65535 - ip || UInt32(ip + payload.count) > route.mtu { return .tooLarge }
  var bytes = [UInt8](repeating: 0, count: ip + payload.count)
  let trafficClass = route.dscp << 2
  if v4 {
    bytes[0] = 0x45
    bytes[1] = trafficClass
    putWord(&bytes, 2, UInt32(bytes.count))
    bytes[6] = 0x40
    bytes[8] = route.hops
    bytes[9] = route.transportProtocol
    for i in 0..<4 {
      bytes[12 + i] = route.source[i]
      bytes[16 + i] = route.destination[i]
    }
    putWord(&bytes, 10, 0xffff ^ sumBytes(bytes, 0, 20, 0))
  } else {
    bytes[0] = 0x60 | (trafficClass >> 4)
    bytes[1] = (trafficClass & 0x0f) << 4
    putWord(&bytes, 4, UInt32(payload.count))
    bytes[6] = route.transportProtocol
    bytes[7] = route.hops
    for i in 0..<16 {
      bytes[8 + i] = route.source[i]
      bytes[24 + i] = route.destination[i]
    }
  }
  bytes.replaceSubrange(ip..<bytes.count, with: payload)
  return .packet(bytes)
}

/// Validate the checksum of one inbound ICMP message. v6 requires the
/// enclosing pseudo-header addresses; v4 needs none.
func icmpChecksumValid(_ message: ArraySlice<UInt8>, v6: Bool, source: [UInt8], destination: [UInt8]) -> Bool {
  let bytes = Array(message)
  guard bytes.count >= 4 else { return false }
  if v6 {
    guard source.count == 16, destination.count == 16 else { return false }
    var sum = sumBytes(source, 0, 16, 0) + sumBytes(destination, 0, 16, 0)
    sum += UInt32(bytes.count) + 58
    sum = (sum & 0xffff) + (sum >> 16)
    return sumBytes(bytes, 0, bytes.count, sum) == 0xffff
  }
  return sumBytes(bytes, 0, bytes.count, 0) == 0xffff
}

/// Encode one endpoint ICMP message into a full IP packet. Bytes 2-3 of the
/// caller's message are ignored and replaced with the checksum the kernel
/// owns, exactly as UDP never exposes its checksum field to endpoints.
func icmpOutput(_ route: RawRoute, _ message: [UInt8]) -> OutputResult {
  guard message.count >= 4 else { return .invalid }
  var payload = message
  payload[2] = 0
  payload[3] = 0
  let v6 = route.family == .v6
  var sum: UInt32
  if v6 {
    sum = sumBytes(route.source, 0, 16, 0) + sumBytes(route.destination, 0, 16, 0)
    sum += UInt32(payload.count) + 58
  } else {
    sum = 0
  }
  sum = sumBytes(payload, 0, payload.count, (sum & 0xffff) + (sum >> 16))
  let checksum = 0xffff ^ sum
  payload[2] = UInt8((checksum >> 8) & 0xff)
  payload[3] = UInt8(checksum & 0xff)
  let ipRoute = RawRoute(
    family: route.family, source: route.source, destination: route.destination,
    transportProtocol: v6 ? 58 : 1, hops: route.hops, mtu: route.mtu, dscp: route.dscp)
  return rawOutput(ipRoute, payload)
}
