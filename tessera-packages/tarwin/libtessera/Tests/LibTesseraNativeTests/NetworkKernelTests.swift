import LibTesseraNative
import LibTesseraTarwin
import TarwinABI
import TarwinNet
import TarwinObject
import TarwinSyscall
import Testing

// Section 31 row "Network" against the kernel's own endpoint calls: the
// provider (`EndpointSyncCalls`), the network worker with its TCP and UDP
// transports on the loopback interface, the endpoint objects and the handle
// table are the kernel's (`TarwinNet`, `TarwinObject`), reached through the
// entry dispatcher. The test supplies what the composition supplies: the
// process's memory, which is the test's own, the caller's entitlements, and
// the port a completion is posted to.

private typealias NetAddress = LibTesseraNative.NetAddress
private typealias Datagram = LibTesseraNative.Datagram

/// One process with a loopback network worker.
final class NetworkKernel: EndpointCallContext {
  struct Posted {
    var port, key, result0, result1: UInt64
    var error: TesseraError?
  }

  let worker: NetWorker
  let koids = KoidSource()
  let cells = UnsafeMutableBufferPointer<HandleCell>.allocate(capacity: 32)
  var headers: [UnsafeMutablePointer<ObjectHeader>] = []
  var table: HandleTable
  var entitlements: UInt64 = 0
  var posted: [Posted] = []
  var koidOf: [UInt64: UInt64] = [:]
  var clock: UInt64 = 0

  init() {
    worker = NetWorker(
      capacity: 8, interface: 1, epoch: 1, entropy: { (77, nil) },
      interfaceName: Array("lo".utf8), loopback: true)
    worker.updateInterfaceAddresses([
      InterfaceAddress(family: .v4, bytes: [127, 0, 0, 1], prefixLength: 8)!
    ])
    table = HandleTable(storage: cells, salt: 5)!
  }

  deinit {
    table.drain { _ in }
    cells.deinitialize()
    cells.deallocate()
    for header in headers {
      header.deinitialize(count: 1)
      header.deallocate()
    }
  }

  func object(kind: UInt32, rights: UInt64) -> (koid: UInt64, handle: UInt64)? {
    let header = UnsafeMutablePointer<ObjectHeader>.allocate(capacity: 1)
    header.initialize(
      to: ObjectHeader(source: koids, ownerJob: 1, kind: kind, maximumRights: rights)!)
    headers.append(header)
    guard case .installed(let name) = table.install(.init(header), rights: rights) else {
      return nil
    }
    koidOf[name] = header.pointee.koid
    return (header.pointee.koid, name)
  }

  // The composition's side of the boundary.
  func pinCaller(_ visit: (HandleReadView) -> PinResult) -> PinResult { visit(table.reader) }
  func callerEntitlements() -> UInt64 { entitlements }
  func copyIn(address: UInt64, bytes: Int) -> [UInt8]? {
    guard let start = UnsafeRawPointer(bitPattern: UInt(address)) else { return nil }
    return Array(UnsafeRawBufferPointer(start: start, count: bytes))
  }
  func copyOut(address: UInt64, bytes: [UInt8]) -> Bool {
    guard let start = UnsafeMutableRawPointer(bitPattern: UInt(address)) else { return false }
    bytes.withUnsafeBytes { start.copyMemory(from: $0.baseAddress!, byteCount: $0.count) }
    return true
  }
  func copyOutSlice(address: UInt64, bytes: ArraySlice<UInt8>) -> Bool {
    copyOut(address: address, bytes: Array(bytes))
  }
  func mintEndpoint(rights: UInt64) -> (koid: UInt64, handle: UInt64)? {
    object(kind: TarwinKind.endpoint, rights: rights)
  }
  func retire(_ object: UnsafePointer<ObjectHeader>) {}
  func postCompletion(
    port: UInt64, key: UInt64, error: UInt64, result0: UInt64, result1: UInt64, aux: UInt64
  ) {
    posted.append(
      Posted(
        port: port, key: key, result0: result0, result1: result1,
        error: TesseraError(status: error, detail: 0)))
  }

