import LibTesseraNative
import LibTesseraTarwin
import Synchronization
import TarwinABI
import TarwinIPC
import TarwinIPCObservers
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
  // The port whose submission ring carries endpoint operations (NET-060).
  static let ringPort: UInt64 = 900
  let ringSlab = UnsafeMutableBufferPointer<PortSlot>.allocate(capacity: 32)
  let ringQueue = UnsafeMutablePointer<CompletionPort>.allocate(capacity: 1)
  let ringOperations = EndpointRingOperations()
  var ringWakes = 0
  /// Kernel entries made through the gate.
  var gateEntries = 0

  init() {
    ringSlab.initialize(repeating: PortSlot())
    ringQueue.initialize(to: CompletionPort(storage: ringSlab)!)
    worker = NetWorker(
      capacity: 8, interface: 1, epoch: 1, entropy: { (77, nil) },
      interfaceName: Array("lo".utf8), loopback: true)
    worker.updateInterfaceAddresses([
      InterfaceAddress(family: .v4, bytes: [127, 0, 0, 1], prefixLength: 8)!
    ])
    table = HandleTable(storage: cells, salt: 5)!
  }

  deinit {
    ringQueue.deinitialize(count: 1)
    ringQueue.deallocate()
    ringSlab.deinitialize()
    ringSlab.deallocate()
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
    kernel.gateEntries += 1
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
/// (LT-023), which is what the kernel's entry check (`EndpointIoCalls`) and
/// its reader (`TarwinNet.EndpointSyncCalls`, NET-059) both take. `Pinned`
/// follows its one entry with memory that is not zero, so a reader with any
/// other stride refuses or misreads the list.
private func transfer(_ body: () throws -> Void) rethrows { try body() }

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

    try transfer {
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
    try transfer {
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
    try transfer {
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
    try transfer {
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
    // A u32-shaped option of the wrong width is a local wire-shape refusal:
    // no kernel entry is made for it.
    let entries = kernel.gateEntries
    var wide = UInt64(1)
    #expect(
      failure {
        try withUnsafeBytes(of: &wide) {
          try tessera.endpointSetOption(endpoint, option: .noDelay, value: $0)
        }
      }?.code == .invalidArgument)
    #expect(kernel.gateEntries == entries)

    // The keep-alive selectors are public typed options of the same u32
    // contract, and the production kernel state reads back what was set.
    var probes = UInt32(7).littleEndian
    try withUnsafeBytes(of: &probes) {
      try tessera.endpointSetOption(endpoint, option: .keepAliveCount, value: $0)
    }
    var readProbes = UInt32(0)
    let probeBytes = try withUnsafeMutableBytes(of: &readProbes) {
      try tessera.endpointGetOption(endpoint, option: .keepAliveCount, out: $0)
    }
    #expect(probeBytes == 4)
    #expect(UInt32(littleEndian: readProbes) == 7)
  }
}

@Test func variableEndpointOptionsKeepTheirExactWireShapes() throws {
  for isa in everyISA {
    let kernel = NetworkKernel()
    kernel.entitlements = client
    var tessera = kernel.tessera(isa: isa)
    let endpoint = try tessera.endpointCreate(family: .ipv4, protocol: .udp)

    // BindToInterface is the one string-valued option. The loopback worker's
    // exact name round-trips through the production endpoint decoder.
    let interfaceName = Array("lo".utf8)
    try interfaceName.withUnsafeBytes {
      try tessera.endpointSetOption(endpoint, option: .bindToInterface, value: $0)
    }
    var interfaceOut = [UInt8](repeating: 0, count: 8)
    let interfaceBytes = try interfaceOut.withUnsafeMutableBytes {
      try tessera.endpointGetOption(endpoint, option: .bindToInterface, out: $0)
    }
    #expect(Array(interfaceOut.prefix(interfaceBytes)) == interfaceName)

    // Malformed UTF-8 and a NetAddress without its trailing interface word
    // are malformed option values, so neither enters the kernel.
    let malformedName: [UInt8] = [0xC0, 0xAF]
    let entries = kernel.gateEntries
    #expect(
      failure {
        try malformedName.withUnsafeBytes {
          try tessera.endpointSetOption(endpoint, option: .bindToInterface, value: $0)
        }
      }?.code == .invalidArgument)
    var group = NetAddress(ipv4: (224, 0, 0, 1), port: 0)
    #expect(
      failure {
        try withUnsafeBytes(of: &group) {
          try tessera.endpointSetOption(endpoint, option: .multicastJoin, value: $0)
        }
      }?.code == .invalidArgument)
    #expect(kernel.gateEntries == entries)

    // Exactly NetAddress + interface reaches the kernel decoder. The test
    // worker's interface number is 1, so membership is actually joined.
    let membership = UnsafeMutableRawBufferPointer.allocate(
      byteCount: NetAddress.byteCount + 4, alignment: 8)
    defer { membership.deallocate() }
    withUnsafeBytes(of: &group) { membership.copyMemory(from: $0) }
    var interface = UInt32(1).littleEndian
    withUnsafeBytes(of: &interface) {
      membership.baseAddress!.advanced(by: NetAddress.byteCount)
        .copyMemory(from: $0.baseAddress!, byteCount: 4)
    }
    let admitted = kernel.gateEntries
    try tessera.endpointSetOption(
      endpoint, option: .multicastJoin, value: UnsafeRawBufferPointer(membership))
    #expect(kernel.gateEntries == admitted + 1)
  }
}

