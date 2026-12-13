import TarwinNetIPv6
import XCTest
import TarwinABI
import TarwinObject
import TarwinSyscall

@testable import TarwinNet

/// Harness context: real object headers and a real handle table, user
/// memory emulated by a flat byte dictionary. The provider under test
/// decodes arguments, gates entitlements and drives the worker exactly as
/// the kernel composition will.
private final class MockContext: EndpointCallContext {
  let worker: NetWorker
  init(entropy: @escaping () -> (UInt32, UInt32?) = { (77, nil) }) {
    worker = NetWorker(
      capacity: 8, interface: 1, epoch: 1, entropy: entropy,
      interfaceName: Array("test0".utf8),
      fastOpenKeys: { ((1...32).map(UInt8.init), nil) })
    // Endpoint-call composition owns address assignment before endpoints
    // connect. The harness's default inventory covers loopback and one
    // unicast source per family; individual policy tests replace it.
    worker.updateInterfaceAddresses([
      InterfaceAddress(family: .v4, bytes: [127, 0, 0, 1], prefixLength: 8)!,
      InterfaceAddress(family: .v4, bytes: [192, 0, 2, 2], prefixLength: 24)!,
      InterfaceAddress(
        family: .v6, bytes: [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1],
        prefixLength: 128)!,
      InterfaceAddress(
        family: .v6,
        bytes: [0x20, 0x01, 0x0d, 0xb8, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 2],
        prefixLength: 64)!,
    ])
  }
  var entitlements: UInt64 = 0
  let flatMemoryBox = FlatMemoryBox()
  /// Blob-addressed view over flat memory: writes lay bytes down
  /// contiguously; reads reconstruct the longest contiguous run. Real
  /// user memory is flat — writebacks landing inside a previously written
  /// blob must compose, which a blob-keyed dict cannot express.
  var userMemory: FlatMemoryView {
    FlatMemoryView(shared: flatMemoryBox)
  }
  // object storage: headers pinned for the harness lifetime
  var headers: [UnsafeMutablePointer<ObjectHeader>] = []
  var ids = KoidSource()
  var cellStorage: UnsafeMutableBufferPointer<HandleCell>?
  // The table is noncopyable and stateful (its free list lives in the
  // value) — it must persist, so it lives in unmanaged storage.
  var tablePtr: UnsafeMutablePointer<HandleTable>?
  // object koid → header pointer, for minting
  var objects: [UInt64: UnsafePointer<ObjectHeader>] = [:]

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
  var background = false
  func callerIsBackground() -> Bool { background }

  func copyIn(address: UInt64, bytes: Int) -> [UInt8]? {
    var out: [UInt8] = []
    for i in 0..<UInt64(bytes) {
      guard let b = flatMemoryBox.bytes[address + i] else { return nil }
      out.append(b)
    }
    return out
  }

  func copyOut(address: UInt64, bytes: [UInt8]) -> Bool {
    for (i, b) in bytes.enumerated() { flatMemoryBox.bytes[address + UInt64(i)] = b }
    return true
  }

  var packetCopyIns = 0
  func copyInPacket(address: UInt64, bytes: Int, into writer: inout PacketWriter) -> Bool {
    packetCopyIns += 1
    return writer.writeDirect(bytes) { target in
      for index in 0..<bytes {
        guard let byte = flatMemoryBox.bytes[address + UInt64(index)] else { return false }
        target[index] = byte
      }
      return true
    }
  }

  var packetCopyOuts = 0
  func copyOutPacket(address: UInt64, bytes: PacketBytes) -> Bool {
    packetCopyOuts += 1
    var at = 0
    while at < bytes.count {
      flatMemoryBox.bytes[address + UInt64(at)] = bytes[at]
      at += 1
    }
    return true
  }

  var lastChildKoid: UInt64?, lastChildHandle: UInt64 = 0
  func mintEndpoint(rights: UInt64) -> (koid: UInt64, handle: UInt64)? {
    let header = UnsafeMutablePointer<ObjectHeader>.allocate(capacity: 1)
    header.initialize(to: ObjectHeader(source: ids, ownerJob: 0, kind: TarwinKind.endpoint,
      maximumRights: TarwinRights.defaultCreated)!)
    headers.append(header)
    objects[header.pointee.koid] = UnsafePointer(header)
    guard let name = installHandle(UnsafePointer(header), rights: rights) else { return nil }
    koidByHandle[name] = header.pointee.koid
    lastChildKoid = header.pointee.koid
    lastChildHandle = name
    return (header.pointee.koid, name)
  }

  func retire(_ object: UnsafePointer<ObjectHeader>) {}

  var koidByHandle: [UInt64: UInt64] = [:]
  var completions: [(port: UInt64, key: UInt64, error: UInt64, result0: UInt64, result1: UInt64)] = []
  func postCompletion(
    port: UInt64, key: UInt64, error: UInt64, result0: UInt64, result1: UInt64, aux: UInt64
  ) {
    completions.append((port, key, error, result0, result1))
  }
}

final class FlatMemoryBox {
  var bytes: [UInt64: UInt8] = [:]
}

struct FlatMemoryView {
  let shared: FlatMemoryBox
  subscript(address: UInt64) -> [UInt8]? {
    get {
      var out: [UInt8] = []
      var cursor = address
      while let b = shared.bytes[cursor] {
        out.append(b)
        cursor += 1
      }
      return out.isEmpty ? nil : out
    }
    nonmutating set {
      guard let bytes = newValue else { return }
      for (i, b) in bytes.enumerated() { shared.bytes[address + UInt64(i)] = b }
    }
  }
}

final class EndpointCallsTests: XCTestCase {
  private func netAddress(_ family: UInt32, _ port: UInt16, _ bytes: [UInt8]) -> [UInt8] {
    var out = [UInt8](repeating: 0, count: 32)
    out[0] = UInt8(family & 0xff)
    out[4] = UInt8(port & 0xff)
    out[5] = UInt8(port >> 8)
    for (i, b) in bytes.enumerated() { out[8 + i] = b }
    return out
  }

  private func invoke(
    _ provider: inout EndpointSyncCalls<MockContext>, _ number: UInt64, _ words: [UInt64]
  ) -> CallResult {
    words.withUnsafeBufferPointer { provider.invoke(number: number, words: $0) }
  }

  func testProbePinRoundtrip() {
    let ctx = MockContext()
    ctx.setup()
    let header = UnsafeMutablePointer<ObjectHeader>.allocate(capacity: 1)
    header.initialize(
      to: ObjectHeader(source: ctx.ids, ownerJob: 0, kind: TarwinKind.endpoint, maximumRights: 15)!)
    ctx.headers.append(header)
    guard let name = ctx.installHandle(UnsafePointer(header), rights: 15)
    else { return XCTFail("no install") }
    switch ctx.pinCaller({ $0.pinWithinEpoch(name, kind: TarwinKind.endpoint, need: 8) }) {
    case .found(let grant):
      grant.drop { _ in }
    case .invalidHandle: XCTFail("invalidHandle")
    case .wrongType: XCTFail("wrongType")
    case .accessDenied: XCTFail("accessDenied")
    }
  }

  func testCreateRequiresNetworkEntitlement() {
    let ctx = MockContext()
    ctx.setup()
    var provider = EndpointSyncCalls(ctx)
    // no entitlements: refused
    var result = invoke(&provider, TarwinCall.endpointCreate, [0, 0, 0])
    XCTAssertNotEqual(result.status, 0)
    // client bit: admitted, handle in value0
    ctx.entitlements = 1 << 1
    result = invoke(&provider, TarwinCall.endpointCreate, [0, 0, 0])
    XCTAssertEqual(result.status, 0)
    XCTAssertNotEqual(result.first, 0)
    // unsupported family refused
    result = invoke(&provider, TarwinCall.endpointCreate, [9, 0, 0])
    XCTAssertNotEqual(result.status, 0)
    // Raw/ICMP endpoint objects require the raw entitlement. They are
    // creatable objects, but their packet backend remains deliberately
    // unsupported rather than silently TCP-shaped.
    for proto: UInt64 in [2, 3] {
      result = invoke(&provider, TarwinCall.endpointCreate, [0, proto, 0])
      XCTAssertEqual(result.status, 5 | (6 << 32))
    }
    ctx.entitlements |= NetWorker.networkRaw
    for proto: UInt64 in [2, 3] {
      result = invoke(&provider, TarwinCall.endpointCreate, [0, proto, 0])
      XCTAssertEqual(result.status, 0)
      XCTAssertNotEqual(result.first, 0)
      let koid = ctx.koidByHandle[result.first]!
      XCTAssertEqual(ctx.worker.endpointProtocol(koid), UInt32(proto))
      let bindPort: UInt16 = proto == 2 ? 99 : 0
      ctx.userMemory[0x1800 + proto * 0x100] = netAddress(0, bindPort, [127, 0, 0, 1])
      XCTAssertEqual(
        invoke(&provider, TarwinCall.endpointBind, [result.first, 0x1800 + proto * 0x100]).status,
        0)
      XCTAssertEqual(ctx.worker.binding(of: koid) != nil, true)
    }
    // DualStack is meaningful on IPv6; on IPv4 it is malformed.
    result = invoke(&provider, TarwinCall.endpointCreate, [1, 0, 2])
    XCTAssertEqual(result.status, 0)
    XCTAssertNotEqual(result.first, 0)
    result = invoke(&provider, TarwinCall.endpointCreate, [0, 0, 2])
    XCTAssertEqual(result.status, 1 | (6 << 32))
  }

  func testEndpointFamilyBoundsBindListenAndConnect() {
    let ctx = MockContext()
    ctx.setup()
    ctx.entitlements = NetWorker.networkClient | NetWorker.networkServer
    var provider = EndpointSyncCalls(ctx)
    let v4: [UInt8] = [127, 0, 0, 1]
    let v6: [UInt8] = [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1]
    let invalid = UInt64(1) | (6 << 32)

    for proto: UInt64 in [0, 1] {
      for endpointFamily: UInt64 in [0, 1] {
        let endpoint = invoke(&provider, TarwinCall.endpointCreate, [endpointFamily, proto, 0])
        XCTAssertEqual(endpoint.status, 0)
        let foreignFamily: UInt32 = endpointFamily == 0 ? 1 : 0
        let foreignBytes = endpointFamily == 0 ? v6 : v4
        let at = UInt64(0x2000 + proto * 0x200 + endpointFamily * 0x80)
        ctx.userMemory[at] = netAddress(foreignFamily, 8080, foreignBytes)
        XCTAssertEqual(
          invoke(&provider, TarwinCall.endpointBind, [endpoint.first, at]).status, invalid)
        let koid = ctx.koidByHandle[endpoint.first]!
        if proto == 0 {
          guard case .unbound? = ctx.worker.binding(of: koid) else {
            XCTFail("foreign bind changed endpoint state")
            continue
          }
          XCTAssertEqual(
            ctx.worker.listenEndpoint(
              koid, local: foreignBytes, port: 8080, backlog: 1, receiveBytes: 4096,
              entitlements: ctx.entitlements),
            .invalidTuple)
          ctx.userMemory[at + 0x40] = netAddress(foreignFamily, 80, foreignBytes)
          XCTAssertEqual(
            invoke(&provider, TarwinCall.endpointConnect, [endpoint.first, at + 0x40, 9, 10]).status,
            invalid)
          guard case .unbound? = ctx.worker.binding(of: koid) else {
            XCTFail("foreign connect changed endpoint state")
            continue
          }
        }
        ctx.worker.destroyEndpoint(koid: koid)
      }
    }
  }

  func testRawEndpointSendToLoopsBackAndReceiveFromReportsProtocol() {
    let ctx = MockContext()
    ctx.setup()
    ctx.entitlements = NetWorker.networkRaw
    var provider = EndpointSyncCalls(ctx)
    func invoke(_ number: UInt64, _ words: [UInt64]) -> CallResult {
      words.withUnsafeBufferPointer { provider.invoke(number: number, words: $0) }
    }
    func vector(_ address: UInt64, _ length: Int) -> [UInt8] {
      var out: [UInt8] = []
      for j in 0..<8 { out.append(UInt8((address >> UInt64(j * 8)) & 0xff)) }
      for j in 0..<8 { out.append(UInt8((UInt64(length) >> UInt64(j * 8)) & 0xff)) }
      return out
    }
    func drive(_ ticks: ClosedRange<UInt64>) {
      for tick in ticks {
        ctx.worker.runPass(at: tick)
        for frame in ctx.worker.drainDriver() { _ = ctx.worker.pump.publishLoopback(frame.bytes) }
      }
    }
    let endpoint = invoke(TarwinCall.endpointCreate, [0, 2, 0])
    XCTAssertEqual(endpoint.status, 0)
    ctx.userMemory[0x1000] = netAddress(0, 99, [127, 0, 0, 1])
    XCTAssertEqual(invoke(TarwinCall.endpointBind, [endpoint.first, 0x1000]).status, 0)

    ctx.userMemory[0x4800] = [UInt8](repeating: 0, count: 16)
    ctx.userMemory[0x4900] = [UInt8](repeating: 0, count: 32)
    ctx.userMemory[0x5800] = vector(0x4800, 16)
    XCTAssertEqual(
      invoke(TarwinCall.endpointReceiveFrom, [endpoint.first, 0x5800, 1, 0x4900, 1, 55, 700]).status,
      0)
    ctx.userMemory[0x5000] = [UInt8](repeating: 0, count: 16)
    ctx.userMemory[0x5100] = [UInt8](repeating: 0, count: 32)
    ctx.userMemory[0x6000] = vector(0x5000, 16)
    XCTAssertEqual(
      invoke(TarwinCall.endpointReceiveFrom, [endpoint.first, 0x6000, 1, 0x5100, 0, 55, 701]).status,
      0)
    let payload: [UInt8] = [1, 2, 3, 4]
    ctx.userMemory[0x7000] = payload
    ctx.userMemory[0x7200] = vector(0x7000, payload.count)
    ctx.userMemory[0x2000] = netAddress(0, 99, [127, 0, 0, 1])
    XCTAssertEqual(
      invoke(TarwinCall.endpointSendTo, [endpoint.first, 0x7200, 1, 0x2000, 0, 55, 702]).status, 0)
    drive(1...20)
    guard let send = ctx.completions.first(where: { $0.key == 702 }) else {
      return XCTFail("raw send never completed")
    }
    XCTAssertEqual(send.error, 0)
    guard let peek = ctx.completions.first(where: { $0.key == 700 }) else {
      return XCTFail("raw peek never completed")
    }
    XCTAssertEqual(peek.error, 0)
    XCTAssertEqual(peek.result0, UInt64(payload.count))
    XCTAssertEqual(Array(ctx.userMemory[0x4800]!.prefix(payload.count)), payload)
    guard let receive = ctx.completions.first(where: { $0.key == 701 }) else {
      return XCTFail("raw receive never completed")
    }
    XCTAssertEqual(receive.error, 0)
    XCTAssertEqual(receive.result0, UInt64(payload.count))
    XCTAssertEqual(Array(ctx.userMemory[0x5000]!.prefix(payload.count)), payload)
    let source = ctx.userMemory[0x5100]!
    XCTAssertEqual(Int(source[4]) | Int(source[5]) << 8, 99)
    XCTAssertEqual(Array(source[8..<12]), [127, 0, 0, 1])
    let koid = ctx.koidByHandle[endpoint.first]!
    XCTAssertEqual(ctx.worker.rawMailbox(koid)?.bytesSent, UInt64(payload.count))
    XCTAssertEqual(ctx.worker.rawMailbox(koid)?.bytesReceived, UInt64(payload.count))
  }

  func testIcmpEndpointReceivesChecksumlessMessagesWithoutStealingEcho() {
    let ctx = MockContext()
    ctx.setup()
    ctx.entitlements = NetWorker.networkRaw
    var provider = EndpointSyncCalls(ctx)
    func invoke(_ number: UInt64, _ words: [UInt64]) -> CallResult {
      words.withUnsafeBufferPointer { provider.invoke(number: number, words: $0) }
    }
    func vector(_ address: UInt64, _ length: Int) -> [UInt8] {
      var out: [UInt8] = []
      for j in 0..<8 { out.append(UInt8((address >> UInt64(j * 8)) & 0xff)) }
      for j in 0..<8 { out.append(UInt8((UInt64(length) >> UInt64(j * 8)) & 0xff)) }
      return out
    }
    func drive(_ ticks: ClosedRange<UInt64>) {
      for tick in ticks {
        ctx.worker.runPass(at: tick)
        for frame in ctx.worker.drainDriver() { _ = ctx.worker.pump.publishLoopback(frame.bytes) }
      }
    }
    let endpoint = invoke(TarwinCall.endpointCreate, [0, 3, 0])
    XCTAssertEqual(endpoint.status, 0)
    ctx.userMemory[0x1000] = netAddress(0, 0, [127, 0, 0, 1])
    XCTAssertEqual(invoke(TarwinCall.endpointBind, [endpoint.first, 0x1000]).status, 0)

    for index: UInt64 in 0..<2 {
      ctx.userMemory[0x5000 + index * 0x100] = [UInt8](repeating: 0, count: 32)
      ctx.userMemory[0x6000 + index * 0x100] = vector(0x5000 + index * 0x100, 32)
      XCTAssertEqual(
        invoke(TarwinCall.endpointReceive, [endpoint.first, 0x6000 + index * 0x100, 1, 0, 55, 701 + index]).status,
        0)
    }
    // Echo request type/code plus kernel-owned checksum space, identifier
    // 0x1234, sequence 7. The wire checksum is computed by the kernel.
    let message: [UInt8] = [8, 0, 0, 0, 0x12, 0x34, 0, 7]
    ctx.userMemory[0x7000] = message
    ctx.userMemory[0x7200] = vector(0x7000, message.count)
    ctx.userMemory[0x2000] = netAddress(0, 0, [127, 0, 0, 1])
    XCTAssertEqual(
      invoke(TarwinCall.endpointSendTo, [endpoint.first, 0x7200, 1, 0x2000, 0, 55, 801]).status, 0)
    drive(1...20)
    guard let first = ctx.completions.first(where: { $0.key == 701 }) else {
      return XCTFail("ICMP request tap never completed")
    }
    XCTAssertEqual(first.error, 0)
    XCTAssertEqual(Array(ctx.userMemory[0x5000]!.prefix(4)), [8, 0, 0, 0])
    guard let sent = ctx.completions.first(where: { $0.key == 801 }) else {
      return XCTFail("ICMP send completion missing")
    }
    XCTAssertEqual(sent.error, 0)
    guard let echoed = ctx.completions.first(where: { $0.key == 702 }) else {
      return XCTFail("ICMP echo reply tap never completed")
    }
    XCTAssertEqual(echoed.error, 0)
    XCTAssertEqual(Array(ctx.userMemory[0x5100]!.prefix(4)), [0, 0, 0, 0])
  }

  func testRawEndpointBufferAndBroadcastOptions() {
    let ctx = MockContext()
    ctx.setup()
    ctx.entitlements = NetWorker.networkRaw
    var provider = EndpointSyncCalls(ctx)
    func invoke(_ number: UInt64, _ words: [UInt64]) -> CallResult {
      words.withUnsafeBufferPointer { provider.invoke(number: number, words: $0) }
    }
    func u32(_ value: UInt32) -> [UInt8] {
      [
        UInt8(value & 0xff), UInt8((value >> 8) & 0xff), UInt8((value >> 16) & 0xff),
        UInt8((value >> 24) & 0xff),
      ]
    }
    func setOption(_ endpoint: UInt64, _ option: UInt64, _ value: UInt32) -> CallResult {
      ctx.userMemory[0x1200] = u32(value)
      return invoke(TarwinCall.endpointSetOption, [endpoint, option, 0x1200, 4])
    }
    func optionValue(_ endpoint: UInt64, _ option: UInt64) -> UInt32? {
      ctx.userMemory[0x1300] = [0, 0, 0, 0]
      let result = invoke(TarwinCall.endpointGetOption, [endpoint, option, 0x1300, 4])
      guard result.status == 0, result.first == 4, let raw = ctx.userMemory[0x1300] else { return nil }
      return UInt32(raw[0]) | UInt32(raw[1]) << 8 | UInt32(raw[2]) << 16 | UInt32(raw[3]) << 24
    }
    let endpoint = invoke(TarwinCall.endpointCreate, [0, 2, 0])
    XCTAssertEqual(endpoint.status, 0)
    XCTAssertEqual(optionValue(endpoint.first, 5), 1 << 20)
    XCTAssertEqual(setOption(endpoint.first, 5, 128).status, 0)
    XCTAssertEqual(optionValue(endpoint.first, 5), 128)
    XCTAssertEqual(setOption(endpoint.first, 6, 128).status, 10 | (6 << 32))
    ctx.userMemory[0x1000] = netAddress(0, 99, [127, 0, 0, 1])
    XCTAssertEqual(invoke(TarwinCall.endpointBind, [endpoint.first, 0x1000]).status, 0)
    XCTAssertEqual(optionValue(endpoint.first, 5), 128)
    XCTAssertEqual(setOption(endpoint.first, 9, 1).status, 0)
    XCTAssertEqual(optionValue(endpoint.first, 9), 1)
  }

  func testBindListenFlowThroughProvider() {
    let ctx = MockContext()
    ctx.setup()
    ctx.entitlements = (1 << 1) | (1 << 2)
    var provider = EndpointSyncCalls(ctx)
    let created = invoke(&provider, TarwinCall.endpointCreate, [0, 0, 0])
    XCTAssertEqual(created.status, 0)
    let handle = created.first
    // bind: address pointer in user memory
    ctx.userMemory[0x1000] = netAddress(0, 80, [10, 0, 0, 1])
    let bound = invoke(&provider, TarwinCall.endpointBind, [handle, 0x1000])
    XCTAssertEqual(bound.status, 0)
    // listen on the bound tuple
    let listened = invoke(&provider, TarwinCall.endpointListen, [handle, 8])
    XCTAssertEqual(listened.status, 0)
    // the worker bound a listener
    guard let koid = ctx.objects.keys.first, case .listener? = ctx.worker.binding(of: koid)
    else { return XCTFail("no listener binding") }
  }

  func testListenWithoutServerEntitlementDenied() {
    let ctx = MockContext()
    ctx.setup()
    ctx.entitlements = 1 << 1  // client only
    var provider = EndpointSyncCalls(ctx)
    let created = invoke(&provider, TarwinCall.endpointCreate, [0, 0, 0])
    let handle = created.first
    ctx.userMemory[0x1000] = netAddress(0, 80, [10, 0, 0, 1])
    _ = invoke(&provider, TarwinCall.endpointBind, [handle, 0x1000])
    let listened = invoke(&provider, TarwinCall.endpointListen, [handle, 8])
    XCTAssertNotEqual(listened.status, 0)
  }

  func testSetGetOptionRoundtrip() {
    let ctx = MockContext()
    ctx.setup()
    ctx.entitlements = 1 << 1
    var provider = EndpointSyncCalls(ctx)
    let created = invoke(&provider, TarwinCall.endpointCreate, [0, 0, 0])
    let handle = created.first
    // setOption NoDelay(0) = 1
    ctx.userMemory[0x2000] = [1, 0, 0, 0]
    let set = invoke(&provider, TarwinCall.endpointSetOption, [handle, 0, 0x2000, 4])
    XCTAssertEqual(set.status, 0)
    // getOption reads it back
    ctx.userMemory[0x3000] = [0, 0, 0, 0]
    let got = invoke(&provider, TarwinCall.endpointGetOption, [handle, 0, 0x3000, 4])
    XCTAssertEqual(got.status, 0)
    XCTAssertEqual(got.first, 4)
    XCTAssertEqual(ctx.userMemory[0x3000], [1, 0, 0, 0])
    // unknown option number is Unsupported without touching the value memory
    let bad = invoke(&provider, TarwinCall.endpointSetOption, [handle, 99, 0xdead, 4])
    XCTAssertEqual(bad.status, 10 | (6 << 32))
    // u32 options are exact-width: short, long and wild lengths are invalid,
    // never an overread or copy amplification.
    for length: UInt64 in [0, 3, 5, UInt64.max] {
      let badLength = invoke(&provider, TarwinCall.endpointSetOption, [handle, 0, 0x2000, length])
      XCTAssertEqual(badLength.status, 1 | (6 << 32))
    }
  }


  func testIpV6OnlyOptionRoundtripThroughProvider() {
    let ctx = MockContext()
    ctx.setup()
    ctx.entitlements = 1 << 1
    var provider = EndpointSyncCalls(ctx)
    let created = invoke(&provider, TarwinCall.endpointCreate, [1, 1, 2])
    XCTAssertEqual(created.status, 0)
    let handle = created.first
    let koid = ctx.koidByHandle[handle]!
    XCTAssertFalse(ctx.worker.ipV6Only(koid) ?? true)
    ctx.userMemory[0x2100] = [1, 0, 0, 0]
    XCTAssertEqual(invoke(&provider, TarwinCall.endpointSetOption, [handle, 21, 0x2100, 4]).status, 0)
    XCTAssertTrue(ctx.worker.ipV6Only(koid) ?? false)
    ctx.userMemory[0x3100] = [0, 0, 0, 0]
    let got = invoke(&provider, TarwinCall.endpointGetOption, [handle, 21, 0x3100, 4])
    XCTAssertEqual(got.status, 0)
    XCTAssertEqual(ctx.userMemory[0x3100], [1, 0, 0, 0])
    ctx.userMemory[0x4100] = netAddress(1, 5300, [UInt8](repeating: 0, count: 16))
    XCTAssertEqual(invoke(&provider, TarwinCall.endpointBind, [handle, 0x4100]).status, 0)
    XCTAssertEqual(
      invoke(&provider, TarwinCall.endpointSetOption, [handle, 21, 0x2100, 4]).status,
      23 | (6 << 32))
  }

  func testWrongHandleTypeRejected() {
    let ctx = MockContext()
    ctx.setup()
    ctx.entitlements = 1 << 1
    var provider = EndpointSyncCalls(ctx)
    // a port object, not an endpoint
    let header = UnsafeMutablePointer<ObjectHeader>.allocate(capacity: 1)
    header.initialize(
      to: ObjectHeader(source: ctx.ids, ownerJob: 0, kind: TarwinKind.port, maximumRights: 15)!)
    ctx.headers.append(header)
    guard let name = ctx.installHandle(UnsafePointer(header), rights: 15)
    else { return XCTFail("no install") }
    ctx.userMemory[0x1000] = netAddress(0, 80, [10, 0, 0, 1])
    let result = invoke(&provider, TarwinCall.endpointBind, [name, 0x1000])
    XCTAssertNotEqual(result.status, 0)
  }
}


// MARK: - connect completion (WORKER.md step 7, async initiation)

final class EndpointConnectTests: XCTestCase {
  private func netAddress(_ family: UInt32, _ port: UInt16, _ bytes: [UInt8]) -> [UInt8] {
    var out = [UInt8](repeating: 0, count: 32)
    out[0] = UInt8(family & 0xff)
    out[4] = UInt8(port & 0xff)
    out[5] = UInt8(port >> 8)
    for (i, b) in bytes.enumerated() { out[8 + i] = b }
    return out
  }

  private func invoke(
    _ provider: inout EndpointSyncCalls<MockContext>, _ number: UInt64, _ words: [UInt64]
  ) -> CallResult {
    words.withUnsafeBufferPointer { provider.invoke(number: number, words: $0) }
  }

  private func route(_ worker: NetWorker) {
    for egress in worker.drainDriver() {
      _ = worker.pump.publishLoopback(egress.bytes)
    }
  }

  func testConnectCompletionPostsOnEstablishment() {
    let ctx = MockContext()
    ctx.setup()
    ctx.entitlements = (1 << 1) | (1 << 2)
    var provider = EndpointSyncCalls(ctx)
    // listener endpoint
    let server = invoke(&provider, TarwinCall.endpointCreate, [0, 0, 0])
    ctx.userMemory[0x1000] = netAddress(0, 80, [127, 0, 0, 1])
    XCTAssertEqual(invoke(&provider, TarwinCall.endpointBind, [server.first, 0x1000]).status, 0)
    XCTAssertEqual(invoke(&provider, TarwinCall.endpointListen, [server.first, 8]).status, 0)
    // client endpoint connects
    let client = invoke(&provider, TarwinCall.endpointCreate, [0, 0, 0])
    ctx.userMemory[0x2000] = netAddress(0, 80, [127, 0, 0, 1])
    let connected = invoke(&provider, TarwinCall.endpointConnect, [client.first, 0x2000, 55, 99])
    XCTAssertEqual(connected.status, 0)
    XCTAssertTrue(ctx.completions.isEmpty)  // async — nothing yet
    // drive passes; loopback carries the handshake
    for tick: UInt64 in 1...15 {
      ctx.worker.runPass(at: tick)
      route(ctx.worker)
    }
    XCTAssertEqual(ctx.completions.count, 1)
    XCTAssertEqual(ctx.completions[0].key, 99)
    XCTAssertEqual(ctx.completions[0].port, 55)
    XCTAssertEqual(ctx.completions[0].error, 0)
  }

  func testConnectSequenceDependsOnSecretClockAndTuple() {
    func sequence(at now: UInt64, port: UInt16, entropy: UInt32) -> UInt32? {
      let ctx = MockContext(entropy: { (entropy, nil) })
      ctx.setup()
      ctx.entitlements = 1 << 1
      ctx.worker.runPass(at: now)
      var provider = EndpointSyncCalls(ctx)
      let endpoint = invoke(&provider, TarwinCall.endpointCreate, [0, 0, 0])
      ctx.userMemory[0x2000] = netAddress(0, port, [192, 0, 2, 1])
      guard invoke(&provider, TarwinCall.endpointConnect, [endpoint.first, 0x2000, 55, 99]).status == 0
      else { return nil }
      return ctx.worker.drainDriver().first.flatMap { tcpSegment($0.bytes)?.sequence }
    }
    guard let first = sequence(at: 4_000, port: 80, entropy: 77),
      let later = sequence(at: 44_000, port: 80, entropy: 77),
      let otherTuple = sequence(at: 4_000, port: 81, entropy: 77),
      let otherSecret = sequence(at: 4_000, port: 80, entropy: 78)
    else { return XCTFail("no SYN") }
    XCTAssertEqual(later &- first, 10)
    XCTAssertNotEqual(first, otherTuple)
    XCTAssertNotEqual(first, otherSecret)
  }

