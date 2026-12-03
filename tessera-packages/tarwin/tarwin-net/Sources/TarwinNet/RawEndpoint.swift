/// Raw/ICMP endpoint receive state. Raw endpoint units are transport
/// payloads below IP; NetAddress.port carries the IP protocol number. ICMP
/// endpoint units are ICMP type/code/body messages with checksum bytes
/// kernel-owned and zeroed on receive. Mailboxes are copy taps: delivery to
/// one never consumes or steals the packet from normal protocol demux.
public enum RawEndpointKind {
  case raw
  case icmp
}

public struct RawEndpointMessage {
  public let bytes: [UInt8]
  public let source: [UInt8]
  public let sourcePort: UInt16
  public let receivedAt: UInt64
}

public final class RawMailbox: EndpointPayload {
  public let koid: UInt64
  public let process: UInt64
  public let kind: RawEndpointKind
  public let family: IpFamily
  public let local: [UInt8]
  /// Raw protocol selector; zero is wildcard. ICMP is always family-fixed
  /// protocol 1 or 58 and does not use this selector.
  public let protocolNumber: UInt8
  public let interface: UInt32
  public let epoch: UInt64
  private var byteLimit: Int
  public private(set) var closed = false
  private var queue: MessageQueue
  public var count: Int { queue.count }
  public var bytesQueued: Int { queue.bytesQueued }
  public private(set) var bytesSent: UInt64 = 0
  public private(set) var bytesReceived: UInt64 = 0

  public init?(
    koid: UInt64, process: UInt64, kind: RawEndpointKind, family: IpFamily,
    local: [UInt8], protocolNumber: UInt8, interface: UInt32, epoch: UInt64,
    packets: Int, bytes: Int
  ) {
    let width = family == .v4 ? 4 : 16
    guard koid != 0, process != 0, local.count == width, interface != 0, epoch != 0,
      (1...4096).contains(packets), (0...16 * 1024 * 1024).contains(bytes)
    else { return nil }
    self.koid = koid
    self.process = process
    self.kind = kind
    self.family = family
    self.local = local
    self.protocolNumber = protocolNumber
    self.interface = interface
    self.epoch = epoch
    byteLimit = bytes
    queue = MessageQueue(packets: packets)
  }

  func acceptsIo(object: UInt64) -> Bool { object == koid && !closed }

  public func close() {
    closed = true
    queue.removeAll()
  }

  public func noteSent(bytes: Int) { bytesSent += UInt64(bytes) }
  public func noteReceived(bytes: Int) { bytesReceived += UInt64(bytes) }

  /// Live receive-byte budget mutation. Shrinking never drops queued units;
  /// it only refuses later admission until the older queue drains.
  func setReceiveBufferBytes(_ bytes: Int) { byteLimit = bytes }

  public func message(at offset: Int) -> RawEndpointMessage {
    precondition(offset >= 0 && offset < count)
    let held = queue.message(at: offset)
    return RawEndpointMessage(
      bytes: held.bytes, source: held.origin.source.bytes, sourcePort: held.origin.sourcePort,
      receivedAt: held.origin.receivedAt)
  }

  public func dequeue(deliveredBytes: Int? = nil) {
    precondition(count > 0)
    if let deliveredBytes { bytesReceived += UInt64(deliveredBytes) }
    queue.removeFirst()
  }

  /// Admit one already validated input unit. A zero-length payload still
  /// costs a packet slot; byte admission follows the datagram budget rule.
  @discardableResult
  func enqueue(_ bytes: [UInt8], source: [UInt8], sourcePort: UInt16, at now: UInt64) -> Bool {
    guard !closed, let source = NetAddress(source) else { return false }
    let origin = MessageOrigin(source: source, sourcePort: sourcePort, receivedAt: now)
    return bytes.withPacketBytes {
      queue.admit($0, origin: origin, budget: byteLimit, direct: nil) { _, _ in false }
    } == .queued
  }
}

/// Payload bounds and addresses of one IP packet after reassembly. Only
/// header-level structure is validated here; transport validity remains the
/// protocol demux's business. v4 options are part of the header and the
/// payload begins after them.
func ipPayloadView(_ packet: [UInt8]) -> (
  family: IpFamily, header: Int, end: Int, transportProtocol: UInt8, source: [UInt8], destination: [UInt8]
)? {
  guard packet.count >= 20 else { return nil }
  if packet[0] >> 4 == 4 {
    guard case .unfragmented(let header, let end) = parseIpv4Packet(packet) else { return nil }
    return (
      .v4, header, end, packet[9], Array(packet[12..<16]), Array(packet[16..<20])
    )
  }
  guard packet[0] >> 4 == 6, packet.count >= 40 else { return nil }
  // Raw units begin at the transport payload, not at the first extension
  // header. Use the same validated chain transport demux uses; otherwise a
  // padding-only Hop-by-Hop/Destination header would be misreported as both
  // the protocol number and endpoint bytes.
  guard case .transport(let upper, let offset, let end) = parseIpv6Chain(packet) else { return nil }
  return (.v6, offset, end, upper, Array(packet[8..<24]), Array(packet[24..<40]))
}
