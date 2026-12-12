import TarwinNetIPv6
import TarwinABI
import TarwinNetWire
import TarwinObject
import TarwinSyscall
import XCTest

@testable import TarwinNet

/// Harness for the endpoint-driven zero-copy UDP path. The flat byte map is
/// user memory; pin tokens are composition-owned grouped transmit pins.
private final class ZeroCopyContext: EndpointCallContext {
  struct Pin {
    var header: [UInt8]
    var payloadAddress: UInt64
    var payloadBytes: Int
    var payloadSpans: [(address: UInt64, length: Int)]
    var vectors: [NetDmaVector]
    var released = false
  }

  let bridge: NetTxBridge
  let worker: NetWorker
  var entitlements: UInt64 = 0
  var memory: [UInt64: UInt8] = [:]
  var pins: [UInt64: Pin] = [:]
  var nextPin: UInt64 = 1
  var pinningEnabled = true
  var pinningSucceeds = true
  var gatherPinningEnabled = true
  var packetHeaderPins = 0
  var canPinContiguousTransmit: Bool { pinningEnabled }
  var canPinTransmit: Bool { pinningEnabled && gatherPinningEnabled }
  var copyInPayloadBytes = 0

  init() {
    bridge = NetTxBridge(slots: 2, slotBytes: 2048, queuePackets: 8, queueFlows: 4) { _ in 100 }!
    worker = NetWorker(
      capacity: 8, interface: 1, epoch: 1, bridge: bridge, entropy: { (77, nil) },
      interfaceName: Array("test0".utf8))
  }

  var headers: [UnsafeMutablePointer<ObjectHeader>] = []
  var ids = KoidSource()
  var cellStorage: UnsafeMutableBufferPointer<HandleCell>?
  var tablePtr: UnsafeMutablePointer<HandleTable>?
  var objects: [UInt64: UnsafePointer<ObjectHeader>] = [:]
  var koidByHandle: [UInt64: UInt64] = [:]
  var completions: [(port: UInt64, key: UInt64, error: UInt64, result0: UInt64)] = []

  func setup() {
    let cells = UnsafeMutableBufferPointer<HandleCell>.allocate(capacity: 16)
    cellStorage = cells
    guard let table = HandleTable(storage: cells, salt: 11) else { return }
    let p = UnsafeMutablePointer<HandleTable>.allocate(capacity: 1)
    p.initialize(to: consume table)
    tablePtr = p
  }

  func pinCaller(_ visit: (HandleReadView) -> PinResult) -> PinResult {
    guard let table = tablePtr else { fatalError("no table") }
    return visit(table.pointee.reader)
  }

  func installHandle(_ header: UnsafePointer<ObjectHeader>, rights: UInt64) -> UInt64? {
    guard let table = tablePtr,
      case .installed(let name) = table.pointee.install(header, rights: rights)
    else { return nil }
    return name
  }

  func callerEntitlements() -> UInt64 { entitlements }

  func copyIn(address: UInt64, bytes: Int) -> [UInt8]? {
    if address >= 0x5000 && address < 0x6000 { copyInPayloadBytes += bytes }
    var out: [UInt8] = []
    for i in 0..<UInt64(bytes) {
      guard let b = memory[address + i] else { return nil }
      out.append(b)
    }
    return out
  }

  func copyOut(address: UInt64, bytes: [UInt8]) -> Bool {
    for (i, b) in bytes.enumerated() { memory[address + UInt64(i)] = b }
    return true
  }

  func checksumIn(address: UInt64, bytes: Int) -> UInt32? {
    var sum: UInt32 = 0
    var index: UInt64 = 0
    while index + 1 < UInt64(bytes) {
      guard let high = memory[address + index], let low = memory[address + index + 1]
      else { return nil }
      sum += UInt32(high) << 8 | UInt32(low)
      sum = (sum & 0xffff) + (sum >> 16)
      index += 2
    }
    if index < UInt64(bytes) {
      guard let high = memory[address + index] else { return nil }
      sum += UInt32(high) << 8
    }
    return (sum & 0xffff) + (sum >> 16)
  }