  func testConnectRequiresEntitlement() {
    let ctx = MockContext()
    ctx.setup()
    ctx.entitlements = 1 << 3  // local only
    var provider = EndpointSyncCalls(ctx)
    let client = invoke(&provider, TarwinCall.endpointCreate, [0, 0, 0])
    ctx.userMemory[0x2000] = netAddress(0, 80, [8, 8, 8, 8])
    let connected = invoke(&provider, TarwinCall.endpointConnect, [client.first, 0x2000, 55, 99])
    XCTAssertNotEqual(connected.status, 0)
    XCTAssertTrue(ctx.completions.isEmpty)
  }
}



final class EndpointFastOpenTests: XCTestCase {
  private func netAddress(_ family: UInt32, _ port: UInt16, _ bytes: [UInt8]) -> [UInt8] {
    var out = [UInt8](repeating: 0, count: 32)
    out[0] = UInt8(family & 0xff)
    out[4] = UInt8(port & 0xff)
    out[5] = UInt8(port >> 8)
    for (i, b) in bytes.enumerated() { out[8 + i] = b }
    return out
  }

  private func invoke(
    _ provider: inout EndpointSyncCalls<MockContext>, _ number: UInt64, _ words: [UInt64]
  ) -> CallResult {
    words.withUnsafeBufferPointer { provider.invoke(number: number, words: $0) }
  }

  private func route(_ worker: NetWorker) {
    for egress in worker.drainDriver() {
      _ = worker.pump.publishLoopback(egress.bytes)
    }
  }

  private func setOption(
    _ provider: inout EndpointSyncCalls<MockContext>, _ endpoint: UInt64,
    _ option: UInt64, _ value: UInt32, context: MockContext
  ) -> CallResult {
    context.userMemory[0x1200] = [
      UInt8(value & 0xff), UInt8((value >> 8) & 0xff), UInt8((value >> 16) & 0xff),
      UInt8((value >> 24) & 0xff),
    ]
    return invoke(&provider, TarwinCall.endpointSetOption, [endpoint, option, 0x1200, 4])
  }

  func testFirstConnectRequestsCookieAndSecondUsesCachedCookie() {
    let ctx = MockContext()
    ctx.setup()
    ctx.entitlements = (1 << 1) | (1 << 2)
    var provider = EndpointSyncCalls(ctx)

    let server = invoke(&provider, TarwinCall.endpointCreate, [0, 0, 0])
    XCTAssertEqual(setOption(&provider, server.first, 20, 1, context: ctx).status, 0)
    ctx.userMemory[0x1000] = netAddress(0, 80, [127, 0, 0, 1])
    XCTAssertEqual(invoke(&provider, TarwinCall.endpointBind, [server.first, 0x1000]).status, 0)
    XCTAssertEqual(invoke(&provider, TarwinCall.endpointListen, [server.first, 8]).status, 0)

    let first = invoke(&provider, TarwinCall.endpointCreate, [0, 0, 0])
    XCTAssertEqual(setOption(&provider, first.first, 20, 1, context: ctx).status, 0)
    ctx.userMemory[0x2000] = netAddress(0, 80, [127, 0, 0, 1])
    XCTAssertEqual(
      invoke(&provider, TarwinCall.endpointConnect, [first.first, 0x2000, 55, 99]).status, 0)
    let firstEgress = ctx.worker.drainDriver()
    XCTAssertEqual(firstEgress.count, 1)
    let firstSyn = tcpSegment(firstEgress[0].bytes)
    XCTAssertEqual(firstSyn?.options.fastOpenCookieRequest, true)
    XCTAssertNil(firstSyn?.options.fastOpenCookie)
    for egress in firstEgress { XCTAssertTrue(ctx.worker.pump.publishLoopback(egress.bytes)) }
    for tick: UInt64 in 1...15 {
      ctx.worker.runPass(at: tick)
      route(ctx.worker)
    }
    XCTAssertEqual(ctx.completions.filter { $0.key == 99 && $0.error == 0 }.count, 1)

    let second = invoke(&provider, TarwinCall.endpointCreate, [0, 0, 0])
    XCTAssertEqual(setOption(&provider, second.first, 20, 1, context: ctx).status, 0)
    XCTAssertEqual(
      invoke(&provider, TarwinCall.endpointConnect, [second.first, 0x2000, 55, 100]).status, 0)
    let secondEgress = ctx.worker.drainDriver()
    XCTAssertEqual(secondEgress.count, 1)
    let secondSyn = tcpSegment(secondEgress[0].bytes)
    XCTAssertEqual(secondSyn?.options.fastOpenCookie?.count, 16)
    XCTAssertFalse(secondSyn?.options.fastOpenCookieRequest ?? true)
    XCTAssertTrue(secondSyn?.payload.isEmpty ?? false)
  }

  func testFastOpenOptionReadbackAndLiveRejection() {
    let ctx = MockContext()
    ctx.setup()
    ctx.entitlements = 1 << 1
    var provider = EndpointSyncCalls(ctx)
    let endpoint = invoke(&provider, TarwinCall.endpointCreate, [0, 0, 0])
    XCTAssertEqual(setOption(&provider, endpoint.first, 20, 1, context: ctx).status, 0)
    ctx.userMemory[0x1300] = [0, 0, 0, 0]
    let got = invoke(&provider, TarwinCall.endpointGetOption, [endpoint.first, 20, 0x1300, 4])
    XCTAssertEqual(got.status, 0)
    XCTAssertEqual(got.first, 4)
    XCTAssertEqual(ctx.userMemory[0x1300], [1, 0, 0, 0])

    ctx.userMemory[0x2000] = netAddress(0, 80, [127, 0, 0, 1])
    XCTAssertEqual(
      invoke(&provider, TarwinCall.endpointConnect, [endpoint.first, 0x2000, 55, 99]).status, 0)
    XCTAssertNotEqual(setOption(&provider, endpoint.first, 20, 0, context: ctx).status, 0)
  }
}


// MARK: - accept completion (WORKER.md step 7, child minting)

final class EndpointAcceptProviderTests: XCTestCase {
  private func netAddress(_ family: UInt32, _ port: UInt16, _ bytes: [UInt8]) -> [UInt8] {
    var out = [UInt8](repeating: 0, count: 32)
    out[0] = UInt8(family & 0xff)
    out[4] = UInt8(port & 0xff)
    out[5] = UInt8(port >> 8)
    for (i, b) in bytes.enumerated() { out[8 + i] = b }
    return out
  }

  private func invoke(
    _ provider: inout EndpointSyncCalls<MockContext>, _ number: UInt64, _ words: [UInt64]
  ) -> CallResult {
    words.withUnsafeBufferPointer { provider.invoke(number: number, words: $0) }
  }

  private func route(_ worker: NetWorker) {
    for egress in worker.drainDriver() {
      _ = worker.pump.publishLoopback(egress.bytes)
    }
  }

  func testAcceptMintsChildWithStreamBinding() {
    let ctx = MockContext()
    ctx.setup()
    ctx.entitlements = (1 << 1) | (1 << 2)
    var provider = EndpointSyncCalls(ctx)
    // listener, with stream buffer template options fixed before listen
    let server = invoke(&provider, TarwinCall.endpointCreate, [0, 0, 0])
    ctx.userMemory[0x1200] = [0x00, 0x80, 0, 0]  // 32768 LE
    XCTAssertEqual(invoke(&provider, TarwinCall.endpointSetOption, [server.first, 5, 0x1200, 4]).status, 0)
    ctx.userMemory[0x1200] = [0x39, 0x30, 0, 0]  // 12345 LE
    XCTAssertEqual(invoke(&provider, TarwinCall.endpointSetOption, [server.first, 6, 0x1200, 4]).status, 0)
    ctx.userMemory[0x1000] = netAddress(0, 80, [127, 0, 0, 1])
    _ = invoke(&provider, TarwinCall.endpointBind, [server.first, 0x1000])
    _ = invoke(&provider, TarwinCall.endpointListen, [server.first, 8])
    // submit accept BEFORE any connection — completion waits
    ctx.userMemory[0x3000] = [UInt8](repeating: 0xcd, count: 32)
    _ = invoke(&provider, TarwinCall.endpointAccept, [server.first, 0x3000, 55, 77])
    // client connects through the provider as well
    let client = invoke(&provider, TarwinCall.endpointCreate, [0, 0, 0])
    ctx.userMemory[0x2000] = netAddress(0, 80, [127, 0, 0, 1])
    _ = invoke(&provider, TarwinCall.endpointConnect, [client.first, 0x2000, 55, 98])
    for tick: UInt64 in 1...15 {
      ctx.worker.runPass(at: tick)
      route(ctx.worker)
    }
    // two completions: accept(key 77) and connect(key 98)
    XCTAssertEqual(ctx.completions.count, 2)
    guard let acceptCompletion = ctx.completions.first(where: { $0.key == 77 }) else {
      return XCTFail("no accept completion")
    }
    XCTAssertEqual(acceptCompletion.error, 0)
    // out_peer filled: v4 family, the client's ephemeral port
    let peer = ctx.userMemory[0x3000]!
    XCTAssertEqual(peer[0], 0)  // v4
    XCTAssertEqual(Array(peer[8..<12]), [127, 0, 0, 1])
    XCTAssertNotEqual(peer[4] == 0 && peer[5] == 0, true)  // nonzero port
    // the minted child handle pins as a live endpoint object, and the
    // worker binds it to the promoted stream
    switch ctx.pinCaller({
      $0.pinWithinEpoch(acceptCompletion.error == 0 ? ctx.lastChildHandle : 0, kind: TarwinKind.endpoint, need: 4)
    }) {
    case .found(let grant):
      grant.drop { _ in }
    default:
      XCTFail("child handle does not pin")
    }
    guard let childKoid = ctx.lastChildKoid,
      case .stream(let childConnection, _)? = ctx.worker.binding(of: childKoid)
    else { return XCTFail("child not bound as stream") }
    let inherited = ctx.worker.pump.withConnectionAccess(childConnection) {
      (receive: $0.receiveBufferBytes, send: $0.sendBufferLimit)
    }
    XCTAssertEqual(inherited?.receive, 32_768)
    XCTAssertEqual(inherited?.send, 12_345)
  }

  func testAcceptOnNonListenerIsBadState() {
    let ctx = MockContext()
    ctx.setup()
    ctx.entitlements = (1 << 1) | (1 << 2)
    var provider = EndpointSyncCalls(ctx)
    let created = invoke(&provider, TarwinCall.endpointCreate, [0, 0, 0])
    ctx.userMemory[0x3000] = [UInt8](repeating: 0, count: 32)
    let result = invoke(&provider, TarwinCall.endpointAccept, [created.first, 0x3000, 55, 77])
    XCTAssertNotEqual(result.status, 0)
    XCTAssertTrue(ctx.completions.isEmpty)
  }
}

// MARK: - stream send/receive providers (copy-mode v1)

final class EndpointStreamIoTests: XCTestCase {
  private func netAddress(_ family: UInt32, _ port: UInt16, _ bytes: [UInt8]) -> [UInt8] {
    var out = [UInt8](repeating: 0, count: 32)
    out[0] = UInt8(family)
    out[4] = UInt8(port & 0xff)
    out[5] = UInt8(port >> 8)
    for (i, b) in bytes.enumerated() { out[8 + i] = b }
    return out
  }

  private func invoke(
    _ provider: inout EndpointSyncCalls<MockContext>, _ number: UInt64, _ words: [UInt64]
  ) -> CallResult {
    words.withUnsafeBufferPointer { provider.invoke(number: number, words: $0) }
  }

  private func route(_ worker: NetWorker) {
    for frame in worker.drainDriver() {
      _ = worker.pump.publishLoopback(frame.bytes)
    }
  }

  /// Encode a buffer list: 16 bytes an entry, address @0, length @8.
  private func vector(_ spans: [(UInt64, Int)]) -> [UInt8] {
    var out: [UInt8] = []
    for (address, length) in spans {
      for j in 0..<8 { out.append(UInt8((address >> UInt64(j * 8)) & 0xff)) }
      for j in 0..<8 { out.append(UInt8((UInt64(length) >> UInt64(j * 8)) & 0xff)) }
    }
    return out
  }

  /// Establish a client/server stream pair entirely through the providers
  /// and return both endpoint handles.
  private func establishedPair(
    _ provider: inout EndpointSyncCalls<MockContext>, _ ctx: MockContext
  ) -> (client: UInt64, server: UInt64) {
    let listener = invoke(&provider, TarwinCall.endpointCreate, [0, 0, 0])
    ctx.userMemory[0x1000] = netAddress(0, 80, [127, 0, 0, 1])
    _ = invoke(&provider, TarwinCall.endpointBind, [listener.first, 0x1000])
    _ = invoke(&provider, TarwinCall.endpointListen, [listener.first, 8])
    ctx.userMemory[0x3000] = [UInt8](repeating: 0, count: 32)
    _ = invoke(&provider, TarwinCall.endpointAccept, [listener.first, 0x3000, 55, 77])
    let client = invoke(&provider, TarwinCall.endpointCreate, [0, 0, 0])
    ctx.userMemory[0x2000] = netAddress(0, 80, [127, 0, 0, 1])
    _ = invoke(&provider, TarwinCall.endpointConnect, [client.first, 0x2000, 55, 98])
    for tick: UInt64 in 1...15 {
      ctx.worker.runPass(at: tick)
      route(ctx.worker)
    }
    return (client.first, ctx.lastChildHandle)
  }

  func testSendReceiveAcrossEstablishedPair() {
    let ctx = MockContext()
    ctx.setup()
    ctx.entitlements = (1 << 1) | (1 << 2)
    var provider = EndpointSyncCalls(ctx)
    let pair = establishedPair(&provider, ctx)
    XCTAssertEqual(ctx.completions.count, 2)
    ctx.completions.removeAll()

    // receive submitted first on the server side: WaitAll over exactly the
    // message length, because TCP may segment the independent spans
    // differently while Nagle avoidance is active.
    let message = Array("hello wire".utf8)
    ctx.userMemory[0x5000] = [UInt8](repeating: 0, count: 64)
    ctx.userMemory[0x6000] = vector([(0x5000, message.count)])
    let sub = invoke(&provider, TarwinCall.endpointReceive, [pair.server, 0x6000, 1, 2, 55, 201])
    XCTAssertEqual(sub.status, 0)
    // client sends "hello wire" split across two vector spans
    ctx.userMemory[0x7000] = Array(message.prefix(5))
    ctx.userMemory[0x7100] = Array(message.dropFirst(5))
    // The empty middle span is part of the vector geometry but contributes
    // no stream bytes; the fixed send cursor must skip it while preserving
    // the order of the two writable spans around it.
    ctx.userMemory[0x7200] = vector([(0x7000, 5), (0x7050, 0), (0x7100, message.count - 5)])
    let ssub = invoke(&provider, TarwinCall.endpointSend, [pair.client, 0x7200, 3, 0, 55, 202])
    XCTAssertEqual(ssub.status, 0)

    for tick: UInt64 in 20...40 {
      ctx.worker.runPass(at: tick)
      route(ctx.worker)
    }
    XCTAssertEqual(ctx.completions.count, 2)
    guard let sendCompletion = ctx.completions.first(where: { $0.key == 202 }),
      let receiveCompletion = ctx.completions.first(where: { $0.key == 201 })
    else { return XCTFail("missing completions: \(ctx.completions)") }
    XCTAssertEqual(sendCompletion.error, 0)
    XCTAssertEqual(sendCompletion.result0, UInt64(message.count))
    XCTAssertEqual(receiveCompletion.error, 0)
    XCTAssertEqual(receiveCompletion.result0, UInt64(message.count))
    // vector-copy reassembly: both spans concatenated in order
    XCTAssertEqual(Array(ctx.userMemory[0x5000]!.prefix(message.count)), message)
  }

  func testReverseDirectionAndWaitAll() {
    let ctx = MockContext()
    ctx.setup()
    ctx.entitlements = (1 << 1) | (1 << 2)
    var provider = EndpointSyncCalls(ctx)
    let pair = establishedPair(&provider, ctx)
    ctx.completions.removeAll()

    // WaitAll receive of exactly the server's reply length: completes only
    // when the full capacity is readable.
    ctx.userMemory[0x5000] = [UInt8](repeating: 0, count: 64)
    ctx.userMemory[0x6000] = vector([(0x5000, 12)])
    _ = invoke(&provider, TarwinCall.endpointReceive, [pair.client, 0x6000, 1, 2, 55, 301])
    // server replies "pong pong!!" (12 bytes)
    let reply = Array("pong pong!!".utf8) + [UInt8]("!".utf8)
    ctx.userMemory[0x7000] = reply
    ctx.userMemory[0x7200] = vector([(0x7000, reply.count)])
    _ = invoke(&provider, TarwinCall.endpointSend, [pair.server, 0x7200, 1, 0, 55, 302])
    for tick: UInt64 in 20...45 {
      ctx.worker.runPass(at: tick)
      route(ctx.worker)
    }
    guard let receiveCompletion = ctx.completions.first(where: { $0.key == 301 }) else {
      return XCTFail("no receive completion")
    }
    XCTAssertEqual(receiveCompletion.error, 0)
    XCTAssertEqual(receiveCompletion.result0, 12)
    XCTAssertEqual(Array(ctx.userMemory[0x5000]!.prefix(12)), Array(reply.prefix(12)))
  }

  func testSendOnUnboundEndpointIsBadState() {
    let ctx = MockContext()
    ctx.setup()
    ctx.entitlements = (1 << 1) | (1 << 2)
    var provider = EndpointSyncCalls(ctx)
    let created = invoke(&provider, TarwinCall.endpointCreate, [0, 0, 0])
    ctx.userMemory[0x7000] = [1, 2, 3]
    ctx.userMemory[0x7200] = vector([(0x7000, 3)])
    let result = invoke(&provider, TarwinCall.endpointSend, [created.first, 0x7200, 1, 0, 55, 401])
    XCTAssertNotEqual(result.status, 0)
  }

  func testReceivePeekDoesNotConsumeStreamBytes() {
    let ctx = MockContext()
    ctx.setup()
    ctx.entitlements = (1 << 1) | (1 << 2)
    var provider = EndpointSyncCalls(ctx)
    let pair = establishedPair(&provider, ctx)
    ctx.completions.removeAll()

    let message = Array("peek stream".utf8)
    ctx.userMemory[0x5000] = [UInt8](repeating: 0, count: 32)
    ctx.userMemory[0x6000] = vector([(0x5000, message.count)])
    XCTAssertEqual(
      invoke(&provider, TarwinCall.endpointReceive, [pair.server, 0x6000, 1, 1, 55, 601]).status,
      0)
    ctx.userMemory[0x7000] = message
    ctx.userMemory[0x7200] = vector([(0x7000, message.count)])
    XCTAssertEqual(
      invoke(&provider, TarwinCall.endpointSend, [pair.client, 0x7200, 1, 0, 55, 602]).status,
      0)
    for tick: UInt64 in 20...40 {
      ctx.worker.runPass(at: tick)
      route(ctx.worker)
    }
    guard let peekCompletion = ctx.completions.first(where: { $0.key == 601 }) else {
      return XCTFail("no peek completion")
    }
    XCTAssertEqual(peekCompletion.error, 0)
    XCTAssertEqual(peekCompletion.result0, UInt64(message.count))
    XCTAssertEqual(Array(ctx.userMemory[0x5000]!.prefix(message.count)), message)
    guard let serverKoid = ctx.koidByHandle[pair.server] else { return XCTFail("no server koid") }
    XCTAssertEqual(ctx.worker.streamReadable(serverKoid), message.count)

    ctx.userMemory[0x5400] = [UInt8](repeating: 0, count: 32)
    ctx.userMemory[0x6400] = vector([(0x5400, message.count)])
    XCTAssertEqual(
      invoke(&provider, TarwinCall.endpointReceive, [pair.server, 0x6400, 1, 0, 55, 603]).status,
      0)
    for tick: UInt64 in 41...55 {
      ctx.worker.runPass(at: tick)
      route(ctx.worker)
    }
    guard let readCompletion = ctx.completions.first(where: { $0.key == 603 }) else {
      return XCTFail("peek consumed the stream bytes")
    }
    XCTAssertEqual(readCompletion.error, 0)
    XCTAssertEqual(readCompletion.result0, UInt64(message.count))
    XCTAssertEqual(Array(ctx.userMemory[0x5400]!.prefix(message.count)), message)
    XCTAssertEqual(ctx.worker.streamReadable(serverKoid), 0)
  }

  func testWaitAllReleasesShortFinalReadAtOrderlyClose() {
    let ctx = MockContext()
    ctx.setup()
    ctx.entitlements = (1 << 1) | (1 << 2)
    var provider = EndpointSyncCalls(ctx)
    let pair = establishedPair(&provider, ctx)
    ctx.completions.removeAll()

    let message = Array("short".utf8)
    ctx.userMemory[0x5000] = [UInt8](repeating: 0, count: 32)
    ctx.userMemory[0x6000] = vector([(0x5000, 16)])
    XCTAssertEqual(
      invoke(&provider, TarwinCall.endpointReceive, [pair.server, 0x6000, 1, 2, 55, 611]).status,
      0)
    ctx.userMemory[0x7000] = message
    ctx.userMemory[0x7200] = vector([(0x7000, message.count)])
    XCTAssertEqual(
      invoke(&provider, TarwinCall.endpointSend, [pair.client, 0x7200, 1, 0, 55, 612]).status,
      0)
    for tick: UInt64 in 50...55 {
      ctx.worker.runPass(at: tick)
      route(ctx.worker)
    }
    guard ctx.completions.contains(where: { $0.key == 612 && $0.error == 0 }) else {
      return XCTFail("short write did not enter the stream before close")
    }
    guard let clientKoid = ctx.koidByHandle[pair.client] else { return XCTFail("no client koid") }
    XCTAssertTrue(ctx.worker.finishStream(clientKoid, at: 56))
    for tick: UInt64 in 57...80 {
      ctx.worker.runPass(at: tick)
      route(ctx.worker)
    }
    guard let completion = ctx.completions.first(where: { $0.key == 611 }) else {
      return XCTFail("WaitAll stayed blocked behind end-of-input")
    }
    XCTAssertEqual(completion.error, 0)
    XCTAssertEqual(completion.result0, UInt64(message.count))
    XCTAssertEqual(Array(ctx.userMemory[0x5000]!.prefix(message.count)), message)
  }

  func testReceiveCompletesZeroOnOrderlyClose() {
    let ctx = MockContext()
    ctx.setup()
    ctx.entitlements = (1 << 1) | (1 << 2)
    var provider = EndpointSyncCalls(ctx)
    let pair = establishedPair(&provider, ctx)
    ctx.completions.removeAll()

    ctx.userMemory[0x5000] = [UInt8](repeating: 0, count: 32)
    ctx.userMemory[0x6000] = vector([(0x5000, 16)])
    _ = invoke(&provider, TarwinCall.endpointReceive, [pair.server, 0x6000, 1, 0, 55, 501])
    // client finishes its sending side: orderly close propagates
    guard let clientKoid = ctx.koidByHandle[pair.client] else { return XCTFail("no client koid") }
    XCTAssertTrue(ctx.worker.finishStream(clientKoid, at: 50))
    for tick: UInt64 in 51...70 {
      ctx.worker.runPass(at: tick)
      route(ctx.worker)
    }
    guard let completion = ctx.completions.first(where: { $0.key == 501 }) else {
      return XCTFail("no close completion")
    }
    XCTAssertEqual(completion.error, 0)
    XCTAssertEqual(completion.result0, 0)
  }
}

// MARK: - EndpointInfo topic mapping (§15.2)

final class EndpointInfoTests: XCTestCase {
  private func netAddress(_ family: UInt32, _ port: UInt16, _ bytes: [UInt8]) -> [UInt8] {
    var out = [UInt8](repeating: 0, count: 32)
    out[0] = UInt8(family)
    out[4] = UInt8(port & 0xff)
    out[5] = UInt8(port >> 8)
    for (i, b) in bytes.enumerated() { out[8 + i] = b }
    return out
  }

  private func u32(_ info: [UInt8], _ at: Int) -> UInt32 {
    UInt32(info[at]) | UInt32(info[at + 1]) << 8 | UInt32(info[at + 2]) << 16
      | UInt32(info[at + 3]) << 24
  }

  private func u64(_ info: [UInt8], _ at: Int) -> UInt64 {
    var v: UInt64 = 0
    for j in 0..<8 { v |= UInt64(info[at + j]) << UInt64(j * 8) }
    return v
  }

  func testInfoLifecycleStates() {
    let ctx = MockContext()
    ctx.setup()
    ctx.entitlements = (1 << 1) | (1 << 2)
    var provider = EndpointSyncCalls(ctx)
    func invoke(_ number: UInt64, _ words: [UInt64]) -> CallResult {
      words.withUnsafeBufferPointer { provider.invoke(number: number, words: $0) }
    }
    // unbound
    let created = invoke(TarwinCall.endpointCreate, [0, 0, 0])
    let koid = ctx.koidByHandle[created.first]!
    var info = ctx.worker.endpointInfo(koid)!
    XCTAssertEqual(info.count, 96)
    XCTAssertEqual(u32(info, 8), 0)  // Unbound
    XCTAssertEqual(u32(info, 0), 0)  // v4 family recorded
    // bound
    ctx.userMemory[0x1000] = netAddress(0, 80, [127, 0, 0, 1])
    _ = invoke(TarwinCall.endpointBind, [created.first, 0x1000])
    info = ctx.worker.endpointInfo(koid)!
    XCTAssertEqual(u32(info, 8), 1)  // Bound
    XCTAssertEqual(Array(info[24..<28]), [127, 0, 0, 1])  // local bytes @16+8
    XCTAssertEqual(info[20] | info[21] << 8, 80)  // local port @16+4
    // listening
    _ = invoke(TarwinCall.endpointListen, [created.first, 8])
    info = ctx.worker.endpointInfo(koid)!
    XCTAssertEqual(u32(info, 8), 2)  // Listening
  }

  func testInfoConnectedReportsPeerAndCounters() {
    let ctx = MockContext()
    ctx.setup()
    ctx.entitlements = (1 << 1) | (1 << 2)
    var provider = EndpointSyncCalls(ctx)
    func invoke(_ number: UInt64, _ words: [UInt64]) -> CallResult {
      words.withUnsafeBufferPointer { provider.invoke(number: number, words: $0) }
    }
    func route() {
      for frame in ctx.worker.drainDriver() {
        _ = ctx.worker.pump.publishLoopback(frame.bytes)
      }
    }
    // establish a pair, send data, verify info
    let listener = invoke(TarwinCall.endpointCreate, [0, 0, 0])
    ctx.userMemory[0x1000] = netAddress(0, 80, [127, 0, 0, 1])
    _ = invoke(TarwinCall.endpointBind, [listener.first, 0x1000])
    _ = invoke(TarwinCall.endpointListen, [listener.first, 8])
    ctx.userMemory[0x3000] = [UInt8](repeating: 0, count: 32)
    _ = invoke(TarwinCall.endpointAccept, [listener.first, 0x3000, 55, 77])
    let client = invoke(TarwinCall.endpointCreate, [0, 0, 0])
    ctx.userMemory[0x2000] = netAddress(0, 80, [127, 0, 0, 1])
    _ = invoke(TarwinCall.endpointConnect, [client.first, 0x2000, 55, 98])
    for tick: UInt64 in 1...15 {
      ctx.worker.runPass(at: tick)
      route()
    }
    let clientKoid = ctx.koidByHandle[client.first]!
    var info = ctx.worker.endpointInfo(clientKoid)!
    XCTAssertEqual(u32(info, 8), 4)  // Connected
    // peer address @48: v4 loopback port 80
    XCTAssertEqual(info[48], 0)
    XCTAssertEqual(Array(info[56..<60]), [127, 0, 0, 1])
    XCTAssertEqual(info[52] | info[53] << 8, 80)
    // send through the client, info counters grow
    let message = Array("counter proof".utf8)
    ctx.userMemory[0x7000] = message
    var vector: [UInt8] = []
    for j in 0..<8 { vector.append(UInt8((UInt64(0x7000) >> UInt64(j * 8)) & 0xff)) }
    for j in 0..<8 { vector.append(UInt8((UInt64(message.count) >> UInt64(j * 8)) & 0xff)) }
    ctx.userMemory[0x7200] = vector
    _ = invoke(TarwinCall.endpointSend, [client.first, 0x7200, 1, 0, 55, 99])
    for tick: UInt64 in 20...40 {
      ctx.worker.runPass(at: tick)
      route()
    }
    info = ctx.worker.endpointInfo(clientKoid)!
    XCTAssertEqual(u64(info, 80), UInt64(message.count))  // bytesSent
    // server side: bytesReceived counts application-consumed bytes — a
    // receive must complete first. Submit one and drive more passes.
    let childKoid = ctx.lastChildKoid!
    ctx.userMemory[0x5000] = [UInt8](repeating: 0, count: 64)
    var rvector: [UInt8] = []
    for j in 0..<8 { rvector.append(UInt8((UInt64(0x5000) >> UInt64(j * 8)) & 0xff)) }
    for j in 0..<8 { rvector.append(UInt8((UInt64(32) >> UInt64(j * 8)) & 0xff)) }
    ctx.userMemory[0x6000] = rvector
    _ = invoke(TarwinCall.endpointReceive, [ctx.lastChildHandle, 0x6000, 1, 0, 55, 100])
    for tick: UInt64 in 41...60 {
      ctx.worker.runPass(at: tick)
      route()
    }
    let serverInfo = ctx.worker.endpointInfo(childKoid)!
    XCTAssertEqual(u64(serverInfo, 88), UInt64(message.count))  // bytesReceived
    XCTAssertEqual(u32(serverInfo, 8), 4)
  }
}

