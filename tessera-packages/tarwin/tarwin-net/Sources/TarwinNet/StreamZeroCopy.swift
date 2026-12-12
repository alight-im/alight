import TarwinNetIPv6
import TarwinNetWire

/// One pinned range of sender memory that a stream transmits without
/// copying (Tarwin §21.2). Offsets are relative to the range's start. The
/// composition keeps the range pinned from submission until `released`.
public struct StreamSendSource {
  /// Copy of `count` bytes at `offset`, for paths that need contiguous
  /// packets: loopback, tunnels and packet filters.
  public let read: (Int, Int) -> [UInt8]?
  /// Folded ones'-complement sum of `count` bytes at `offset`, computed in
  /// place. Used when the interface does not complete TCP checksums.
  public let checksum: (Int, Int) -> UInt32?
  /// Group the kernel header and `count` bytes at `offset` for DMA.
  public let pin: ([UInt8], Int, Int) -> TransmitScatterPin?
  /// Release one group made by `pin`.
  public let releasePin: (UInt64) -> Void
  /// The stream no longer needs the range. True when every byte was
  /// acknowledged, false when the connection gave the bytes up.
  public let released: (Bool) -> Void

  public init(
    read: @escaping (Int, Int) -> [UInt8]?, checksum: @escaping (Int, Int) -> UInt32?,
    pin: @escaping ([UInt8], Int, Int) -> TransmitScatterPin?,
    releasePin: @escaping (UInt64) -> Void, released: @escaping (Bool) -> Void
  ) {
    self.read = read
    self.checksum = checksum
    self.pin = pin
    self.releasePin = releasePin
    self.released = released
  }
}

/// Add a payload sum to a header whose TCP checksum field holds the folded,
/// not complemented sum of everything before the payload. The mutation is
/// the kernel-profile primitive in TcpPath.swift; this array form is the
/// hosted zero-copy bridge's adapter.
func completeReferencedChecksum(_ header: inout [UInt8], payloadSum: UInt32) {
  header.withUnsafeMutableBytes { raw in
    _ = completeReferencedChecksum(raw, payloadSum: payloadSum)
  }
}

extension NetWorker {
  /// Hand a plain stream a pinned range of `bytes` bytes to send by
  /// reference. Returns the source's token, or nil when this stream cannot
  /// take referenced payload now (multipath, handshake, no send-buffer
  /// room); the caller then copies. On nil the source was not retained.
  public func sendStreamReferenced(
    _ koid: UInt64, bytes: Int, at now: UInt64, source: StreamSendSource
  ) -> UInt64? {
    adoptSession(for: koid)
    guard bytes > 0, !applicationPolicy.refuses(koid),
      case .stream(let connection, nil)? = endpoints[koid], nextStreamSource < .max
    else { return nil }
    let token = nextStreamSource + 1
    // Registered first: the write below may already publish segments that
    // name the token. Fixed-memory refusal simply selects the caller's
    // copying path, like every other unavailable referenced-send resource.
    guard streamSources.insert(token: token, connection: connection, source: source)
    else { return nil }
    nextStreamSource = token
    let accepted = pump.writeReferenced(
      connection, TcpReference(source: token, offset: 0, count: bytes), sink: streamReferenceSink,
      at: now, publish: { self.publishEgress($0) })
    guard accepted else {
      _ = streamSources.remove(token)
      return nil
    }
    markSignalDirty(koid)
    drainStreamReleases()
    return token
  }

  /// Sources registered and not yet released.
  public var streamSourceCount: Int { streamSources.count }

  /// Tell each source the stream has finished with that its range is free.
  /// The cost is the number of sources released since the last call.
  public func drainStreamReleases() {
    guard !streamReferenceSink.isEmpty else { return }
    for entry in streamReferenceSink.drain() {
      streamSources.remove(entry.source)?.source.released(entry.delivered)
    }
  }

  /// The sender withdraws a source before its bytes are acknowledged (the
  /// send was cancelled). The stream copies what it still needs, so the
  /// bytes it accepted are still delivered; if the memory cannot be read the
  /// connection is reset. The source's `released` is not called.
  public func withdrawStreamSource(_ token: UInt64, endpoint koid: UInt64) {
    guard let removed = streamSources.remove(token) else { return }
    let source = removed.source
    let connection = removed.connection
    let kept = pump.adoptReferences(connection, source: token, read: source.read)
    if !kept {
      _ = pump.reset(connection, at: clock) { self.publishEgress($0) }
      markSignalDirty(koid)
    }
    // The connection's own report of this token names a source already gone.
    streamReferenceSink.discardReport(source: token)
  }