@Test func undefinedEndpointFlagsAndOptionWidthsNeverEnterTheKernel() throws {
  for isa in everyISA {
    let kernel = NetworkKernel()
    kernel.entitlements = client
    var tessera = kernel.tessera(isa: isa)
    let endpoint = try tessera.endpointCreate(family: .ipv4, protocol: .udp)
    let port = Handle(raw: kernel.object(kind: TarwinKind.port, rights: 15)!.handle)
    let payload = Pinned("x")
    let entries = kernel.gateEntries

    #expect(
      failure {
        try tessera.endpointSend(
          endpoint, buffers: payload.buffers, flags: SendFlags(rawValue: 1 << 7), port: port,
          key: 1)
      }?.code == .invalidArgument)
    #expect(
      failure {
        try tessera.endpointReceive(
          endpoint, buffers: payload.buffers, flags: ReceiveFlags(rawValue: 1 << 7), port: port,
          key: 2)
      }?.code == .invalidArgument)
    #expect(
      failure {
        try tessera.endpointCreate(
          family: .ipv4, protocol: .udp, options: EndpointOptions(rawValue: 1 << 7))
      }?.code == .invalidArgument)
    #expect(kernel.gateEntries == entries)
  }
}

// Section 21.2, "Operations are submitted through port rings": LibTessera
// writes endpoint operations to a port's submission ring, the kernel's
// reader and interpreter take them from the same memory, and the kernel's
// carrier for endpoint operations (`EndpointRingCalls`, NET-060) runs them
// on the loopback worker. No operation below enters the kernel through the
// gate, and none posts to a port handle: each ends as a completion of the
// ring's own port.

extension NetworkKernel: EndpointRingContext {
  func withLockedRingPort(_ port: UInt64, _ visit: (inout CompletionPort) -> Void) {
    guard port == Self.ringPort else { return }
    visit(&ringQueue.pointee)
  }
  func wakeRingPort(_ port: UInt64, count: Int) { ringWakes += count }
  func ringNow() -> UInt64 { clock }
}

/// The ring interpreter's backend: endpoint calls go to the kernel's
/// carrier; the test submits nothing else.
private struct EndpointRingBackend: PortRingBackend, PortNotifications, ~Copyable {
  let kernel: NetworkKernel