// MARK: - shutdown provider

final class EndpointShutdownProviderTests: XCTestCase {
  private func netAddress(_ family: UInt32, _ port: UInt16, _ bytes: [UInt8]) -> [UInt8] {
    var out = [UInt8](repeating: 0, count: 32)
    out[0] = UInt8(family)
    out[4] = UInt8(port & 0xff)
    out[5] = UInt8(port >> 8)
    for (i, b) in bytes.enumerated() { out[8 + i] = b }
    return out
  }

  private func pair(
    _ provider: inout EndpointSyncCalls<MockContext>, _ ctx: MockContext
  ) -> (client: UInt64, server: UInt64) {
    func invoke(_ number: UInt64, _ words: [UInt64]) -> CallResult {
      words.withUnsafeBufferPointer { provider.invoke(number: number, words: $0) }
    }
    let listener = invoke(TarwinCall.endpointCreate, [0, 0, 0])
    ctx.userMemory[0x1000] = netAddress(0, 80, [127, 0, 0, 1])
    _ = invoke(TarwinCall.endpointBind, [listener.first, 0x1000])
    _ = invoke(TarwinCall.endpointListen, [listener.first, 8])
    ctx.userMemory[0x3000] = [UInt8](repeating: 0, count: 32)
    _ = invoke(TarwinCall.endpointAccept, [listener.first, 0x3000, 55, 77])
    let client = invoke(TarwinCall.endpointCreate, [0, 0, 0])
    ctx.userMemory[0x2000] = netAddress(0, 80, [127, 0, 0, 1])
    _ = invoke(TarwinCall.endpointConnect, [client.first, 0x2000, 55, 98])
    for tick: UInt64 in 1...15 {
      ctx.worker.runPass(at: tick)
      for frame in ctx.worker.drainDriver() {
        _ = ctx.worker.pump.publishLoopback(frame.bytes)
      }
    }
    return (client.first, ctx.lastChildHandle)
  }

  func testWriteShutdownPropagatesFin() {
    let ctx = MockContext()
    ctx.setup()
    ctx.entitlements = (1 << 1) | (1 << 2)
    var provider = EndpointSyncCalls(ctx)
    let endpoints = pair(&provider, ctx)
    ctx.completions.removeAll()
    // server posts a receive; client write-shutdown completes it with zero
    ctx.userMemory[0x5000] = [UInt8](repeating: 0, count: 32)
    var vector: [UInt8] = []
    for j in 0..<8 { vector.append(UInt8((UInt64(0x5000) >> UInt64(j * 8)) & 0xff)) }
    for j in 0..<8 { vector.append(UInt8((UInt64(16) >> UInt64(j * 8)) & 0xff)) }
    ctx.userMemory[0x6000] = vector
    _ = [endpoints.server, 0x6000, 1, 0, 55, 601].withUnsafeBufferPointer {
      provider.invoke(number: TarwinCall.endpointReceive, words: $0)
    }
    let result = [endpoints.client, 1].withUnsafeBufferPointer {
      provider.invoke(number: TarwinCall.endpointShutdown, words: $0)
    }
    XCTAssertEqual(result.status, 0)
    for tick: UInt64 in 20...40 {
      ctx.worker.runPass(at: tick)
      for frame in ctx.worker.drainDriver() {
        _ = ctx.worker.pump.publishLoopback(frame.bytes)
      }
    }
    guard let completion = ctx.completions.first(where: { $0.key == 601 }) else {
      return XCTFail("receive never completed after write shutdown")
    }
    XCTAssertEqual(completion.error, 0)
    XCTAssertEqual(completion.result0, 0)
  }

  func testReadShutdownCompletesReceiveLocally() {
    let ctx = MockContext()
    ctx.setup()
    ctx.entitlements = (1 << 1) | (1 << 2)
    var provider = EndpointSyncCalls(ctx)
    let endpoints = pair(&provider, ctx)
    ctx.completions.removeAll()
    // client posts a receive, then read-shuts: completion without wire traffic
    ctx.userMemory[0x5000] = [UInt8](repeating: 0, count: 32)
    var vector: [UInt8] = []
    for j in 0..<8 { vector.append(UInt8((UInt64(0x5000) >> UInt64(j * 8)) & 0xff)) }
    for j in 0..<8 { vector.append(UInt8((UInt64(16) >> UInt64(j * 8)) & 0xff)) }
    ctx.userMemory[0x6000] = vector
    _ = [endpoints.client, 0x6000, 1, 0, 55, 602].withUnsafeBufferPointer {
      provider.invoke(number: TarwinCall.endpointReceive, words: $0)
    }
    let result = [endpoints.client, 0].withUnsafeBufferPointer {
      provider.invoke(number: TarwinCall.endpointShutdown, words: $0)
    }
    XCTAssertEqual(result.status, 0)
    for tick: UInt64 in 20...30 {
      ctx.worker.runPass(at: tick)
    }
    guard let completion = ctx.completions.first(where: { $0.key == 602 }) else {
      return XCTFail("receive never completed after read shutdown")
    }
    XCTAssertEqual(completion.error, 0)
    XCTAssertEqual(completion.result0, 0)
  }

  func testSendAfterWriteShutdownCompletesPeerClosed() {
    let ctx = MockContext()
    ctx.setup()
    ctx.entitlements = (1 << 1) | (1 << 2)
    var provider = EndpointSyncCalls(ctx)
    let endpoints = pair(&provider, ctx)
    ctx.completions.removeAll()
    // write-shutdown the client, drive the FIN out, then send: the bytes
    // can never be written — data after FIN is forbidden — so the
    // operation completes PeerClosed (27) instead of pending forever.
    _ = [endpoints.client, 1].withUnsafeBufferPointer {
      provider.invoke(number: TarwinCall.endpointShutdown, words: $0)
    }
    for tick: UInt64 in 20...30 {
      ctx.worker.runPass(at: tick)
      for frame in ctx.worker.drainDriver() {
        _ = ctx.worker.pump.publishLoopback(frame.bytes)
      }
    }
    let payload = Array("too late".utf8)
    ctx.userMemory[0x7000] = payload
    var vector: [UInt8] = []
    for j in 0..<8 { vector.append(UInt8((UInt64(0x7000) >> UInt64(j * 8)) & 0xff)) }
    for j in 0..<8 { vector.append(UInt8((UInt64(payload.count) >> UInt64(j * 8)) & 0xff)) }
    ctx.userMemory[0x7200] = vector
    _ = [endpoints.client, 0x7200, 1, 0, 55, 603].withUnsafeBufferPointer {
      provider.invoke(number: TarwinCall.endpointSend, words: $0)
    }
    for tick: UInt64 in 31...45 {
      ctx.worker.runPass(at: tick)
      for frame in ctx.worker.drainDriver() {
        _ = ctx.worker.pump.publishLoopback(frame.bytes)
      }
    }
    guard let completion = ctx.completions.first(where: { $0.key == 603 }) else {
      return XCTFail("send after write shutdown pended forever")
    }
    XCTAssertEqual(completion.error, 27 | (6 << 32))
  }

  func testShutdownBadHowRejected() {
    let ctx = MockContext()
    ctx.setup()
    ctx.entitlements = (1 << 1) | (1 << 2)
    var provider = EndpointSyncCalls(ctx)
    let endpoints = pair(&provider, ctx)
    let result = [endpoints.client, 3].withUnsafeBufferPointer {
      provider.invoke(number: TarwinCall.endpointShutdown, words: $0)
    }
    XCTAssertNotEqual(result.status, 0)
  }
}

// MARK: - datagram providers (sendTo/receiveFrom)

final class EndpointDatagramProviderTests: XCTestCase {
  private func netAddress(_ family: UInt32, _ port: UInt16, _ bytes: [UInt8]) -> [UInt8] {
    var out = [UInt8](repeating: 0, count: 32)
    out[0] = UInt8(family)
    out[4] = UInt8(port & 0xff)
    out[5] = UInt8(port >> 8)
    for (i, b) in bytes.enumerated() { out[8 + i] = b }
    return out
  }

  private func vector(_ spans: [(UInt64, Int)]) -> [UInt8] {
    var out: [UInt8] = []
    for (address, length) in spans {
      for j in 0..<8 { out.append(UInt8((address >> UInt64(j * 8)) & 0xff)) }
      for j in 0..<8 { out.append(UInt8((UInt64(length) >> UInt64(j * 8)) & 0xff)) }
    }
    return out
  }

  private func u64(_ bytes: [UInt8], _ at: Int) -> UInt64 {
    var value: UInt64 = 0
    for j in 0..<8 { value |= UInt64(bytes[at + j]) << UInt64(j * 8) }
    return value
  }

  func testSendToReceiveFromLoopback() {
    let ctx = MockContext()
    ctx.setup()
    ctx.entitlements = (1 << 1) | (1 << 2)
    var provider = EndpointSyncCalls(ctx)
    func invoke(_ number: UInt64, _ words: [UInt64]) -> CallResult {
      words.withUnsafeBufferPointer { provider.invoke(number: number, words: $0) }
    }
    func pass(_ tick: UInt64) {
      ctx.worker.runPass(at: tick)
      for frame in ctx.worker.drainDriver() {
        _ = ctx.worker.pump.publishLoopback(frame.bytes)
      }
    }
    // receiver endpoint bound to :9090 — UDP proto 1
    let receiver = invoke(TarwinCall.endpointCreate, [0, 1, 0])
    ctx.userMemory[0x1000] = netAddress(0, 9090, [127, 0, 0, 1])
    let rb = invoke(TarwinCall.endpointBind, [receiver.first, 0x1000])
    XCTAssertEqual(rb.status, 0)
    // sender endpoint bound to :9091
    let sender = invoke(TarwinCall.endpointCreate, [0, 1, 0])
    ctx.userMemory[0x1100] = netAddress(0, 9091, [127, 0, 0, 1])
    _ = invoke(TarwinCall.endpointBind, [sender.first, 0x1100])
    // post receiveFrom on the receiver through two adjacent spans, so the
    // direct fill crosses a vector boundary exactly as a ring receive must
    ctx.userMemory[0x5000] = [UInt8](repeating: 0, count: 64)
    ctx.userMemory[0x5040] = [UInt8](repeating: 0, count: 64)
    ctx.userMemory[0x5100] = [UInt8](repeating: 0, count: 32)
    // A zero-length middle span is exact vector geometry: admission must
    // retain it while every copy cursor skips it and still crosses from the
    // first writable span into the third.
    ctx.userMemory[0x6000] = vector([(0x5000, 5), (0x5100, 0), (0x5040, 43)])
    let rs = invoke(TarwinCall.endpointReceiveFrom, [receiver.first, 0x6000, 3, 0x5100, 0, 55, 701])
    XCTAssertEqual(rs.status, 0)
    // sendTo the receiver
    let payload = Array("datagram proof".utf8)
    ctx.userMemory[0x7000] = payload
    ctx.userMemory[0x7200] = vector([(0x7000, payload.count)])
    ctx.userMemory[0x2000] = netAddress(0, 9090, [127, 0, 0, 1])
    let ss = invoke(TarwinCall.endpointSendTo, [sender.first, 0x7200, 1, 0x2000, 0, 55, 702])
    XCTAssertEqual(ss.status, 0)
    for tick: UInt64 in 1...20 { pass(tick) }
    guard let sendCompletion = ctx.completions.first(where: { $0.key == 702 }) else {
      return XCTFail("no send completion")
    }
    XCTAssertEqual(sendCompletion.error, 0)
    XCTAssertEqual(sendCompletion.result0, UInt64(payload.count))
    guard let receiveCompletion = ctx.completions.first(where: { $0.key == 701 }) else {
      return XCTFail("no receive completion")
    }
    XCTAssertEqual(receiveCompletion.error, 0)
    XCTAssertEqual(receiveCompletion.result0, UInt64(payload.count))
    XCTAssertEqual(Array(ctx.userMemory[0x5000]!.prefix(5)), Array(payload.prefix(5)))
    XCTAssertEqual(
      Array(ctx.userMemory[0x5040]!.prefix(payload.count - 5)), Array(payload.dropFirst(5)))
    // The direct ring used the packet-memory copy primitive once per span
    // rather than materializing the datagram as an array slice.
    XCTAssertEqual(ctx.packetCopyOuts, 2)
    // EndpointInfo counts accepted send payload and delivered receive payload.
    let senderInfo = ctx.worker.endpointInfo(ctx.koidByHandle[sender.first]!)!
    let receiverInfo = ctx.worker.endpointInfo(ctx.koidByHandle[receiver.first]!)!
    XCTAssertEqual(u64(senderInfo, 80), UInt64(payload.count))
    XCTAssertEqual(u64(receiverInfo, 88), UInt64(payload.count))
    // source address filled: sender :9091
    let source = ctx.userMemory[0x5100]!
    XCTAssertEqual(source[0], 0)
    XCTAssertEqual(Array(source[8..<12]), [127, 0, 0, 1])
    XCTAssertEqual(Int(source[4]) | Int(source[5]) << 8, 9091)
  }

  func testDatagramPeekDoesNotConsumeOrUseDirectRing() {
    let ctx = MockContext()
    ctx.setup()
    ctx.entitlements = (1 << 1) | (1 << 2)
    var provider = EndpointSyncCalls(ctx)
    func invoke(_ number: UInt64, _ words: [UInt64]) -> CallResult {
      words.withUnsafeBufferPointer { provider.invoke(number: number, words: $0) }
    }
    func pass(_ tick: UInt64) {
      ctx.worker.runPass(at: tick)
      for frame in ctx.worker.drainDriver() {
        _ = ctx.worker.pump.publishLoopback(frame.bytes)
      }
    }
    let receiver = invoke(TarwinCall.endpointCreate, [0, 1, 0])
    ctx.userMemory[0x1000] = netAddress(0, 9090, [127, 0, 0, 1])
    XCTAssertEqual(invoke(TarwinCall.endpointBind, [receiver.first, 0x1000]).status, 0)
    let sender = invoke(TarwinCall.endpointCreate, [0, 1, 0])
    ctx.userMemory[0x1100] = netAddress(0, 9091, [127, 0, 0, 1])
    XCTAssertEqual(invoke(TarwinCall.endpointBind, [sender.first, 0x1100]).status, 0)

    let payload = Array("peek datagram".utf8)
    ctx.userMemory[0x5000] = [UInt8](repeating: 0, count: 32)
    ctx.userMemory[0x5100] = [UInt8](repeating: 0, count: 32)
    ctx.userMemory[0x6000] = vector([(0x5000, payload.count)])
    XCTAssertEqual(
      invoke(TarwinCall.endpointReceiveFrom, [receiver.first, 0x6000, 1, 0x5100, 1, 55, 751]).status,
      0)
    ctx.userMemory[0x7000] = payload
    ctx.userMemory[0x7200] = vector([(0x7000, payload.count)])
    ctx.userMemory[0x2000] = netAddress(0, 9090, [127, 0, 0, 1])
    XCTAssertEqual(
      invoke(TarwinCall.endpointSendTo, [sender.first, 0x7200, 1, 0x2000, 0, 55, 752]).status, 0)
    for tick: UInt64 in 1...20 { pass(tick) }
    guard let peekCompletion = ctx.completions.first(where: { $0.key == 751 }) else {
      return XCTFail("no datagram peek completion")
    }
    XCTAssertEqual(peekCompletion.error, 0)
    XCTAssertEqual(peekCompletion.result0, UInt64(payload.count))
    XCTAssertEqual(Array(ctx.userMemory[0x5000]!.prefix(payload.count)), payload)
    let koid = ctx.koidByHandle[receiver.first]!
    XCTAssertEqual(ctx.worker.pumpMailbox(koid)?.count, 1)
    XCTAssertEqual(ctx.worker.pumpMailbox(koid)?.bytesReceived, 0)

    ctx.userMemory[0x5400] = [UInt8](repeating: 0, count: 32)
    ctx.userMemory[0x5500] = [UInt8](repeating: 0, count: 32)
    ctx.userMemory[0x6400] = vector([(0x5400, payload.count)])
    XCTAssertEqual(
      invoke(TarwinCall.endpointReceiveFrom, [receiver.first, 0x6400, 1, 0x5500, 0, 55, 753]).status,
      0)
    for tick: UInt64 in 21...35 { pass(tick) }
    guard let readCompletion = ctx.completions.first(where: { $0.key == 753 }) else {
      return XCTFail("datagram peek consumed the message")
    }
    XCTAssertEqual(readCompletion.error, 0)
    XCTAssertEqual(readCompletion.result0, UInt64(payload.count))
    XCTAssertEqual(Array(ctx.userMemory[0x5400]!.prefix(payload.count)), payload)
    XCTAssertEqual(ctx.worker.pumpMailbox(koid)?.count, 0)
    XCTAssertEqual(ctx.worker.pumpMailbox(koid)?.bytesReceived, UInt64(payload.count))
  }

  func testPostedReceiveFromRingCompletesOutOfOrderByBufferFit() {
    let ctx = MockContext()
    ctx.setup()
    ctx.entitlements = (1 << 1) | (1 << 2)
    var provider = EndpointSyncCalls(ctx)
    func invoke(_ number: UInt64, _ words: [UInt64]) -> CallResult {
      words.withUnsafeBufferPointer { provider.invoke(number: number, words: $0) }
    }
    func pass(_ tick: UInt64) {
      ctx.worker.runPass(at: tick)
      for frame in ctx.worker.drainDriver() {
        _ = ctx.worker.pump.publishLoopback(frame.bytes)
      }
    }
    let receiver = invoke(TarwinCall.endpointCreate, [0, 1, 0])
    ctx.userMemory[0x1000] = netAddress(0, 9090, [127, 0, 0, 1])
    XCTAssertEqual(invoke(TarwinCall.endpointBind, [receiver.first, 0x1000]).status, 0)
    let sender = invoke(TarwinCall.endpointCreate, [0, 1, 0])
    ctx.userMemory[0x1100] = netAddress(0, 9091, [127, 0, 0, 1])
    XCTAssertEqual(invoke(TarwinCall.endpointBind, [sender.first, 0x1100]).status, 0)

    // The first registration is too small for the first datagram; the
    // second fits it. Registration order must not force the small buffer
    // to truncate traffic a later registered buffer can carry whole.
    ctx.userMemory[0x5000] = [UInt8](repeating: 0, count: 2)
    ctx.userMemory[0x5100] = [UInt8](repeating: 0, count: 32)
    ctx.userMemory[0x6000] = vector([(0x5000, 2)])
    XCTAssertEqual(
      invoke(TarwinCall.endpointReceiveFrom, [receiver.first, 0x6000, 1, 0x5100, 0, 55, 701]).status,
      0)
    ctx.userMemory[0x5200] = [UInt8](repeating: 0, count: 16)
    ctx.userMemory[0x5300] = [UInt8](repeating: 0, count: 32)
    ctx.userMemory[0x6100] = vector([(0x5200, 16)])
    XCTAssertEqual(
      invoke(TarwinCall.endpointReceiveFrom, [receiver.first, 0x6100, 1, 0x5300, 0, 55, 702]).status,
      0)

    let large: [UInt8] = [1, 2, 3, 4, 5, 6, 7, 8]
    ctx.userMemory[0x7000] = large
    ctx.userMemory[0x7200] = vector([(0x7000, large.count)])
    ctx.userMemory[0x2000] = netAddress(0, 9090, [127, 0, 0, 1])
    XCTAssertEqual(
      invoke(TarwinCall.endpointSendTo, [sender.first, 0x7200, 1, 0x2000, 0, 55, 801]).status, 0)
    for tick: UInt64 in 1...20 { pass(tick) }

    XCTAssertNil(ctx.completions.first(where: { $0.key == 701 }))
    guard let largeCompletion = ctx.completions.first(where: { $0.key == 702 }) else {
      return XCTFail("fitting registered buffer did not complete")
    }
    XCTAssertEqual(largeCompletion.error, 0)
    XCTAssertEqual(largeCompletion.result0, UInt64(large.count))
    XCTAssertEqual(Array(ctx.userMemory[0x5200]!.prefix(large.count)), large)

    let small: [UInt8] = [9]
    ctx.userMemory[0x7400] = small
    ctx.userMemory[0x7600] = vector([(0x7400, small.count)])
    XCTAssertEqual(
      invoke(TarwinCall.endpointSendTo, [sender.first, 0x7600, 1, 0x2000, 0, 55, 802]).status, 0)
    for tick: UInt64 in 21...40 { pass(tick) }
    guard let smallCompletion = ctx.completions.first(where: { $0.key == 701 }) else {
      return XCTFail("small registered buffer did not complete after the fitting one")
    }
    XCTAssertEqual(smallCompletion.error, 0)
    XCTAssertEqual(smallCompletion.result0, 1)
    XCTAssertEqual(ctx.userMemory[0x5000], small + [0])
  }

  func testEndpointReceiveOnDatagramUsesRegisteredRing() {
    let ctx = MockContext()
    ctx.setup()
    ctx.entitlements = (1 << 1) | (1 << 2)
    var provider = EndpointSyncCalls(ctx)
    func invoke(_ number: UInt64, _ words: [UInt64]) -> CallResult {
      words.withUnsafeBufferPointer { provider.invoke(number: number, words: $0) }
    }
    func pass(_ tick: UInt64) {
      ctx.worker.runPass(at: tick)
      for frame in ctx.worker.drainDriver() {
        _ = ctx.worker.pump.publishLoopback(frame.bytes)
      }
    }
    let receiver = invoke(TarwinCall.endpointCreate, [0, 1, 0])
    ctx.userMemory[0x1000] = netAddress(0, 9090, [127, 0, 0, 1])
    XCTAssertEqual(invoke(TarwinCall.endpointBind, [receiver.first, 0x1000]).status, 0)
    let sender = invoke(TarwinCall.endpointCreate, [0, 1, 0])
    ctx.userMemory[0x1100] = netAddress(0, 9091, [127, 0, 0, 1])
    XCTAssertEqual(invoke(TarwinCall.endpointBind, [sender.first, 0x1100]).status, 0)

    ctx.userMemory[0x5000] = [UInt8](repeating: 0, count: 16)
    ctx.userMemory[0x6000] = vector([(0x5000, 16)])
    XCTAssertEqual(
      invoke(TarwinCall.endpointReceive, [receiver.first, 0x6000, 1, 0, 55, 701]).status, 0)
    let payload: [UInt8] = [9, 8, 7]
    ctx.userMemory[0x7000] = payload
    ctx.userMemory[0x7200] = vector([(0x7000, payload.count)])
    ctx.userMemory[0x2000] = netAddress(0, 9090, [127, 0, 0, 1])
    XCTAssertEqual(
      invoke(TarwinCall.endpointSendTo, [sender.first, 0x7200, 1, 0x2000, 0, 55, 702]).status, 0)
    for tick: UInt64 in 1...20 { pass(tick) }
    guard let completion = ctx.completions.first(where: { $0.key == 701 }) else {
      return XCTFail("datagram Endpoint.receive never completed")
    }
    XCTAssertEqual(completion.error, 0)
    XCTAssertEqual(completion.result0, UInt64(payload.count))
    XCTAssertEqual(Array(ctx.userMemory[0x5000]!.prefix(payload.count)), payload)
    let koid = ctx.koidByHandle[receiver.first]!
    XCTAssertEqual(ctx.worker.pumpMailbox(koid)?.count, 0)
  }

  func testStreamBufferOptionsReachLiveTcpState() {
    let ctx = MockContext()
    ctx.setup()
    ctx.entitlements = (1 << 1) | (1 << 2)
    var provider = EndpointSyncCalls(ctx)
    func invoke(_ number: UInt64, _ words: [UInt64]) -> CallResult {
      words.withUnsafeBufferPointer { provider.invoke(number: number, words: $0) }
    }
    func u32(_ value: UInt32) -> [UInt8] {
      [
        UInt8(value & 0xff), UInt8((value >> 8) & 0xff), UInt8((value >> 16) & 0xff),
        UInt8((value >> 24) & 0xff),
      ]
    }
    func setOption(_ endpoint: UInt64, _ option: UInt64, _ value: UInt32) -> CallResult {
      ctx.userMemory[0x1200] = u32(value)
      return invoke(TarwinCall.endpointSetOption, [endpoint, option, 0x1200, 4])
    }
    func optionValue(_ endpoint: UInt64, _ option: UInt64) -> UInt32? {
      ctx.userMemory[0x1300] = [0, 0, 0, 0]
      let result = invoke(TarwinCall.endpointGetOption, [endpoint, option, 0x1300, 4])
      guard result.status == 0, result.first == 4, let raw = ctx.userMemory[0x1300] else { return nil }
      return UInt32(raw[0]) | UInt32(raw[1]) << 8 | UInt32(raw[2]) << 16 | UInt32(raw[3]) << 24
    }

    let endpoint = invoke(TarwinCall.endpointCreate, [0, 0, 0])
    XCTAssertNotNil(optionValue(endpoint.first, 5))
    XCTAssertNotNil(optionValue(endpoint.first, 6))
    XCTAssertNotEqual(setOption(endpoint.first, 5, 0).status, 0)
    XCTAssertEqual(setOption(endpoint.first, 5, 32_768).status, 0)
    XCTAssertEqual(setOption(endpoint.first, 6, 12_345).status, 0)
    XCTAssertEqual(optionValue(endpoint.first, 5), 32_768)
    XCTAssertEqual(optionValue(endpoint.first, 6), 12_345)
    // Fixed output memory is the honest ceiling (NET-107). A larger budget
    // is refused immediately and is not stored to poison the later connect.
    XCTAssertNotEqual(
      setOption(endpoint.first, 6, UInt32(TcpConnection.outputByteCapacity + 1)).status, 0)
    XCTAssertEqual(optionValue(endpoint.first, 6), 12_345)

    ctx.userMemory[0x2000] = netAddress(0, 80, [192, 0, 2, 1])
    XCTAssertEqual(invoke(TarwinCall.endpointConnect, [endpoint.first, 0x2000, 55, 99]).status, 0)
    // Receive capacity and window scaling are wire-bound at connect: resizing
    // afterwards is a wrong-state error, not a silent no-op.
    XCTAssertEqual(setOption(endpoint.first, 5, 65_536).status, 23 | (6 << 32))
    XCTAssertEqual(setOption(endpoint.first, 6, 20_000).status, 0)
    let koid = ctx.koidByHandle[endpoint.first]!
    guard case .stream(let connection, _)? = ctx.worker.binding(of: koid) else {
      return XCTFail("connect did not bind a stream")
    }
    let observed = ctx.worker.pump.withConnectionAccess(connection) {
      (receive: $0.receiveBufferBytes, send: $0.sendBufferLimit)
    }
    XCTAssertEqual(observed?.receive, 32_768)
    XCTAssertEqual(observed?.send, 20_000)
    XCTAssertEqual(optionValue(endpoint.first, 5), 32_768)
    XCTAssertEqual(optionValue(endpoint.first, 6), 20_000)
  }