  /// Direct-memory checksum over the logical concatenation. This deliberately
  /// exercises odd vector boundaries: the carry byte pairs with the next
  /// span's first byte exactly as it does on the wire.
  func checksumIn(spans: [(address: UInt64, length: Int)]) -> UInt32? {
    var sum: UInt32 = 0
    var carriedHigh: UInt8?
    for span in spans where span.length > 0 {
      var index = 0
      if let high = carriedHigh {
        guard let low = memory[span.address] else { return nil }
        sum += UInt32(high) << 8 | UInt32(low)
        sum = (sum & 0xffff) + (sum >> 16)
        carriedHigh = nil
        index = 1
      }
      while index + 1 < span.length {
        guard let high = memory[span.address + UInt64(index)],
          let low = memory[span.address + UInt64(index + 1)]
        else { return nil }
        sum += UInt32(high) << 8 | UInt32(low)
        sum = (sum & 0xffff) + (sum >> 16)
        index += 2
      }
      if index < span.length {
        guard let high = memory[span.address + UInt64(index)] else { return nil }
        carriedHigh = high
      }
    }
    if let high = carriedHigh { sum += UInt32(high) << 8 }
    return (sum & 0xffff) + (sum >> 16)
  }

  func pinTransmit(
    header: [UInt8], spans: [(address: UInt64, length: Int)]
  ) -> TransmitScatterPin? {
    let nonempty = spans.filter { $0.length > 0 }
    let payloadBytes = nonempty.reduce(0) { $0 + $1.length }
    guard pinningEnabled, pinningSucceeds, payloadBytes > 0, checksumIn(spans: nonempty) != nil
    else { return nil }
    let token = nextPin
    nextPin += 1
    let headerVector = NetDmaVector(
      address: 0x20_000 + token * 0x1000, bytes: UInt32(header.count))
    var vectors = [headerVector]
    for span in nonempty {
      let split = min(512, span.length)
      vectors.append(
        NetDmaVector(address: 0x100_000 + span.address, bytes: UInt32(split)))
      if split < span.length {
        vectors.append(
          NetDmaVector(
            address: 0x200_000 + span.address + UInt64(split),
            bytes: UInt32(span.length - split)))
      }
    }
    pins[token] = Pin(
      header: header, payloadAddress: nonempty[0].address, payloadBytes: payloadBytes,
      payloadSpans: nonempty, vectors: vectors)
    return TransmitScatterPin(
      token: token, memory: 99, listOffset: token * 0x1000, vectors: vectors)
  }

  /// Exercise the packet-view composition primitive. The harness still keeps
  /// an array as test evidence, but production of that evidence begins from
  /// the synchronous fixed header view rather than from a stack-materialized
  /// header array.
  func pinTransmitPacket(
    header: PacketBytes, spans: [(address: UInt64, length: Int)]
  ) -> TransmitScatterPin? {
    packetHeaderPins += 1
    return pinTransmit(header: packetCopy(header), spans: spans)
  }

  func pinContiguousTransmit(
    header: [UInt8], payloadAddress: UInt64, payloadBytes: Int
  ) -> TransmitScatterPin? {
    pinTransmit(header: header, spans: [(address: payloadAddress, length: payloadBytes)])
  }

  func releaseTransmit(pin: UInt64) {
    pins[pin]?.released = true
  }

  func mintEndpoint(rights: UInt64) -> (koid: UInt64, handle: UInt64)? {
    let header = UnsafeMutablePointer<ObjectHeader>.allocate(capacity: 1)
    header.initialize(
      to: ObjectHeader(
        source: ids, ownerJob: 0, kind: TarwinKind.endpoint,
        maximumRights: TarwinRights.defaultCreated)!)
    headers.append(header)
    objects[header.pointee.koid] = UnsafePointer(header)
    guard let name = installHandle(UnsafePointer(header), rights: rights) else { return nil }
    koidByHandle[name] = header.pointee.koid
    return (header.pointee.koid, name)
  }

  func retire(_ object: UnsafePointer<ObjectHeader>) {}

  func postCompletion(
    port: UInt64, key: UInt64, error: UInt64, result0: UInt64, result1: UInt64, aux: UInt64
  ) {
    completions.append((port, key, error, result0))
  }
}

final class EndpointZeroCopyTests: XCTestCase {
  private func put(_ bytes: [UInt8], at address: UInt64, in ctx: ZeroCopyContext) {
    for (i, b) in bytes.enumerated() { ctx.memory[address + UInt64(i)] = b }
  }

  private func le64(_ value: UInt64) -> [UInt8] {
    (0..<8).map { UInt8((value >> UInt64($0 * 8)) & 0xff) }
  }