  mutating func waitSignal(
    process: UInt64, object: UInt64, mask: UInt32, mode: SignalWaitMode, key: UInt64,
    table: inout HandleTable, at now: UInt64, port: UInt64, queue: inout CompletionPort
  ) -> SignalRingArmResult { SignalRingArmResult(status: .invalidHandle, wake: 0) }
  mutating func setTimer(
    process: UInt64, object: UInt64, first: UInt64, period: UInt64, slack: UInt64, wake: Bool,
    key: UInt64, table: inout HandleTable, at now: UInt64, port: UInt64,
    queue: inout CompletionPort
  ) -> TimerArmResult { .invalidHandle }
  mutating func writeChannel(
    process: UInt64, object: UInt64, message: ChannelMessageSubmission, key: UInt64,
    table: inout HandleTable, at now: UInt64
  ) -> RingOperationOutcome { .failure(2) }
  mutating func readChannel(
    process: UInt64, object: UInt64, message: ChannelMessageSubmission, key: UInt64,
    table: inout HandleTable, at now: UInt64
  ) -> RingOperationOutcome { .failure(2) }
  mutating func callChannel(
    process: UInt64, object: UInt64, parameterBlock: UInt64, deadline: UInt64, key: UInt64,
    table: inout HandleTable, at now: UInt64, port: UInt64, queue: inout CompletionPort
  ) -> RingOperationOutcome { .failure(2) }
  mutating func submitCall(
    process: UInt64, call: PortCallSubmission, table: inout HandleTable, at now: UInt64,
    port: UInt64, queue: inout CompletionPort
  ) -> RingCallOutcome {
    var carrier = EndpointRingCalls(context: kernel, operations: kernel.ringOperations)
    return carrier.submitCall(
      process: process, call: call, table: &table, at: now, port: port, queue: &queue)
  }
  mutating func portEvent(_ event: PortQueueEvent) {}
  mutating func wakeOne(port: UInt64) {}
  mutating func scheduleCancel(port: UInt64, source: UInt64, operation: PortOperation) {}
}

/// The submission ring of the kernel's ring port: the memory both sides
/// share, LibTessera's writer and the kernel's reader and interpreter.
private final class EndpointRing {
  let kernel: NetworkKernel
  let memory: UnsafeMutableRawBufferPointer
  var reader: PortSubmissions
  var work: CorePortRingWork<EndpointRingBackend>
  var writer: SubmissionRing
  var completions: [UInt64: PortPacket] = [:]

  init(_ kernel: NetworkKernel) {
    self.kernel = kernel
    memory = .allocate(byteCount: 4096 + 2 * 64 * 64, alignment: 4096)
    let words = RingMapping(initializing: memory, count: 64, stride: 64)!.storage
    reader = PortSubmissions(fresh: words)!
    work = CorePortRingWork(backend: EndpointRingBackend(kernel: kernel))
    writer = SubmissionRing(fresh: words)!
  }

  deinit { memory.deallocate() }

  /// What a thread entering the port does: the kernel takes the records,
  /// then carries out the work its turn parked.
  func enter() {
    _ = reader.drain(budget: 64) { record in
      work.capture(
        process: 1, port: NetworkKernel.ringPort, record: record, table: &kernel.table,
        at: kernel.clock, queue: &kernel.ringQueue.pointee)
    }
    let carrier = EndpointRingCalls(context: kernel, operations: kernel.ringOperations)
    var holding = false
    while let parked = kernel.ringQueue.pointee.takeDeferred(holding: holding) {
      holding = true
      carrier.carryOut(parked, port: NetworkKernel.ringPort)
    }
  }

  /// Runs the network task until the operation submitted with `key` has
  /// completed on the ring's port.
  func completion(
    _ key: UInt64, sourceLocation: SourceLocation = #_sourceLocation
  ) -> PortPacket? {
    for _ in 0..<200 {
      while let packet = kernel.ringQueue.pointee.take() { completions[packet.key] = packet }
      if let found = completions[key] { return found }
      kernel.clock += 1_000
      kernel.worker.runPass(at: kernel.clock)
    }
    Issue.record("no ring completion for key \(key)", sourceLocation: sourceLocation)
    return nil
  }
}