  func testDatagramBufferOptionsPersistAcrossBindAndGateQueues() {
    let ctx = MockContext()
    ctx.setup()
    ctx.entitlements = (1 << 1) | (1 << 2)
    var provider = EndpointSyncCalls(ctx)
    func invoke(_ number: UInt64, _ words: [UInt64]) -> CallResult {
      words.withUnsafeBufferPointer { provider.invoke(number: number, words: $0) }
    }
    func pass(_ tick: UInt64) {
      ctx.worker.runPass(at: tick)
      for frame in ctx.worker.drainDriver() {
        _ = ctx.worker.pump.publishLoopback(frame.bytes)
      }
    }
    func u32(_ value: UInt32) -> [UInt8] {
      [
        UInt8(value & 0xff), UInt8((value >> 8) & 0xff), UInt8((value >> 16) & 0xff),
        UInt8((value >> 24) & 0xff),
      ]
    }
    func setOption(_ endpoint: UInt64, _ option: UInt64, _ value: UInt32) -> CallResult {
      ctx.userMemory[0x1200] = u32(value)
      return invoke(TarwinCall.endpointSetOption, [endpoint, option, 0x1200, 4])
    }
    func optionValue(_ endpoint: UInt64, _ option: UInt64) -> UInt32? {
      ctx.userMemory[0x1300] = [0, 0, 0, 0]
      let result = invoke(TarwinCall.endpointGetOption, [endpoint, option, 0x1300, 4])
      guard result.status == 0, result.first == 4, let raw = ctx.userMemory[0x1300] else { return nil }
      return UInt32(raw[0]) | UInt32(raw[1]) << 8 | UInt32(raw[2]) << 16 | UInt32(raw[3]) << 24
    }

    let stream = invoke(TarwinCall.endpointCreate, [0, 0, 0])
    XCTAssertEqual(setOption(stream.first, 5, 4).status, 0)
    XCTAssertEqual(optionValue(stream.first, 5), 4)

    let receiver = invoke(TarwinCall.endpointCreate, [0, 1, 0])
    XCTAssertEqual(optionValue(receiver.first, 5), 1 << 20)
    XCTAssertEqual(optionValue(receiver.first, 6), 1 << 20)
    XCTAssertEqual(setOption(receiver.first, 5, 4).status, 0)
    XCTAssertEqual(optionValue(receiver.first, 5), 4)
    XCTAssertNotEqual(setOption(receiver.first, 5, 17 * 1024 * 1024).status, 0)
    XCTAssertEqual(optionValue(receiver.first, 5), 4)
    ctx.userMemory[0x1000] = netAddress(0, 9092, [127, 0, 0, 1])
    XCTAssertEqual(invoke(TarwinCall.endpointBind, [receiver.first, 0x1000]).status, 0)
    XCTAssertEqual(optionValue(receiver.first, 5), 4)

    let sender = invoke(TarwinCall.endpointCreate, [0, 1, 0])
    XCTAssertEqual(setOption(sender.first, 6, 30).status, 0)
    XCTAssertEqual(setOption(sender.first, 19, 1).status, 0)
    XCTAssertEqual(optionValue(sender.first, 6), 30)
    XCTAssertEqual(optionValue(sender.first, 19), 1)
    ctx.userMemory[0x1100] = netAddress(0, 9093, [127, 0, 0, 1])
    XCTAssertEqual(invoke(TarwinCall.endpointBind, [sender.first, 0x1100]).status, 0)
    XCTAssertEqual(optionValue(sender.first, 6), 30)
    XCTAssertEqual(optionValue(sender.first, 19), 1)
    let senderKoid = ctx.koidByHandle[sender.first]!
    XCTAssertEqual(ctx.worker.pumpMailbox(senderKoid)?.receiveErrorQueue, true)

    ctx.userMemory[0x5000] = [UInt8](repeating: 0, count: 64)
    ctx.userMemory[0x5100] = [UInt8](repeating: 0, count: 32)
    ctx.userMemory[0x6000] = vector([(0x5000, 48)])
    XCTAssertEqual(
      invoke(TarwinCall.endpointReceiveFrom, [receiver.first, 0x6000, 1, 0x5100, 0, 55, 701]).status,
      0)
    let payload = Array("8 bytes!".utf8)
    XCTAssertEqual(payload.count, 8)
    ctx.userMemory[0x7000] = payload
    ctx.userMemory[0x7200] = vector([(0x7000, payload.count)])
    ctx.userMemory[0x2000] = netAddress(0, 9092, [127, 0, 0, 1])

    XCTAssertEqual(
      invoke(TarwinCall.endpointSendTo, [sender.first, 0x7200, 1, 0x2000, 0, 55, 702]).status,
      0)
    for tick: UInt64 in 1...8 { pass(tick) }
    guard let tooLarge = ctx.completions.first(where: { $0.key == 702 }) else {
      return XCTFail("no over-budget send completion")
    }
    XCTAssertEqual(tooLarge.error, 1 | (6 << 32))
    XCTAssertNil(ctx.completions.first(where: { $0.key == 701 }))

    XCTAssertEqual(setOption(sender.first, 6, 64).status, 0)
    XCTAssertEqual(
      invoke(TarwinCall.endpointSendTo, [sender.first, 0x7200, 1, 0x2000, 0, 55, 703]).status,
      0)
    for tick: UInt64 in 9...16 { pass(tick) }
    guard let sent = ctx.completions.first(where: { $0.key == 703 }) else {
      return XCTFail("no resized send completion")
    }
    XCTAssertEqual(sent.error, 0)
    XCTAssertNil(ctx.completions.first(where: { $0.key == 701 }))

    XCTAssertEqual(setOption(receiver.first, 5, 16).status, 0)
    XCTAssertEqual(
      invoke(TarwinCall.endpointSendTo, [sender.first, 0x7200, 1, 0x2000, 0, 55, 704]).status,
      0)
    for tick: UInt64 in 17...24 { pass(tick) }
    guard let finalSend = ctx.completions.first(where: { $0.key == 704 }) else {
      return XCTFail("no final send completion")
    }
    XCTAssertEqual(finalSend.error, 0)
    guard let received = ctx.completions.first(where: { $0.key == 701 }) else {
      return XCTFail("receive buffer increase did not admit the datagram")
    }
    XCTAssertEqual(received.error, 0)
    XCTAssertEqual(received.result0, UInt64(payload.count))
  }

  func testUtf8ValidationRejectsOverlongSurrogateAndOutOfRange() {
    for valid: [UInt8] in [
      [], [0x24], [0xc2, 0xa2], [0xe0, 0xa0, 0x80], [0xed, 0x9f, 0xbf],
      [0xf0, 0x90, 0x80, 0x80], [0xf4, 0x8f, 0xbf, 0xbf],
    ] {
      XCTAssertTrue(validUtf8(valid))
    }
    for invalid: [UInt8] in [
      [0x80], [0xc0, 0x80], [0xc2], [0xe0, 0x80, 0x80], [0xed, 0xa0, 0x80],
      [0xf0, 0x80, 0x80, 0x80], [0xf4, 0x90, 0x80, 0x80], [0xf5, 0x80, 0x80, 0x80],
    ] {
      XCTAssertFalse(validUtf8(invalid))
    }
  }

  func testBindToInterfaceReadbackValidationAndClear() {
    let ctx = MockContext()
    ctx.setup()
    ctx.entitlements = (1 << 1) | (1 << 2)
    var provider = EndpointSyncCalls(ctx)
    func invoke(_ number: UInt64, _ words: [UInt64]) -> CallResult {
      words.withUnsafeBufferPointer { provider.invoke(number: number, words: $0) }
    }
    func setInterface(_ endpoint: UInt64, _ name: [UInt8]) -> UInt64 {
      if !name.isEmpty { ctx.userMemory[0x1200] = name }
      return invoke(TarwinCall.endpointSetOption, [endpoint, 18, 0x1200, UInt64(name.count)]).status
    }
    func interfaceName(_ endpoint: UInt64) -> [UInt8]? {
      let result = invoke(TarwinCall.endpointGetOption, [endpoint, 18, 0x1300, 64])
      guard result.status == 0 else { return nil }
      return (0..<Int(result.first)).map { ctx.flatMemoryBox.bytes[0x1300 + UInt64($0)] ?? 0 }
    }

    let stream = invoke(TarwinCall.endpointCreate, [0, 0, 0])
    XCTAssertEqual(interfaceName(stream.first), [])
    XCTAssertEqual(setInterface(stream.first, Array("test0".utf8)), 0)
    XCTAssertEqual(interfaceName(stream.first), Array("test0".utf8))
    XCTAssertEqual(setInterface(stream.first, Array("other0".utf8)), 1 | (6 << 32))
    XCTAssertEqual(interfaceName(stream.first), Array("test0".utf8))
    XCTAssertEqual(setInterface(stream.first, [0xff]), 1 | (6 << 32))
    XCTAssertEqual(interfaceName(stream.first), Array("test0".utf8))
    XCTAssertEqual(setInterface(stream.first, []), 0)
    XCTAssertEqual(interfaceName(stream.first), [])

    let datagram = invoke(TarwinCall.endpointCreate, [0, 1, 0])
    XCTAssertEqual(setInterface(datagram.first, Array("test0".utf8)), 0)
    XCTAssertEqual(interfaceName(datagram.first), Array("test0".utf8))
  }

  func testLingerOptionReadbackAndDatagramRejection() {
    let ctx = MockContext()
    ctx.setup()
    ctx.entitlements = (1 << 1) | (1 << 2)
    var provider = EndpointSyncCalls(ctx)
    func invoke(_ number: UInt64, _ words: [UInt64]) -> CallResult {
      words.withUnsafeBufferPointer { provider.invoke(number: number, words: $0) }
    }
    func u32(_ value: UInt32) -> [UInt8] {
      [
        UInt8(value & 0xff), UInt8((value >> 8) & 0xff), UInt8((value >> 16) & 0xff),
        UInt8((value >> 24) & 0xff),
      ]
    }
    func setLinger(_ endpoint: UInt64, _ seconds: UInt32) -> UInt64 {
      ctx.userMemory[0x1200] = u32(seconds)
      return invoke(TarwinCall.endpointSetOption, [endpoint, 14, 0x1200, 4]).status
    }
    func linger(_ endpoint: UInt64) -> UInt32? {
      ctx.userMemory[0x1300] = [0, 0, 0, 0]
      let result = invoke(TarwinCall.endpointGetOption, [endpoint, 14, 0x1300, 4])
      guard result.status == 0, result.first == 4, let raw = ctx.userMemory[0x1300] else { return nil }
      return UInt32(raw[0]) | UInt32(raw[1]) << 8 | UInt32(raw[2]) << 16 | UInt32(raw[3]) << 24
    }

    let stream = invoke(TarwinCall.endpointCreate, [0, 0, 0])
    XCTAssertEqual(linger(stream.first), 0)
    XCTAssertEqual(setLinger(stream.first, 7), 0)
    XCTAssertEqual(linger(stream.first), 7)

    let datagram = invoke(TarwinCall.endpointCreate, [0, 1, 0])
    XCTAssertEqual(setLinger(datagram.first, 7), 23 | (6 << 32))
    XCTAssertNil(linger(datagram.first))
  }

  func testSendToMoreCorksIntoOneDatagram() {
    let ctx = MockContext()
    ctx.setup()
    ctx.entitlements = (1 << 1) | (1 << 2)
    var provider = EndpointSyncCalls(ctx)
    func invoke(_ number: UInt64, _ words: [UInt64]) -> CallResult {
      words.withUnsafeBufferPointer { provider.invoke(number: number, words: $0) }
    }
    func pass(_ tick: UInt64) {
      ctx.worker.runPass(at: tick)
      for frame in ctx.worker.drainDriver() {
        _ = ctx.worker.pump.publishLoopback(frame.bytes)
      }
    }
    let receiver = invoke(TarwinCall.endpointCreate, [0, 1, 0])
    ctx.userMemory[0x1000] = netAddress(0, 9094, [127, 0, 0, 1])
    _ = invoke(TarwinCall.endpointBind, [receiver.first, 0x1000])
    let sender = invoke(TarwinCall.endpointCreate, [0, 1, 0])
    ctx.userMemory[0x1100] = netAddress(0, 9095, [127, 0, 0, 1])
    _ = invoke(TarwinCall.endpointBind, [sender.first, 0x1100])
    ctx.userMemory[0x5000] = [UInt8](repeating: 0, count: 64)
    ctx.userMemory[0x5100] = [UInt8](repeating: 0, count: 32)
    ctx.userMemory[0x6000] = vector([(0x5000, 48)])
    _ = invoke(TarwinCall.endpointReceiveFrom, [receiver.first, 0x6000, 1, 0x5100, 0, 55, 811])
    ctx.userMemory[0x7000] = Array("cork-".utf8)
    ctx.userMemory[0x7100] = Array("joined".utf8)
    ctx.userMemory[0x7200] = vector([(0x7000, 5)])
    ctx.userMemory[0x7300] = vector([(0x7100, 6)])
    ctx.userMemory[0x2000] = netAddress(0, 9094, [127, 0, 0, 1])
    XCTAssertEqual(
      invoke(TarwinCall.endpointSendTo, [sender.first, 0x7200, 1, 0x2000, 2, 55, 812]).status, 0)
    for tick: UInt64 in 1...5 { pass(tick) }
    guard let firstCompletion = ctx.completions.first(where: { $0.key == 812 }) else {
      return XCTFail("no corked send completion")
    }
    XCTAssertEqual(firstCompletion.error, 0)
    XCTAssertEqual(firstCompletion.result0, 5)
    XCTAssertNil(ctx.completions.first(where: { $0.key == 811 }))
    XCTAssertEqual(
      invoke(TarwinCall.endpointSendTo, [sender.first, 0x7300, 1, 0x2000, 0, 55, 813]).status, 0)
    for tick: UInt64 in 6...25 { pass(tick) }
    guard let receiveCompletion = ctx.completions.first(where: { $0.key == 811 }) else {
      return XCTFail("no corked receive completion")
    }
    XCTAssertEqual(receiveCompletion.error, 0)
    XCTAssertEqual(receiveCompletion.result0, 11)
    XCTAssertEqual(Array(ctx.userMemory[0x5000]!.prefix(11)), Array("cork-joined".utf8))
    let senderKoid = ctx.koidByHandle[sender.first]!
    let receiverKoid = ctx.koidByHandle[receiver.first]!
    XCTAssertEqual(ctx.worker.endpointInfo(of: senderKoid)?.bytesSent, 11)
    XCTAssertEqual(ctx.worker.endpointInfo(of: receiverKoid)?.bytesReceived, 11)
  }

  func testSendToMoreRejectsDestinationChangeAndPreservesCork() {
    let ctx = MockContext()
    ctx.setup()
    ctx.entitlements = (1 << 1) | (1 << 2)
    var provider = EndpointSyncCalls(ctx)
    func invoke(_ number: UInt64, _ words: [UInt64]) -> CallResult {
      words.withUnsafeBufferPointer { provider.invoke(number: number, words: $0) }
    }
    func pass(_ tick: UInt64) {
      ctx.worker.runPass(at: tick)
      for frame in ctx.worker.drainDriver() {
        _ = ctx.worker.pump.publishLoopback(frame.bytes)
      }
    }
    let receiver = invoke(TarwinCall.endpointCreate, [0, 1, 0])
    ctx.userMemory[0x1000] = netAddress(0, 9096, [127, 0, 0, 1])
    _ = invoke(TarwinCall.endpointBind, [receiver.first, 0x1000])
    let sender = invoke(TarwinCall.endpointCreate, [0, 1, 0])
    ctx.userMemory[0x1100] = netAddress(0, 9097, [127, 0, 0, 1])
    _ = invoke(TarwinCall.endpointBind, [sender.first, 0x1100])
    ctx.userMemory[0x5000] = [UInt8](repeating: 0, count: 64)
    ctx.userMemory[0x5100] = [UInt8](repeating: 0, count: 32)
    ctx.userMemory[0x6000] = vector([(0x5000, 32)])
    _ = invoke(TarwinCall.endpointReceiveFrom, [receiver.first, 0x6000, 1, 0x5100, 0, 55, 821])
    ctx.userMemory[0x7000] = Array("abc".utf8)
    ctx.userMemory[0x7100] = Array("bad".utf8)
    ctx.userMemory[0x7200] = Array("def".utf8)
    ctx.userMemory[0x7800] = vector([(0x7000, 3)])
    ctx.userMemory[0x7900] = vector([(0x7100, 3)])
    ctx.userMemory[0x7a00] = vector([(0x7200, 3)])
    ctx.userMemory[0x2000] = netAddress(0, 9096, [127, 0, 0, 1])
    ctx.userMemory[0x2100] = netAddress(0, 9098, [127, 0, 0, 1])
    _ = invoke(TarwinCall.endpointSendTo, [sender.first, 0x7800, 1, 0x2000, 2, 55, 822])
    _ = invoke(TarwinCall.endpointSendTo, [sender.first, 0x7900, 1, 0x2100, 2, 55, 823])
    _ = invoke(TarwinCall.endpointSendTo, [sender.first, 0x7a00, 1, 0x2000, 0, 55, 824])
    for tick: UInt64 in 1...25 { pass(tick) }
    guard let rejected = ctx.completions.first(where: { $0.key == 823 }) else {
      return XCTFail("no mismatched cork completion")
    }
    XCTAssertNotEqual(rejected.error, 0)
    guard let received = ctx.completions.first(where: { $0.key == 821 }) else {
      return XCTFail("no preserved cork receive")
    }
    XCTAssertEqual(received.error, 0)
    XCTAssertEqual(received.result0, 6)
    XCTAssertEqual(Array(ctx.userMemory[0x5000]!.prefix(6)), Array("abcdef".utf8))
  }

  func testReceiveTruncationSetsAux() {
    let ctx = MockContext()
    ctx.setup()
    ctx.entitlements = (1 << 1) | (1 << 2)
    var provider = EndpointSyncCalls(ctx)
    func invoke(_ number: UInt64, _ words: [UInt64]) -> CallResult {
      words.withUnsafeBufferPointer { provider.invoke(number: number, words: $0) }
    }
    func pass(_ tick: UInt64) {
      ctx.worker.runPass(at: tick)
      for frame in ctx.worker.drainDriver() {
        _ = ctx.worker.pump.publishLoopback(frame.bytes)
      }
    }
    let receiver = invoke(TarwinCall.endpointCreate, [0, 1, 0])
    ctx.userMemory[0x1000] = netAddress(0, 9092, [127, 0, 0, 1])
    _ = invoke(TarwinCall.endpointBind, [receiver.first, 0x1000])
    let sender = invoke(TarwinCall.endpointCreate, [0, 1, 0])
    ctx.userMemory[0x1100] = netAddress(0, 9093, [127, 0, 0, 1])
    _ = invoke(TarwinCall.endpointBind, [sender.first, 0x1100])
    // tiny 4-byte receive vector against a larger datagram
    ctx.userMemory[0x5000] = [UInt8](repeating: 0, count: 64)
    ctx.userMemory[0x5100] = [UInt8](repeating: 0, count: 32)
    ctx.userMemory[0x6000] = vector([(0x5000, 4)])
    _ = invoke(TarwinCall.endpointReceiveFrom, [receiver.first, 0x6000, 1, 0x5100, 0, 55, 801])
    let payload = Array("truncation proof".utf8)
    ctx.userMemory[0x7000] = payload
    ctx.userMemory[0x7200] = vector([(0x7000, payload.count)])
    ctx.userMemory[0x2000] = netAddress(0, 9092, [127, 0, 0, 1])
    _ = invoke(TarwinCall.endpointSendTo, [sender.first, 0x7200, 1, 0x2000, 0, 55, 802])
    for tick: UInt64 in 1...20 { pass(tick) }
    guard let completion = ctx.completions.first(where: { $0.key == 801 }) else {
      return XCTFail("no receive completion")
    }
    XCTAssertEqual(completion.error, 0)
    XCTAssertEqual(completion.result0, 4)
    XCTAssertEqual(Array(ctx.userMemory[0x5000]!.prefix(4)), Array(payload.prefix(4)))
  }
}

// MARK: - batched datagram providers (sendMany/receiveMany)

final class EndpointManyProviderTests: XCTestCase {
  private func netAddress(_ family: UInt32, _ port: UInt16, _ bytes: [UInt8]) -> [UInt8] {
    var out = [UInt8](repeating: 0, count: 32)
    out[0] = UInt8(family)
    out[4] = UInt8(port & 0xff)
    out[5] = UInt8(port >> 8)
    for (i, b) in bytes.enumerated() { out[8 + i] = b }
    return out
  }

  private func vector(_ spans: [(UInt64, Int)]) -> [UInt8] {
    var out: [UInt8] = []
    for (address, length) in spans {
      for j in 0..<8 { out.append(UInt8((address >> UInt64(j * 8)) & 0xff)) }
      for j in 0..<8 { out.append(UInt8((UInt64(length) >> UInt64(j * 8)) & 0xff)) }
    }
    return out
  }

  /// Encode one 56-byte Datagram record.
  private func record(_ buffersPtr: UInt64, _ vectorCount: UInt32, _ address: [UInt8]) -> [UInt8] {
    var out = [UInt8](repeating: 0, count: 56)
    for j in 0..<8 { out[j] = UInt8((buffersPtr >> UInt64(j * 8)) & 0xff) }
    for j in 0..<4 { out[8 + j] = UInt8((UInt64(vectorCount) >> UInt64(j * 8)) & 0xff) }
    out.replaceSubrange(16..<48, with: address)
    return out
  }

  private func u64le(_ bytes: [UInt8], _ at: Int) -> UInt64 {
    var v: UInt64 = 0
    for j in 0..<8 { v |= UInt64(bytes[at + j]) << UInt64(j * 8) }
    return v
  }

  func testSendManyReceiveManyBatch() {
    let ctx = MockContext()
    ctx.setup()
    ctx.entitlements = (1 << 1) | (1 << 2)
    var provider = EndpointSyncCalls(ctx)
    func invoke(_ number: UInt64, _ words: [UInt64]) -> CallResult {
      words.withUnsafeBufferPointer { provider.invoke(number: number, words: $0) }
    }
    func pass(_ tick: UInt64) {
      ctx.worker.runPass(at: tick)
      for frame in ctx.worker.drainDriver() {
        _ = ctx.worker.pump.publishLoopback(frame.bytes)
      }
    }
    let receiver = invoke(TarwinCall.endpointCreate, [0, 1, 0])
    ctx.userMemory[0x1000] = netAddress(0, 9100, [127, 0, 0, 1])
    _ = invoke(TarwinCall.endpointBind, [receiver.first, 0x1000])
    let sender = invoke(TarwinCall.endpointCreate, [0, 1, 0])
    ctx.userMemory[0x1100] = netAddress(0, 9101, [127, 0, 0, 1])
    _ = invoke(TarwinCall.endpointBind, [sender.first, 0x1100])

    // receiveMany with capacity for 3 records before anything is sent.
    // The first message scatters across two writable spans with exact empty
    // geometry between them; later messages keep one contiguous span.
    for i: UInt64 in 0..<3 {
      ctx.userMemory[0x5000 + i * 0x100] = [UInt8](repeating: 0, count: 64)
    }
    ctx.userMemory[0x5040] = [UInt8](repeating: 0, count: 64)
    ctx.userMemory[0x5800] = vector([(0x5000, 4), (0x5060, 0), (0x5040, 44)])
    for i: UInt64 in 1..<3 {
      ctx.userMemory[0x5800 + i * 0x100] = vector([(0x5000 + i * 0x100, 48)])
    }
    let receiveRecords =
      record(0x5800, 3, [UInt8](repeating: 0, count: 32))
      + record(0x5900, 1, [UInt8](repeating: 0, count: 32))
      + record(0x5a00, 1, [UInt8](repeating: 0, count: 32))
    ctx.userMemory[0x6000] = receiveRecords
    let rs = invoke(TarwinCall.endpointReceiveMany, [receiver.first, 0x6000, 3, 0, 55, 901])
    XCTAssertEqual(rs.status, 0)

    // sendMany: two messages in one batch
    let first = Array("batch one".utf8)
    let second = Array("batch two!!".utf8)
    ctx.userMemory[0x7000] = first
    ctx.userMemory[0x7100] = second
    ctx.userMemory[0x7800] = vector([(0x7000, first.count)])
    ctx.userMemory[0x7900] = vector([(0x7100, second.count)])
    let destination = netAddress(0, 9100, [127, 0, 0, 1])
    let sendRecords = record(0x7800, 1, destination) + record(0x7900, 1, destination)
    ctx.userMemory[0x8000] = sendRecords
    let ss = invoke(TarwinCall.endpointSendMany, [sender.first, 0x8000, 2, 0, 55, 902])
    XCTAssertEqual(ss.status, 0)
    for tick: UInt64 in 1...25 { pass(tick) }

    guard let sendCompletion = ctx.completions.first(where: { $0.key == 902 }) else {
      return XCTFail("no sendMany completion")
    }
    XCTAssertEqual(sendCompletion.error, 0)
    XCTAssertEqual(sendCompletion.result0, 2)
    // transferred writeback in the send records
    let writtenSend = ctx.userMemory[0x8000]!
    XCTAssertEqual(u64le(writtenSend, 48), UInt64(first.count))
    XCTAssertEqual(u64le(writtenSend, 56 + 48), UInt64(second.count))

    guard let receiveCompletion = ctx.completions.first(where: { $0.key == 901 }) else {
      return XCTFail("no receiveMany completion")
    }
    XCTAssertEqual(receiveCompletion.error, 0)
    XCTAssertEqual(receiveCompletion.result0, 2)
    // payloads landed in order, sources filled, transferred written back;
    // the first one crossed the empty vector entry into its second span.
    XCTAssertEqual(Array(ctx.userMemory[0x5000]!.prefix(4)), Array(first.prefix(4)))
    XCTAssertEqual(Array(ctx.userMemory[0x5040]!.prefix(first.count - 4)), Array(first.dropFirst(4)))
    XCTAssertEqual(Array(ctx.userMemory[0x5100]!.prefix(second.count)), second)
    let writtenReceive = ctx.userMemory[0x6000]!
    XCTAssertEqual(u64le(writtenReceive, 48), UInt64(first.count))
    XCTAssertEqual(u64le(writtenReceive, 56 + 48), UInt64(second.count))
    // source @16 of first record: sender port 9101
    XCTAssertEqual(Int(writtenReceive[20]) | Int(writtenReceive[21]) << 8, 9101)
  }

  func testReceiveManyPeekPreservesEveryQueuedDatagram() {
    let ctx = MockContext()
    ctx.setup()
    ctx.entitlements = (1 << 1) | (1 << 2)
    var provider = EndpointSyncCalls(ctx)
    func invoke(_ number: UInt64, _ words: [UInt64]) -> CallResult {
      words.withUnsafeBufferPointer { provider.invoke(number: number, words: $0) }
    }
    func pass(_ tick: UInt64) {
      ctx.worker.runPass(at: tick)
      for frame in ctx.worker.drainDriver() {
        _ = ctx.worker.pump.publishLoopback(frame.bytes)
      }
    }
    let receiver = invoke(TarwinCall.endpointCreate, [0, 1, 0])
    ctx.userMemory[0x1000] = netAddress(0, 9100, [127, 0, 0, 1])
    _ = invoke(TarwinCall.endpointBind, [receiver.first, 0x1000])
    let sender = invoke(TarwinCall.endpointCreate, [0, 1, 0])
    ctx.userMemory[0x1100] = netAddress(0, 9101, [127, 0, 0, 1])
    _ = invoke(TarwinCall.endpointBind, [sender.first, 0x1100])

    for i: UInt64 in 0..<2 {
      ctx.userMemory[0x5000 + i * 0x100] = [UInt8](repeating: 0, count: 32)
      ctx.userMemory[0x5800 + i * 0x100] = vector([(0x5000 + i * 0x100, 24)])
    }
    ctx.userMemory[0x6000] =
      record(0x5800, 1, [UInt8](repeating: 0, count: 32))
      + record(0x5900, 1, [UInt8](repeating: 0, count: 32))
    XCTAssertEqual(
      invoke(TarwinCall.endpointReceiveMany, [receiver.first, 0x6000, 2, 1, 55, 931]).status, 0)

    let first = Array("peek one".utf8)
    let second = Array("peek two!!".utf8)
    ctx.userMemory[0x7000] = first
    ctx.userMemory[0x7100] = second
    ctx.userMemory[0x7800] = vector([(0x7000, first.count)])
    ctx.userMemory[0x7900] = vector([(0x7100, second.count)])
    let destination = netAddress(0, 9100, [127, 0, 0, 1])
    ctx.userMemory[0x8000] = record(0x7800, 1, destination) + record(0x7900, 1, destination)
    XCTAssertEqual(
      invoke(TarwinCall.endpointSendMany, [sender.first, 0x8000, 2, 0, 55, 932]).status, 0)
    for tick: UInt64 in 1...25 { pass(tick) }
    guard let peekCompletion = ctx.completions.first(where: { $0.key == 931 }) else {
      return XCTFail("no peek receiveMany completion")
    }
    XCTAssertEqual(peekCompletion.error, 0)
    XCTAssertEqual(peekCompletion.result0, 2)
    XCTAssertEqual(Array(ctx.userMemory[0x5000]!.prefix(first.count)), first)
    XCTAssertEqual(Array(ctx.userMemory[0x5100]!.prefix(second.count)), second)
    let koid = ctx.koidByHandle[receiver.first]!
    XCTAssertEqual(ctx.worker.pumpMailbox(koid)?.count, 2)
    XCTAssertEqual(ctx.worker.pumpMailbox(koid)?.bytesReceived, 0)

    for i: UInt64 in 0..<2 {
      ctx.userMemory[0x5200 + i * 0x100] = [UInt8](repeating: 0, count: 32)
      ctx.userMemory[0x5a00 + i * 0x100] = vector([(0x5200 + i * 0x100, 24)])
    }
    ctx.userMemory[0x6800] =
      record(0x5a00, 1, [UInt8](repeating: 0, count: 32))
      + record(0x5b00, 1, [UInt8](repeating: 0, count: 32))
    XCTAssertEqual(
      invoke(TarwinCall.endpointReceiveMany, [receiver.first, 0x6800, 2, 0, 55, 933]).status, 0)
    for tick: UInt64 in 26...40 { pass(tick) }
    guard let readCompletion = ctx.completions.first(where: { $0.key == 933 }) else {
      return XCTFail("peek receiveMany consumed the queue")
    }
    XCTAssertEqual(readCompletion.error, 0)
    XCTAssertEqual(readCompletion.result0, 2)
    XCTAssertEqual(Array(ctx.userMemory[0x5200]!.prefix(first.count)), first)
    XCTAssertEqual(Array(ctx.userMemory[0x5300]!.prefix(second.count)), second)
    XCTAssertEqual(ctx.worker.pumpMailbox(koid)?.count, 0)
    XCTAssertEqual(
      ctx.worker.pumpMailbox(koid)?.bytesReceived, UInt64(first.count + second.count))
  }
}