  private func netAddress(_ family: UInt32, _ port: UInt16, _ bytes: [UInt8]) -> [UInt8] {
    var out = [UInt8](repeating: 0, count: 32)
    out[0] = UInt8(family & 0xff)
    out[4] = UInt8(port & 0xff)
    out[5] = UInt8(port >> 8)
    for (i, b) in bytes.enumerated() { out[8 + i] = b }
    return out
  }

  private func bufferVector(address: UInt64, length: Int) -> [UInt8] {
    le64(address) + le64(UInt64(length))
  }

  private func invoke(
    _ provider: inout EndpointSyncCalls<ZeroCopyContext>, _ number: UInt64, _ words: [UInt64]
  ) -> CallResult {
    words.withUnsafeBufferPointer { provider.invoke(number: number, words: $0) }
  }

  private func udpEndpoint(
    _ provider: inout EndpointSyncCalls<ZeroCopyContext>, _ ctx: ZeroCopyContext
  ) -> UInt64 {
    ctx.entitlements = 1 << 1
    let created = invoke(&provider, TarwinCall.endpointCreate, [0, 1, 0])
    XCTAssertEqual(created.status, 0)
    put(netAddress(0, 5678, [192, 0, 2, 3]), at: 0x800, in: ctx)
    XCTAssertEqual(invoke(&provider, TarwinCall.endpointBind, [created.first, 0x800]).status, 0)
    return created.first
  }

  private func submitSendTo(
    _ provider: inout EndpointSyncCalls<ZeroCopyContext>, _ ctx: ZeroCopyContext,
    handle: UInt64, payload: [UInt8]
  ) {
    submitSendToPieces(
      &provider, ctx, handle: handle, pieces: [(address: 0x5000, payload: payload)])
  }

  private func submitSendToPieces(
    _ provider: inout EndpointSyncCalls<ZeroCopyContext>, _ ctx: ZeroCopyContext,
    handle: UInt64, pieces: [(address: UInt64, payload: [UInt8])],
    emptyVectors: Int = 0
  ) {
    var vector: [UInt8] = []
    for piece in pieces {
      put(piece.payload, at: piece.address, in: ctx)
      vector += bufferVector(address: piece.address, length: piece.payload.count)
    }
    for _ in 0..<emptyVectors { vector += bufferVector(address: 0, length: 0) }
    put(vector, at: 0x2000, in: ctx)
    put(netAddress(0, 1234, [192, 0, 2, 4]), at: 0x1000, in: ctx)
    let submitted = invoke(
      &provider, TarwinCall.endpointSendTo,
      [handle, 0x2000, UInt64(pieces.count + emptyVectors), 0x1000, 0, 9, 77])
    XCTAssertEqual(submitted.status, 0)
  }

  func testContiguousDatagramPinsAndTransmitsByScatterBeforeCompletion() {
    let ctx = ZeroCopyContext()
    ctx.setup()
    var provider = EndpointSyncCalls(ctx)
    let handle = udpEndpoint(&provider, ctx)
    let payload = [UInt8](repeating: 0xa5, count: 900)
    submitSendTo(&provider, ctx, handle: handle, payload: payload)

    guard let token = ctx.pins.keys.sorted().first, let pin = ctx.pins[token]
    else { return XCTFail("no grouped transmit pin") }
    XCTAssertEqual(pin.header.count, 28)
    XCTAssertEqual(pin.vectors.count, 3)
    XCTAssertEqual(pin.vectors.reduce(0) { $0 + Int($1.bytes) }, 28 + payload.count)
    XCTAssertEqual(ctx.copyInPayloadBytes, 0)
    XCTAssertEqual(ctx.packetHeaderPins, 1)
    XCTAssertEqual(ctx.worker.referencedTransmitPacket(pin: token), pin.header)

    // The kernel-owned header plus the still-referenced user payload is a
    // valid UDP wire datagram; checksum coverage came from checksumIn, not a
    // payload copy.
    let wire = pin.header + payload
    guard case .accepted(let decoded) = decodeUdp(wire)
    else { return XCTFail("encoded scatter header is not valid wire UDP") }
    XCTAssertEqual(decoded.length, payload.count)
    XCTAssertEqual(decoded.destinationPort, 1234)

    ctx.worker.runPass(at: 1)
    XCTAssertTrue(ctx.completions.isEmpty)
    XCTAssertFalse(ctx.pins[token]?.released ?? true)

    var transmitted: [[NetDmaVector]] = []
    let sent = ctx.bridge.drainScatter(
      at: 1, congested: false,
      readVectors: { ctx.worker.referencedTransmitVectors(pin: $0) },
      transmit: { vectors, _, _, _, _ in
        transmitted.append(vectors)
        return true
      })
    XCTAssertEqual(sent, 1)
    XCTAssertEqual(transmitted, [pin.vectors])
    XCTAssertTrue(ctx.pins[token]?.released ?? false)
    XCTAssertTrue(ctx.completions.isEmpty)

    ctx.worker.runPass(at: 2)
    XCTAssertEqual(ctx.completions.count, 1)
    XCTAssertEqual(ctx.completions[0].error, 0)
    XCTAssertEqual(ctx.completions[0].result0, UInt64(payload.count))
    let koid = ctx.koidByHandle[handle]
    XCTAssertEqual(ctx.worker.pumpMailbox(koid!)?.bytesSent, UInt64(payload.count))
  }