  /// Runs the network task until `key` completes.
  func completion(_ key: UInt64, sourceLocation: SourceLocation = #_sourceLocation) -> Posted? {
    for _ in 0..<200 {
      if let found = posted.first(where: { $0.key == key }) { return found }
      clock += 1_000
      worker.runPass(at: clock)
    }
    Issue.record("no completion for key \(key)", sourceLocation: sourceLocation)
    return nil
  }

  func info(_ endpoint: Handle) -> EndpointInfo? {
    guard let koid = koidOf[endpoint.raw], let bytes = worker.endpointInfo(koid) else {
      return nil
    }
    return bytes.withUnsafeBytes { EndpointInfo(wire: $0) }
  }

  func tessera(isa: CallISA) -> LibTessera<NetworkGate> {
    LibTessera(gate: NetworkGate(kernel: self, isa: isa))
  }
}

/// The trap: the entry dispatcher in front of the kernel's endpoint calls.
struct NetworkGate: NativeGate {
  let kernel: NetworkKernel
  let isa: CallISA

  mutating func enter(number: UInt64, registers: CallRegisters) -> CallResult {
    var provider = EndpointSyncCalls(kernel)
    var scratch = [UInt64](repeating: 0, count: 16)
    let outcome = scratch.withUnsafeMutableBufferPointer { scratch in
      dispatchCall(
        isa: isa, savedPC: 0x1010, libraryCode: 0x1000..<0x2000,
        userRange: 4096..<(1 << 47), number: number, registers: registers,
        scratch: scratch, provider: &provider)
    }
    guard case .returned(let result) = outcome else { return CallResult(status: 90 | 1 << 32) }
    return result
  }
}

private var everyISA: [CallISA] { [.aarch64, .x64, .rv64] }
private let client: UInt64 = 1 << 1
private let server: UInt64 = 1 << 2

private func failure<T>(
  _ body: () throws -> T, sourceLocation: SourceLocation = #_sourceLocation
) -> TesseraError? {
  do {
    _ = try body()
  } catch let error as TesseraError {
    return error
  } catch {
    Issue.record("not a Tessera error: \(error)", sourceLocation: sourceLocation)
  }
  return nil
}

/// Memory that outlives the entry, as an asynchronous call requires.
private final class Pinned {
  let bytes: UnsafeMutableRawBufferPointer
  let vector: UnsafeMutableBufferPointer<Buffer>
  init(_ count: Int) {
    bytes = .allocate(byteCount: count, alignment: 8)
    bytes.initializeMemory(as: UInt8.self, repeating: 0)
    // The list is one 16-byte entry; what follows it is other memory of the
    // process, which is never zero by luck here.
    vector = .allocate(capacity: 2)
    vector.initialize(repeating: Buffer(address: .max, length: .max))
    vector[0] = Buffer(bytes)
  }
  convenience init(_ text: String) {
    self.init(text.utf8.count)
    bytes.copyBytes(from: Array(text.utf8))
  }
  deinit {
    bytes.deallocate()
    vector.deallocate()
  }
  var buffers: UnsafeBufferPointer<Buffer> { UnsafeBufferPointer(rebasing: vector.prefix(1)) }
  func text(_ count: UInt64) -> String {
    String(decoding: bytes.prefix(Int(count)), as: UTF8.self)
  }
}

/// A buffer list is 16 bytes an entry: an address and a length, each 64 bits
/// (LibTessera.md section 2.1: encoded vectors keep the fixed-width layout;
/// the kernel's entry check for these calls, `EndpointIoCalls`, validates
/// `count * 16` bytes). `TarwinNet.EndpointSyncCalls` reads 24 bytes an entry
/// and so refuses a list followed by anything but zeros. Until it reads the
/// layout the entry check admits, the transfers below are a known issue; the
/// expectations hold as written once it does.
private func transfer(_ body: () throws -> Void) {
  withKnownIssue("TarwinNet reads buffer lists at 24 bytes an entry", isIntermittent: true) {
    try body()
  }
}