extension EndpointManyProviderTests {
  func testRawSendManyReceiveManyBatchAndMoreUnsupported() {
    let ctx = MockContext()
    ctx.setup()
    ctx.entitlements = NetWorker.networkRaw
    var provider = EndpointSyncCalls(ctx)
    func invoke(_ number: UInt64, _ words: [UInt64]) -> CallResult {
      words.withUnsafeBufferPointer { provider.invoke(number: number, words: $0) }
    }
    func pass(_ tick: UInt64) {
      ctx.worker.runPass(at: tick)
      for frame in ctx.worker.drainDriver() {
        _ = ctx.worker.pump.publishLoopback(frame.bytes)
      }
    }
    let endpoint = invoke(TarwinCall.endpointCreate, [0, 2, 0])
    XCTAssertEqual(endpoint.status, 0)
    ctx.userMemory[0x1000] = netAddress(0, 99, [127, 0, 0, 1])
    XCTAssertEqual(invoke(TarwinCall.endpointBind, [endpoint.first, 0x1000]).status, 0)

    for i: UInt64 in 0..<2 {
      ctx.userMemory[0x5000 + i * 0x100] = [UInt8](repeating: 0, count: 32)
      ctx.userMemory[0x5800 + i * 0x100] = vector([(0x5000 + i * 0x100, 32)])
    }
    let receiveRecords = record(0x5800, 1, [UInt8](repeating: 0, count: 32))
      + record(0x5900, 1, [UInt8](repeating: 0, count: 32))
    ctx.userMemory[0x6000] = receiveRecords
    XCTAssertEqual(
      invoke(TarwinCall.endpointReceiveMany, [endpoint.first, 0x6000, 2, 0, 55, 901]).status, 0)

    let first: [UInt8] = [1, 2, 3]
    let second: [UInt8] = [4, 5, 6, 7]
    ctx.userMemory[0x7000] = first
    ctx.userMemory[0x7100] = second
    ctx.userMemory[0x7800] = vector([(0x7000, first.count)])
    ctx.userMemory[0x7900] = vector([(0x7100, second.count)])
    let destination = netAddress(0, 99, [127, 0, 0, 1])
    ctx.userMemory[0x8000] = record(0x7800, 1, destination) + record(0x7900, 1, destination)
    XCTAssertEqual(
      invoke(TarwinCall.endpointSendMany, [endpoint.first, 0x8000, 2, 0, 55, 902]).status, 0)
    for tick: UInt64 in 1...20 { pass(tick) }
    guard let send = ctx.completions.first(where: { $0.key == 902 }) else {
      return XCTFail("raw sendMany never completed")
    }
    XCTAssertEqual(send.error, 0)
    XCTAssertEqual(send.result0, 2)
    guard let receive = ctx.completions.first(where: { $0.key == 901 }) else {
      return XCTFail("raw receiveMany never completed")
    }
    XCTAssertEqual(receive.error, 0)
    XCTAssertEqual(receive.result0, 2)
    XCTAssertEqual(Array(ctx.userMemory[0x5000]!.prefix(first.count)), first)
    XCTAssertEqual(Array(ctx.userMemory[0x5100]!.prefix(second.count)), second)
    let written = ctx.userMemory[0x6000]!
    XCTAssertEqual(Int(written[20]) | Int(written[21]) << 8, 99)
    XCTAssertEqual(u64le(written, 48), UInt64(first.count))
    XCTAssertEqual(u64le(written, 56 + 48), UInt64(second.count))

    XCTAssertEqual(
      invoke(TarwinCall.endpointSendMany, [endpoint.first, 0x8000, 2, 2, 55, 903]).status,
      10 | (6 << 32))
  }

  func testSendManyMoreCorksBatchIntoOneDatagram() {
    let ctx = MockContext()
    ctx.setup()
    ctx.entitlements = (1 << 1) | (1 << 2)
    var provider = EndpointSyncCalls(ctx)
    func invoke(_ number: UInt64, _ words: [UInt64]) -> CallResult {
      words.withUnsafeBufferPointer { provider.invoke(number: number, words: $0) }
    }
    func pass(_ tick: UInt64) {
      ctx.worker.runPass(at: tick)
      for frame in ctx.worker.drainDriver() {
        _ = ctx.worker.pump.publishLoopback(frame.bytes)
      }
    }
    let receiver = invoke(TarwinCall.endpointCreate, [0, 1, 0])
    ctx.userMemory[0x1000] = netAddress(0, 9102, [127, 0, 0, 1])
    _ = invoke(TarwinCall.endpointBind, [receiver.first, 0x1000])
    let sender = invoke(TarwinCall.endpointCreate, [0, 1, 0])
    ctx.userMemory[0x1100] = netAddress(0, 9103, [127, 0, 0, 1])
    _ = invoke(TarwinCall.endpointBind, [sender.first, 0x1100])
    ctx.userMemory[0x5000] = [UInt8](repeating: 0, count: 64)
    ctx.userMemory[0x5100] = [UInt8](repeating: 0, count: 32)
    ctx.userMemory[0x6000] = vector([(0x5000, 48)])
    _ = invoke(TarwinCall.endpointReceiveFrom, [receiver.first, 0x6000, 1, 0x5100, 0, 55, 911])
    let first = Array("many-".utf8), second = Array("cork".utf8), third = Array("!".utf8)
    ctx.userMemory[0x7000] = first
    ctx.userMemory[0x7100] = second
    ctx.userMemory[0x7200] = third
    ctx.userMemory[0x7800] = vector([(0x7000, first.count)])
    ctx.userMemory[0x7900] = vector([(0x7100, second.count)])
    ctx.userMemory[0x7a00] = vector([(0x7200, third.count)])
    let destination = netAddress(0, 9102, [127, 0, 0, 1])
    ctx.userMemory[0x8000] = record(0x7800, 1, destination) + record(0x7900, 1, destination)
    XCTAssertEqual(
      invoke(TarwinCall.endpointSendMany, [sender.first, 0x8000, 2, 2, 55, 912]).status, 0)
    for tick: UInt64 in 1...5 { pass(tick) }
    guard let batch = ctx.completions.first(where: { $0.key == 912 }) else {
      return XCTFail("no corked batch completion")
    }
    XCTAssertEqual(batch.error, 0)
    XCTAssertEqual(batch.result0, 2)
    XCTAssertNil(ctx.completions.first(where: { $0.key == 911 }))
    // The final fragment uses the same destination through sendTo.
    ctx.userMemory[0x2000] = destination
    XCTAssertEqual(
      invoke(TarwinCall.endpointSendTo, [sender.first, 0x7a00, 1, 0x2000, 0, 55, 913]).status, 0)
    for tick: UInt64 in 6...25 { pass(tick) }
    guard let completion = ctx.completions.first(where: { $0.key == 911 }) else {
      return XCTFail("no corked batch receive")
    }
    XCTAssertEqual(completion.error, 0)
    XCTAssertEqual(completion.result0, UInt64(first.count + second.count + third.count))
    XCTAssertEqual(
      Array(ctx.userMemory[0x5000]!.prefix(first.count + second.count + third.count)),
      first + second + third)
  }
}

// MARK: - trap-level dispatch integration

final class EndpointDispatchTests: XCTestCase {
  private func netAddress(_ family: UInt32, _ port: UInt16, _ bytes: [UInt8]) -> [UInt8] {
    var out = [UInt8](repeating: 0, count: 32)
    out[0] = UInt8(family)
    out[4] = UInt8(port & 0xff)
    out[5] = UInt8(port >> 8)
    for (i, b) in bytes.enumerated() { out[8 + i] = b }
    return out
  }

  private func vector(_ spans: [(UInt64, Int)]) -> [UInt8] {
    var out: [UInt8] = []
    for (address, length) in spans {
      for j in 0..<8 { out.append(UInt8((address >> UInt64(j * 8)) & 0xff)) }
      for j in 0..<8 { out.append(UInt8((UInt64(length) >> UInt64(j * 8)) & 0xff)) }
    }
    return out
  }

  /// Drive one call through the real trap path: origin gate, register
  /// window, tail copy, provider. `savedPC` inside libraryCode passes the
  /// origin gate; outside it must terminate.
  private func trap(
    _ provider: inout EndpointSyncCalls<MockContext>,
    _ number: UInt64, _ words: [UInt64], isa: CallISA = .x64,
    tail: (address: UInt64, words: [UInt64])? = nil, badOrigin: Bool = false
  ) -> DispatchResult {
    var registers = CallRegisters()
    // dispatchCall fills registers[..<capacity-1] with leading words and
    // reads the tail pointer from registers[capacity-1] when words spill.
    let capacity = isa == .x64 ? 6 : isa == .rv64 ? 7 : 8
    let direct = min(words.count, capacity - 1)
    for i in 0..<direct { registers[i] = words[i] }
    if words.count > capacity - 1, let tail {
      registers[capacity - 1] = tail.address
    }
    var scratch = [UInt64](repeating: 0, count: 8)
    return scratch.withUnsafeMutableBufferPointer {
      dispatchCall(
        isa: isa, savedPC: badOrigin ? 0x9000 : 0x1000 + isa.instructionWidth,
        libraryCode: 0x1000..<0x2000, userRange: 0..<UInt64.max,
        number: number, registers: registers, scratch: $0, provider: &provider)
    }
  }

  func testCreateThroughTrapPath() {
    let ctx = MockContext()
    ctx.setup()
    ctx.entitlements = (1 << 1) | (1 << 2)
    var provider = EndpointSyncCalls(ctx)
    guard case .returned(let result) = trap(&provider, TarwinCall.endpointCreate, [0, 0, 0])
    else { return XCTFail("not returned") }
    XCTAssertEqual(result.status, 0)
    XCTAssertNotEqual(result.first, 0)
    // every ISA accepts the same call
    for isa: CallISA in [.aarch64, .x64, .rv64] {
      guard case .returned(let r) = trap(&provider, TarwinCall.endpointCreate, [0, 1, 0], isa: isa)
      else { return XCTFail("not returned on \(isa)") }
      XCTAssertEqual(r.status, 0)
    }
  }

  func testBadOriginTerminates() {
    let ctx = MockContext()
    ctx.setup()
    ctx.entitlements = (1 << 1) | (1 << 2)
    var provider = EndpointSyncCalls(ctx)
    guard case .terminateBadOrigin = trap(
      &provider, TarwinCall.endpointCreate, [0, 0, 0], badOrigin: true)
    else { return XCTFail("bad origin not terminated") }
  }

  func testSendToTailCopyOnX64() {
    // x64 carries 6 argument registers; sendTo needs 7 words, so the last
    // spills into user memory — the tail-copy path. Proves copyUserWords.
    let ctx = MockContext()
    ctx.setup()
    ctx.entitlements = (1 << 1) | (1 << 2)
    var provider = EndpointSyncCalls(ctx)
    guard case .returned(let created) = trap(&provider, TarwinCall.endpointCreate, [0, 1, 0])
    else { return XCTFail("create failed") }
    ctx.userMemory[0x1000] = netAddress(0, 9200, [127, 0, 0, 1])
    _ = trap(&provider, TarwinCall.endpointBind, [created.first, 0x1000])

    ctx.userMemory[0x7000] = [1, 2, 3]
    ctx.userMemory[0x7200] = vector([(0x7000, 3)])
    ctx.userMemory[0x2000] = netAddress(0, 9200, [127, 0, 0, 1])
    // 7 words: endpoint, vector, count, address, flags, port, key. x64
    // takes capacity-1 = 5 into registers; words 5+6 (port, key) spill
    // into tail memory at 0x9000.
    var tailBytes: [UInt8] = []
    for word: UInt64 in [55, 4242] {
      for j in 0..<8 { tailBytes.append(UInt8((word >> UInt64(j * 8)) & 0xff)) }
    }
    ctx.userMemory[0x9000] = tailBytes
    let words: [UInt64] = [created.first, 0x7200, 1, 0x2000, 0, 55, 0]
    guard case .returned(let submitted) = trap(
      &provider, TarwinCall.endpointSendTo, words, isa: .x64, tail: (0x9000, [4242]))
    else { return XCTFail("sendTo not returned") }
    XCTAssertEqual(submitted.status, 0)
    // the completion must carry the tail-supplied key, not the register zero
    for tick: UInt64 in 1...10 {
      ctx.worker.runPass(at: tick)
      for frame in ctx.worker.drainDriver() {
        _ = ctx.worker.pump.publishLoopback(frame.bytes)
      }
    }
    guard let completion = ctx.completions.first(where: { $0.key == 4242 }) else {
      return XCTFail("no completion with tail-copied key — tail words never arrived")
    }
    XCTAssertEqual(completion.error, 0)
    XCTAssertEqual(completion.result0, 3)
  }

  func testUnassignedNumberRejectedBeforeProvider() {
    let ctx = MockContext()
    ctx.setup()
    var provider = EndpointSyncCalls(ctx)
    guard case .returned(let result) = trap(&provider, 9999, []) else {
      return XCTFail("not returned")
    }
    XCTAssertNotEqual(result.status, 0)
  }
}

// MARK: - multicast options through the seam

final class EndpointMulticastTests: XCTestCase {
  private func netAddress(_ family: UInt32, _ port: UInt16, _ bytes: [UInt8]) -> [UInt8] {
    var out = [UInt8](repeating: 0, count: 32)
    out[0] = UInt8(family)
    out[4] = UInt8(port & 0xff)
    out[5] = UInt8(port >> 8)
    for (i, b) in bytes.enumerated() { out[8 + i] = b }
    return out
  }

  func testJoinLeaveThroughSetOption() {
    let ctx = MockContext()
    ctx.setup()
    ctx.entitlements = (1 << 1) | (1 << 2)
    var provider = EndpointSyncCalls(ctx)
    func invoke(_ number: UInt64, _ words: [UInt64]) -> CallResult {
      words.withUnsafeBufferPointer { provider.invoke(number: number, words: $0) }
    }
    let udp = invoke(TarwinCall.endpointCreate, [0, 1, 0])
    ctx.userMemory[0x1000] = netAddress(0, 9300, [127, 0, 0, 1])
    _ = invoke(TarwinCall.endpointBind, [udp.first, 0x1000])
    // join 224.0.0.1: NetAddress + interface u32
    ctx.userMemory[0x2000] = netAddress(0, 0, [224, 0, 0, 1]) + [1, 0, 0, 0]
    let join = invoke(TarwinCall.endpointSetOption, [udp.first, 10, 0x2000, 36])
    XCTAssertEqual(join.status, 0)
    // membership visible in the mailbox binding
    let koid = ctx.koidByHandle[udp.first]!
    XCTAssertTrue(ctx.worker.pumpMailbox(koid)?.binding.groups.contains([224, 0, 0, 1]) ?? false)
    // a wrong interface or short wire value is invalid before any join
    ctx.userMemory[0x2100] = netAddress(0, 0, [224, 0, 0, 1]) + [2, 0, 0, 0]
    XCTAssertEqual(
      invoke(TarwinCall.endpointSetOption, [udp.first, 10, 0x2100, 36]).status,
      1 | (6 << 32))
    XCTAssertEqual(
      invoke(TarwinCall.endpointSetOption, [udp.first, 10, 0x2000, 35]).status,
      1 | (6 << 32))
    XCTAssertTrue(ctx.worker.pumpMailbox(koid)?.binding.groups.contains([224, 0, 0, 1]) ?? false)
    // leave
    let leave = invoke(TarwinCall.endpointSetOption, [udp.first, 11, 0x2000, 36])
    XCTAssertEqual(leave.status, 0)
    XCTAssertFalse(ctx.worker.pumpMailbox(koid)?.binding.groups.contains([224, 0, 0, 1]) ?? true)
  }

  func testJoinOnStreamEndpointRejected() {
    let ctx = MockContext()
    ctx.setup()
    ctx.entitlements = (1 << 1) | (1 << 2)
    var provider = EndpointSyncCalls(ctx)
    func invoke(_ number: UInt64, _ words: [UInt64]) -> CallResult {
      words.withUnsafeBufferPointer { provider.invoke(number: number, words: $0) }
    }
    let tcp = invoke(TarwinCall.endpointCreate, [0, 0, 0])
    ctx.userMemory[0x2000] = netAddress(0, 0, [224, 0, 0, 1]) + [1, 0, 0, 0]
    let result = invoke(TarwinCall.endpointSetOption, [tcp.first, 10, 0x2000, 36])
    XCTAssertNotEqual(result.status, 0)
  }
}

// MARK: - ReceiveTimestamps option

final class EndpointTimestampTests: XCTestCase {
  private func netAddress(_ family: UInt32, _ port: UInt16, _ bytes: [UInt8]) -> [UInt8] {
    var out = [UInt8](repeating: 0, count: 32)
    out[0] = UInt8(family)
    out[4] = UInt8(port & 0xff)
    out[5] = UInt8(port >> 8)
    for (i, b) in bytes.enumerated() { out[8 + i] = b }
    return out
  }

  private func vector(_ spans: [(UInt64, Int)]) -> [UInt8] {
    var out: [UInt8] = []
    for (address, length) in spans {
      for j in 0..<8 { out.append(UInt8((address >> UInt64(j * 8)) & 0xff)) }
      for j in 0..<8 { out.append(UInt8((UInt64(length) >> UInt64(j * 8)) & 0xff)) }
    }
    return out
  }

  func testTimestampCarriedWhenEnabled() {
    let ctx = MockContext()
    ctx.setup()
    ctx.entitlements = (1 << 1) | (1 << 2)
    var provider = EndpointSyncCalls(ctx)
    func invoke(_ number: UInt64, _ words: [UInt64]) -> CallResult {
      words.withUnsafeBufferPointer { provider.invoke(number: number, words: $0) }
    }
    func pass(_ tick: UInt64) {
      ctx.worker.runPass(at: tick)
      for frame in ctx.worker.drainDriver() {
        _ = ctx.worker.pump.publishLoopback(frame.bytes)
      }
    }
    let receiver = invoke(TarwinCall.endpointCreate, [0, 1, 0])
    ctx.userMemory[0x1000] = netAddress(0, 9400, [127, 0, 0, 1])
    _ = invoke(TarwinCall.endpointBind, [receiver.first, 0x1000])
    // enable ReceiveTimestamps (option 15)
    ctx.userMemory[0x1100] = [1, 0, 0, 0]
    let ts = invoke(TarwinCall.endpointSetOption, [receiver.first, 15, 0x1100, 4])
    XCTAssertEqual(ts.status, 0)
    let sender = invoke(TarwinCall.endpointCreate, [0, 1, 0])
    ctx.userMemory[0x1200] = netAddress(0, 9401, [127, 0, 0, 1])
    _ = invoke(TarwinCall.endpointBind, [sender.first, 0x1200])
    ctx.userMemory[0x5000] = [UInt8](repeating: 0, count: 64)
    ctx.userMemory[0x5100] = [UInt8](repeating: 0, count: 32)
    ctx.userMemory[0x6000] = vector([(0x5000, 48)])
    _ = invoke(TarwinCall.endpointReceiveFrom, [receiver.first, 0x6000, 1, 0x5100, 0, 55, 701])
    ctx.userMemory[0x7000] = [9, 9, 9]
    ctx.userMemory[0x7200] = vector([(0x7000, 3)])
    ctx.userMemory[0x2000] = netAddress(0, 9400, [127, 0, 0, 1])
    _ = invoke(TarwinCall.endpointSendTo, [sender.first, 0x7200, 1, 0x2000, 0, 55, 702])
    for tick: UInt64 in 1...20 { pass(tick) }
    guard let completion = ctx.completions.first(where: { $0.key == 701 }) else {
      return XCTFail("no receive completion")
    }
    XCTAssertEqual(completion.error, 0)
    // result1 carries the admission instant — nonzero once enabled
    XCTAssertNotEqual(completion.result1, 0)
  }

  func testNoTimestampWhenDisabled() {
    let ctx = MockContext()
    ctx.setup()
    ctx.entitlements = (1 << 1) | (1 << 2)
    var provider = EndpointSyncCalls(ctx)
    func invoke(_ number: UInt64, _ words: [UInt64]) -> CallResult {
      words.withUnsafeBufferPointer { provider.invoke(number: number, words: $0) }
    }
    func pass(_ tick: UInt64) {
      ctx.worker.runPass(at: tick)
      for frame in ctx.worker.drainDriver() {
        _ = ctx.worker.pump.publishLoopback(frame.bytes)
      }
    }
    let receiver = invoke(TarwinCall.endpointCreate, [0, 1, 0])
    ctx.userMemory[0x1000] = netAddress(0, 9402, [127, 0, 0, 1])
    _ = invoke(TarwinCall.endpointBind, [receiver.first, 0x1000])
    let sender = invoke(TarwinCall.endpointCreate, [0, 1, 0])
    ctx.userMemory[0x1200] = netAddress(0, 9403, [127, 0, 0, 1])
    _ = invoke(TarwinCall.endpointBind, [sender.first, 0x1200])
    ctx.userMemory[0x5000] = [UInt8](repeating: 0, count: 64)
    ctx.userMemory[0x5100] = [UInt8](repeating: 0, count: 32)
    ctx.userMemory[0x6000] = vector([(0x5000, 48)])
    _ = invoke(TarwinCall.endpointReceiveFrom, [receiver.first, 0x6000, 1, 0x5100, 0, 55, 701])
    ctx.userMemory[0x7000] = [9]
    ctx.userMemory[0x7200] = vector([(0x7000, 1)])
    ctx.userMemory[0x2000] = netAddress(0, 9402, [127, 0, 0, 1])
    _ = invoke(TarwinCall.endpointSendTo, [sender.first, 0x7200, 1, 0x2000, 0, 55, 702])
    for tick: UInt64 in 1...20 { pass(tick) }
    guard let completion = ctx.completions.first(where: { $0.key == 701 }) else {
      return XCTFail("no receive completion")
    }
    XCTAssertEqual(completion.result1, 0)
  }
}

// MARK: - Ttl/HopLimit option

final class EndpointHopLimitTests: XCTestCase {
  private func netAddress(_ family: UInt32, _ port: UInt16, _ bytes: [UInt8]) -> [UInt8] {
    var out = [UInt8](repeating: 0, count: 32)
    out[0] = UInt8(family)
    out[4] = UInt8(port & 0xff)
    out[5] = UInt8(port >> 8)
    for (i, b) in bytes.enumerated() { out[8 + i] = b }
    return out
  }

  private func vector(_ spans: [(UInt64, Int)]) -> [UInt8] {
    var out: [UInt8] = []
    for (address, length) in spans {
      for j in 0..<8 { out.append(UInt8((address >> UInt64(j * 8)) & 0xff)) }
      for j in 0..<8 { out.append(UInt8((UInt64(length) >> UInt64(j * 8)) & 0xff)) }
    }
    return out
  }

  func testTtlReachesWireHeader() {
    let ctx = MockContext()
    ctx.setup()
    ctx.entitlements = (1 << 1) | (1 << 2)
    var provider = EndpointSyncCalls(ctx)
    func invoke(_ number: UInt64, _ words: [UInt64]) -> CallResult {
      words.withUnsafeBufferPointer { provider.invoke(number: number, words: $0) }
    }
    let sender = invoke(TarwinCall.endpointCreate, [0, 1, 0])
    ctx.userMemory[0x1200] = netAddress(0, 9500, [127, 0, 0, 1])
    _ = invoke(TarwinCall.endpointBind, [sender.first, 0x1200])
    // set Ttl to 5
    ctx.userMemory[0x1100] = [5, 0, 0, 0]
    let r = invoke(TarwinCall.endpointSetOption, [sender.first, 7, 0x1100, 4])
    XCTAssertEqual(r.status, 0)
    ctx.userMemory[0x7000] = [1]
    ctx.userMemory[0x7200] = vector([(0x7000, 1)])
    ctx.userMemory[0x2000] = netAddress(0, 9500, [127, 0, 0, 1])
    _ = invoke(TarwinCall.endpointSendTo, [sender.first, 0x7200, 1, 0x2000, 0, 55, 702])
    // first pass emits the packet — capture before reinjecting
    ctx.worker.runPass(at: 1)
    let frames = ctx.worker.drainDriver()
    guard let frame = frames.first else { return XCTFail("no frame emitted") }
    // IPv4 TTL at offset 8
    XCTAssertEqual(frame.bytes[8], 5)
    // invalid hop counts rejected
    ctx.userMemory[0x1100] = [0, 0, 0, 0]
    XCTAssertNotEqual(invoke(TarwinCall.endpointSetOption, [sender.first, 7, 0x1100, 4]).status, 0)
  }
}

// MARK: - multicast transmission options

final class EndpointMulticastTtlTests: XCTestCase {
  private func netAddress(_ family: UInt32, _ port: UInt16, _ bytes: [UInt8]) -> [UInt8] {
    var out = [UInt8](repeating: 0, count: 32)
    out[0] = UInt8(family)
    out[4] = UInt8(port & 0xff)
    out[5] = UInt8(port >> 8)
    for (i, b) in bytes.enumerated() { out[8 + i] = b }
    return out
  }

  func testMulticastTtlAndLoop() {
    let ctx = MockContext()
    ctx.setup()
    ctx.entitlements = (1 << 1) | (1 << 2)
    var provider = EndpointSyncCalls(ctx)
    func invoke(_ number: UInt64, _ words: [UInt64]) -> CallResult {
      words.withUnsafeBufferPointer { provider.invoke(number: number, words: $0) }
    }
    let udp = invoke(TarwinCall.endpointCreate, [0, 1, 0])
    ctx.userMemory[0x1000] = netAddress(0, 9600, [127, 0, 0, 1])
    _ = invoke(TarwinCall.endpointBind, [udp.first, 0x1000])
    let koid = ctx.koidByHandle[udp.first]!
    XCTAssertEqual(ctx.worker.pumpMailbox(koid)?.binding.multicastTtl, 1)  // default
    XCTAssertEqual(ctx.worker.pumpMailbox(koid)?.binding.multicastLoop, true)
    // widen multicast ttl to 8
    ctx.userMemory[0x1100] = [8, 0, 0, 0]
    XCTAssertEqual(invoke(TarwinCall.endpointSetOption, [udp.first, 12, 0x1100, 4]).status, 0)
    XCTAssertEqual(ctx.worker.pumpMailbox(koid)?.binding.multicastTtl, 8)
    // disable loop
    ctx.userMemory[0x1100] = [0, 0, 0, 0]
    XCTAssertEqual(invoke(TarwinCall.endpointSetOption, [udp.first, 13, 0x1100, 4]).status, 0)
    XCTAssertEqual(ctx.worker.pumpMailbox(koid)?.binding.multicastLoop, false)
    // out-of-range ttl rejected
    ctx.userMemory[0x1100] = [0, 1, 0, 0]  // 256
    XCTAssertNotEqual(invoke(TarwinCall.endpointSetOption, [udp.first, 12, 0x1100, 4]).status, 0)
    // stream endpoints rejected
    let tcp = invoke(TarwinCall.endpointCreate, [0, 0, 0])
    ctx.userMemory[0x1100] = [1, 0, 0, 0]
    XCTAssertNotEqual(invoke(TarwinCall.endpointSetOption, [tcp.first, 12, 0x1100, 4]).status, 0)
  }
}

// MARK: - keepalive knob composition

final class EndpointKeepAliveKnobTests: XCTestCase {
  func testKnobsAccumulateAndApply() {
    let ctx = MockContext()
    ctx.setup()
    ctx.entitlements = (1 << 1) | (1 << 2)
    var provider = EndpointSyncCalls(ctx)
    func invoke(_ number: UInt64, _ words: [UInt64]) -> CallResult {
      words.withUnsafeBufferPointer { provider.invoke(number: number, words: $0) }
    }
    let tcp = invoke(TarwinCall.endpointCreate, [0, 0, 0])
    let koid = ctx.koidByHandle[tcp.first]!
    // set idle 30s (knob 2), interval 5s (knob 3), count 4 (knob 4)
    ctx.userMemory[0x1100] = [30, 0, 0, 0]
    XCTAssertEqual(invoke(TarwinCall.endpointSetOption, [tcp.first, 2, 0x1100, 4]).status, 0)
    ctx.userMemory[0x1100] = [5, 0, 0, 0]
    XCTAssertEqual(invoke(TarwinCall.endpointSetOption, [tcp.first, 3, 0x1100, 4]).status, 0)
    ctx.userMemory[0x1100] = [4, 0, 0, 0]
    XCTAssertEqual(invoke(TarwinCall.endpointSetOption, [tcp.first, 4, 0x1100, 4]).status, 0)
    // enable (knob 1) applies the accumulation
    ctx.userMemory[0x1100] = [1, 0, 0, 0]
    XCTAssertEqual(invoke(TarwinCall.endpointSetOption, [tcp.first, 1, 0x1100, 4]).status, 0)
    // the pending option carries the accumulated parameters in nanoseconds
    guard case .keepAlive(let idle, let interval, let count)? = ctx.worker.endpointOption(
      koid, matching: "KeepAlive")
    else { return XCTFail("no pending keepalive") }
    XCTAssertEqual(idle, 30_000_000_000)
    XCTAssertEqual(interval, 5_000_000_000)
    XCTAssertEqual(count, 4)
    func readback(_ knob: UInt64, _ value: UInt32) {
      ctx.userMemory[0x1200] = [0, 0, 0, 0]
      let got = invoke(TarwinCall.endpointGetOption, [tcp.first, knob, 0x1200, 4])
      XCTAssertEqual(got.status, 0)
      XCTAssertEqual(got.first, 4)
      XCTAssertEqual(ctx.userMemory[0x1200], [
        UInt8(value & 0xff), UInt8((value >> 8) & 0xff), UInt8((value >> 16) & 0xff),
        UInt8((value >> 24) & 0xff),
      ])
    }
    readback(1, 1)
    readback(2, 30)
    readback(3, 5)
    readback(4, 4)
    // zero-valued knobs rejected
    ctx.userMemory[0x1100] = [0, 0, 0, 0]
    XCTAssertNotEqual(invoke(TarwinCall.endpointSetOption, [tcp.first, 2, 0x1100, 4]).status, 0)
    // disable zeroes the probe count
    ctx.userMemory[0x1100] = [0, 0, 0, 0]
    XCTAssertEqual(invoke(TarwinCall.endpointSetOption, [tcp.first, 1, 0x1100, 4]).status, 0)
    guard case .keepAlive(_, _, let offCount)? = ctx.worker.endpointOption(
      koid, matching: "KeepAlive")
    else { return XCTFail("no pending keepalive") }
    XCTAssertEqual(offCount, 0)
    readback(1, 0)
    readback(2, 30)
    readback(3, 5)
    readback(4, 4)
  }
}

// MARK: - getOption coverage symmetry

final class EndpointGetOptionCoverageTests: XCTestCase {
  private func netAddress(_ family: UInt32, _ port: UInt16, _ bytes: [UInt8]) -> [UInt8] {
    var out = [UInt8](repeating: 0, count: 32)
    out[0] = UInt8(family)
    out[4] = UInt8(port & 0xff)
    out[5] = UInt8(port >> 8)
    for (i, b) in bytes.enumerated() { out[8 + i] = b }
    return out
  }