@Test func aStreamIsAcceptedConnectedAndCarriedThroughThePortRing() throws {
  let kernel = NetworkKernel()
  kernel.entitlements = client | server
  var tessera = kernel.tessera(isa: .aarch64)
  let ring = EndpointRing(kernel)

  let listener = try tessera.endpointCreate(family: .ipv4, protocol: .tcp)
  try tessera.endpointBind(listener, address: loopback(8180))
  try tessera.endpointListen(listener, backlog: 4)
  let caller = try tessera.endpointCreate(family: .ipv4, protocol: .tcp)
  let entries = kernel.gateEntries

  let addresses = UnsafeMutablePointer<NetAddress>.allocate(capacity: 2)
  defer { addresses.deallocate() }
  addresses.initialize(to: NetAddress())
  (addresses + 1).initialize(to: loopback(8180))
  try ring.writer.endpointAccept(listener, peer: addresses, key: 10)
  try ring.writer.endpointConnect(caller, address: addresses + 1, key: 11)
  // Nothing has happened until the kernel reads the ring.
  #expect(kernel.info(caller)?.state == EndpointInfo.State.unbound.rawValue)
  ring.enter()

  let connected = try #require(ring.completion(11))
  #expect(connected.error == 0)
  #expect(connected.kind == endpointCompletionKind)
  let accepted = try #require(ring.completion(10))
  #expect(accepted.error == 0)
  let child = Handle(raw: accepted.result0)
  #expect(kernel.info(child)?.state == EndpointInfo.State.connected.rawValue)
  #expect(addresses.pointee.family == .ipv4)
  #expect(addresses.pointee.port == kernel.info(caller)?.local.port)

  let outgoing = Pinned("stream through the port ring")
  let incoming = Pinned(64)
  try ring.writer.endpointReceive(child, buffers: incoming.buffers, key: 20)
  try ring.writer.endpointSend(caller, buffers: outgoing.buffers, flags: .push, key: 21)
  ring.enter()
  let sent = try #require(ring.completion(21))
  #expect(sent.error == 0)
  #expect(sent.result0 == UInt64(outgoing.bytes.count))
  let received = try #require(ring.completion(20))
  #expect(received.error == 0)
  #expect(incoming.text(received.result0) == "stream through the port ring")

  // The ring's operations never used the gate or a port handle.
  #expect(kernel.gateEntries == entries)
  #expect(kernel.posted.isEmpty)
  #expect(kernel.ringOperations.outstanding == 0)
}