  func testConcatenatedChecksumReadsSpansInPlaceAcrossOddBoundaries() {
    let bytes: [UInt8] = [0xaa, 0xbb, 0xcc, 0xdd, 1, 2, 3, 4, 5]
    let cuts = [1, 0, 2, 1, 3, 0, 2]
    bytes.withUnsafeBytes { raw in
      let view = PacketBytes(raw)
      var checksum = ConcatenatedChecksum()
      var at = 0
      for length in cuts {
        guard let piece = view.slice(at, length) else { return XCTFail("test cut outside bytes") }
        checksum.add(piece)
        at += length
      }
      XCTAssertEqual(at, bytes.count)
      XCTAssertEqual(checksum.folded, sumBytes(view, 0, view.count, 0))
    }
  }

  func testConcatenatedSpanChecksumUsesWireAlignmentAcrossOddBoundaries() {
    let pieces: [(address: UInt64, bytes: [UInt8])] = [
      (0x100, [0xaa, 0xbb, 0xcc]),
      (0x200, []),
      (0x300, [0xdd]),
      (0x400, [0x01, 0x02, 0x03, 0x04, 0x05]),
    ]
    var memory: [UInt64: UInt8] = [:]
    for piece in pieces {
      for (index, byte) in piece.bytes.enumerated() {
        memory[piece.address + UInt64(index)] = byte
      }
    }
    let spans = pieces.map { (address: $0.address, length: $0.bytes.count) }
    let concatenated = pieces.flatMap(\.bytes)
    let read: (UInt64, Int) -> [UInt8]? = { address, count in
      var out: [UInt8] = []
      for index in 0..<UInt64(count) {
        guard let byte = memory[address + index] else { return nil }
        out.append(byte)
      }
      return out
    }
    XCTAssertEqual(
      concatenatedSpanChecksum(spans: spans, copyIn: read),
      sumBytes(concatenated, 0, concatenated.count, 0))
    memory.removeValue(forKey: 0x400)
    XCTAssertNil(concatenatedSpanChecksum(spans: spans, copyIn: read))
  }

