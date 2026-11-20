import TarwinIPC
import TarwinNetWire
import VirtioGuest

public struct PendingNetFrame {
  public let request: NetFrame, packet: NetPacket, receiveChecksum: Bool
  public func complete(cookie: UInt64, written: UInt32, flags: UInt8, gso: UInt8) -> NetFrameDone? {
    guard cookie == request.id else { return nil }
    let count: UInt32
    var offloads: UInt32 = 0
    var segmentSize: UInt32 = 0
    switch frameResult(
      request.direction == .receive, request.bytes, written, flags, gso,
      checksumOffload: receiveChecksum)
    {
    case .sent: count = request.bytes
    case .received(let n, let reported, let segment):
      count = n
      offloads = reported
      segmentSize = segment
    case .invalid: return nil
    }
    return NetFrameDone(
      direction: request.direction, queue: request.queue, id: request.id, epoch: request.epoch,
      bytes: count, offloads: offloads, segmentSize: segmentSize)
  }
}
/// header belongs to the driver, not to the sending process. Accept only
/// the current interface grant and the expected direction of this queue.
public func prepareNetFrame(
  _ r: borrowing RingRecord, epoch: UInt64, queue: UInt32, direction: NetDirection,
  maximum: UInt32, header: UInt64, receiveChecksum: Bool = false,
  transmitChecksum: Bool = false,
  read: (UInt64, UInt32) -> [UInt8]? = { _, _ in nil },
  grant: (UInt64, UInt32, Bool) -> Bool
) -> PendingNetFrame? {
  guard let f = NetFrame(record: r), f.epoch == epoch, f.queue == queue, f.direction == direction,
    f.bytes <= maximum, maximum <= 65553, direction != .receive || f.bytes == maximum,
    header <= UInt64.max - 11
  else { return nil }
  if f.iova >= header ? f.iova - header < 12 : header - f.iova < UInt64(f.bytes) { return nil }
  // The only transmit offload this virtio translation can satisfy is a
  // simple TCP/UDP checksum. Other ring requests are rejected rather than
  // silently dropped: dropping a checksum bit would emit a partial sum, and
  // dropping a segmentation bit would emit an oversized frame.
  guard direction == .transmit || f.offloads == 0, f.offloads & ~1 == 0 else { return nil }
  var checksumStart: UInt16?
  var checksumOffset: UInt16?
  if direction == .transmit && f.offloads & 1 != 0 {
    guard transmitChecksum else { return nil }
    let prefixBytes = min(f.bytes, 94)
    guard let prefix = read(f.iova, prefixBytes), prefix.count == prefixBytes,
      let checksum = netTransportChecksumOffsets(prefix)
    else { return nil }
    checksumStart = checksum.start
    checksumOffset = checksum.offset
  }
  guard grant(f.iova, f.bytes, direction == .receive) else { return nil }
  return PendingNetFrame(
    request: f,
    packet: NetPacket(
      header: header, frame: f.iova, bytes: f.bytes, checksumStart: checksumStart,
      checksumOffset: checksumOffset),
    receiveChecksum: receiveChecksum && direction == .receive)
}