@Test func aDatagramIsSentAndReceivedWithItsAddressesThroughThePortRing() throws {
  let kernel = NetworkKernel()
  kernel.entitlements = client | server
  var tessera = kernel.tessera(isa: .x64)
  let ring = EndpointRing(kernel)
  let receiver = try tessera.endpointCreate(family: .ipv4, protocol: .udp)
  try tessera.endpointBind(receiver, address: loopback(9190))
  let sender = try tessera.endpointCreate(family: .ipv4, protocol: .udp)
  try tessera.endpointBind(sender, address: loopback(9191))

  let addresses = UnsafeMutablePointer<NetAddress>.allocate(capacity: 2)
  defer { addresses.deallocate() }
  addresses.initialize(to: NetAddress())
  (addresses + 1).initialize(to: loopback(9190))
  let incoming = Pinned(48)
  let outgoing = Pinned("datagram by ring")
  try ring.writer.endpointReceiveFrom(
    receiver, buffers: incoming.buffers, source: addresses, key: 701)
  try ring.writer.endpointSendTo(
    sender, buffers: outgoing.buffers, address: addresses + 1, key: 702)
  ring.enter()
  let sent = try #require(ring.completion(702))
  #expect(sent.error == 0)
  #expect(sent.result0 == UInt64(outgoing.bytes.count))
  let received = try #require(ring.completion(701))
  #expect(received.error == 0)
  #expect(incoming.text(received.result0) == "datagram by ring")
  #expect(addresses.pointee.family == .ipv4)
  #expect(addresses.pointee.port == 9191)

  // A batch each way.
  let texts = ["ring batch one", "ring batch two!"]
  let batch = texts.map { Pinned($0) }
  let slots = (0..<3).map { _ in Pinned(48) }
  let sends = UnsafeMutableBufferPointer<Datagram>.allocate(capacity: 2)
  let receives = UnsafeMutableBufferPointer<Datagram>.allocate(capacity: 3)
  defer {
    sends.deallocate()
    receives.deallocate()
  }
  for index in 0..<2 {
    sends.initializeElement(
      at: index, to: Datagram(buffers: batch[index].buffers, address: loopback(9190)))
  }
  for index in 0..<3 {
    receives.initializeElement(
      at: index, to: Datagram(buffers: slots[index].buffers, address: NetAddress()))
  }
  try ring.writer.endpointReceiveMany(receiver, messages: receives, key: 901)
  try ring.writer.endpointSendMany(sender, messages: sends, key: 902)
  ring.enter()
  #expect(try #require(ring.completion(902)).result0 == 2)
  let many = try #require(ring.completion(901))
  #expect(many.error == 0)
  #expect(many.result0 == 2)
  for index in 0..<2 {
    #expect(slots[index].text(receives[index].transferred) == texts[index])
    #expect(receives[index].address.port == 9191)
  }
  #expect(kernel.posted.isEmpty)
}

@Test func aRingOperationTheKernelRefusesCompletesWithTheRefusal() throws {
  let kernel = NetworkKernel()
  kernel.entitlements = client | server
  var tessera = kernel.tessera(isa: .rv64)
  let ring = EndpointRing(kernel)
  let endpoint = try tessera.endpointCreate(family: .ipv4, protocol: .tcp)
  let other = Handle(raw: kernel.object(kind: TarwinKind.port, rights: 15)!.handle)
  let remote = UnsafeMutablePointer<NetAddress>.allocate(capacity: 1)
  defer { remote.deallocate() }
  remote.initialize(to: loopback(8190))
  let incoming = Pinned(16)

  // A handle of another type, a handle that names nothing, and a receive on
  // a stream that is not connected: each is the call's own refusal, and it
  // arrives as the operation's completion.
  try ring.writer.endpointConnect(other, address: remote, key: 1)
  try ring.writer.endpointConnect(Handle(raw: 0x7777), address: remote, key: 2)
  try ring.writer.endpointReceive(endpoint, buffers: incoming.buffers, key: 3)
  ring.enter()
  let wrongType = try #require(ring.completion(1))
  #expect(TesseraError(status: UInt64(wrongType.error), detail: 0)?.code == .wrongType)
  let invalid = try #require(ring.completion(2))
  #expect(TesseraError(status: UInt64(invalid.error), detail: 0)?.code == .invalidHandle)
  let unconnected = try #require(ring.completion(3))
  let synchronous = failure {
    try tessera.endpointReceive(endpoint, buffers: incoming.buffers, port: other, key: 4)
  }
  #expect(synchronous != nil)
  #expect(TesseraError(status: UInt64(unconnected.error), detail: 0)?.code == synchronous?.code)
  #expect(kernel.ringOperations.outstanding == 0)

  // What LibTessera refuses before a trap it refuses before a record too.
  let none = UnsafeBufferPointer<Buffer>(start: nil, count: 0)
  #expect(failure { try ring.writer.endpointSendTo(endpoint, buffers: none, address: remote, key: 5) }?.code == .invalidArgument)
  #expect(failure { try ring.writer.endpointReceiveFrom(endpoint, buffers: none, source: remote, key: 6) }?.code == .invalidArgument)
  ring.enter()
  #expect(kernel.ringQueue.pointee.take() == nil)
}
