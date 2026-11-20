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
  var canPinContiguousTransmit: Bool { pinningEnabled }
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

  func pinContiguousTransmit(
    header: [UInt8], payloadAddress: UInt64, payloadBytes: Int
  ) -> TransmitScatterPin? {
    guard pinningEnabled, payloadBytes > 0,
      checksumIn(address: payloadAddress, bytes: payloadBytes) != nil
    else { return nil }
    let token = nextPin
    nextPin += 1
    let headerVector = NetDmaVector(
      address: 0x20_000 + token * 0x1000, bytes: UInt32(header.count))
    let split = min(512, payloadBytes)
    var vectors = [
      headerVector,
      NetDmaVector(address: 0x100_000 + payloadAddress, bytes: UInt32(split)),
    ]
    if split < payloadBytes {
      vectors.append(
        NetDmaVector(
          address: 0x200_000 + payloadAddress + UInt64(split),
          bytes: UInt32(payloadBytes - split)))
    }
    pins[token] = Pin(
      header: header, payloadAddress: payloadAddress, payloadBytes: payloadBytes,
      vectors: vectors)
    return TransmitScatterPin(
      token: token, memory: 99, listOffset: token * 0x1000, vectors: vectors)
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
    le64(address) + le64(UInt64(length)) + [UInt8](repeating: 0, count: 8)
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
    put(payload, at: 0x5000, in: ctx)
    put(bufferVector(address: 0x5000, length: payload.count), at: 0x2000, in: ctx)
    put(netAddress(0, 1234, [192, 0, 2, 4]), at: 0x1000, in: ctx)
    let submitted = invoke(
      &provider, TarwinCall.endpointSendTo, [handle, 0x2000, 1, 0x1000, 0, 9, 77])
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
      transmit: { vectors, _ in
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
        transmit: { _, _ in true }),
      1)
    XCTAssertTrue(ctx.pins[token]?.released ?? false)
    XCTAssertEqual(ctx.completions.count, 1)
    XCTAssertEqual(ctx.completions[0].error, syscallStatus(26, 6))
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
}