  func testSetGetRoundtripForComposedOptions() {
    let ctx = MockContext()
    ctx.setup()
    ctx.entitlements = (1 << 1) | (1 << 2)
    var provider = EndpointSyncCalls(ctx)
    func invoke(_ number: UInt64, _ words: [UInt64]) -> CallResult {
      words.withUnsafeBufferPointer { provider.invoke(number: number, words: $0) }
    }
    let udp = invoke(TarwinCall.endpointCreate, [0, 1, 0])
    ctx.userMemory[0x1000] = netAddress(0, 9700, [127, 0, 0, 1])
    _ = invoke(TarwinCall.endpointBind, [udp.first, 0x1000])
    // Ttl 42 → gettable
    ctx.userMemory[0x1100] = [42, 0, 0, 0]
    _ = invoke(TarwinCall.endpointSetOption, [udp.first, 7, 0x1100, 4])
    ctx.userMemory[0x1200] = [UInt8](repeating: 0, count: 8)
    let got = invoke(TarwinCall.endpointGetOption, [udp.first, 7, 0x1200, 4])
    XCTAssertEqual(got.status, 0)
    XCTAssertEqual(ctx.userMemory[0x1200]?[0], 42)
    // MulticastTtl 9 → gettable
    ctx.userMemory[0x1100] = [9, 0, 0, 0]
    _ = invoke(TarwinCall.endpointSetOption, [udp.first, 12, 0x1100, 4])
    ctx.userMemory[0x1200] = [UInt8](repeating: 0, count: 8)
    _ = invoke(TarwinCall.endpointGetOption, [udp.first, 12, 0x1200, 4])
    XCTAssertEqual(ctx.userMemory[0x1200]?[0], 9)
    // MulticastLoop off → gettable
    ctx.userMemory[0x1100] = [0, 0, 0, 0]
    _ = invoke(TarwinCall.endpointSetOption, [udp.first, 13, 0x1100, 4])
    ctx.userMemory[0x1200] = [UInt8](repeating: 0, count: 8)
    _ = invoke(TarwinCall.endpointGetOption, [udp.first, 13, 0x1200, 4])
    XCTAssertEqual(ctx.userMemory[0x1200]?[0], 0)
    // ReceiveTimestamps on → gettable
    ctx.userMemory[0x1100] = [1, 0, 0, 0]
    _ = invoke(TarwinCall.endpointSetOption, [udp.first, 15, 0x1100, 4])
    ctx.userMemory[0x1200] = [UInt8](repeating: 0, count: 8)
    _ = invoke(TarwinCall.endpointGetOption, [udp.first, 15, 0x1200, 4])
    XCTAssertEqual(ctx.userMemory[0x1200]?[0], 1)
  }
}

// MARK: - TypeOfService option

final class EndpointTosTests: XCTestCase {
  private func netAddress(_ family: UInt32, _ port: UInt16, _ bytes: [UInt8]) -> [UInt8] {
    var out = [UInt8](repeating: 0, count: 32)
    out[0] = UInt8(family)
    out[4] = UInt8(port & 0xff)
    out[5] = UInt8(port >> 8)
    for (i, b) in bytes.enumerated() { out[8 + i] = b }
    return out
  }

  private func vector(_ spans: [(UInt64, Int)]) -> [UInt8] {
    var out: [UInt8] = []
    for (address, length) in spans {
      for j in 0..<8 { out.append(UInt8((address >> UInt64(j * 8)) & 0xff)) }
      for j in 0..<8 { out.append(UInt8((UInt64(length) >> UInt64(j * 8)) & 0xff)) }
    }
    return out
  }

  func testDscpReachesWireHeader() {
    let ctx = MockContext()
    ctx.setup()
    ctx.entitlements = (1 << 1) | (1 << 2)
    var provider = EndpointSyncCalls(ctx)
    func invoke(_ number: UInt64, _ words: [UInt64]) -> CallResult {
      words.withUnsafeBufferPointer { provider.invoke(number: number, words: $0) }
    }
    let sender = invoke(TarwinCall.endpointCreate, [0, 1, 0])
    ctx.userMemory[0x1200] = netAddress(0, 9800, [127, 0, 0, 1])
    _ = invoke(TarwinCall.endpointBind, [sender.first, 0x1200])
    // DSCP 46 (EF) — wire byte should be 46<<2 = 184
    ctx.userMemory[0x1100] = [46, 0, 0, 0]
    XCTAssertEqual(invoke(TarwinCall.endpointSetOption, [sender.first, 17, 0x1100, 4]).status, 0)
    ctx.userMemory[0x7000] = [1]
    ctx.userMemory[0x7200] = vector([(0x7000, 1)])
    ctx.userMemory[0x2000] = netAddress(0, 9800, [127, 0, 0, 1])
    _ = invoke(TarwinCall.endpointSendTo, [sender.first, 0x7200, 1, 0x2000, 0, 55, 702])
    ctx.worker.runPass(at: 1)
    let frames = ctx.worker.drainDriver()
    guard let frame = frames.first else { return XCTFail("no frame emitted") }
    XCTAssertEqual(frame.bytes[1], 184)  // IPv4 TOS byte: DSCP<<2
    // getOption reflects
    ctx.userMemory[0x1300] = [UInt8](repeating: 0, count: 8)
    _ = invoke(TarwinCall.endpointGetOption, [sender.first, 17, 0x1300, 4])
    XCTAssertEqual(ctx.userMemory[0x1300]?[0], 46)
    // out-of-range rejected
    ctx.userMemory[0x1100] = [64, 0, 0, 0]
    XCTAssertNotEqual(invoke(TarwinCall.endpointSetOption, [sender.first, 17, 0x1100, 4]).status, 0)
  }
}

// MARK: - Broadcast gate

final class EndpointBroadcastTests: XCTestCase {
  private func netAddress(_ family: UInt32, _ port: UInt16, _ bytes: [UInt8]) -> [UInt8] {
    var out = [UInt8](repeating: 0, count: 32)
    out[0] = UInt8(family)
    out[4] = UInt8(port & 0xff)
    out[5] = UInt8(port >> 8)
    for (i, b) in bytes.enumerated() { out[8 + i] = b }
    return out
  }

  private func vector(_ spans: [(UInt64, Int)]) -> [UInt8] {
    var out: [UInt8] = []
    for (address, length) in spans {
      for j in 0..<8 { out.append(UInt8((address >> UInt64(j * 8)) & 0xff)) }
      for j in 0..<8 { out.append(UInt8((UInt64(length) >> UInt64(j * 8)) & 0xff)) }
    }
    return out
  }

  func testBroadcastRefusedWithoutOptionAllowedWith() {
    let ctx = MockContext()
    ctx.setup()
    ctx.entitlements = (1 << 1) | (1 << 2)
    var provider = EndpointSyncCalls(ctx)
    func invoke(_ number: UInt64, _ words: [UInt64]) -> CallResult {
      words.withUnsafeBufferPointer { provider.invoke(number: number, words: $0) }
    }
    func pass(_ tick: UInt64) {
      ctx.worker.runPass(at: tick)
      for frame in ctx.worker.drainDriver() {
        _ = ctx.worker.pump.publishLoopback(frame.bytes)
      }
    }
    let sender = invoke(TarwinCall.endpointCreate, [0, 1, 0])
    ctx.userMemory[0x1200] = netAddress(0, 9900, [127, 0, 0, 1])
    _ = invoke(TarwinCall.endpointBind, [sender.first, 0x1200])
    ctx.userMemory[0x7000] = [1]
    ctx.userMemory[0x7200] = vector([(0x7000, 1)])
    ctx.userMemory[0x2000] = netAddress(0, 9900, [255, 255, 255, 255])
    // without the option: completion carries an error
    _ = invoke(TarwinCall.endpointSendTo, [sender.first, 0x7200, 1, 0x2000, 0, 55, 801])
    for tick: UInt64 in 1...5 { pass(tick) }
    guard let refused = ctx.completions.first(where: { $0.key == 801 }) else {
      return XCTFail("no completion")
    }
    XCTAssertNotEqual(refused.error, 0)
    // enable broadcast, resubmit: completes cleanly
    ctx.userMemory[0x1100] = [1, 0, 0, 0]
    XCTAssertEqual(invoke(TarwinCall.endpointSetOption, [sender.first, 9, 0x1100, 4]).status, 0)
    _ = invoke(TarwinCall.endpointSendTo, [sender.first, 0x7200, 1, 0x2000, 0, 55, 802])
    for tick: UInt64 in 6...12 { pass(tick) }
    guard let allowed = ctx.completions.first(where: { $0.key == 802 }) else {
      return XCTFail("no completion")
    }
    XCTAssertEqual(allowed.error, 0)
    // getOption reflects
    ctx.userMemory[0x1300] = [UInt8](repeating: 0, count: 8)
    _ = invoke(TarwinCall.endpointGetOption, [sender.first, 9, 0x1300, 4])
    XCTAssertEqual(ctx.userMemory[0x1300]?[0], 1)
    // multicast never gated: 224.0.0.1 with broadcast still off on a fresh endpoint
    let plain = invoke(TarwinCall.endpointCreate, [0, 1, 0])
    ctx.userMemory[0x1400] = netAddress(0, 9901, [127, 0, 0, 1])
    _ = invoke(TarwinCall.endpointBind, [plain.first, 0x1400])
    ctx.userMemory[0x2100] = netAddress(0, 9900, [224, 0, 0, 1])
    _ = invoke(TarwinCall.endpointSendTo, [plain.first, 0x7200, 1, 0x2100, 0, 55, 803])
    for tick: UInt64 in 13...20 { pass(tick) }
    guard let multicast = ctx.completions.first(where: { $0.key == 803 }) else {
      return XCTFail("no multicast completion")
    }
    XCTAssertEqual(multicast.error, 0)
  }
}

// MARK: - UDP connect (peer fixing)

final class EndpointUdpConnectTests: XCTestCase {
  private func netAddress(_ family: UInt32, _ port: UInt16, _ bytes: [UInt8]) -> [UInt8] {
    var out = [UInt8](repeating: 0, count: 32)
    out[0] = UInt8(family)
    out[4] = UInt8(port & 0xff)
    out[5] = UInt8(port >> 8)
    for (i, b) in bytes.enumerated() { out[8 + i] = b }
    return out
  }

  private func vector(_ spans: [(UInt64, Int)]) -> [UInt8] {
    var out: [UInt8] = []
    for (address, length) in spans {
      for j in 0..<8 { out.append(UInt8((address >> UInt64(j * 8)) & 0xff)) }
      for j in 0..<8 { out.append(UInt8((UInt64(length) >> UInt64(j * 8)) & 0xff)) }
    }
    return out
  }

  func testConnectFixesPeerThenPlainSendWorks() {
    let ctx = MockContext()
    ctx.setup()
    ctx.entitlements = (1 << 1) | (1 << 2)
    var provider = EndpointSyncCalls(ctx)
    func invoke(_ number: UInt64, _ words: [UInt64]) -> CallResult {
      words.withUnsafeBufferPointer { provider.invoke(number: number, words: $0) }
    }
    func pass(_ tick: UInt64) {
      ctx.worker.runPass(at: tick)
      for frame in ctx.worker.drainDriver() {
        _ = ctx.worker.pump.publishLoopback(frame.bytes)
      }
    }
    let receiver = invoke(TarwinCall.endpointCreate, [0, 1, 0])
    ctx.userMemory[0x1000] = netAddress(0, 9950, [127, 0, 0, 1])
    _ = invoke(TarwinCall.endpointBind, [receiver.first, 0x1000])
    let sender = invoke(TarwinCall.endpointCreate, [0, 1, 0])
    ctx.userMemory[0x1100] = netAddress(0, 9951, [127, 0, 0, 1])
    _ = invoke(TarwinCall.endpointBind, [sender.first, 0x1100])
    // plain send BEFORE connect: bad state — no peer fixed
    ctx.userMemory[0x7000] = [1, 2]
    ctx.userMemory[0x7200] = vector([(0x7000, 2)])
    let early = invoke(TarwinCall.endpointSend, [sender.first, 0x7200, 1, 0, 55, 900])
    XCTAssertNotEqual(early.status, 0)
    // connect fixes the peer; completion posts asynchronously
    ctx.userMemory[0x2000] = netAddress(0, 9950, [127, 0, 0, 1])
    XCTAssertEqual(invoke(TarwinCall.endpointConnect, [sender.first, 0x2000, 55, 901]).status, 0)
    for tick: UInt64 in 1...5 { pass(tick) }
    guard let connectCompletion = ctx.completions.first(where: { $0.key == 901 }) else {
      return XCTFail("no connect completion")
    }
    XCTAssertEqual(connectCompletion.error, 0)
    // A fault in the second span of a corked send copies a prefix into
    // uncommitted cork storage but must not commit it. The valid datagram
    // below therefore starts at the cork base rather than concatenating
    // bytes from this failed message.
    ctx.userMemory[0x7000] = [88, 89]
    ctx.userMemory[0x7300] = vector([(0x7000, 2), (0x7f00, 4)])
    XCTAssertEqual(invoke(TarwinCall.endpointSend, [sender.first, 0x7300, 2, 2, 55, 904]).status, 0)
    for tick: UInt64 in 6...8 { pass(tick) }
    guard let faultCompletion = ctx.completions.first(where: { $0.key == 904 }) else {
      return XCTFail("no faulted send completion")
    }
    XCTAssertNotEqual(faultCompletion.error, 0)
    ctx.packetCopyIns = 0
    // plain endpointSend now flows to the fixed peer
    let payload = Array("udp connected".utf8)
    ctx.userMemory[0x7000] = Array(payload.prefix(5))
    ctx.userMemory[0x7100] = Array(payload.dropFirst(5))
    ctx.userMemory[0x7200] = vector([(0x7000, 5), (0x7050, 0), (0x7100, payload.count - 5)])
    XCTAssertEqual(invoke(TarwinCall.endpointSend, [sender.first, 0x7200, 3, 0, 55, 902]).status, 0)
    // receive on the other end
    ctx.userMemory[0x5000] = [UInt8](repeating: 0, count: 64)
    ctx.userMemory[0x5100] = [UInt8](repeating: 0, count: 32)
    ctx.userMemory[0x6000] = vector([(0x5000, 48)])
    _ = invoke(TarwinCall.endpointReceiveFrom, [receiver.first, 0x6000, 1, 0x5100, 0, 55, 903])
    for tick: UInt64 in 9...30 { pass(tick) }
    guard let sendCompletion = ctx.completions.first(where: { $0.key == 902 }) else {
      return XCTFail("no send completion")
    }
    XCTAssertEqual(sendCompletion.error, 0)
    guard let receiveCompletion = ctx.completions.first(where: { $0.key == 903 }) else {
      return XCTFail("no receive completion")
    }
    XCTAssertEqual(receiveCompletion.result0, UInt64(payload.count))
    XCTAssertEqual(Array(ctx.userMemory[0x5000]!.prefix(payload.count)), payload)
    // The connected datagram copied each nonempty span straight through
    // the packet-writer primitive, skipping the empty vector entry rather
    // than materializing one contiguous payload array first.
    XCTAssertEqual(ctx.packetCopyIns, 2)
  }
}

// MARK: - close cancellation (§2.4)

final class EndpointCloseCancellationTests: XCTestCase {
  private func netAddress(_ family: UInt32, _ port: UInt16, _ bytes: [UInt8]) -> [UInt8] {
    var out = [UInt8](repeating: 0, count: 32)
    out[0] = UInt8(family)
    out[4] = UInt8(port & 0xff)
    out[5] = UInt8(port >> 8)
    for (i, b) in bytes.enumerated() { out[8 + i] = b }
    return out
  }

  func testDestroyCancelsInflightReceive() {
    let ctx = MockContext()
    ctx.setup()
    ctx.entitlements = (1 << 1) | (1 << 2)
    var provider = EndpointSyncCalls(ctx)
    func invoke(_ number: UInt64, _ words: [UInt64]) -> CallResult {
      words.withUnsafeBufferPointer { provider.invoke(number: number, words: $0) }
    }
    func pass(_ tick: UInt64) {
      ctx.worker.runPass(at: tick)
      for frame in ctx.worker.drainDriver() {
        _ = ctx.worker.pump.publishLoopback(frame.bytes)
      }
    }
    // establish a pair, post a receive that never satisfies, destroy the endpoint
    let listener = invoke(TarwinCall.endpointCreate, [0, 0, 0])
    ctx.userMemory[0x1000] = netAddress(0, 80, [127, 0, 0, 1])
    _ = invoke(TarwinCall.endpointBind, [listener.first, 0x1000])
    _ = invoke(TarwinCall.endpointListen, [listener.first, 8])
    ctx.userMemory[0x3000] = [UInt8](repeating: 0, count: 32)
    _ = invoke(TarwinCall.endpointAccept, [listener.first, 0x3000, 55, 77])
    let client = invoke(TarwinCall.endpointCreate, [0, 0, 0])
    ctx.userMemory[0x2000] = netAddress(0, 80, [127, 0, 0, 1])
    _ = invoke(TarwinCall.endpointConnect, [client.first, 0x2000, 55, 98])
    for tick: UInt64 in 1...15 { pass(tick) }
    ctx.completions.removeAll()
    // receive on the client that never satisfies (nobody sends)
    var vector: [UInt8] = []
    for j in 0..<8 { vector.append(UInt8((UInt64(0x5000) >> UInt64(j * 8)) & 0xff)) }
    for j in 0..<8 { vector.append(UInt8((UInt64(16) >> UInt64(j * 8)) & 0xff)) }
    ctx.userMemory[0x6000] = vector
    ctx.userMemory[0x5000] = [UInt8](repeating: 0, count: 32)
    _ = invoke(TarwinCall.endpointReceive, [client.first, 0x6000, 1, 0, 55, 777])
    pass(20)
    XCTAssertTrue(ctx.completions.isEmpty)  // still waiting
    // close the endpoint object: §2.4 — in-flight completes Cancelled
    let clientKoid = ctx.koidByHandle[client.first]!
    ctx.worker.destroyEndpoint(koid: clientKoid)
    guard let completion = ctx.completions.first(where: { $0.key == 777 }) else {
      return XCTFail("no cancellation completion")
    }
    // Cancelled = 26, subsystem 6
    XCTAssertEqual(completion.error, 26 | (6 << 32))
    // the operation is gone: further passes post nothing more
    ctx.completions.removeAll()
    for tick: UInt64 in 21...30 { pass(tick) }
    XCTAssertTrue(ctx.completions.isEmpty)
  }
}

// MARK: - bind conflict detection (AddressInUse)

final class EndpointBindConflictTests: XCTestCase {
  private func netAddress(_ family: UInt32, _ port: UInt16, _ bytes: [UInt8]) -> [UInt8] {
    var out = [UInt8](repeating: 0, count: 32)
    out[0] = UInt8(family)
    out[4] = UInt8(port & 0xff)
    out[5] = UInt8(port >> 8)
    for (i, b) in bytes.enumerated() { out[8 + i] = b }
    return out
  }

  func testConflictingBindRefused() {
    let ctx = MockContext()
    ctx.setup()
    ctx.entitlements = (1 << 1) | (1 << 2)
    var provider = EndpointSyncCalls(ctx)
    func invoke(_ number: UInt64, _ words: [UInt64]) -> CallResult {
      words.withUnsafeBufferPointer { provider.invoke(number: number, words: $0) }
    }
    let first = invoke(TarwinCall.endpointCreate, [0, 1, 0])
    ctx.userMemory[0x1000] = netAddress(0, 9990, [127, 0, 0, 1])
    XCTAssertEqual(invoke(TarwinCall.endpointBind, [first.first, 0x1000]).status, 0)
    // second endpoint same port: AddressInUse = 63 subsystem 6
    let second = invoke(TarwinCall.endpointCreate, [0, 1, 0])
    let conflict = invoke(TarwinCall.endpointBind, [second.first, 0x1000])
    XCTAssertEqual(conflict.status, 63 | (6 << 32))
    // different port fine
    ctx.userMemory[0x1100] = netAddress(0, 9991, [127, 0, 0, 1])
    XCTAssertEqual(invoke(TarwinCall.endpointBind, [second.first, 0x1100]).status, 0)
  }

  func testReuseAddressPermitsSharingWhenBothSet() {
    let ctx = MockContext()
    ctx.setup()
    ctx.entitlements = (1 << 1) | (1 << 2)
    var provider = EndpointSyncCalls(ctx)
    func invoke(_ number: UInt64, _ words: [UInt64]) -> CallResult {
      words.withUnsafeBufferPointer { provider.invoke(number: number, words: $0) }
    }
    // both endpoints created with ReuseAddress (options bit0)
    let first = invoke(TarwinCall.endpointCreate, [0, 1, 1])
    ctx.userMemory[0x1000] = netAddress(0, 9992, [127, 0, 0, 1])
    XCTAssertEqual(invoke(TarwinCall.endpointBind, [first.first, 0x1000]).status, 0)
    let second = invoke(TarwinCall.endpointCreate, [0, 1, 1])
    XCTAssertEqual(invoke(TarwinCall.endpointBind, [second.first, 0x1000]).status, 0)
    // but sharer against non-reuse holder still conflicts
    let third = invoke(TarwinCall.endpointCreate, [0, 1, 0])
    ctx.userMemory[0x1100] = netAddress(0, 9993, [127, 0, 0, 1])
    XCTAssertEqual(invoke(TarwinCall.endpointBind, [third.first, 0x1100]).status, 0)
    let fourth = invoke(TarwinCall.endpointCreate, [0, 1, 1])
    XCTAssertEqual(invoke(TarwinCall.endpointBind, [fourth.first, 0x1100]).status, 63 | (6 << 32))
  }

  func testDestroyReleasesPort() {
    let ctx = MockContext()
    ctx.setup()
    ctx.entitlements = (1 << 1) | (1 << 2)
    var provider = EndpointSyncCalls(ctx)
    func invoke(_ number: UInt64, _ words: [UInt64]) -> CallResult {
      words.withUnsafeBufferPointer { provider.invoke(number: number, words: $0) }
    }
    let first = invoke(TarwinCall.endpointCreate, [0, 1, 0])
    ctx.userMemory[0x1000] = netAddress(0, 9994, [127, 0, 0, 1])
    XCTAssertEqual(invoke(TarwinCall.endpointBind, [first.first, 0x1000]).status, 0)
    ctx.worker.destroyEndpoint(koid: ctx.koidByHandle[first.first]!)
    let second = invoke(TarwinCall.endpointCreate, [0, 1, 0])
    XCTAssertEqual(invoke(TarwinCall.endpointBind, [second.first, 0x1000]).status, 0)
  }
}

// MARK: - listener conflict

final class EndpointListenerConflictTests: XCTestCase {
  private func netAddress(_ family: UInt32, _ port: UInt16, _ bytes: [UInt8]) -> [UInt8] {
    var out = [UInt8](repeating: 0, count: 32)
    out[0] = UInt8(family)
    out[4] = UInt8(port & 0xff)
    out[5] = UInt8(port >> 8)
    for (i, b) in bytes.enumerated() { out[8 + i] = b }
    return out
  }

  func testTwoListenersSameTupleConflict() {
    let ctx = MockContext()
    ctx.setup()
    ctx.entitlements = (1 << 1) | (1 << 2)
    var provider = EndpointSyncCalls(ctx)
    func invoke(_ number: UInt64, _ words: [UInt64]) -> CallResult {
      words.withUnsafeBufferPointer { provider.invoke(number: number, words: $0) }
    }
    ctx.userMemory[0x1000] = netAddress(0, 81, [127, 0, 0, 1])
    let first = invoke(TarwinCall.endpointCreate, [0, 0, 0])
    _ = invoke(TarwinCall.endpointBind, [first.first, 0x1000])
    XCTAssertEqual(invoke(TarwinCall.endpointListen, [first.first, 8]).status, 0)
    // second listener on the same tuple: bind itself conflicts first
    let second = invoke(TarwinCall.endpointCreate, [0, 0, 0])
    XCTAssertEqual(invoke(TarwinCall.endpointBind, [second.first, 0x1000]).status, 63 | (6 << 32))
  }
}

// MARK: - connect completion error mapping (§15.3)

final class EndpointConnectErrorTests: XCTestCase {
  private func netAddress(_ family: UInt32, _ port: UInt16, _ bytes: [UInt8]) -> [UInt8] {
    var out = [UInt8](repeating: 0, count: 32)
    out[0] = UInt8(family)
    out[4] = UInt8(port & 0xff)
    out[5] = UInt8(port >> 8)
    for (i, b) in bytes.enumerated() { out[8 + i] = b }
    return out
  }
  private func invoke(_ provider: inout EndpointSyncCalls<MockContext>, _ number: UInt64, _ words: [UInt64]) -> CallResult {
    words.withUnsafeBufferPointer { provider.invoke(number: number, words: $0) }
  }

  private func route(_ worker: NetWorker) {
    for egress in worker.drainDriver() {
      _ = worker.pump.publishLoopback(egress.bytes)
    }
  }

  private func connectToDeadPort(_ ctx: MockContext, _ provider: inout EndpointSyncCalls<MockContext>) -> UInt64 {
    let client = invoke(&provider, TarwinCall.endpointCreate, [0, 0, 0])
    ctx.userMemory[0x2000] = netAddress(0, 99, [127, 0, 0, 1])
    _ = invoke(&provider, TarwinCall.endpointConnect, [client.first, 0x2000, 55, 98])
    return client.first
  }

  func testConnectRefusedCompletesConnectionRefused() {
    let ctx = MockContext()
    ctx.setup()
    ctx.entitlements = (1 << 1) | (1 << 2)
    var provider = EndpointSyncCalls(ctx)
    _ = connectToDeadPort(ctx, &provider)
    for tick: UInt64 in 1...15 {
      ctx.worker.runPass(at: tick)
      route(ctx.worker)
    }
    XCTAssertEqual(ctx.completions.count, 1)
    // 60 = ConnectionRefused, subsystem 6 — the peer's RST, not a reset.
    XCTAssertEqual(ctx.completions.first?.error, 60 | (6 << 32))
  }

  func testConnectUnreachableCompletesUnreachable() {
    let ctx = MockContext()
    ctx.setup()
    ctx.entitlements = (1 << 1) | (1 << 2)
    var provider = EndpointSyncCalls(ctx)
    _ = connectToDeadPort(ctx, &provider)
    // one pass emits the SYN; before any RST can return, an ICMP hard
    // error quoting it arrives — the RFC 1122 hard-error case in SYN-SENT.
    ctx.worker.runPass(at: 1)
    let synSequence = ctx.worker.drainDriver().first.flatMap { tcpSegment($0.bytes)?.sequence }
    guard let synSequence, let koid = ctx.lastChildKoid,
      let connection = ctx.worker.streamConnection(of: koid)
    else { XCTFail("no connection"); return }
    let localPort = UInt16(0xc000 + (koid % 0x3fff))
    let error = IcmpError(
      family: .v4, kind: .hostUnreachable, originalFamily: .v4, originalProtocol: 6,
      originalSource: [127, 0, 0, 1], originalDestination: [127, 0, 0, 1],
      sourcePort: localPort, destinationPort: 99, tcpSequence: synSequence)
    XCTAssertEqual(ctx.worker.pump.inputIcmpError(error, at: 2), .aborted)
    for tick: UInt64 in 2...15 {
      ctx.worker.runPass(at: tick)
      route(ctx.worker)
    }
    XCTAssertEqual(ctx.completions.count, 1)
    // 62 = Unreachable, subsystem 6.
    XCTAssertEqual(ctx.completions.first?.error, 62 | (6 << 32))
    _ = connection
  }
}

// MARK: - UDP ICMP error propagation

final class EndpointDatagramErrorTests: XCTestCase {
  private func netAddress(_ family: UInt32, _ port: UInt16, _ bytes: [UInt8]) -> [UInt8] {
    var out = [UInt8](repeating: 0, count: 32)
    out[0] = UInt8(family)
    out[4] = UInt8(port & 0xff)
    out[5] = UInt8(port >> 8)
    for (i, b) in bytes.enumerated() { out[8 + i] = b }
    return out
  }

  private func vector(_ spans: [(UInt64, Int)]) -> [UInt8] {
    var out: [UInt8] = []
    for (address, length) in spans {
      for j in 0..<8 { out.append(UInt8((address >> UInt64(j * 8)) & 0xff)) }
      for j in 0..<8 { out.append(UInt8((UInt64(length) >> UInt64(j * 8)) & 0xff)) }
    }
    return out
  }

  func testDeadPortDatagramSurfacesUnreachableAtNextOperation() {
    let ctx = MockContext()
    ctx.setup()
    ctx.entitlements = (1 << 1) | (1 << 2)
    var provider = EndpointSyncCalls(ctx)
    func invoke(_ number: UInt64, _ words: [UInt64]) -> CallResult {
      words.withUnsafeBufferPointer { provider.invoke(number: number, words: $0) }
    }
    func pass(_ tick: UInt64) {
      ctx.worker.runPass(at: tick)
      for frame in ctx.worker.drainDriver() {
        _ = ctx.worker.pump.publishLoopback(frame.bytes)
      }
    }
    // sender bound to :9200; nothing listens on :9299
    let sender = invoke(TarwinCall.endpointCreate, [0, 1, 0])
    ctx.userMemory[0x1100] = netAddress(0, 9200, [127, 0, 0, 1])
    XCTAssertEqual(invoke(TarwinCall.endpointBind, [sender.first, 0x1100]).status, 0)
    let payload = Array("probe".utf8)
    ctx.userMemory[0x7000] = payload
    ctx.userMemory[0x7200] = vector([(0x7000, payload.count)])
    ctx.userMemory[0x2000] = netAddress(0, 9299, [127, 0, 0, 1])
    _ = invoke(TarwinCall.endpointSendTo, [sender.first, 0x7200, 1, 0x2000, 0, 55, 901])
    // the send completes fine — the error is asynchronous; the looped
    // datagram hits no mailbox and the stack answers port-unreachable,
    // which loopback returns into error demux.
    for tick: UInt64 in 1...20 { pass(tick) }
    guard ctx.completions.first(where: { $0.key == 901 }) != nil else {
      return XCTFail("no send completion")
    }
    XCTAssertEqual(ctx.completions.first(where: { $0.key == 901 })?.error, 0)
    // the next operation consumes the recorded error once
    ctx.userMemory[0x5000] = [UInt8](repeating: 0, count: 64)
    ctx.userMemory[0x5100] = [UInt8](repeating: 0, count: 32)
    ctx.userMemory[0x6000] = vector([(0x5000, 48)])
    _ = invoke(TarwinCall.endpointReceiveFrom, [sender.first, 0x6000, 1, 0x5100, 0, 55, 902])
    for tick: UInt64 in 21...30 { pass(tick) }
    guard let errored = ctx.completions.first(where: { $0.key == 902 }) else {
      return XCTFail("no receive completion")
    }
    XCTAssertEqual(errored.error, 62 | (6 << 32))
    // consumed once: a following operation does not see it again — this
    // receive simply pends (no completion within the driven passes).
    ctx.completions.removeAll()
    _ = invoke(TarwinCall.endpointReceiveFrom, [sender.first, 0x6000, 1, 0x5100, 0, 55, 903])
    for tick: UInt64 in 31...40 { pass(tick) }
    XCTAssertTrue(ctx.completions.isEmpty)
  }