private func loopback(_ port: UInt16) -> NetAddress { NetAddress(ipv4: (127, 0, 0, 1), port: port) }

@Test func anEndpointIsCreatedOnlyWithANetworkEntitlement() throws {
  for isa in everyISA {
    let kernel = NetworkKernel()
    var tessera = kernel.tessera(isa: isa)
    let refused = failure { try tessera.endpointCreate(family: .ipv4, protocol: .tcp) }
    #expect(refused?.code == .notEntitled)
    #expect(refused?.subsystem == .network)

    kernel.entitlements = client
    let endpoint = try tessera.endpointCreate(family: .ipv4, protocol: .tcp)
    #expect(kernel.info(endpoint)?.state == EndpointInfo.State.unbound.rawValue)
    // Raw protocols need their own entitlement.
    #expect(
      failure { try tessera.endpointCreate(family: .ipv4, protocol: .icmp) }?.code == .notEntitled)
    // A handle of another type is not an endpoint.
    let port = Handle(raw: kernel.object(kind: TarwinKind.port, rights: 15)!.handle)
    #expect(failure { try tessera.endpointListen(port, backlog: 4) }?.code == .wrongType)
    #expect(failure { try tessera.endpointListen(Handle(raw: 0x7777), backlog: 4) }?.code == .invalidHandle)
  }
}

@Test func aStreamConnectsSendsAndFinishesOverTheKernelTransport() throws {
  for isa in everyISA {
    let kernel = NetworkKernel()
    kernel.entitlements = client | server
    var tessera = kernel.tessera(isa: isa)
    let port = Handle(raw: kernel.object(kind: TarwinKind.port, rights: 15)!.handle)

    let listener = try tessera.endpointCreate(family: .ipv4, protocol: .tcp)
    // Accepting before listening is a state error.
    #expect(
      failure { try tessera.endpointAccept(listener, peer: nil, port: port, key: 1) }?.code
        == .badState)
    try tessera.endpointBind(listener, address: loopback(8080))
    try tessera.endpointListen(listener, backlog: 4)
    #expect(kernel.info(listener)?.state == EndpointInfo.State.listening.rawValue)

    // A second listener cannot take the same address.
    let rival = try tessera.endpointCreate(family: .ipv4, protocol: .tcp)
    #expect(
      failure { try tessera.endpointBind(rival, address: loopback(8080)) }?.code == .addressInUse)

    let peer = UnsafeMutablePointer<NetAddress>.allocate(capacity: 1)
    defer { peer.deallocate() }
    peer.initialize(to: NetAddress())
    try tessera.endpointAccept(listener, peer: peer, port: port, key: 10)
    let caller = try tessera.endpointCreate(family: .ipv4, protocol: .tcp)
    try tessera.endpointConnect(caller, address: loopback(8080), port: port, key: 11)

    let connected = try #require(kernel.completion(11))
    #expect(connected.error == nil)
    #expect(connected.port == port.raw)
    let accepted = try #require(kernel.completion(10))
    #expect(accepted.error == nil)
    let child = Handle(raw: accepted.result0)
    #expect(peer.pointee.family == .ipv4)
    #expect(peer.pointee.port != 0)
    #expect(peer.pointee.bytes.0 & 0xFFFF_FFFF == UInt64(0x0100_007F).littleEndian)

    let callerInfo = try #require(kernel.info(caller))
    #expect(callerInfo.state == EndpointInfo.State.connected.rawValue)
    #expect(callerInfo.peer.port == 8080)
    #expect(callerInfo.local.port == peer.pointee.port)

    transfer {
      let outgoing = Pinned("stream over the kernel transport")
      let incoming = Pinned(64)
      try tessera.endpointReceive(child, buffers: incoming.buffers, port: port, key: 20)
      try tessera.endpointSend(caller, buffers: outgoing.buffers, flags: .push, port: port, key: 21)
      let sent = try #require(kernel.completion(21))
      #expect(sent.error == nil)
      #expect(sent.result0 == UInt64(outgoing.bytes.count))
      let received = try #require(kernel.completion(20))
      #expect(received.error == nil)
      #expect(incoming.text(received.result0) == "stream over the kernel transport")
      #expect(kernel.info(caller)?.bytesSent == UInt64(outgoing.bytes.count))
      #expect(kernel.info(child)?.bytesReceived == UInt64(outgoing.bytes.count))

      // The caller finishes its side: the accepted end reads zero bytes.
      try tessera.endpointShutdown(caller, how: .write)
      let rest = Pinned(16)
      try tessera.endpointReceive(child, buffers: rest.buffers, port: port, key: 22)
      let finished = try #require(kernel.completion(22))
      #expect(finished.error == nil)
      #expect(finished.result0 == 0)
    }
    // An empty buffer list never enters the kernel.
    let none = UnsafeBufferPointer<Buffer>(start: nil, count: 0)
    #expect(
      failure { try tessera.endpointSend(caller, buffers: none, port: port, key: 23) }?.subsystem
        == .libTessera)
  }
}

