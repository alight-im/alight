import TarwinIPC
import TarwinNetWire
import VirtioGuest

public struct PendingNetFrame {
  public let request: NetFrame, packet: NetPacket, receiveChecksum: Bool
  public let receiveSegmentation: NetReceiveSegmentationCapabilities

  public func complete(
    cookie: UInt64, written: UInt32, flags: UInt8, gso: UInt8,
    segmentBytes: UInt16 = 0, bufferCount: UInt16 = 1,
    receiveFrameByteAt: ((Int) -> UInt8?)? = nil
  ) -> NetFrameDone? {
    guard cookie == request.id else { return nil }
    let count: UInt32
    var offloads: UInt32 = 0
    var segmentSize: UInt32 = 0
    switch frameResult(
      request.direction == .receive, request.bytes, written, flags, gso,
      checksumOffload: receiveChecksum, receiveSegmentation: receiveSegmentation,
      segmentBytes: segmentBytes, bufferCount: bufferCount,
      receiveFrameByteAt: receiveFrameByteAt)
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

  /// Complete from the exact virtio receive header. Only the modern base
  /// header exists in this negotiation: hash-report extension bytes are not
  /// present because HASH_REPORT is not negotiated.
  public func complete(
    cookie: UInt64, written: UInt32, receiveHeader header: NetReceiveHeader,
    receiveFrameByteAt: ((Int) -> UInt8?)? = nil
  ) -> NetFrameDone? {
    complete(
      cookie: cookie, written: written, flags: header.flags, gso: header.gsoType,
      segmentBytes: header.segmentBytes, bufferCount: header.bufferCount,
      receiveFrameByteAt: receiveFrameByteAt)
  }
}
private func netAreasOverlap(_ a: UInt64, _ aBytes: UInt64, _ b: UInt64, _ bBytes: UInt64)
  -> Bool
{
  if a <= b { return b - a < aBytes }
  return a - b < bBytes
}

/// Logical frame bytes for checksum parsing. Reads are cached in 64-byte
/// header chunks; scatter chunks translate their logical offsets through the
/// vector cursor without materializing the packet. The cursor moves forward
/// with the parser, so a long extension-header chain costs in proportion to
/// its own bytes plus the vectors it crosses, never the payload behind them.
private struct LogicalFrameBytes {
  enum Storage {
    case contiguous(base: UInt64)
    case scatter(vectors: [NetDmaVector])
  }

  let byteCount: UInt32
  let storage: Storage
  private var cacheValid = false
  private var cacheBase: UInt32 = 0
  private var cache: [UInt8] = []
  private var scatterVectorIndex = 0
  private var scatterVectorStart: UInt64 = 0

  init?(byteCount: UInt32, storage: Storage) {
    if case .contiguous(let base) = storage, byteCount != 0 {
      guard UInt64(byteCount) - 1 <= UInt64.max - base else { return nil }
    }
    self.byteCount = byteCount
    self.storage = storage
  }

  mutating func byte(at offset: Int, read: (UInt64, UInt32) -> [UInt8]?) -> UInt8? {
    guard offset >= 0, offset < Int(byteCount) else { return nil }
    let logical = UInt32(offset)
    if cacheValid, logical >= cacheBase {
      let index = Int(logical - cacheBase)
      if index < cache.count { return cache[index] }
    }
    let base = logical & ~UInt32(63)
    let count = min(UInt32(64), byteCount - base)
    guard let bytes = chunk(at: base, count: count, read: read), bytes.count == Int(count) else {
      cacheValid = false
      return nil
    }
    cacheValid = true
    cacheBase = base
    cache = bytes
    return cache[Int(logical - base)]
  }

  private mutating func chunk(
    at start: UInt32, count: UInt32, read: (UInt64, UInt32) -> [UInt8]?
  ) -> [UInt8]? {
    switch storage {
    case .contiguous(let base):
      return read(base + UInt64(start), count)
    case .scatter(let vectors):
      var output: [UInt8] = []
      output.reserveCapacity(Int(count))
      var position = UInt64(start)
      let end = position + UInt64(count)
      while position < end {
        guard let located = locateVector(at: position, vectors: vectors) else { return nil }
        let inside = position - located.logicalStart
        let available = UInt64(located.vector.bytes) - inside
        let take = min(available, end - position)
        guard take <= UInt32.max, take != 0 else { return nil }
        let length = UInt32(take)
        guard let bytes = read(located.vector.address + inside, length), bytes.count == Int(length)
        else { return nil }
        output.append(contentsOf: bytes)
        position += take
      }
      return output
    }
  }