  func testVectoredDatagramPinsEverySpanAndChecksumsAcrossOddBoundaries() {
    let ctx = ZeroCopyContext()
    ctx.setup()
    var provider = EndpointSyncCalls(ctx)
    let handle = udpEndpoint(&provider, ctx)
    let tail = [UInt8](repeating: 0xc3, count: 700)
    let pieces: [(address: UInt64, payload: [UInt8])] = [
      (address: 0x5000, payload: [0x01]),
      (address: 0x5080, payload: []),
      (address: 0x5100, payload: [0x02, 0x03]),
      (address: 0x5200, payload: tail),
    ]
    submitSendToPieces(&provider, ctx, handle: handle, pieces: pieces)

    guard let token = ctx.pins.keys.sorted().first, let pin = ctx.pins[token]
    else { return XCTFail("no vectored transmit pin") }
    XCTAssertEqual(pin.payloadSpans.count, 3)
    XCTAssertEqual(pin.payloadSpans.map(\.length), [1, 2, 700])
    XCTAssertEqual(pin.payloadSpans.map(\.address), [0x5000, 0x5100, 0x5200])
    XCTAssertEqual(pin.vectors.count, 5)
    XCTAssertEqual(pin.vectors.reduce(0) { $0 + Int($1.bytes) }, 28 + 703)
    XCTAssertEqual(ctx.copyInPayloadBytes, 0)

    // The odd one-byte first span pairs its final byte with the next span's
    // first byte in the UDP checksum. If vector-local alignment were used
    // instead, this reconstructed wire datagram's checksum would not decode.
    let payload = [0x01, 0x02, 0x03] + tail
    let wire = pin.header + payload
    guard case .accepted(let decoded) = decodeUdp(wire)
    else { return XCTFail("vectored scatter header checksum is not valid wire UDP") }
    XCTAssertEqual(decoded.length, payload.count)

    var transmitted: [[NetDmaVector]] = []
    XCTAssertEqual(
      ctx.bridge.drainScatter(
        at: 1, congested: false,
        readVectors: { ctx.worker.referencedTransmitVectors(pin: $0) },
        transmit: { vectors, _, _, _, _ in
          transmitted.append(vectors)
          return true
        }),
      1)
    XCTAssertEqual(transmitted, [pin.vectors])
    XCTAssertTrue(ctx.pins[token]?.released ?? false)

    ctx.worker.runPass(at: 2)
    XCTAssertEqual(ctx.completions.count, 1)
    XCTAssertEqual(ctx.completions[0].error, 0)
    XCTAssertEqual(ctx.completions[0].result0, 703)
  }

  func testCancellationCompletionWaitsForTransmitPinRelease() {
    let ctx = ZeroCopyContext()
    ctx.setup()
    var provider = EndpointSyncCalls(ctx)
    let handle = udpEndpoint(&provider, ctx)
    submitSendTo(&provider, ctx, handle: handle, payload: [UInt8](repeating: 7, count: 600))
    guard let token = ctx.pins.keys.sorted().first else { return XCTFail("no pin") }

    XCTAssertEqual(ctx.worker.cancelOperations(port: 9, key: 77), 1)
    XCTAssertTrue(ctx.completions.isEmpty)
    XCTAssertFalse(ctx.pins[token]?.released ?? true)

    XCTAssertEqual(
      ctx.bridge.drainScatter(
        at: 1, congested: false,
        readVectors: { ctx.worker.referencedTransmitVectors(pin: $0) },
        transmit: { _, _, _, _, _ in true }),
      1)
    XCTAssertTrue(ctx.pins[token]?.released ?? false)
    XCTAssertEqual(ctx.completions.count, 1)
    XCTAssertEqual(ctx.completions[0].error, syscallStatus(26, 6))
  }

  func testTunnelSelectedDatagramFallsBackToCopyAndIsCaptured() {
    let ctx = ZeroCopyContext()
    ctx.setup()
    var provider = EndpointSyncCalls(ctx)
    let handle = udpEndpoint(&provider, ctx)
    XCTAssertTrue(ctx.worker.createEndpoint(koid: 900))
    XCTAssertNil(ctx.worker.activateTunnelEndpoint(
      koid: 900, entitlements: NetWorker.networkVpn, packetLimit: 4, byteLimit: 1 << 20))
    let captureAll = NetworkTunnelRoute(family: .v4, prefix: [0, 0, 0, 0], prefixLength: 0)!
    XCTAssertNil(ctx.worker.configureTunnel(
      koid: 900, routes: [captureAll], entitlements: NetWorker.networkVpn))

    let payload = [UInt8](repeating: 0x5c, count: 700)
    submitSendTo(&provider, ctx, handle: handle, payload: payload)
    // The tunnel ring needs one contiguous inner packet. Selecting this
    // destination must refuse scatter publication before any pin is taken;
    // the ordinary copy fallback then reaches publishEgress and is captured.
    XCTAssertTrue(ctx.pins.isEmpty)
    ctx.worker.runPass(at: 1)
    XCTAssertGreaterThan(ctx.copyInPayloadBytes, 0)
    XCTAssertEqual(ctx.worker.tunnelSnapshot(900)?.queuedPackets, 1)
    XCTAssertEqual(
      ctx.bridge.drainScatter(
        at: 1, congested: false,
        readVectors: { ctx.worker.referencedTransmitVectors(pin: $0) },
        transmit: { _, _, _, _, _ in true }),
      0)
  }