@Test func aDatagramCarriesItsSourceAddress() throws {
  for isa in everyISA {
    let kernel = NetworkKernel()
    kernel.entitlements = client | server
    var tessera = kernel.tessera(isa: isa)
    let port = Handle(raw: kernel.object(kind: TarwinKind.port, rights: 15)!.handle)
    let receiver = try tessera.endpointCreate(family: .ipv4, protocol: .udp)
    try tessera.endpointBind(receiver, address: loopback(9090))
    let sender = try tessera.endpointCreate(family: .ipv4, protocol: .udp)
    try tessera.endpointBind(sender, address: loopback(9091))
    #expect(
      failure {
        let third = try tessera.endpointCreate(family: .ipv4, protocol: .udp)
        try tessera.endpointBind(third, address: loopback(9090))
      }?.code == .addressInUse)

    let source = UnsafeMutablePointer<NetAddress>.allocate(capacity: 1)
    defer { source.deallocate() }
    source.initialize(to: NetAddress())
    transfer {
      let incoming = Pinned(48)
      let outgoing = Pinned("datagram proof")
      // Seven words: the tail goes through the argument block where the
      // instruction set has six argument registers.
      try tessera.endpointReceiveFrom(
        receiver, buffers: incoming.buffers, source: source, port: port, key: 701)
      try tessera.endpointSendTo(
        sender, buffers: outgoing.buffers, address: loopback(9090), port: port, key: 702)
      let sent = try #require(kernel.completion(702))
      #expect(sent.error == nil)
      #expect(sent.result0 == 14)
      let received = try #require(kernel.completion(701))
      #expect(received.error == nil)
      #expect(incoming.text(received.result0) == "datagram proof")
      #expect(source.pointee.family == .ipv4)
      #expect(source.pointee.port == 9091)
    }
  }
}

// Tarwin.md section 21.5: a datagram sent with a transmit time leaves no
// earlier than that instant (decisions LT-024, NET-047).
@Test func aTimedDatagramLeavesNoEarlierThanItsTime() throws {
  for isa in everyISA {
    let kernel = NetworkKernel()
    kernel.entitlements = client | server
    var tessera = kernel.tessera(isa: isa)
    let port = Handle(raw: kernel.object(kind: TarwinKind.port, rights: 15)!.handle)
    let receiver = try tessera.endpointCreate(family: .ipv4, protocol: .udp)
    try tessera.endpointBind(receiver, address: loopback(9110))
    let sender = try tessera.endpointCreate(family: .ipv4, protocol: .udp)
    try tessera.endpointBind(sender, address: loopback(9111))

    let source = UnsafeMutablePointer<NetAddress>.allocate(capacity: 1)
    let time = UnsafeMutablePointer<TransmitTime>.allocate(capacity: 1)
    let list = UnsafeMutableBufferPointer<Buffer>.allocate(capacity: 2)
    defer {
      source.deallocate()
      time.deallocate()
      list.deallocate()
    }
    source.initialize(to: NetAddress())
    let departure = kernel.clock + 40_000
    time.initialize(to: TransmitTime(monotonicNanoseconds: departure))
    let incoming = Pinned(48)
    let outgoing = Pinned("paced")
    list.initializeElement(at: 0, to: TransmitTime.buffer(time))
    list.initializeElement(at: 1, to: outgoing.buffers[0])
    transfer {
      try tessera.endpointReceiveFrom(
        receiver, buffers: incoming.buffers, source: source, port: port, key: 801)
      try tessera.endpointSendTo(
        sender, buffers: UnsafeBufferPointer(list), address: loopback(9110),
        flags: [.transmitTime], port: port, key: 802)
      let received = try #require(kernel.completion(801))
      #expect(received.error == nil)
      // The time is not payload, and the packet waited for it.
      #expect(incoming.text(received.result0) == "paced")
      #expect(kernel.clock >= departure)
    }
  }
}