  /// Publish one stream segment whose payload is a source range. nil means
  /// the reference path does not apply and the caller must materialize the
  /// packet; otherwise the result is the publication outcome.
  func publishReferencedStream(
    _ egress: NetEgress, _ range: TcpReference, _ source: StreamSendSource
  ) -> Bool? {
    // Filters, tunnels and loopback need the packet's bytes in one piece.
    guard let bridge, !loopback, egressPacketFilterCount == 0,
      egress.bytes.withPacketBytes({ tunnelRoutes.tunnel(forPacket: $0) }) == nil
    else { return nil }
    var header = egress.bytes
    var offloads: UInt32 = 0
    var segmentSize: UInt32 = 0
    if egress.referenceChecksumPartial {
      guard let sum = source.checksum(range.offset, range.count) else { return nil }
      completeReferencedChecksum(&header, payloadSum: sum)
    } else {
      offloads |= 1
    }
    let frameBytes = egress.frameBytes
    if egress.tcpSegmentSize > 0 {
      guard pump.tcpSegmentationFrameBytes >= frameBytes else { return nil }
      offloads |= 2
      segmentSize = egress.tcpSegmentSize
    }
    guard let scatter = source.pin(header, range.offset, range.count) else { return nil }
    var vectorBytes: UInt64 = 0
    var shapeValid = scatter.token != 0 && scatter.memory != 0 && scatter.listOffset % 8 == 0
      && scatter.vectors.count >= 2 && scatter.vectors.count <= 65_536
      && scatter.vectors.first?.bytes == UInt32(header.count)
    for vector in scatter.vectors where shapeValid {
      shapeValid = vector.bytes != 0 && UInt64(vector.bytes) - 1 <= UInt64.max - vector.address
      vectorBytes += UInt64(vector.bytes)
    }
    guard shapeValid, vectorBytes == UInt64(frameBytes) else {
      source.releasePin(scatter.token)
      return nil
    }
    let wireCost = egress.tcpSegmentSize > 0
      ? tcpSegmentationWireBytes(
        header, segmentSize: Int(egress.tcpSegmentSize), referencedBytes: range.count) : nil
    let packet = TxPacket(
      process: egress.connection == 0 ? 1 : egress.connection, flow: egress.flow,
      memory: scatter.memory, offset: scatter.listOffset, bytes: UInt32(frameBytes),
      notBefore: egress.notBefore, background: egress.background, offloads: offloads,
      segmentSize: segmentSize,
      costBytes: UInt32(min(wireCost ?? frameBytes, Int(UInt32.max))),
      scatterVectors: UInt32(scatter.vectors.count))
    guard registerReferencedTransmit(pin: scatter.token, vectors: scatter.vectors, packet: header)
    else {
      source.releasePin(scatter.token)
      // Metadata memory is composition-full. Copying is still exact and is
      // the same fallback used when the reference path does not apply.
      return nil
    }
    let forget = referencedTransmitForgetter()
    let releasePin = source.releasePin
    let published = bridge.publishReferenced(packet, pin: scatter.token) { token, _ in
      forget(token)
      releasePin(token)
    }
    if !published {
      forget(scatter.token)
      source.releasePin(scatter.token)
      // The queue is full: the stream keeps the segment and retries.
      return false
    }
    referencedStreamSegments &+= 1
    return true
  }

  /// A stream segment with a referenced payload as one contiguous packet
  /// with a complete checksum, for the paths that cannot carry references.
  func materializeReferencedStream(_ egress: NetEgress, _ range: TcpReference) -> NetEgress? {
    guard let source = streamSources.source(range.source),
      let payload = source.read(range.offset, range.count), payload.count == range.count
    else { return nil }
    var bytes = egress.bytes
    if egress.referenceChecksumPartial {
      completeReferencedChecksum(&bytes, payloadSum: sumBytes(payload, 0, payload.count, 0))
    }
    bytes += payload
    copiedStreamSegments &+= 1
    return NetEgress(
      connection: egress.connection, bytes: bytes, notBefore: egress.notBefore, flow: egress.flow,
      background: egress.background, tcpSegmentSize: egress.tcpSegmentSize,
      packetMark: egress.packetMark)
  }
}
