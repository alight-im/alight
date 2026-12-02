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
private func netAreasOverlap(_ a: UInt64, _ aBytes: UInt64, _ b: UInt64, _ bBytes: UInt64)
  -> Bool
{
  if a <= b { return b - a < aBytes }
  return a - b < bBytes
}

/// header belongs to the driver, not to the sending process. Accept only
/// the current interface grant and the expected direction of this queue.
/// Scatter/gather transmit records carry the pinned vector list in
/// `scatterList`; snapshot that list once through `readVector`, validate the
/// exact payload pins, and publish those spans in wire order. The vector list
/// itself is never a device DMA span.
public func prepareNetFrame(
  _ r: borrowing RingRecord, epoch: UInt64, queue: UInt32, direction: NetDirection,
  maximum: UInt32, header: UInt64, receiveChecksum: Bool = false,
  transmitChecksum: Bool = false,
  read: (UInt64, UInt32) -> [UInt8]? = { _, _ in nil },
  readVector: (UInt64) -> NetDmaVector? = { _ in nil },
  grant: (UInt64, UInt32, Bool) -> Bool
) -> PendingNetFrame? {
  guard let f = NetFrame(record: r), f.epoch == epoch, f.queue == queue, f.direction == direction,
    f.bytes <= maximum, maximum <= 65553, direction != .receive || f.bytes == maximum,
    header <= UInt64.max - 11
  else { return nil }

  // The only transmit offload this virtio translation can satisfy is a
  // simple TCP/UDP checksum. Other ring requests are rejected rather than
  // silently dropped: dropping a checksum bit would emit a partial sum, and
  // dropping a segmentation bit would emit an oversized frame.
  guard direction == .transmit || f.offloads == 0, f.offloads & ~1 == 0 else { return nil }

  var payloadSegments: [Segment]?
  var vectors: [NetDmaVector] = []
  if f.scatterVectors != 0 {
    // TarwinNet's scatter extension encodes no contiguous base in `iova`;
    // treating zero as a frame address would be an identity-DMA failure, and
    // receive postings have no scatter encoding at all.
    guard direction == .transmit, f.iova == 0 else { return nil }
    let listBytes64 = UInt64(f.scatterVectors) * 16
    guard listBytes64 <= UInt64(UInt32.max),
      !netAreasOverlap(header, 12, f.scatterList, listBytes64),
      grant(f.scatterList, UInt32(listBytes64), false)
    else { return nil }

    var total: UInt64 = 0
    vectors.reserveCapacity(Int(f.scatterVectors))
    for index in 0..<f.scatterVectors {
      guard let vector = readVector(f.scatterList + UInt64(index) * 16), vector.bytes != 0,
        UInt64(vector.bytes) - 1 <= UInt64.max - vector.address,
        !netAreasOverlap(header, 12, vector.address, UInt64(vector.bytes))
      else { return nil }
      total += UInt64(vector.bytes)
      guard total <= UInt64(f.bytes), grant(vector.address, vector.bytes, false)
      else { return nil }
      vectors.append(vector)
    }
    guard total == UInt64(f.bytes) else { return nil }
    payloadSegments = vectors.map {
      Segment(iova: $0.address, length: $0.bytes, deviceWrites: false)
    }
  } else {
    guard f.scatterList == 0,
      !netAreasOverlap(header, 12, f.iova, UInt64(f.bytes)),
      grant(f.iova, f.bytes, direction == .receive)
    else { return nil }
  }

  var checksumStart: UInt16?
  var checksumOffset: UInt16?
  if direction == .transmit && f.offloads & 1 != 0 {
    guard transmitChecksum else { return nil }
    let prefixBytes = min(f.bytes, 94)
    let prefix: [UInt8]
    if payloadSegments == nil {
      guard let contiguous = read(f.iova, prefixBytes), contiguous.count == prefixBytes
      else { return nil }
      prefix = contiguous
    } else {
      var gathered: [UInt8] = []
      gathered.reserveCapacity(Int(prefixBytes))
      var remaining = prefixBytes
      for vector in vectors {
        guard remaining != 0 else { break }
        let take = min(remaining, vector.bytes)
        guard let part = read(vector.address, take), part.count == take else { return nil }
        gathered.append(contentsOf: part)
        remaining -= take
      }
      guard remaining == 0 else { return nil }
      prefix = gathered
    }
    guard let checksum = netTransportChecksumOffsets(prefix) else { return nil }
    checksumStart = checksum.start
    checksumOffset = checksum.offset
  }

  return PendingNetFrame(
    request: f,
    packet: NetPacket(
      header: header, frame: payloadSegments == nil ? f.iova : 0, bytes: f.bytes,
      checksumStart: checksumStart, checksumOffset: checksumOffset,
      payloadSegments: payloadSegments),
    receiveChecksum: receiveChecksum && direction == .receive)
}