  /// Locate a logical offset in the ordered vector list. Offsets in the
  /// checksum parser are monotonic after chunk alignment, so the retained
  /// cursor makes repeated lookup amortized constant; a rare backward probe
  /// resets once rather than inventing a random-access list format.
  private mutating func locateVector(
    at logical: UInt64, vectors: [NetDmaVector]
  ) -> (vector: NetDmaVector, logicalStart: UInt64)? {
    if logical < scatterVectorStart {
      scatterVectorIndex = 0
      scatterVectorStart = 0
    }
    while scatterVectorIndex < vectors.count {
      let vector = vectors[scatterVectorIndex]
      let end = scatterVectorStart + UInt64(vector.bytes)
      if logical < end { return (vector, scatterVectorStart) }
      scatterVectorStart = end
      scatterVectorIndex += 1
    }
    return nil
  }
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
  receiveSegmentation: NetReceiveSegmentationCapabilities = NetReceiveSegmentationCapabilities(),
  transmitChecksum: Bool = false,
  transmitSegmentation: NetSegmentationCapabilities = NetSegmentationCapabilities(),
  read: (UInt64, UInt32) -> [UInt8]? = { _, _ in nil },
  readVector: (UInt64) -> NetDmaVector? = { _ in nil },
  grant: (UInt64, UInt32, Bool) -> Bool
) -> PendingNetFrame? {
  guard let f = NetFrame(record: r), f.epoch == epoch, f.queue == queue, f.direction == direction,
    maximum <= 65553, direction != .receive || f.bytes == maximum,
    header <= UInt64.max - 11
  else { return nil }
  let tcpSegmentation = direction == .transmit && f.offloads & 2 != 0
  let udpSegmentation = direction == .transmit && f.offloads & 4 != 0
  let segmentationRequested = tcpSegmentation || udpSegmentation
  guard f.bytes <= (segmentationRequested ? 65553 : maximum) else { return nil }

  // The transmit offloads this virtio translation can satisfy are a transport
  // checksum and exactly one TCP or UDP segmentation request. Other ring
  // requests are rejected rather than silently dropped: dropping a checksum
  // bit would emit a partial sum, and dropping a segmentation bit would emit
  // an oversized frame.
  guard direction == .transmit || f.offloads == 0, f.offloads & ~7 == 0,
    !(tcpSegmentation && udpSegmentation)
  else { return nil }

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
  var segmentation: NetSegmentation?
  if direction == .transmit && (f.offloads & 1 != 0 || segmentationRequested) {
    guard transmitChecksum else { return nil }
    var logicalBytes: LogicalFrameBytes?
    if payloadSegments == nil {
      logicalBytes = LogicalFrameBytes(
        byteCount: f.bytes, storage: .contiguous(base: f.iova))
    } else {
      logicalBytes = LogicalFrameBytes(
        byteCount: f.bytes, storage: .scatter(vectors: vectors))
    }
    guard var bytes = logicalBytes else { return nil }
    guard let layout = netTransportLayout(byteCount: Int(f.bytes), byteAt: {
      bytes.byte(at: $0, read: read)
    }), netTransportChecksumSeedValid(layout, byteCount: Int(f.bytes), byteAt: {
      bytes.byte(at: $0, read: read)
    })
    else { return nil }
    checksumStart = layout.checksumStart
    checksumOffset = layout.checksumOffset

    if segmentationRequested {
      let headerBytes64 = UInt32(layout.checksumStart) + UInt32(layout.transportHeaderBytes)
      let payloadBytes = layout.transportBytes - UInt32(layout.transportHeaderBytes)
      guard f.segmentSize <= UInt16.max, payloadBytes > f.segmentSize,
        headerBytes64 <= UInt16.max
      else { return nil }

      var gsoType: UInt8
      if layout.transportProtocol == 6 {
        guard tcpSegmentation else { return nil }
        if layout.ipVersion == 4 {
          guard transmitSegmentation.tcp4 else { return nil }
          gsoType = 1  // VIRTIO_NET_HDR_GSO_TCPV4
        } else {
          guard layout.ipVersion == 6, transmitSegmentation.tcp6 else { return nil }
          gsoType = 4  // VIRTIO_NET_HDR_GSO_TCPV6
        }

        // Virtio's GSO ECN bit follows the TCP CWR flag in the first segment's
        // replicated header. CWR is the high bit of the TCP flags byte.
        let start = Int(layout.checksumStart)
        guard let flags = bytes.byte(at: start + 13, read: read) else { return nil }
        if flags & 0x80 != 0 {
          guard transmitSegmentation.ecn else { return nil }
          gsoType |= 0x80  // VIRTIO_NET_HDR_GSO_ECN
        }
      } else {
        guard udpSegmentation, layout.transportProtocol == 17, transmitSegmentation.udp
        else { return nil }
        gsoType = 5  // VIRTIO_NET_HDR_GSO_UDP_L4
      }
      segmentation = NetSegmentation(
        gsoType: gsoType, headerBytes: UInt16(headerBytes64), segmentBytes: UInt16(f.segmentSize))
    }
  }

  return PendingNetFrame(
    request: f,
    packet: NetPacket(
      header: header, frame: payloadSegments == nil ? f.iova : 0, bytes: f.bytes,
      checksumStart: checksumStart, checksumOffset: checksumOffset,
      segmentation: segmentation, payloadSegments: payloadSegments),
    receiveChecksum: receiveChecksum && direction == .receive,
    receiveSegmentation: direction == .receive ? receiveSegmentation : NetReceiveSegmentationCapabilities())
}