  func testPinUnsupportedFallsBackToCopyMode() {
    let ctx = ZeroCopyContext()
    ctx.setup()
    ctx.pinningEnabled = false
    var provider = EndpointSyncCalls(ctx)
    let handle = udpEndpoint(&provider, ctx)
    let payload = [UInt8](repeating: 3, count: 600)
    submitSendTo(&provider, ctx, handle: handle, payload: payload)

    XCTAssertTrue(ctx.pins.isEmpty)
    ctx.worker.runPass(at: 1)
    XCTAssertEqual(ctx.completions.count, 1)
    XCTAssertEqual(ctx.completions[0].error, 0)
    XCTAssertEqual(ctx.completions[0].result0, UInt64(payload.count))
    XCTAssertGreaterThan(ctx.copyInPayloadBytes, 0)
  }

  func testPinRefusalFallbackDoesNotChargePacingTwice() {
    let ctx = ZeroCopyContext()
    ctx.setup()
    ctx.pinningSucceeds = false
    var provider = EndpointSyncCalls(ctx)
    let handle = udpEndpoint(&provider, ctx)
    XCTAssertTrue(
      ctx.worker.pump.setDatagramRate(
        source: [192, 0, 2, 3], destination: [192, 0, 2, 4], sourcePort: 5678,
        destinationPort: 1234, bytesPerSecond: 1_000_000_000))
    let payload = [UInt8](repeating: 3, count: 100)
    submitSendTo(&provider, ctx, handle: handle, payload: payload)

    // Capable composition refused the pin, so copy mode owns the send. The
    // failed referenced probe cannot advance pacing state: this datagram is
    // due at the pass time, not one phantom frame-time later.
    XCTAssertTrue(ctx.pins.isEmpty)
    ctx.worker.runPass(at: 1)
    var transmitted = 0
    XCTAssertEqual(
      ctx.bridge.drain(at: 1, congested: false) { bytes, _, _, _, _ in
        XCTAssertEqual(bytes.count, 28 + payload.count)
        transmitted += 1
        return true
      }, 1)
    XCTAssertEqual(transmitted, 1)
  }

  func testFilteredEgressFallsBackToCopyMode() {
    let ctx = ZeroCopyContext()
    ctx.setup()
    XCTAssertTrue(ctx.worker.attachPacketFilter(hookToken: 70, direction: .egress) { _ in .pass })
    var provider = EndpointSyncCalls(ctx)
    let handle = udpEndpoint(&provider, ctx)
    let payload = [UInt8](repeating: 3, count: 600)
    submitSendTo(&provider, ctx, handle: handle, payload: payload)

    XCTAssertTrue(ctx.pins.isEmpty, "a packet-filtered interface cannot bypass policy with scatter")
    ctx.worker.runPass(at: 1)
    XCTAssertEqual(ctx.completions.count, 1)
    XCTAssertEqual(ctx.completions[0].error, 0)
    XCTAssertEqual(ctx.completions[0].result0, UInt64(payload.count))
    XCTAssertGreaterThan(ctx.copyInPayloadBytes, 0)
  }

  // Stream sends by reference (§21.2).

  /// A stream endpoint connected to a peer the test plays.
  private func streamEndpoint(
    _ provider: inout EndpointSyncCalls<ZeroCopyContext>, _ ctx: ZeroCopyContext
  ) -> UInt64 {
    ctx.entitlements = 1 << 1
    ctx.worker.updateInterfaceAddresses([
      InterfaceAddress(family: .v4, bytes: [192, 0, 2, 2], prefixLength: 24)!
    ])
    let created = invoke(&provider, TarwinCall.endpointCreate, [0, 0, 0])
    XCTAssertEqual(created.status, 0)
    guard let koid = ctx.koidByHandle[created.first] else {
      XCTFail("no endpoint")
      return 0
    }
    XCTAssertNil(
      ctx.worker.bindEndpoint(koid, local: [192, 0, 2, 2], port: 0x8144, entitlements: 1 << 1))
    guard
      case .success = ctx.worker.connectEndpoint(
        koid, remote: [192, 0, 2, 1], remotePort: 80, localPort: 0x8144,
        initialSequence: 1000, receiveBytes: 4096, retries: 3, entitlements: 1 << 1, at: 0)
    else {
      XCTFail("connect refused")
      return 0
    }
    _ = transmitted(ctx, at: 0)
    ctx.worker.deliver(wire(70, [], flags: 18, ack: 1001, window: 60000))
    ctx.worker.runPass(at: 1)
    _ = transmitted(ctx, at: 1)
    XCTAssertEqual(ctx.worker.streamState(koid), .established)
    return created.first
  }

