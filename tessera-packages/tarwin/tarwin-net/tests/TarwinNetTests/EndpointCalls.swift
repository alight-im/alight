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
  let worker = NetWorker(capacity: 8, interface: 1, epoch: 1, entropy: { (77, nil) })
  var entitlements: UInt64 = 0
  var userMemory: [UInt64: [UInt8]] = [:]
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

  func copyIn(address: UInt64, bytes: Int) -> [UInt8]? {
    guard let flat = userMemory[address], flat.count >= bytes else { return nil }
    return Array(flat.prefix(bytes))
  }

  func copyOut(address: UInt64, bytes: [UInt8]) -> Bool {
    userMemory[address] = bytes
    return true
  }

  var lastChildKoid: UInt64?, lastChildHandle: UInt64 = 0
  func mintEndpoint(rights: UInt64) -> (koid: UInt64, handle: UInt64)? {
    let header = UnsafeMutablePointer<ObjectHeader>.allocate(capacity: 1)
    header.initialize(to: ObjectHeader(source: ids, ownerJob: 0, kind: TarwinKind.endpoint, maximumRights: 15)!)
    headers.append(header)
    objects[header.pointee.koid] = UnsafePointer(header)
    guard let name = installHandle(UnsafePointer(header), rights: rights) else { return nil }
    lastChildKoid = header.pointee.koid
    lastChildHandle = name
    return (header.pointee.koid, name)
  }

  func retire(_ object: UnsafePointer<ObjectHeader>) {}

  var completions: [(port: UInt64, key: UInt64, error: UInt64)] = []
  func postCompletion(port: UInt64, key: UInt64, error: UInt64, result0: UInt64, result1: UInt64) {
    completions.append((port, key, error))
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
    // unknown option number is Unsupported
    let bad = invoke(&provider, TarwinCall.endpointSetOption, [handle, 99, 0x2000, 4])
    XCTAssertNotEqual(bad.status, 0)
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
    // listener
    let server = invoke(&provider, TarwinCall.endpointCreate, [0, 0, 0])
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
      case .stream? = ctx.worker.binding(of: childKoid)
    else { return XCTFail("child not bound as stream") }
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