  func testReceiveErrorQueueControlsTransientUnreachable() {
    let ctx = MockContext()
    ctx.setup()
    ctx.entitlements = (1 << 1) | (1 << 2)
    var provider = EndpointSyncCalls(ctx)
    func invoke(_ number: UInt64, _ words: [UInt64]) -> CallResult {
      words.withUnsafeBufferPointer { provider.invoke(number: number, words: $0) }
    }
    func pass(_ tick: UInt64) {
      ctx.worker.runPass(at: tick)
      for frame in ctx.worker.drainDriver() {
        _ = ctx.worker.pump.publishLoopback(frame.bytes)
      }
    }
    func unreachable(_ kind: IcmpErrorKind, at port: UInt16) -> IcmpError {
      IcmpError(
        family: .v4, kind: kind, originalFamily: .v4, originalProtocol: 17,
        originalSource: [127, 0, 0, 1], originalDestination: [127, 0, 0, 1],
        sourcePort: port, destinationPort: 9298)
    }
    func hostUnreachable(at port: UInt16) -> IcmpError { unreachable(.hostUnreachable, at: port) }
    let sender = invoke(TarwinCall.endpointCreate, [0, 1, 0])
    ctx.userMemory[0x1100] = netAddress(0, 9201, [127, 0, 0, 1])
    XCTAssertEqual(invoke(TarwinCall.endpointBind, [sender.first, 0x1100]).status, 0)
    ctx.userMemory[0x5000] = [UInt8](repeating: 0, count: 64)
    ctx.userMemory[0x5100] = [UInt8](repeating: 0, count: 32)
    ctx.userMemory[0x6000] = vector([(0x5000, 48)])
    _ = invoke(TarwinCall.endpointReceiveFrom, [sender.first, 0x6000, 1, 0x5100, 0, 55, 951])
    XCTAssertEqual(ctx.worker.pump.inputIcmpError(hostUnreachable(at: 9201), at: 1), .udpFiltered)
    XCTAssertEqual(
      ctx.worker.pump.inputIcmpError(unreachable(.timeExceeded, at: 9201), at: 1),
      .udpFiltered)
    for tick: UInt64 in 2...5 { pass(tick) }
    XCTAssertNil(ctx.completions.first(where: { $0.key == 951 }))

    ctx.userMemory[0x1200] = [1, 0, 0, 0]
    XCTAssertEqual(invoke(TarwinCall.endpointSetOption, [sender.first, 19, 0x1200, 4]).status, 0)
    ctx.userMemory[0x1300] = [UInt8](repeating: 0, count: 4)
    let got = invoke(TarwinCall.endpointGetOption, [sender.first, 19, 0x1300, 4])
    XCTAssertEqual(got.status, 0)
    XCTAssertEqual(got.first, 4)
    XCTAssertEqual(ctx.userMemory[0x1300], [1, 0, 0, 0])

    XCTAssertEqual(ctx.worker.pump.inputIcmpError(hostUnreachable(at: 9201), at: 6), .udpNotified)
    XCTAssertEqual(
      ctx.worker.pump.inputIcmpError(unreachable(.timeExceeded, at: 9201), at: 6),
      .udpNotified)
    for tick: UInt64 in 7...10 { pass(tick) }
    guard let errored = ctx.completions.first(where: { $0.key == 951 }) else {
      return XCTFail("no queued unreachable completion")
    }
    XCTAssertEqual(errored.error, 62 | (6 << 32))

    XCTAssertEqual(ctx.worker.pump.inputIcmpError(hostUnreachable(at: 9201), at: 11), .udpNotified)
    ctx.userMemory[0x1200] = [0, 0, 0, 0]
    XCTAssertEqual(invoke(TarwinCall.endpointSetOption, [sender.first, 19, 0x1200, 4]).status, 0)
    ctx.completions.removeAll()
    _ = invoke(TarwinCall.endpointReceiveFrom, [sender.first, 0x6000, 1, 0x5100, 0, 55, 952])
    for tick: UInt64 in 12...16 { pass(tick) }
    XCTAssertTrue(ctx.completions.isEmpty)

    XCTAssertEqual(
      ctx.worker.pump.inputIcmpError(unreachable(.portUnreachable, at: 9201), at: 17),
      .udpNotified)
    XCTAssertEqual(invoke(TarwinCall.endpointSetOption, [sender.first, 19, 0x1200, 4]).status, 0)
    for tick: UInt64 in 18...21 { pass(tick) }
    guard let fatal = ctx.completions.first(where: { $0.key == 952 }) else {
      return XCTFail("disable purged a fatal unreachable")
    }
    XCTAssertEqual(fatal.error, 62 | (6 << 32))

    XCTAssertEqual(
      ctx.worker.pump.inputIcmpError(unreachable(.other(6), at: 9201), at: 22),
      .udpNotified)
    XCTAssertEqual(
      ctx.worker.pump.inputIcmpError(unreachable(.other(5), at: 9201), at: 23),
      .udpFiltered)
  }
}

// MARK: - UDP-connected endpoint info

final class EndpointDatagramInfoTests: XCTestCase {
  private func netAddress(_ family: UInt32, _ port: UInt16, _ bytes: [UInt8]) -> [UInt8] {
    var out = [UInt8](repeating: 0, count: 32)
    out[0] = UInt8(family)
    out[4] = UInt8(port & 0xff)
    out[5] = UInt8(port >> 8)
    for (i, b) in bytes.enumerated() { out[8 + i] = b }
    return out
  }

  func testConnectedDatagramExposesPeerAndConnectedState() {
    let ctx = MockContext()
    ctx.setup()
    ctx.entitlements = (1 << 1) | (1 << 2)
    var provider = EndpointSyncCalls(ctx)
    func invoke(_ number: UInt64, _ words: [UInt64]) -> CallResult {
      words.withUnsafeBufferPointer { provider.invoke(number: number, words: $0) }
    }
    let endpoint = invoke(TarwinCall.endpointCreate, [0, 1, 0])
    ctx.userMemory[0x1100] = netAddress(0, 9300, [127, 0, 0, 1])
    XCTAssertEqual(invoke(TarwinCall.endpointBind, [endpoint.first, 0x1100]).status, 0)
    // before connect: bound state, no peer
    guard let before = ctx.worker.endpointInfo(ctx.lastChildKoid!) else {
      return XCTFail("no info")
    }
    XCTAssertEqual(before[8], 1)
    XCTAssertTrue(before[48..<80].allSatisfy { $0 == 0 })
    ctx.userMemory[0x2000] = netAddress(0, 9301, [127, 0, 0, 1])
    _ = invoke(TarwinCall.endpointConnect, [endpoint.first, 0x2000, 55, 77])
    ctx.worker.runPass(at: 1)
    guard let after = ctx.worker.endpointInfo(ctx.lastChildKoid!) else {
      return XCTFail("no info")
    }
    XCTAssertEqual(after[8], 4)  // Connected
    XCTAssertEqual(Int(after[52]) | Int(after[53]) << 8, 9301)
    XCTAssertEqual(Array(after[56..<60]), [127, 0, 0, 1])
  }
}

// MARK: - multicast loop enforcement

final class EndpointMulticastLoopTests: XCTestCase {
  private func netAddress(_ family: UInt32, _ port: UInt16, _ bytes: [UInt8]) -> [UInt8] {
    var out = [UInt8](repeating: 0, count: 32)
    out[0] = UInt8(family)
    out[4] = UInt8(port & 0xff)
    out[5] = UInt8(port >> 8)
    for (i, b) in bytes.enumerated() { out[8 + i] = b }
    return out
  }

  private func vector(_ spans: [(UInt64, Int)]) -> [UInt8] {
    var out: [UInt8] = []
    for (address, length) in spans {
      for j in 0..<8 { out.append(UInt8((address >> UInt64(j * 8)) & 0xff)) }
      for j in 0..<8 { out.append(UInt8((UInt64(length) >> UInt64(j * 8)) & 0xff)) }
    }
    return out
  }

  private func u32le(_ value: UInt32) -> [UInt8] {
    [UInt8(value & 0xff), UInt8((value >> 8) & 0xff), UInt8((value >> 16) & 0xff), UInt8((value >> 24) & 0xff)]
  }

  private func setup(
    _ ctx: MockContext, _ provider: inout EndpointSyncCalls<MockContext>, loop: Bool
  ) -> UInt64 {
    func invoke(_ number: UInt64, _ words: [UInt64]) -> CallResult {
      words.withUnsafeBufferPointer { provider.invoke(number: number, words: $0) }
    }
    let endpoint = invoke(TarwinCall.endpointCreate, [0, 1, 0])
    ctx.userMemory[0x1100] = netAddress(0, 9400, [])
    XCTAssertEqual(invoke(TarwinCall.endpointBind, [endpoint.first, 0x1100]).status, 0)
    // join 239.5.5.5 — address-shaped: NetAddress + interface u32
    ctx.userMemory[0x2000] = netAddress(0, 0, [239, 5, 5, 5]) + u32le(1)
    XCTAssertEqual(invoke(TarwinCall.endpointSetOption, [endpoint.first, 10, 0x2000, 36]).status, 0)
    if !loop {
      ctx.userMemory[0x2100] = u32le(0)
      XCTAssertEqual(invoke(TarwinCall.endpointSetOption, [endpoint.first, 13, 0x2100, 4]).status, 0)
    }
    return endpoint.first
  }

  private func sendToGroup(
    _ ctx: MockContext, _ provider: inout EndpointSyncCalls<MockContext>, _ endpoint: UInt64
  ) {
    func invoke(_ number: UInt64, _ words: [UInt64]) -> CallResult {
      words.withUnsafeBufferPointer { provider.invoke(number: number, words: $0) }
    }
    let payload = Array("mc loop".utf8)
    ctx.userMemory[0x7000] = payload
    ctx.userMemory[0x7200] = vector([(0x7000, payload.count)])
    ctx.userMemory[0x3000] = netAddress(0, 9400, [239, 5, 5, 5])
    _ = invoke(TarwinCall.endpointSendTo, [endpoint, 0x7200, 1, 0x3000, 0, 55, 950])
  }

  private func drive(_ ctx: MockContext, _ ticks: ClosedRange<UInt64>) {
    for tick in ticks {
      ctx.worker.runPass(at: tick)
      for frame in ctx.worker.drainDriver() {
        _ = ctx.worker.pump.publishLoopback(frame.bytes)
      }
    }
  }

  func testLoopEnabledReceivesOwnMulticastCopy() {
    let ctx = MockContext()
    ctx.setup()
    ctx.worker.updateInterfaceAddresses([
      InterfaceAddress(family: .v4, bytes: [192, 0, 2, 10], prefixLength: 24)!
    ])
    ctx.entitlements = (1 << 1) | (1 << 2)
    var provider = EndpointSyncCalls(ctx)
    func invoke(_ number: UInt64, _ words: [UInt64]) -> CallResult {
      words.withUnsafeBufferPointer { provider.invoke(number: number, words: $0) }
    }
    let endpoint = setup(ctx, &provider, loop: true)
    ctx.userMemory[0x5000] = [UInt8](repeating: 0, count: 64)
    ctx.userMemory[0x5100] = [UInt8](repeating: 0, count: 32)
    ctx.userMemory[0x6000] = vector([(0x5000, 48)])
    _ = invoke(TarwinCall.endpointReceiveFrom, [endpoint, 0x6000, 1, 0x5100, 0, 55, 951])
    sendToGroup(ctx, &provider, endpoint)
    drive(ctx, 1...20)
    guard let completion = ctx.completions.first(where: { $0.key == 951 }) else {
      return XCTFail("looped multicast copy never arrived")
    }
    XCTAssertEqual(completion.error, 0)
    XCTAssertEqual(Array(ctx.userMemory[0x5000]!.prefix(7)), Array("mc loop".utf8))
  }

  func testLoopDisabledSuppressesOwnMulticastCopy() {
    let ctx = MockContext()
    ctx.setup()
    ctx.worker.updateInterfaceAddresses([
      InterfaceAddress(family: .v4, bytes: [192, 0, 2, 10], prefixLength: 24)!
    ])
    ctx.entitlements = (1 << 1) | (1 << 2)
    var provider = EndpointSyncCalls(ctx)
    func invoke(_ number: UInt64, _ words: [UInt64]) -> CallResult {
      words.withUnsafeBufferPointer { provider.invoke(number: number, words: $0) }
    }
    let endpoint = setup(ctx, &provider, loop: false)
    ctx.userMemory[0x5000] = [UInt8](repeating: 0, count: 64)
    ctx.userMemory[0x5100] = [UInt8](repeating: 0, count: 32)
    ctx.userMemory[0x6000] = vector([(0x5000, 48)])
    _ = invoke(TarwinCall.endpointReceiveFrom, [endpoint, 0x6000, 1, 0x5100, 0, 55, 951])
    sendToGroup(ctx, &provider, endpoint)
    drive(ctx, 1...20)
    // the receive must NOT complete — the only traffic is the endpoint's
    // own looped copy, which loop=0 suppresses.
    XCTAssertNil(ctx.completions.first(where: { $0.key == 951 }))
  }
}

// MARK: - multicast replication

final class EndpointMulticastReplicationTests: XCTestCase {
  private func netAddress(_ family: UInt32, _ port: UInt16, _ bytes: [UInt8]) -> [UInt8] {
    var out = [UInt8](repeating: 0, count: 32)
    out[0] = UInt8(family)
    out[4] = UInt8(port & 0xff)
    out[5] = UInt8(port >> 8)
    for (i, b) in bytes.enumerated() { out[8 + i] = b }
    return out
  }

  private func vector(_ spans: [(UInt64, Int)]) -> [UInt8] {
    var out: [UInt8] = []
    for (address, length) in spans {
      for j in 0..<8 { out.append(UInt8((address >> UInt64(j * 8)) & 0xff)) }
      for j in 0..<8 { out.append(UInt8((UInt64(length) >> UInt64(j * 8)) & 0xff)) }
    }
    return out
  }

  private func u32le(_ value: UInt32) -> [UInt8] {
    [UInt8(value & 0xff), UInt8((value >> 8) & 0xff), UInt8((value >> 16) & 0xff), UInt8((value >> 24) & 0xff)]
  }

  func testGroupDatagramReplicatesToEveryJoinedEndpoint() {
    let ctx = MockContext()
    ctx.setup()
    ctx.worker.updateInterfaceAddresses([
      InterfaceAddress(family: .v4, bytes: [192, 0, 2, 10], prefixLength: 24)!
    ])
    ctx.entitlements = (1 << 1) | (1 << 2)
    var provider = EndpointSyncCalls(ctx)
    func invoke(_ number: UInt64, _ words: [UInt64]) -> CallResult {
      words.withUnsafeBufferPointer { provider.invoke(number: number, words: $0) }
    }
    // two listeners sharing :9500 through ReuseAddress (create bit0),
    // both joined to 239.7.7.7
    var endpoints: [UInt64] = []
    for i: UInt64 in 0..<2 {
      let endpoint = invoke(TarwinCall.endpointCreate, [0, 1, 1])
      ctx.userMemory[0x1100 + i * 0x100] = netAddress(0, 9500, [])
      XCTAssertEqual(invoke(TarwinCall.endpointBind, [endpoint.first, 0x1100 + i * 0x100]).status, 0)
      ctx.userMemory[0x2000 + i * 0x100] = netAddress(0, 0, [239, 7, 7, 7]) + u32le(1)
      XCTAssertEqual(invoke(TarwinCall.endpointSetOption, [endpoint.first, 10, 0x2000 + i * 0x100, 36]).status, 0)
      endpoints.append(endpoint.first)
    }
    // both post receives
    for (i, endpoint) in endpoints.enumerated() {
      ctx.userMemory[0x5000 + UInt64(i) * 0x1000] = [UInt8](repeating: 0, count: 64)
      ctx.userMemory[0x5100 + UInt64(i) * 0x1000] = [UInt8](repeating: 0, count: 32)
      ctx.userMemory[0x6000 + UInt64(i) * 0x1000] = vector([(0x5000 + UInt64(i) * 0x1000, 48)])
      _ = invoke(TarwinCall.endpointReceiveFrom, [endpoint, 0x6000 + UInt64(i) * 0x1000, 1, 0x5100 + UInt64(i) * 0x1000, 0, 55, 960 + UInt64(i)])
    }
    // sender on its own port transmits to the group
    let sender = invoke(TarwinCall.endpointCreate, [0, 1, 0])
    ctx.userMemory[0x1300] = netAddress(0, 9501, [])
    _ = invoke(TarwinCall.endpointBind, [sender.first, 0x1300])
    let payload = Array("replicate me".utf8)
    ctx.userMemory[0x7000] = payload
    ctx.userMemory[0x7200] = vector([(0x7000, payload.count)])
    ctx.userMemory[0x3000] = netAddress(0, 9500, [239, 7, 7, 7])
    _ = invoke(TarwinCall.endpointSendTo, [sender.first, 0x7200, 1, 0x3000, 0, 55, 969])
    for tick: UInt64 in 1...20 {
      ctx.worker.runPass(at: tick)
      for frame in ctx.worker.drainDriver() {
        _ = ctx.worker.pump.publishLoopback(frame.bytes)
      }
    }
    // BOTH receives complete with the payload — replication, not
    // first-match-wins.
    for i: UInt64 in 0..<2 {
      guard let completion = ctx.completions.first(where: { $0.key == 960 + i }) else {
        return XCTFail("endpoint \(i) never received the group copy")
      }
      XCTAssertEqual(completion.error, 0)
      XCTAssertEqual(
        Array(ctx.userMemory[0x5000 + i * 0x1000]!.prefix(payload.count)), payload)
    }
  }
}

// MARK: - Port.cancel integration surface

final class EndpointCancelTests: XCTestCase {
  func testCancelOperationsCompletesCancelled() {
    let ctx = MockContext()
    ctx.setup()
    ctx.entitlements = (1 << 1) | (1 << 2)
    var provider = EndpointSyncCalls(ctx)
    func invoke(_ number: UInt64, _ words: [UInt64]) -> CallResult {
      words.withUnsafeBufferPointer { provider.invoke(number: number, words: $0) }
    }
    let pair = { () -> (UInt64, UInt64) in
      let listener = invoke(TarwinCall.endpointCreate, [0, 0, 0])
      var na = [UInt8](repeating: 0, count: 32)
      na[4] = 80
      na[8] = 127; na[11] = 1
      ctx.userMemory[0x1000] = na
      _ = invoke(TarwinCall.endpointBind, [listener.first, 0x1000])
      _ = invoke(TarwinCall.endpointListen, [listener.first, 8])
      ctx.userMemory[0x3000] = [UInt8](repeating: 0, count: 32)
      _ = invoke(TarwinCall.endpointAccept, [listener.first, 0x3000, 55, 77])
      let client = invoke(TarwinCall.endpointCreate, [0, 0, 0])
      ctx.userMemory[0x2000] = na
      _ = invoke(TarwinCall.endpointConnect, [client.first, 0x2000, 55, 98])
      for tick: UInt64 in 1...15 {
        ctx.worker.runPass(at: tick)
        for frame in ctx.worker.drainDriver() { _ = ctx.worker.pump.publishLoopback(frame.bytes) }
      }
      return (client.first, ctx.lastChildHandle)
    }()
    ctx.completions.removeAll()
    // server posts a receive that will never be satisfied
    ctx.userMemory[0x5000] = [UInt8](repeating: 0, count: 64)
    var vector: [UInt8] = []
    for j in 0..<8 { vector.append(UInt8((UInt64(0x5000) >> UInt64(j * 8)) & 0xff)) }
    for j in 0..<8 { vector.append(UInt8((UInt64(32) >> UInt64(j * 8)) & 0xff)) }
    ctx.userMemory[0x6000] = vector
    _ = invoke(TarwinCall.endpointReceive, [pair.1, 0x6000, 1, 0, 55, 555])
    // a non-matching key cancels nothing
    ctx.worker.cancelOperations(port: 55, key: 556)
    ctx.worker.runPass(at: 20)
    XCTAssertTrue(ctx.completions.isEmpty)
    // the matching (port, key) cancels: completion carries Cancelled 26
    ctx.worker.cancelOperations(port: 55, key: 555)
    XCTAssertEqual(ctx.completions.count, 1)
    XCTAssertEqual(ctx.completions.first?.error, 26 | (6 << 32))
    // and the operation is gone — no repeat completion on later passes
    ctx.worker.runPass(at: 21)
    XCTAssertEqual(ctx.completions.count, 1)
  }

  func testCancelledDirectDatagramRegistrationCannotBeFilled() {
    let ctx = MockContext()
    ctx.setup()
    ctx.entitlements = (1 << 1) | (1 << 2)
    var provider = EndpointSyncCalls(ctx)
    func invoke(_ number: UInt64, _ words: [UInt64]) -> CallResult {
      words.withUnsafeBufferPointer { provider.invoke(number: number, words: $0) }
    }
    func netAddress(_ port: UInt16) -> [UInt8] {
      var out = [UInt8](repeating: 0, count: 32)
      out[4] = UInt8(port & 0xff)
      out[5] = UInt8(port >> 8)
      out[8] = 127
      out[11] = 1
      return out
    }
    func vector(_ address: UInt64, _ length: Int) -> [UInt8] {
      var out: [UInt8] = []
      for j in 0..<8 { out.append(UInt8((address >> UInt64(j * 8)) & 0xff)) }
      for j in 0..<8 { out.append(UInt8((UInt64(length) >> UInt64(j * 8)) & 0xff)) }
      return out
    }
    func drive(_ ticks: ClosedRange<UInt64>) {
      for tick in ticks {
        ctx.worker.runPass(at: tick)
        for frame in ctx.worker.drainDriver() { _ = ctx.worker.pump.publishLoopback(frame.bytes) }
      }
    }
    let receiver = invoke(TarwinCall.endpointCreate, [0, 1, 0])
    ctx.userMemory[0x1000] = netAddress(9700)
    XCTAssertEqual(invoke(TarwinCall.endpointBind, [receiver.first, 0x1000]).status, 0)
    let sender = invoke(TarwinCall.endpointCreate, [0, 1, 0])
    ctx.userMemory[0x1100] = netAddress(9701)
    XCTAssertEqual(invoke(TarwinCall.endpointBind, [sender.first, 0x1100]).status, 0)

    ctx.userMemory[0x5000] = [UInt8](repeating: 0, count: 16)
    ctx.userMemory[0x5100] = [UInt8](repeating: 0, count: 32)
    ctx.userMemory[0x6000] = vector(0x5000, 16)
    XCTAssertEqual(
      invoke(TarwinCall.endpointReceiveFrom, [receiver.first, 0x6000, 1, 0x5100, 0, 55, 701]).status,
      0)
    XCTAssertEqual(ctx.worker.cancelOperations(port: 55, key: 701), 1)
    XCTAssertEqual(ctx.completions.count, 1)
    XCTAssertEqual(ctx.completions.first?.error, 26 | (6 << 32))

    let payload: [UInt8] = [1, 2, 3, 4]
    ctx.userMemory[0x7000] = payload
    ctx.userMemory[0x7200] = vector(0x7000, payload.count)
    ctx.userMemory[0x2000] = netAddress(9700)
    XCTAssertEqual(
      invoke(TarwinCall.endpointSendTo, [sender.first, 0x7200, 1, 0x2000, 0, 55, 702]).status, 0)
    drive(1...20)
    XCTAssertEqual(Array(ctx.userMemory[0x5000]!.prefix(16)), [UInt8](repeating: 0, count: 16))
    XCTAssertNil(ctx.completions.first(where: { $0.key == 701 && $0.error == 0 }))
  }

  func testCancelAfterDirectFillConsumesTheCommittedCompletion() {
    let ctx = MockContext()
    ctx.setup()
    ctx.entitlements = (1 << 1) | (1 << 2)
    var provider = EndpointSyncCalls(ctx)
    func invoke(_ number: UInt64, _ words: [UInt64]) -> CallResult {
      words.withUnsafeBufferPointer { provider.invoke(number: number, words: $0) }
    }
    func netAddress(_ port: UInt16) -> [UInt8] {
      var out = [UInt8](repeating: 0, count: 32)
      out[4] = UInt8(port & 0xff)
      out[5] = UInt8(port >> 8)
      out[8] = 127
      out[11] = 1
      return out
    }
    func vector(_ address: UInt64, _ length: Int) -> [UInt8] {
      var out: [UInt8] = []
      for j in 0..<8 { out.append(UInt8((address >> UInt64(j * 8)) & 0xff)) }
      for j in 0..<8 { out.append(UInt8((UInt64(length) >> UInt64(j * 8)) & 0xff)) }
      return out
    }
    func drive(_ ticks: ClosedRange<UInt64>) {
      for tick in ticks {
        ctx.worker.runPass(at: tick)
        for frame in ctx.worker.drainDriver() { _ = ctx.worker.pump.publishLoopback(frame.bytes) }
      }
    }
    let receiver = invoke(TarwinCall.endpointCreate, [0, 1, 0])
    ctx.userMemory[0x1000] = netAddress(9710)
    XCTAssertEqual(invoke(TarwinCall.endpointBind, [receiver.first, 0x1000]).status, 0)
    let sender = invoke(TarwinCall.endpointCreate, [0, 1, 0])
    ctx.userMemory[0x1100] = netAddress(9711)
    XCTAssertEqual(invoke(TarwinCall.endpointBind, [sender.first, 0x1100]).status, 0)

    ctx.userMemory[0x5000] = [UInt8](repeating: 0, count: 16)
    ctx.userMemory[0x5100] = [UInt8](repeating: 0, count: 32)
    ctx.userMemory[0x6000] = vector(0x5000, 16)
    XCTAssertEqual(
      invoke(TarwinCall.endpointReceiveFrom, [receiver.first, 0x6000, 1, 0x5100, 0, 55, 701]).status,
      0)
    let payload: [UInt8] = [1, 2, 3, 4]
    ctx.userMemory[0x7000] = payload
    ctx.userMemory[0x7200] = vector(0x7000, payload.count)
    ctx.userMemory[0x2000] = netAddress(9710)
    XCTAssertEqual(
      invoke(TarwinCall.endpointSendTo, [sender.first, 0x7200, 1, 0x2000, 0, 55, 702]).status, 0)

    // The first pass publishes the send; the second drains loopback after
    // operations have polled, so input commits the direct fill while the
    // receive operation is still outstanding.
    drive(1...2)
    XCTAssertEqual(Array(ctx.userMemory[0x5000]!.prefix(payload.count)), payload)
    let receiverKoid = ctx.koidByHandle[receiver.first]!
    XCTAssertEqual(ctx.worker.pumpMailbox(receiverKoid)?.directCompletionCount, 1)

    XCTAssertEqual(ctx.worker.cancelOperations(port: 55, key: 701), 1)
    XCTAssertEqual(ctx.completions.last?.key, 701)
    XCTAssertEqual(ctx.completions.last?.error, 26 | (6 << 32))
    XCTAssertEqual(ctx.worker.pumpMailbox(receiverKoid)?.directCompletionCount, 0)
    XCTAssertEqual(ctx.worker.endpointInfo(of: receiverKoid)?.bytesReceived, UInt64(payload.count))

    drive(3...5)
    XCTAssertNil(ctx.completions.first(where: { $0.key == 701 && $0.error == 0 }))
    XCTAssertEqual(ctx.worker.pumpMailbox(receiverKoid)?.directCompletionCount, 0)
  }
}

// MARK: - endpoint readiness signals (§3.4 through §15.3)

final class EndpointSignalTests: XCTestCase {
  private func netAddress(_ family: UInt32, _ port: UInt16, _ bytes: [UInt8]) -> [UInt8] {
    var out = [UInt8](repeating: 0, count: 32)
    out[0] = UInt8(family)
    out[4] = UInt8(port & 0xff)
    out[5] = UInt8(port >> 8)
    for (i, b) in bytes.enumerated() { out[8 + i] = b }
    return out
  }