  /// Wire packets the interface sends now. A scatter packet is its pinned
  /// header followed by the user memory its pin names.
  private func transmitted(_ ctx: ZeroCopyContext, at now: UInt64) -> [[UInt8]] {
    var packets: [[UInt8]] = []
    var progress = true
    while progress {
      progress = false
      if ctx.bridge.drain(at: now, congested: false, transmit: { bytes, _, _, _, _ in
        packets.append(Array(bytes))
        return true
      }) > 0 { progress = true }
      var token: UInt64 = 0
      if ctx.bridge.drainScatter(
        at: now, congested: false,
        readVectors: {
          token = $0
          return ctx.worker.referencedTransmitVectors(pin: $0)
        },
        transmit: { _, _, _, _, _ in
          guard let pin = ctx.pins[token] else { return false }
          var packet = pin.header
          for span in pin.payloadSpans {
            for i in 0..<UInt64(span.length) { packet.append(ctx.memory[span.address + i] ?? 0) }
          }
          packets.append(packet)
          return true
        }) > 0
      { progress = true }
    }
    return packets
  }

  /// Play the peer for `rounds` passes: collect in-order payload and
  /// acknowledge it.
  private func peer(
    _ ctx: ZeroCopyContext, from start: UInt64, rounds: Int, received: inout [UInt8],
    acknowledge: Bool = true
  ) -> UInt64 {
    var now = start
    for _ in 0..<rounds {
      now += 1_000_000
      ctx.worker.runPass(at: now)
      var progressed = false
      for packet in transmitted(ctx, at: now + 1_000_000_000) {
        guard let segment = tcpSegment(packet) else {
          XCTFail("transmitted packet does not decode")
          continue
        }
        if !segment.payload.isEmpty, segment.sequence == 1001 &+ UInt32(received.count) {
          received += segment.payload
          progressed = true
        }
      }
      if progressed, acknowledge {
        ctx.worker.deliver(wire(71, [], ack: 1001 &+ UInt32(received.count), window: 60000))
      }
    }
    return now
  }

  private func submitStreamSend(
    _ provider: inout EndpointSyncCalls<ZeroCopyContext>, _ ctx: ZeroCopyContext,
    handle: UInt64, pieces: [(address: UInt64, payload: [UInt8])]
  ) {
    var vector: [UInt8] = []
    for piece in pieces {
      put(piece.payload, at: piece.address, in: ctx)
      vector += bufferVector(address: piece.address, length: piece.payload.count)
    }
    put(vector, at: 0x2000, in: ctx)
    let submitted = invoke(
      &provider, TarwinCall.endpointSend, [handle, 0x2000, UInt64(pieces.count), 0, 9, 78])
    XCTAssertEqual(submitted.status, 0)
  }

  private func streamPayload(_ count: Int) -> [UInt8] {
    (0..<count).map { UInt8(truncatingIfNeeded: $0 &* 13 &+ $0 / 7) }
  }

  func testLargeStreamSendTransmitsFromCallerMemoryAndCompletesWhenAcknowledged() {
    let ctx = ZeroCopyContext()
    ctx.setup()
    var provider = EndpointSyncCalls(ctx)
    let handle = streamEndpoint(&provider, ctx)
    ctx.worker.streamReferenceThreshold = 2048
    let payload = streamPayload(4000)
    submitStreamSend(&provider, ctx, handle: handle, pieces: [(0x5000, payload)])

    var received: [UInt8] = []
    var now = peer(ctx, from: 2, rounds: 3, received: &received, acknowledge: false)
    XCTAssertFalse(received.isEmpty)
    XCTAssertTrue(ctx.completions.isEmpty, "completed while the stack still reads the memory")

    ctx.worker.deliver(wire(71, [], ack: 1001 &+ UInt32(received.count), window: 60000))
    now = peer(ctx, from: now, rounds: 12, received: &received)
    XCTAssertEqual(received, payload)
    XCTAssertEqual(ctx.completions.count, 1)
    XCTAssertEqual(ctx.completions.first?.error, 0)
    XCTAssertEqual(ctx.completions.first?.result0, UInt64(payload.count))
    XCTAssertEqual(ctx.copyInPayloadBytes, 0, "the payload was copied")
    XCTAssertTrue(ctx.pins.values.allSatisfy { $0.released })
  }