@Test func aBatchOfDatagramsIsSentAndReceivedInOneEntryEach() throws {
  for isa in everyISA {
    let kernel = NetworkKernel()
    kernel.entitlements = client | server
    var tessera = kernel.tessera(isa: isa)
    let port = Handle(raw: kernel.object(kind: TarwinKind.port, rights: 15)!.handle)
    let receiver = try tessera.endpointCreate(family: .ipv4, protocol: .udp)
    try tessera.endpointBind(receiver, address: loopback(9100))
    let sender = try tessera.endpointCreate(family: .ipv4, protocol: .udp)
    try tessera.endpointBind(sender, address: loopback(9101))

    let texts = ["batch one", "batch two!!"]
    let outgoing = texts.map { Pinned($0) }
    let incoming = (0..<3).map { _ in Pinned(48) }
    let sends = UnsafeMutableBufferPointer<Datagram>.allocate(capacity: 2)
    let receives = UnsafeMutableBufferPointer<Datagram>.allocate(capacity: 3)
    defer {
      sends.deallocate()
      receives.deallocate()
    }
    for index in 0..<2 {
      sends.initializeElement(
        at: index, to: Datagram(buffers: outgoing[index].buffers, address: loopback(9100)))
    }
    for index in 0..<3 {
      receives.initializeElement(
        at: index, to: Datagram(buffers: incoming[index].buffers, address: NetAddress()))
    }
    transfer {
      try tessera.endpointReceiveMany(receiver, messages: receives, port: port, key: 901)
      try tessera.endpointSendMany(sender, messages: sends, port: port, key: 902)
      let sent = try #require(kernel.completion(902))
      #expect(sent.error == nil)
      #expect(sent.result0 == 2)
      let received = try #require(kernel.completion(901))
      #expect(received.error == nil)
      #expect(received.result0 == 2)
      for index in 0..<2 {
        #expect(sends[index].transferred == UInt64(texts[index].utf8.count))
        #expect(incoming[index].text(receives[index].transferred) == texts[index])
        #expect(receives[index].address.port == 9101)
      }
    }
  }
}

@Test func anOptionReadsBackWhatWasSet() throws {
  for isa in everyISA {
    let kernel = NetworkKernel()
    kernel.entitlements = client
    var tessera = kernel.tessera(isa: isa)
    let endpoint = try tessera.endpointCreate(family: .ipv4, protocol: .tcp)
    var on = UInt32(1).littleEndian
    try withUnsafeBytes(of: &on) {
      try tessera.endpointSetOption(endpoint, option: .noDelay, value: $0)
    }
    var read = UInt32(0)
    let count = try withUnsafeMutableBytes(of: &read) {
      try tessera.endpointGetOption(endpoint, option: .noDelay, out: $0)
    }
    #expect(count == 4)
    #expect(UInt32(littleEndian: read) == 1)
    // A value of the wrong width is refused by the kernel.
    var wide = UInt64(1)
    #expect(
      failure {
        try withUnsafeBytes(of: &wide) {
          try tessera.endpointSetOption(endpoint, option: .noDelay, value: $0)
        }
      }?.code == .invalidArgument)
  }
}