  func testStreamSignalsFollowReadabilityAndPeerClose() {
    let ctx = MockContext()
    ctx.setup()
    ctx.entitlements = (1 << 1) | (1 << 2)
    var provider = EndpointSyncCalls(ctx)
    func invoke(_ number: UInt64, _ words: [UInt64]) -> CallResult {
      words.withUnsafeBufferPointer { provider.invoke(number: number, words: $0) }
    }
    func drive(_ ticks: ClosedRange<UInt64>) {
      for tick in ticks {
        ctx.worker.runPass(at: tick)
        for frame in ctx.worker.drainDriver() { _ = ctx.worker.pump.publishLoopback(frame.bytes) }
      }
    }
    let listener = invoke(TarwinCall.endpointCreate, [0, 0, 0])
    ctx.userMemory[0x1000] = netAddress(0, 80, [127, 0, 0, 1])
    _ = invoke(TarwinCall.endpointBind, [listener.first, 0x1000])
    _ = invoke(TarwinCall.endpointListen, [listener.first, 8])
    let listenerKoid = ctx.koidByHandle[listener.first]!
    // no promotion yet: listener not readable
    XCTAssertEqual(ctx.worker.endpointSignals(listenerKoid) & 1, 0)
    let client = invoke(TarwinCall.endpointCreate, [0, 0, 0])
    ctx.userMemory[0x2000] = netAddress(0, 80, [127, 0, 0, 1])
    _ = invoke(TarwinCall.endpointConnect, [client.first, 0x2000, 55, 98])
    // no accept posted yet: the promotion QUEUES at the listener, which
    // is exactly the readability the signal must report.
    drive(1...15)
    XCTAssertEqual(ctx.worker.endpointSignals(listenerKoid) & 1, 1)
    ctx.userMemory[0x3000] = [UInt8](repeating: 0, count: 32)
    _ = invoke(TarwinCall.endpointAccept, [listener.first, 0x3000, 55, 77])
    drive(16...20)
    let serverKoid = ctx.lastChildKoid!
    let clientKoid = ctx.koidByHandle[client.first]!
    // accepted: the promotion is consumed, listener readable no more.
    XCTAssertEqual(ctx.worker.endpointSignals(listenerKoid) & 1, 0)
    let established = ctx.worker.endpointSignals(clientKoid)
    XCTAssertEqual(established & 1, 0)  // nothing to read
    XCTAssertEqual(established & 2, 2)  // writable
    // client write-shutdown: server becomes readable (end-of-stream
    // completes reads), and eventually peer-closed once fully closed.
    ctx.userMemory[0x5000] = [UInt8](repeating: 0, count: 32)
    var vector: [UInt8] = []
    for j in 0..<8 { vector.append(UInt8((UInt64(0x5000) >> UInt64(j * 8)) & 0xff)) }
    for j in 0..<8 { vector.append(UInt8((UInt64(16) >> UInt64(j * 8)) & 0xff)) }
    ctx.userMemory[0x6000] = vector
    _ = invoke(TarwinCall.endpointReceive, [ctx.lastChildHandle, 0x6000, 1, 0, 55, 601])
    _ = [client.first, UInt64(1)].withUnsafeBufferPointer {
      provider.invoke(number: TarwinCall.endpointShutdown, words: $0)
    }
    drive(20...40)
    let serverBits = ctx.worker.endpointSignals(serverKoid)
    XCTAssertEqual(serverBits & 1, 1, "end-of-stream must read as readable")
  }

  func testDatagramSignalsReadableOnQueuedMessage() {
    let ctx = MockContext()
    ctx.setup()
    ctx.entitlements = (1 << 1) | (1 << 2)
    var provider = EndpointSyncCalls(ctx)
    func invoke(_ number: UInt64, _ words: [UInt64]) -> CallResult {
      words.withUnsafeBufferPointer { provider.invoke(number: number, words: $0) }
    }
    let endpoint = invoke(TarwinCall.endpointCreate, [0, 1, 0])
    ctx.userMemory[0x1100] = netAddress(0, 9600, [127, 0, 0, 1])
    _ = invoke(TarwinCall.endpointBind, [endpoint.first, 0x1100])
    let koid = ctx.koidByHandle[endpoint.first]!
    let initial = ctx.worker.endpointSignals(koid)
    XCTAssertEqual(initial & 1, 0)
    XCTAssertEqual(initial & 2, 2)  // datagrams always writable
  }
}

// MARK: - accept of a died pending connection (§15.3)

final class EndpointAcceptDeadTests: XCTestCase {
  private func netAddress(_ family: UInt32, _ port: UInt16, _ bytes: [UInt8]) -> [UInt8] {
    var out = [UInt8](repeating: 0, count: 32)
    out[0] = UInt8(family)
    out[4] = UInt8(port & 0xff)
    out[5] = UInt8(port >> 8)
    for (i, b) in bytes.enumerated() { out[8 + i] = b }
    return out
  }

  func testAcceptCompletesConnectionResetWhenPendingDied() {
    let ctx = MockContext()
    ctx.setup()
    ctx.entitlements = (1 << 1) | (1 << 2)
    var provider = EndpointSyncCalls(ctx)
    func invoke(_ number: UInt64, _ words: [UInt64]) -> CallResult {
      words.withUnsafeBufferPointer { provider.invoke(number: number, words: $0) }
    }
    func drive(_ ticks: ClosedRange<UInt64>) {
      for tick in ticks {
        ctx.worker.runPass(at: tick)
        for frame in ctx.worker.drainDriver() { _ = ctx.worker.pump.publishLoopback(frame.bytes) }
      }
    }
    let listener = invoke(TarwinCall.endpointCreate, [0, 0, 0])
    ctx.userMemory[0x1000] = netAddress(0, 80, [127, 0, 0, 1])
    _ = invoke(TarwinCall.endpointBind, [listener.first, 0x1000])
    _ = invoke(TarwinCall.endpointListen, [listener.first, 8])
    let client = invoke(TarwinCall.endpointCreate, [0, 0, 0])
    ctx.userMemory[0x2000] = netAddress(0, 80, [127, 0, 0, 1])
    _ = invoke(TarwinCall.endpointConnect, [client.first, 0x2000, 55, 98])
    // handshake completes with no accept posted: the promotion queues.
    drive(1...15)
    // the pending connection dies before any accept consumes it.
    let promotions = ctx.worker.promotions
    XCTAssertEqual(promotions.count, 1)
    _ = ctx.worker.pump.withConnectionAccess(promotions[0].connection) { c in c.abort() }
    // now the accept posts — the spec's answer is ConnectionReset, no child.
    ctx.userMemory[0x3000] = [UInt8](repeating: 0, count: 32)
    ctx.completions.removeAll()
    _ = invoke(TarwinCall.endpointAccept, [listener.first, 0x3000, 55, 77])
    drive(16...20)
    guard let completion = ctx.completions.first(where: { $0.key == 77 }) else {
      return XCTFail("accept never completed")
    }
    XCTAssertEqual(completion.error, 61 | (6 << 32))
    XCTAssertEqual(completion.result0, 0)
  }
}

// MARK: - multicast ttl wire emission

final class EndpointMulticastTtlWireTests: XCTestCase {
  private func netAddress(_ family: UInt32, _ port: UInt16, _ bytes: [UInt8]) -> [UInt8] {
    var out = [UInt8](repeating: 0, count: 32)
    out[0] = UInt8(family)
    out[4] = UInt8(port & 0xff)
    out[5] = UInt8(port >> 8)
    for (i, b) in bytes.enumerated() { out[8 + i] = b }
    return out
  }

  private func vector(_ spans: [(UInt64, Int)]) -> [UInt8] {
    var out: [UInt8] = []
    for (address, length) in spans {
      for j in 0..<8 { out.append(UInt8((address >> UInt64(j * 8)) & 0xff)) }
      for j in 0..<8 { out.append(UInt8((UInt64(length) >> UInt64(j * 8)) & 0xff)) }
    }
    return out
  }

  private func u32le(_ value: UInt32) -> [UInt8] {
    [UInt8(value & 0xff), UInt8((value >> 8) & 0xff), UInt8((value >> 16) & 0xff), UInt8((value >> 24) & 0xff)]
  }

  func testMulticastEgressCarriesMulticastTtlNotUnicastHops() {
    let ctx = MockContext()
    ctx.setup()
    ctx.entitlements = (1 << 1) | (1 << 2)
    var provider = EndpointSyncCalls(ctx)
    func invoke(_ number: UInt64, _ words: [UInt64]) -> CallResult {
      words.withUnsafeBufferPointer { provider.invoke(number: number, words: $0) }
    }
    let endpoint = invoke(TarwinCall.endpointCreate, [0, 1, 0])
    ctx.userMemory[0x1100] = netAddress(0, 9700, [127, 0, 0, 1])
    _ = invoke(TarwinCall.endpointBind, [endpoint.first, 0x1100])
    // unicast hop limit 64, multicast ttl 5 — the wire must show 5.
    ctx.userMemory[0x2100] = u32le(5)
    XCTAssertEqual(invoke(TarwinCall.endpointSetOption, [endpoint.first, 12, 0x2100, 4]).status, 0)
    let payload = Array("ttl proof".utf8)
    ctx.userMemory[0x7000] = payload
    ctx.userMemory[0x7200] = vector([(0x7000, payload.count)])
    ctx.userMemory[0x3000] = netAddress(0, 9701, [239, 9, 9, 9])
    _ = invoke(TarwinCall.endpointSendTo, [endpoint.first, 0x7200, 1, 0x3000, 0, 55, 975])
    ctx.worker.runPass(at: 1)
    let frames = ctx.worker.drainDriver()
    XCTAssertFalse(frames.isEmpty)
    // v4 TTL is byte 8 of the IP header.
    XCTAssertEqual(frames.first?.bytes[8], 5)
  }

  func testUnicastEgressStillCarriesUnicastHops() {
    let ctx = MockContext()
    ctx.setup()
    ctx.entitlements = (1 << 1) | (1 << 2)
    var provider = EndpointSyncCalls(ctx)
    func invoke(_ number: UInt64, _ words: [UInt64]) -> CallResult {
      words.withUnsafeBufferPointer { provider.invoke(number: number, words: $0) }
    }
    let endpoint = invoke(TarwinCall.endpointCreate, [0, 1, 0])
    ctx.userMemory[0x1100] = netAddress(0, 9702, [127, 0, 0, 1])
    _ = invoke(TarwinCall.endpointBind, [endpoint.first, 0x1100])
    ctx.userMemory[0x2100] = u32le(5)
    _ = invoke(TarwinCall.endpointSetOption, [endpoint.first, 12, 0x2100, 4])
    ctx.userMemory[0x2200] = u32le(42)
    _ = invoke(TarwinCall.endpointSetOption, [endpoint.first, 7, 0x2200, 4])
    let payload = Array("ttl proof".utf8)
    ctx.userMemory[0x7000] = payload
    ctx.userMemory[0x7200] = vector([(0x7000, payload.count)])
    ctx.userMemory[0x3000] = netAddress(0, 9703, [127, 0, 0, 1])
    _ = invoke(TarwinCall.endpointSendTo, [endpoint.first, 0x7200, 1, 0x3000, 0, 55, 976])
    ctx.worker.runPass(at: 1)
    let frames = ctx.worker.drainDriver()
    XCTAssertFalse(frames.isEmpty)
    XCTAssertEqual(frames.first?.bytes[8], 42)
  }
}

// MARK: - v6 wire coverage through the provider seam

final class EndpointV6Tests: XCTestCase {
  private func netAddress6(_ port: UInt16, _ bytes: [UInt8]) -> [UInt8] {
    var out = [UInt8](repeating: 0, count: 32)
    out[0] = 1  // family v6
    out[4] = UInt8(port & 0xff)
    out[5] = UInt8(port >> 8)
    for (i, b) in bytes.enumerated() { out[8 + i] = b }
    return out
  }

  private func vector(_ spans: [(UInt64, Int)]) -> [UInt8] {
    var out: [UInt8] = []
    for (address, length) in spans {
      for j in 0..<8 { out.append(UInt8((address >> UInt64(j * 8)) & 0xff)) }
      for j in 0..<8 { out.append(UInt8((UInt64(length) >> UInt64(j * 8)) & 0xff)) }
    }
    return out
  }

  func testV6DatagramLoopbackSendReceive() {
    let ctx = MockContext()
    ctx.setup()
    ctx.entitlements = (1 << 1) | (1 << 2)
    var provider = EndpointSyncCalls(ctx)
    func invoke(_ number: UInt64, _ words: [UInt64]) -> CallResult {
      words.withUnsafeBufferPointer { provider.invoke(number: number, words: $0) }
    }
    func drive(_ ticks: ClosedRange<UInt64>) {
      for tick in ticks {
        ctx.worker.runPass(at: tick)
        for frame in ctx.worker.drainDriver() { _ = ctx.worker.pump.publishLoopback(frame.bytes) }
      }
    }
    let loopback6: [UInt8] = [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1]
    let receiver = invoke(TarwinCall.endpointCreate, [1, 1, 0])
    ctx.userMemory[0x1000] = netAddress6(9800, loopback6)
    XCTAssertEqual(invoke(TarwinCall.endpointBind, [receiver.first, 0x1000]).status, 0)
    let sender = invoke(TarwinCall.endpointCreate, [1, 1, 0])
    ctx.userMemory[0x1100] = netAddress6(9801, loopback6)
    XCTAssertEqual(invoke(TarwinCall.endpointBind, [sender.first, 0x1100]).status, 0)
    ctx.userMemory[0x5000] = [UInt8](repeating: 0, count: 64)
    ctx.userMemory[0x5100] = [UInt8](repeating: 0, count: 32)
    ctx.userMemory[0x6000] = vector([(0x5000, 48)])
    _ = invoke(TarwinCall.endpointReceiveFrom, [receiver.first, 0x6000, 1, 0x5100, 0, 55, 981])
    let payload = Array("v6 loopback proof".utf8)
    ctx.userMemory[0x7000] = payload
    ctx.userMemory[0x7200] = vector([(0x7000, payload.count)])
    ctx.userMemory[0x2000] = netAddress6(9800, loopback6)
    _ = invoke(TarwinCall.endpointSendTo, [sender.first, 0x7200, 1, 0x2000, 0, 55, 982])
    drive(1...20)
    guard let completion = ctx.completions.first(where: { $0.key == 981 }) else {
      return XCTFail("v6 datagram never arrived")
    }
    XCTAssertEqual(completion.error, 0)
    XCTAssertEqual(completion.result0, UInt64(payload.count))
    XCTAssertEqual(Array(ctx.userMemory[0x5000]!.prefix(payload.count)), payload)
    // source NetAddress: v6 family, ::1, port 9801
    let source = ctx.userMemory[0x5100]!
    XCTAssertEqual(source[0], 1)
    XCTAssertEqual(Array(source[8..<24]), loopback6)
    XCTAssertEqual(Int(source[4]) | Int(source[5]) << 8, 9801)
  }

  func testV6StreamHandshakeAndData() {
    let ctx = MockContext()
    ctx.setup()
    ctx.entitlements = (1 << 1) | (1 << 2)
    var provider = EndpointSyncCalls(ctx)
    func invoke(_ number: UInt64, _ words: [UInt64]) -> CallResult {
      words.withUnsafeBufferPointer { provider.invoke(number: number, words: $0) }
    }
    func drive(_ ticks: ClosedRange<UInt64>) {
      for tick in ticks {
        ctx.worker.runPass(at: tick)
        for frame in ctx.worker.drainDriver() { _ = ctx.worker.pump.publishLoopback(frame.bytes) }
      }
    }
    let loopback6: [UInt8] = [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1]
    let listener = invoke(TarwinCall.endpointCreate, [1, 0, 0])
    ctx.userMemory[0x1000] = netAddress6(80, loopback6)
    XCTAssertEqual(invoke(TarwinCall.endpointBind, [listener.first, 0x1000]).status, 0)
    XCTAssertEqual(invoke(TarwinCall.endpointListen, [listener.first, 8]).status, 0)
    ctx.userMemory[0x3000] = [UInt8](repeating: 0, count: 32)
    _ = invoke(TarwinCall.endpointAccept, [listener.first, 0x3000, 55, 77])
    let client = invoke(TarwinCall.endpointCreate, [1, 0, 0])
    ctx.userMemory[0x2000] = netAddress6(80, loopback6)
    _ = invoke(TarwinCall.endpointConnect, [client.first, 0x2000, 55, 98])
    drive(1...15)
    XCTAssertEqual(ctx.completions.count, 2)
    guard let accepted = ctx.completions.first(where: { $0.key == 77 }) else {
      return XCTFail("v6 accept never completed")
    }
    let acceptedKoid = ctx.koidByHandle[accepted.result0]!
    let acceptedInfo = ctx.worker.endpointInfo(acceptedKoid)!
    XCTAssertEqual(UInt32(acceptedInfo[0]), 1)
    XCTAssertEqual(UInt32(acceptedInfo[4]), 0)
    // server receives what the client sends, v6 wire throughout
    ctx.completions.removeAll()
    ctx.userMemory[0x5000] = [UInt8](repeating: 0, count: 64)
    ctx.userMemory[0x6000] = vector([(0x5000, 32)])
    _ = invoke(TarwinCall.endpointReceive, [accepted.result0, 0x6000, 1, 0, 55, 985])
    let payload = Array("v6 stream proof".utf8)
    ctx.userMemory[0x7000] = payload
    ctx.userMemory[0x7200] = vector([(0x7000, payload.count)])
    _ = invoke(TarwinCall.endpointSend, [client.first, 0x7200, 1, 0, 55, 986])
    drive(16...40)
    guard let completion = ctx.completions.first(where: { $0.key == 985 }) else {
      return XCTFail("v6 stream data never arrived")
    }
    XCTAssertEqual(completion.error, 0)
    XCTAssertEqual(Array(ctx.userMemory[0x5000]!.prefix(payload.count)), payload)
  }
}

/// Tarwin §21.5: endpoint traffic carries the QoS of the thread that created
/// the endpoint.
final class EndpointQosTests: XCTestCase {
  private func netAddress(_ port: UInt16) -> [UInt8] {
    var out = [UInt8](repeating: 0, count: 32)
    out[4] = UInt8(port & 0xff)
    out[5] = UInt8(port >> 8)
    out[8] = 127
    out[11] = 1
    return out
  }

  private func vector(_ address: UInt64, _ length: Int) -> [UInt8] {
    var out = [UInt8]()
    for word in [address, UInt64(length)] {
      for shift in stride(from: 0, to: 64, by: 8) { out.append(UInt8(word >> UInt64(shift) & 0xff)) }
    }
    return out
  }

  /// IPv4 without options: the transport source port of a frame.
  private func sourcePort(_ frame: [UInt8]) -> UInt16 { UInt16(frame[20]) << 8 | UInt16(frame[21]) }

  func testStreamsCarryTheQosOfTheThreadThatCreatedTheirEndpoint() {
    let ctx = MockContext()
    ctx.setup()
    ctx.entitlements = (1 << 1) | (1 << 2)
    var provider = EndpointSyncCalls(ctx)
    func invoke(_ number: UInt64, _ words: [UInt64]) -> CallResult {
      words.withUnsafeBufferPointer { provider.invoke(number: number, words: $0) }
    }
    // A Background thread creates the listening endpoint.
    ctx.background = true
    let server = invoke(TarwinCall.endpointCreate, [0, 0, 0])
    ctx.userMemory[0x1000] = netAddress(80)
    XCTAssertEqual(invoke(TarwinCall.endpointBind, [server.first, 0x1000]).status, 0)
    // Every later call comes from a thread of another class: only creation counts.
    ctx.background = false
    XCTAssertEqual(invoke(TarwinCall.endpointListen, [server.first, 8]).status, 0)
    ctx.userMemory[0x3000] = [UInt8](repeating: 0, count: 32)
    _ = invoke(TarwinCall.endpointAccept, [server.first, 0x3000, 55, 77])
    let client = invoke(TarwinCall.endpointCreate, [0, 0, 0])
    ctx.userMemory[0x2000] = netAddress(80)
    XCTAssertEqual(invoke(TarwinCall.endpointConnect, [client.first, 0x2000, 55, 98]).status, 0)
    var fromListener = 0
    var fromClient = 0
    for tick: UInt64 in 1...15 {
      ctx.worker.runPass(at: tick)
      for egress in ctx.worker.drainDriver() {
        if sourcePort(egress.bytes) == 80 {
          fromListener += 1
          XCTAssertTrue(egress.background, "the listener's side was created by a Background thread")
        } else {
          fromClient += 1
          XCTAssertFalse(egress.background, "the client endpoint was not")
        }
        _ = ctx.worker.pump.publishLoopback(egress.bytes)
      }
    }
    XCTAssertGreaterThan(fromListener, 0)
    XCTAssertGreaterThan(fromClient, 0)
    XCTAssertEqual(ctx.completions.filter { $0.error == 0 }.count, 2)
    // The accepted endpoint continues the stream its listener established.
    guard let child = ctx.lastChildKoid, let clientKoid = ctx.koidByHandle[client.first] else {
      return XCTFail("no accepted endpoint")
    }
    XCTAssertTrue(ctx.worker.endpointIsBackground(child))
    XCTAssertFalse(ctx.worker.endpointIsBackground(clientKoid))
    // Data the accepted stream sends is marked; the client's is not.
    let payload = Array("yield".utf8)
    ctx.userMemory[0x7000] = payload
    ctx.userMemory[0x7200] = vector(0x7000, payload.count)
    XCTAssertEqual(invoke(TarwinCall.endpointSend, [ctx.lastChildHandle, 0x7200, 1, 0, 55, 201]).status, 0)
    XCTAssertEqual(invoke(TarwinCall.endpointSend, [client.first, 0x7200, 1, 0, 55, 202]).status, 0)
    var data = [Bool: Int]()
    for tick: UInt64 in 16...30 {
      ctx.worker.runPass(at: tick)
      for egress in ctx.worker.drainDriver() {
        XCTAssertEqual(egress.background, sourcePort(egress.bytes) == 80)
        data[egress.background, default: 0] += 1
        _ = ctx.worker.pump.publishLoopback(egress.bytes)
      }
    }
    XCTAssertGreaterThan(data[true] ?? 0, 0)
    XCTAssertGreaterThan(data[false] ?? 0, 0)
  }

  func testDatagramsCarryTheQosOfTheThreadThatCreatedTheirEndpoint() {
    let ctx = MockContext()
    ctx.setup()
    ctx.entitlements = (1 << 1) | (1 << 2)
    var provider = EndpointSyncCalls(ctx)
    func invoke(_ number: UInt64, _ words: [UInt64]) -> CallResult {
      words.withUnsafeBufferPointer { provider.invoke(number: number, words: $0) }
    }
    ctx.background = true
    let quiet = invoke(TarwinCall.endpointCreate, [0, 1, 0])
    ctx.background = false
    let eager = invoke(TarwinCall.endpointCreate, [0, 1, 0])
    ctx.userMemory[0x1000] = netAddress(9091)
    XCTAssertEqual(invoke(TarwinCall.endpointBind, [quiet.first, 0x1000]).status, 0)
    ctx.userMemory[0x1100] = netAddress(9092)
    XCTAssertEqual(invoke(TarwinCall.endpointBind, [eager.first, 0x1100]).status, 0)
    let payload = Array("datagram".utf8)
    ctx.userMemory[0x7000] = payload
    ctx.userMemory[0x7200] = vector(0x7000, payload.count)
    ctx.userMemory[0x2000] = netAddress(9090)
    // The sending thread's class is not the endpoint's: swap them.
    XCTAssertEqual(invoke(TarwinCall.endpointSendTo, [quiet.first, 0x7200, 1, 0x2000, 0, 55, 1]).status, 0)
    ctx.background = true
    XCTAssertEqual(invoke(TarwinCall.endpointSendTo, [eager.first, 0x7200, 1, 0x2000, 0, 55, 2]).status, 0)
    var seen = [UInt16: Bool]()
    for tick: UInt64 in 1...5 {
      ctx.worker.runPass(at: tick)
      for egress in ctx.worker.drainDriver() { seen[sourcePort(egress.bytes)] = egress.background }
    }
    XCTAssertEqual(seen[9091], true)
    XCTAssertEqual(seen[9092], false)
  }

  /// A datagram endpoint bound to `port`, and the provider's call entry.
  private func timedSender(_ ctx: MockContext, port: UInt16) -> (UInt64, (UInt64, [UInt64]) -> CallResult) {
    ctx.setup()
    ctx.entitlements = (1 << 1) | (1 << 2)
    var provider = EndpointSyncCalls(ctx)
    func invoke(_ number: UInt64, _ words: [UInt64]) -> CallResult {
      words.withUnsafeBufferPointer { provider.invoke(number: number, words: $0) }
    }
    let endpoint = invoke(TarwinCall.endpointCreate, [0, 1, 0])
    ctx.userMemory[0x1000] = netAddress(port)
    XCTAssertEqual(invoke(TarwinCall.endpointBind, [endpoint.first, 0x1000]).status, 0)
    ctx.userMemory[0x2000] = netAddress(9090)
    return (endpoint.first, invoke)
  }

  private func time(_ value: UInt64) -> [UInt8] {
    (0..<8).map { UInt8(value >> UInt64($0 * 8) & 0xff) }
  }

  /// IPv4 without options: the UDP payload of a frame.
  private func payload(_ frame: [UInt8]) -> [UInt8] { Array(frame[28...]) }

  /// §21.5: a sender's per-packet transmit time is the packet's departure
  /// time in the interface queue, and is not part of what it sends.
  func testADatagramLeavesNoEarlierThanTheTransmitTimeItsSenderGave() {
    let ctx = MockContext()
    let (endpoint, invoke) = timedSender(ctx, port: 9093)
    let body = Array("paced by the sender".utf8)
    ctx.userMemory[0x7000] = body
    ctx.userMemory[0x7100] = time(5_000_000)
    ctx.userMemory[0x7200] = vector(0x7100, 8) + vector(0x7000, body.count)
    ctx.worker.runPass(at: 1_000)
    XCTAssertEqual(invoke(TarwinCall.endpointSendTo, [endpoint, 0x7200, 2, 0x2000, 4, 55, 1]).status, 0)
    // The same bytes without a time leave when the worker gets to them.
    ctx.userMemory[0x7300] = vector(0x7000, body.count)
    XCTAssertEqual(invoke(TarwinCall.endpointSendTo, [endpoint, 0x7300, 1, 0x2000, 0, 55, 2]).status, 0)
    // A time already past asks for nothing.
    ctx.userMemory[0x7400] = time(7)
    ctx.userMemory[0x7500] = vector(0x7400, 8) + vector(0x7000, body.count)
    XCTAssertEqual(invoke(TarwinCall.endpointSendTo, [endpoint, 0x7500, 2, 0x2000, 4, 55, 3]).status, 0)
    ctx.worker.runPass(at: 2_000)
    let sent = ctx.worker.drainDriver()
    XCTAssertEqual(sent.map(\.notBefore), [5_000_000, 2_000, 2_000])
    XCTAssertEqual(sent.map { payload($0.bytes) }, [body, body, body])
    XCTAssertEqual(Set(sent.map(\.flow)).count, 1)
    for key: UInt64 in 1...3 {
      let completion = ctx.completions.first { $0.key == key }
      XCTAssertEqual(completion?.error, 0)
      XCTAssertEqual(completion?.result0, UInt64(body.count))
    }
  }

  func testEachMessageOfABatchCarriesItsOwnTransmitTime() {
    let ctx = MockContext()
    let (endpoint, invoke) = timedSender(ctx, port: 9094)
    let bodies = [Array("first".utf8), Array("second!".utf8), [UInt8]()]
    let times: [UInt64] = [3_000_000, 9_000_000, 4_000_000]
    var records = [UInt8]()
    for (i, body) in bodies.enumerated() {
      let base = 0x7000 + UInt64(i) * 0x400
      ctx.userMemory[base] = time(times[i])
      var list = vector(base, 8)
      if !body.isEmpty {
        ctx.userMemory[base + 0x100] = body
        list += vector(base + 0x100, body.count)
      }
      ctx.userMemory[base + 0x200] = list
      var record = [UInt8](repeating: 0, count: 56)
      for shift in 0..<8 { record[shift] = UInt8((base + 0x200) >> UInt64(shift * 8) & 0xff) }
      record[8] = body.isEmpty ? 1 : 2
      record.replaceSubrange(16..<48, with: netAddress(9090))
      records += record
    }
    ctx.userMemory[0x9000] = records
    ctx.worker.runPass(at: 1_000)
    XCTAssertEqual(invoke(TarwinCall.endpointSendMany, [endpoint, 0x9000, 3, 4, 55, 9]).status, 0)
    ctx.worker.runPass(at: 2_000)
    let sent = ctx.worker.drainDriver()
    XCTAssertEqual(sent.map(\.notBefore), times)
    XCTAssertEqual(sent.map { payload($0.bytes) }, bodies)
    XCTAssertEqual(ctx.completions.first { $0.key == 9 }?.result0, 3)
    let written = ctx.userMemory[0x9000]!
    for (i, body) in bodies.enumerated() {
      XCTAssertEqual(written[i * 56 + 48], UInt8(body.count))
    }
  }

  func testATransmitTimeIsRefusedWhereItCannotBeKept() {
    let ctx = MockContext()
    let (endpoint, invoke) = timedSender(ctx, port: 9095)
    let body = Array("x".utf8)
    ctx.userMemory[0x7000] = body
    ctx.worker.runPass(at: 1_000)
    // Further ahead than the queue holds a packet for.
    ctx.userMemory[0x7100] = time(1_000 + NetPump.transmitTimeHorizon + 1)
    ctx.userMemory[0x7200] = vector(0x7100, 8) + vector(0x7000, body.count)
    XCTAssertNotEqual(invoke(TarwinCall.endpointSendTo, [endpoint, 0x7200, 2, 0x2000, 4, 55, 1]).status, 0)
    // At the horizon it is kept.
    ctx.userMemory[0x7100] = time(1_000 + NetPump.transmitTimeHorizon)
    XCTAssertEqual(invoke(TarwinCall.endpointSendTo, [endpoint, 0x7200, 2, 0x2000, 4, 55, 2]).status, 0)
    // The first buffer must be the time, whole.
    ctx.userMemory[0x7300] = vector(0x7100, 4) + vector(0x7000, body.count)
    XCTAssertNotEqual(invoke(TarwinCall.endpointSendTo, [endpoint, 0x7300, 2, 0x2000, 4, 55, 3]).status, 0)
    ctx.userMemory[0x7400] = vector(0x7000, body.count)
    XCTAssertNotEqual(invoke(TarwinCall.endpointSendTo, [endpoint, 0x7400, 1, 0x2000, 4, 55, 4]).status, 0)
    // A corked fragment is not a packet.
    XCTAssertNotEqual(invoke(TarwinCall.endpointSendTo, [endpoint, 0x7200, 2, 0x2000, 6, 55, 5]).status, 0)
    ctx.worker.runPass(at: 2_000)
    let sent = ctx.worker.drainDriver()
    XCTAssertEqual(sent.map(\.notBefore), [1_000 + NetPump.transmitTimeHorizon])
    XCTAssertEqual(ctx.completions.map(\.key), [2])
  }
}