  func testSmallStreamSendIsCopied() {
    let ctx = ZeroCopyContext()
    ctx.setup()
    var provider = EndpointSyncCalls(ctx)
    let handle = streamEndpoint(&provider, ctx)
    ctx.worker.streamReferenceThreshold = 2048
    let payload = streamPayload(300)
    submitStreamSend(&provider, ctx, handle: handle, pieces: [(0x5000, payload)])
    var received: [UInt8] = []
    _ = peer(ctx, from: 2, rounds: 4, received: &received)
    XCTAssertEqual(received, payload)
    XCTAssertEqual(ctx.completions.first?.result0, UInt64(payload.count))
    XCTAssertEqual(ctx.copyInPayloadBytes, payload.count)
    XCTAssertTrue(ctx.pins.isEmpty)
  }

  func testMixedSpansKeepOrderAndOnlyLargeSpansAreReferenced() {
    let ctx = ZeroCopyContext()
    ctx.setup()
    var provider = EndpointSyncCalls(ctx)
    let handle = streamEndpoint(&provider, ctx)
    ctx.worker.streamReferenceThreshold = 2048
    let head = streamPayload(100), body = streamPayload(3000).reversed() as [UInt8]
    let tail = streamPayload(77)
    submitStreamSend(
      &provider, ctx, handle: handle,
      pieces: [(0x9000, head), (0x5000, body), (0xa000, tail)])
    var received: [UInt8] = []
    _ = peer(ctx, from: 2, rounds: 16, received: &received)
    XCTAssertEqual(received, head + body + tail)
    XCTAssertEqual(ctx.completions.count, 1)
    XCTAssertEqual(ctx.completions.first?.result0, UInt64(received.count))
    XCTAssertEqual(ctx.copyInPayloadBytes, 0, "the large span was copied")
  }

  func testCancelledStreamSendStopsReadingCallerMemoryAndTheStreamStaysWhole() {
    let ctx = ZeroCopyContext()
    ctx.setup()
    var provider = EndpointSyncCalls(ctx)
    let handle = streamEndpoint(&provider, ctx)
    ctx.worker.streamReferenceThreshold = 2048
    let payload = streamPayload(4000)
    submitStreamSend(&provider, ctx, handle: handle, pieces: [(0x5000, payload)])
    var received: [UInt8] = []
    var now = peer(ctx, from: 2, rounds: 2, received: &received, acknowledge: false)
    let seen = received.count

    XCTAssertEqual(ctx.worker.cancelOperations(port: 9, key: 78), 1)
    XCTAssertEqual(ctx.completions.count, 1)
    XCTAssertEqual(ctx.completions.first?.error, syscallStatus(26, 6))
    // The stream took its own copy of what it had accepted.
    XCTAssertEqual(ctx.copyInPayloadBytes, payload.count)
    // The caller reuses the memory.
    for i in 0..<UInt64(payload.count) { ctx.memory[0x5000 + i] = nil }

    ctx.worker.deliver(wire(71, [], ack: 1001 &+ UInt32(seen), window: 60000))
    for _ in 0..<8 where received.count < payload.count {
      now = peer(ctx, from: now, rounds: 6, received: &received)
      now += 1_000_000_000
    }
    XCTAssertEqual(received, payload)
    XCTAssertEqual(ctx.copyInPayloadBytes, payload.count)
    XCTAssertEqual(ctx.completions.count, 1)
  }

  func testPeerResetFailsAReferencedStreamSend() {
    let ctx = ZeroCopyContext()
    ctx.setup()
    var provider = EndpointSyncCalls(ctx)
    let handle = streamEndpoint(&provider, ctx)
    ctx.worker.streamReferenceThreshold = 2048
    submitStreamSend(&provider, ctx, handle: handle, pieces: [(0x5000, streamPayload(4000))])
    var received: [UInt8] = []
    let now = peer(ctx, from: 2, rounds: 2, received: &received, acknowledge: false)
    ctx.worker.deliver(wire(71, [], flags: 4, ack: 1001, window: 0))
    ctx.worker.runPass(at: now + 1)
    ctx.worker.runPass(at: now + 2)
    XCTAssertEqual(ctx.completions.count, 1)
    XCTAssertEqual(ctx.completions.first?.error, syscallStatus(61, 6))
    XCTAssertEqual(ctx.worker.streamSourceCount, 0)
  }
}
