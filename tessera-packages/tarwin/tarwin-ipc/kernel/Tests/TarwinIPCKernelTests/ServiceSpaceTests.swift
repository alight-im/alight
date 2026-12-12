import Foundation
import TarwinABI
import TarwinChannelCalls
import TarwinIPC
import TarwinIPCChannels
import TarwinIPCKernel
import TarwinObject
import TarwinSched
import TarwinSchedKernel
import XCTest

/// A request or a reply in the service wire format: the transaction in the
/// first word, the response mark at byte 16, `fill` from byte 24 on.
func serviceWire(_ transaction: UInt64, response: Bool, byteCount: Int = 64, fill: UInt8 = 0)
  -> [UInt8]
{
  var bytes = [UInt8](repeating: fill, count: max(byteCount, 24))
  for index in 0..<24 { bytes[index] = 0 }
  for index in 0..<8 { bytes[index] = UInt8(truncatingIfNeeded: transaction >> UInt64(index * 8)) }
  if response { bytes[16] = 1 }
  return bytes
}

/// A kernel's synchronous calls on host memory: the channel space, the
/// service space over it and one production scheduler state per CPU. The
/// server is thread 1 of one process, the client thread 2 of another; each
/// test drives the CPUs by hand, as the kernel's call and interrupt paths
/// would.
final class ServiceMachine {
  static let server: UInt64 = 1
  static let client: UInt64 = 2

  let host: Host
  let services: UnsafeMutablePointer<KernelServiceSpace<BootstrapCPU>>
  let cpus: UnsafeMutablePointer<BootstrapCPU>
  let cpuCount: Int
  let graph: UnsafeMutablePointer<WaitPropagation>
  private var storage: [UnsafeMutableRawPointer] = []
  private let tables: UnsafeMutablePointer<KernelServiceTables>
  private let clientTable: UnsafeMutablePointer<HandleTable>
  private let serverTable: UnsafeMutablePointer<HandleTable>

  var now: UInt64 = 10
  var base: [UInt64: UInt8] = [:]
  var inherited: [UInt64: UInt8] = [:]
  /// CPUs the space asked to be sent the service notification.
  var notified: [UInt32] = []
  /// Buffers of the server's Service.receive and the client's Channel.call.
  let serverBytes = UnsafeMutableRawBufferPointer.allocate(byteCount: 512, alignment: 8)
  let serverNames = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: 8)
  let serverSize = UnsafeMutablePointer<ChannelSize>.allocate(capacity: 1)
  let response = UnsafeMutableRawBufferPointer.allocate(byteCount: 512, alignment: 8)
  let responseNames = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: 8)
  let responseSize = UnsafeMutablePointer<ChannelSize>.allocate(capacity: 1)

  private func slab<T: ~Copyable>(_ type: T.Type, _ count: Int) -> UnsafeMutableBufferPointer<T> {
    let buffer = UnsafeMutableBufferPointer<T>.allocate(capacity: count)
    storage.append(UnsafeMutableRawPointer(buffer.baseAddress!))
    return buffer
  }

  /// `waiters` is the per-CPU count of Service.receive parking slots: the
  /// space stripes the waiter slab evenly across its CPUs, so a fixture
  /// parking many receivers on one CPU sizes this rather than the slab.
  init(
    channels: Int = 4, cpus count: Int = 2, bindings: Int = 8, queued: Int = 8, messages: Int = 4,
    waiters: Int = 4
  ) {
    host = Host(channels: channels, messages: messages, queueBytes: 1024)
    cpuCount = count
    cpus = .allocate(capacity: count)
    for index in 0..<count {
      (cpus + index).initialize(to: BootstrapCPU(now: 0, identity: UInt64(index + 1)))
    }
    graph = .allocate(capacity: 1)
    tables = .allocate(capacity: 1)
    services = .allocate(capacity: 1)
    clientTable = .allocate(capacity: 1)
    serverTable = .allocate(capacity: 1)
    let edges = slab(WaitPropagationSlot.self, 64)
    edges.initialize(repeating: WaitPropagationSlot())
    let waiterIndex = slab(Int.self, 64)
    let ownerIndex = slab(Int.self, 64)
    graph.initialize(
      to: WaitPropagation(storage: edges, waiterIndex: waiterIndex, ownerIndex: ownerIndex))
    clientTable.initialize(to: HandleTable(storage: slab(HandleCell.self, 16), salt: 11)!)
    serverTable.initialize(to: HandleTable(storage: slab(HandleCell.self, 16), salt: 12)!)
    services.initialize(
      to: KernelServiceSpace(
        channels: UnsafePointer(host.channels), koids: UnsafePointer(host.koids), tables: tables,
        locals: slab(KernelServiceLocal<BootstrapCPU>.self, count),
        workHeads: slab(Int.self, count),
        bindingSlots: slab(ServiceBindingSlot.self, bindings),
        bindingObjects: slab(ServiceBindingObjectStorage.self, bindings),
        work: slab(KernelServiceWork.self, bindings),
        parkSlots: slab(ServiceParkSlot.self, bindings),
        servingSlots: slab(ServiceParkSlot.self, bindings),
        queuedSlots: slab(QueuedServiceWaitSlot.self, queued),
        waiterSlots: slab(ServiceWaiterSlot<BootstrapCPU>.self, count * waiters),
        activeSlots: slab(ActiveServiceCallSlot<BootstrapCPU>.self, count * 4))!)
    serverNames.initialize(repeating: 0)
    responseNames.initialize(repeating: 0)
    serverSize.initialize(to: ChannelSize())
    responseSize.initialize(to: ChannelSize())
    serverBytes.initializeMemory(as: UInt8.self, repeating: 0xcc)
    response.initializeMemory(as: UInt8.self, repeating: 0xcc)
  }

  deinit {
    clientTable.pointee.drain { _ in }
    serverTable.pointee.drain { _ in }
    for pointer in storage { pointer.deallocate() }
    for pointer in [serverBytes, response] { pointer.deallocate() }
    serverNames.deallocate()
    responseNames.deallocate()
    serverSize.deallocate()
    responseSize.deallocate()
  }

  var space: KernelServiceSpace<BootstrapCPU> {
    _read { yield services.pointee }
  }

  // MARK: Threads

  /// Put the server (the higher class) and the client on their CPUs, ready.
  func threads(server: Int, client: Int) {
    base = [Self.server: SchedClass.interactive, Self.client: SchedClass.background]
    XCTAssertTrue(cpus[server].create(id: Self.server, qos: SchedClass.interactive))
    XCTAssertTrue(cpus[client].create(id: Self.client, qos: SchedClass.background))
    XCTAssertTrue(cpus[server].wake(Self.server, now: 0))
    XCTAssertTrue(cpus[client].wake(Self.client, now: 0))
  }

  /// The thread `cpu` runs after its running thread gives the CPU up.
  @discardableResult
  func pick(_ cpu: Int) -> UInt64 {
    now += 1
    return cpus[cpu].select(now: now, yield: true)
  }

  // MARK: Channels. A handle is the creator's reference to an end.

  struct Channel {
    let a: UnsafePointer<ObjectHeader>
    let b: UnsafePointer<ObjectHeader>
  }

  func channel() -> Channel {
    let slot = host.channels.pointee.create(ownerJob: 1)!
    let ends = host.channels.pointee.ends(of: slot)
    return Channel(a: ends.a, b: ends.b)
  }

  private func drop(_ header: UnsafePointer<ObjectHeader>) {
    if header.pointee.release() == .destroy { _ = host.channels.pointee.destroy(header) }
  }

  /// Close the last handle of an end from `cpu` and settle, as the handle
  /// calls do.
  func close(_ header: UnsafePointer<ObjectHeader>, on cpu: Int) {
    host.channels.pointee.lastHandleClosed(koid: header.pointee.koid)
    drop(header)
    settle(on: cpu)
  }

  func settle(on cpu: Int) {
    var transfers = ChannelWriteNoPageTransfers()
    now += 1
    host.channels.pointee.settle(
      limit: 64, cpu: cpu, transfers: &transfers, retire: { self.drop($0) }, notify: { _ in },
      closed: { header, pair, _ in
        self.services.pointee.endpointClosed(
          header, pair: pair, cpu: &self.cpus[cpu], on: UInt32(cpu), now: self.now,
          retire: { self.drop($0) }, notify: { self.notified.append($0) })
      })
  }

  /// The service notification's handler on `cpu`.
  @discardableResult
  func runWork(on cpu: Int) -> Int {
    now += 1
    let done = services.pointee.runWork(
      cpu: &cpus[cpu], on: UInt32(cpu), now: now, retire: { self.drop($0) },
      notify: { self.notified.append($0) })
    settle(on: cpu)
    return done
  }

  // MARK: The calls

  /// Service.receive on end B by the server thread, running on `cpu`.
  func receive(_ channel: Channel, on cpu: Int, server: UInt64 = ServiceMachine.server)
    -> KernelServiceReceive
  {
    now += 1
    return host.channels.pointee.withPair(channel.b) { pair in
      services.pointee.receive(
        endpoint: channel.b, pair: &pair, server: server, bytes: serverBytes, names: serverNames,
        size: serverSize, table: &serverTable.pointee, cpu: &cpus[cpu], on: UInt32(cpu), now: now,
        graph: &graph.pointee, baseClass: { self.base[$0] },
        apply: {
          self.inherited[$0] = $1
          return true
        }, notify: { _ in })
    }!
  }

  var output: BlockingCallOutput {
    BlockingCallOutput(bytes: response, names: responseNames, size: responseSize)
  }

  /// The blocking Channel.call on end A by `caller`, running on `cpu`.
  func call(
    _ channel: Channel, _ request: [UInt8], on cpu: Int, caller: UInt64 = ServiceMachine.client,
    deadline: UInt64 = .max, direct: Bool = true, peerHeld: Bool = true
  ) -> KernelServiceStart {
    now += 1
    return request.withUnsafeBytes { bytes in
      host.channels.pointee.withPair(channel.a) { pair in
        services.pointee.startCall(
          pair: &pair, from: .a, caller: caller, deadline: deadline,
          message: ServiceMessage(bytes: bytes, names: .init(start: nil, count: 0)),
          output: output, sender: &clientTable.pointee, peer: peerHeld ? serverTable : nil,
          direct: direct, cpu: &cpus[cpu], on: UInt32(cpu), now: now,
          invalidate: { _ in }, retire: { self.drop($0) }, notify: { _ in })
      }!
    }
  }

  /// Service.reply on end B from the server, running on `cpu`.
  func reply(
    _ channel: Channel, _ reply: [UInt8], transaction: UInt64, on cpu: Int, peerHeld: Bool = true
  ) -> KernelServiceReply {
    now += 1
    return reply.withUnsafeBytes { bytes in
      host.channels.pointee.withPair(channel.b) { pair in
        services.pointee.reply(
          endpoint: channel.b, pair: &pair, transaction: transaction,
          message: ServiceMessage(bytes: bytes, names: .init(start: nil, count: 0)),
          sender: &serverTable.pointee, receiver: peerHeld ? clientTable : nil, cpu: &cpus[cpu], on: UInt32(cpu),
          now: now, invalidate: { _ in }, retire: { self.drop($0) }, notify: { _ in })
      }!
    }
  }

  /// The caller's look at its end after it ran again.
  func collect(_ channel: Channel, transaction: UInt64, donated: Bool, deadline: UInt64 = .max)
    -> BlockingCallCollect
  {
    host.channels.pointee.withPair(channel.a) { pair in
      BlockingChannelCall<BootstrapCPU>.collect(
        pair: &pair, at: .a, transaction: transaction, deadline: deadline, now: now,
        donated: donated, output: output, table: &clientTable.pointee, notify: { _ in })
    }!
  }

  func endCall(service: UInt64, transaction: UInt64) {
    services.pointee.endCall(
      service: service, transaction: transaction, graph: &graph.pointee,
      baseClass: { self.base[$0] },
      apply: {
        self.inherited[$0] = $1
        return true
      })
  }

  func directCaller(_ channel: Channel, transaction: UInt64, on cpu: Int) -> UInt64? {
    host.channels.pointee.withPair(channel.b) { pair in
      services.pointee.directCaller(
        endpoint: channel.b, pair: pair, transaction: transaction, on: UInt32(cpu))
    }!
  }

  func parked(_ channel: Channel, on cpu: Int) -> UInt32 {
    host.channels.pointee.withPair(channel.b) { pair in
      services.pointee.parked(endpoint: channel.b, pair: pair, cpu: UInt32(cpu))
    }!
  }
}

final class ServiceSpaceTests: XCTestCase {
  private typealias M = ServiceMachine

  /// The server parks in Service.receive and the client then runs.
  private func parkServer(_ machine: M, _ channel: M.Channel, server cpu: Int, client: Int) {
    XCTAssertEqual(machine.pick(cpu), M.server)
    XCTAssertEqual(machine.receive(channel, on: cpu), .parked)
    XCTAssertEqual(machine.pick(client), M.client)
  }

  func testACallToAParkedReceiverSwitchesToItAndTheReplySwitchesBack() {
    let machine = M()
    machine.threads(server: 0, client: 0)
    let channel = machine.channel()
    parkServer(machine, channel, server: 0, client: 0)
    XCTAssertEqual(machine.space.bindingCount, 1)
    XCTAssertEqual(machine.parked(channel, on: 0), 1)

    let request = serviceWire(41, response: false, fill: 3)
    guard case .started(.switched(transaction: 41), let service, notify: nil) =
      machine.call(channel, request, on: 0)
    else { return XCTFail("the call did not switch") }
    // The server runs on the caller's scheduling context with the request in
    // its message area; nothing went through the channel.
    XCTAssertEqual(machine.cpus[0].running, M.server)
    XCTAssertEqual(machine.cpus[0].charging, M.client)
    XCTAssertEqual(Array(machine.serverBytes[0..<64]), request)
    XCTAssertEqual(machine.serverSize.pointee.bytes, 64)
    XCTAssertEqual(machine.parked(channel, on: 0), 0)
    XCTAssertEqual(machine.space.queuedCount, 0)
    // The reply is owed to the caller, on this CPU only.
    XCTAssertEqual(machine.directCaller(channel, transaction: 41, on: 0), M.client)
    XCTAssertNil(machine.directCaller(channel, transaction: 41, on: 1))
    XCTAssertNil(machine.directCaller(channel, transaction: 40, on: 0))

    let answer = serviceWire(41, response: true, fill: 7)
    XCTAssertEqual(machine.reply(channel, answer, transaction: 41, on: 0), .switched)
    XCTAssertEqual(machine.cpus[0].running, M.client)
    XCTAssertEqual(machine.cpus[0].charging, M.client)
    XCTAssertEqual(machine.collect(channel, transaction: 41, donated: true), .reply(bytes: 64, handles: 0))
    XCTAssertEqual(Array(machine.response[0..<64]), answer)
    machine.endCall(service: service, transaction: 41)
    // Answered once: the transaction is gone.
    XCTAssertEqual(machine.reply(channel, answer, transaction: 41, on: 0), .notFound)
  }

  func testACallWithNoReceiverIsQueuedAndItsServerInheritsTheCallersClass() {
    let machine = M()
    machine.threads(server: 0, client: 0)
    // The client is the more urgent thread here.
    machine.base = [M.server: SchedClass.background, M.client: SchedClass.interactive]
    let channel = machine.channel()
    XCTAssertEqual(machine.pick(0), M.server)
    XCTAssertTrue(machine.cpus[0].sleepRunning(now: machine.now))
    XCTAssertEqual(machine.pick(0), M.client)

    let request = serviceWire(9, response: false, byteCount: 200, fill: 5)
    guard case .started(.blocked(transaction: 9, wake: .none), let service, notify: nil) =
      machine.call(channel, request, on: 0)
    else { return XCTFail("the call was not queued") }
    // The call bound the service: the first Service.receive comes later.
    XCTAssertEqual(machine.space.bindingCount, 1)
    XCTAssertEqual(machine.space.queuedCount, 1)
    XCTAssertEqual(machine.collect(channel, transaction: 9, donated: false), .pending)

    XCTAssertEqual(
      machine.receive(channel, on: 0), .received(transaction: 9, bytes: 200, handles: 0))
    XCTAssertEqual(Array(machine.serverBytes[0..<200]), request)
    XCTAssertEqual(machine.inherited[M.server], SchedClass.interactive)

    let answer = serviceWire(9, response: true, byteCount: 300, fill: 6)
    XCTAssertEqual(machine.reply(channel, answer, transaction: 9, on: 0), .queued(caller: M.client))
    XCTAssertEqual(
      machine.collect(channel, transaction: 9, donated: false), .reply(bytes: 300, handles: 0))
    XCTAssertEqual(Array(machine.response[0..<300]), answer)
    machine.endCall(service: service, transaction: 9)
    XCTAssertEqual(machine.space.queuedCount, 0)
    XCTAssertEqual(machine.inherited[M.server], SchedClass.background)
  }

  func testAReceiverParkedOnAnotherCPUIsWokenByThatCPU() {
    let machine = M()
    machine.threads(server: 1, client: 0)
    let channel = machine.channel()
    parkServer(machine, channel, server: 1, client: 0)
    XCTAssertEqual(machine.parked(channel, on: 1), 1)

    // No receiver on the caller's CPU: the request is queued and CPU 1 is
    // owed a notification.
    guard case .started(.blocked(transaction: 5, wake: .remote(cpu: 1)), _, notify: 1) =
      machine.call(channel, serviceWire(5, response: false), on: 0)
    else { return XCTFail("the call did not name the receiver's CPU") }
    XCTAssertTrue(machine.space.hasWork(on: 1))
    XCTAssertFalse(machine.space.hasWork(on: 0))
    XCTAssertEqual(machine.runWork(on: 0), 0)
    XCTAssertEqual(machine.parked(channel, on: 1), 1)

    XCTAssertEqual(machine.runWork(on: 1), 1)
    XCTAssertFalse(machine.space.hasWork(on: 1))
    XCTAssertEqual(machine.parked(channel, on: 1), 0)
    // The receiver runs again and finds the request.
    XCTAssertEqual(machine.pick(1), M.server)
    XCTAssertEqual(
      machine.receive(channel, on: 1), .received(transaction: 5, bytes: 64, handles: 0))
    XCTAssertEqual(machine.runWork(on: 1), 0)
  }

  func testAMessageWithoutHandlesSwitchesWithoutTheOtherProcesssTable() {
    let machine = M()
    machine.threads(server: 0, client: 0)
    let channel = machine.channel()
    parkServer(machine, channel, server: 0, client: 0)
    let request = serviceWire(7, response: false, fill: 3)
    guard case .started(.switched(transaction: 7), _, notify: nil) =
      machine.call(channel, request, on: 0, peerHeld: false)
    else { return XCTFail("the call did not switch") }
    XCTAssertEqual(machine.cpus[0].running, M.server)
    XCTAssertEqual(machine.cpus[0].charging, M.client)
    XCTAssertEqual(Array(machine.serverBytes[0..<64]), request)
    let answer = serviceWire(7, response: true, fill: 9)
    XCTAssertEqual(
      machine.reply(channel, answer, transaction: 7, on: 0, peerHeld: false), .switched)
    XCTAssertEqual(machine.cpus[0].running, M.client)
    XCTAssertEqual(machine.collect(channel, transaction: 7, donated: true), .reply(bytes: 64, handles: 0))
    XCTAssertEqual(Array(machine.response[0..<64]), answer)
  }

  func testARequestIsQueuedWhenADirectSwitchIsNotAllowed() {
    let machine = M()
    machine.threads(server: 0, client: 0)
    let channel = machine.channel()
    parkServer(machine, channel, server: 0, client: 0)
    guard case .started(.blocked(transaction: 3, wake: .local), _, notify: nil) =
      machine.call(channel, serviceWire(3, response: false), on: 0, direct: false)
    else { return XCTFail("the call was not queued") }
    // The caller keeps the CPU and its context; the receiver was made ready.
    XCTAssertEqual(machine.cpus[0].running, M.client)
    XCTAssertEqual(machine.parked(channel, on: 0), 0)
    XCTAssertEqual(machine.pick(0), M.server)
    XCTAssertEqual(
      machine.receive(channel, on: 0), .received(transaction: 3, bytes: 64, handles: 0))
  }

  func testClosingTheServiceEndWithdrawsReceiversOnEveryCPUBeforeItUnbinds() {
    let machine = M()
    machine.threads(server: 1, client: 0)
    let channel = machine.channel()
    parkServer(machine, channel, server: 1, client: 0)

    // The end is closed from CPU 0, which holds nothing of the service.
    machine.close(channel.b, on: 0)
    XCTAssertEqual(machine.notified, [1])
    XCTAssertEqual(machine.space.bindingCount, 1)
    // A caller is turned away at once.
    XCTAssertEqual(
      machine.call(channel, serviceWire(8, response: false), on: 0), .failed(code: 27))

    XCTAssertEqual(machine.runWork(on: 1), 1)
    XCTAssertEqual(machine.space.bindingCount, 0)
    // The receiver runs again; its channel end is gone.
    XCTAssertEqual(machine.pick(1), M.server)
    machine.close(channel.a, on: 0)
    XCTAssertEqual(machine.host.channels.pointee.channelCount, 0)
    XCTAssertEqual(machine.host.channels.pointee.pendingCount, 0)
  }

  /// Section 32 allows 4,096 CPUs: a receiver parked on the last of them is
  /// woken for a queued request and withdrawn when its end closes.
  func testAReceiverOnTheLastCPUOfTheLargestMachineIsWokenAndTornDown() {
    let machine = M(cpus: 4_096)
    machine.threads(server: 4_095, client: 0)
    let channel = machine.channel()
    parkServer(machine, channel, server: 4_095, client: 0)
    XCTAssertEqual(machine.parked(channel, on: 4_095), 1)

    guard case .started(.blocked(transaction: 5, wake: .remote(cpu: 4_095)), _, notify: 4_095) =
      machine.call(channel, serviceWire(5, response: false), on: 0)
    else { return XCTFail("the call did not name the receiver's CPU") }
    XCTAssertEqual(machine.runWork(on: 4_095), 1)
    XCTAssertEqual(machine.pick(4_095), M.server)
    XCTAssertEqual(
      machine.receive(channel, on: 4_095), .received(transaction: 5, bytes: 64, handles: 0))

    // Parked again, then its end is closed from a CPU that holds nothing.
    XCTAssertEqual(machine.receive(channel, on: 4_095), .parked)
    machine.notified = []
    machine.close(channel.b, on: 0)
    XCTAssertEqual(machine.notified, [4_095])
    XCTAssertEqual(machine.space.bindingCount, 1)
    XCTAssertEqual(machine.runWork(on: 4_095), 1)
    XCTAssertEqual(machine.space.bindingCount, 0)
    XCTAssertEqual(machine.parked(channel, on: 4_095), 0)
  }

  func testClosingTheCallersEndCancelsItsDonatedCallAndKeepsTheServiceBound() {
    let machine = M()
    machine.threads(server: 0, client: 0)
    let channel = machine.channel()
    parkServer(machine, channel, server: 0, client: 0)
    guard case .started(.switched(transaction: 12), let service, _) =
      machine.call(channel, serviceWire(12, response: false), on: 0)
    else { return XCTFail("the call did not switch") }
    XCTAssertEqual(machine.cpus[0].charging, M.client)

    // Another thread of the client closes the end the call went out on.
    machine.close(channel.a, on: 0)
    XCTAssertEqual(machine.notified, [])
    XCTAssertEqual(machine.cpus[0].charging, machine.cpus[0].running)
    XCTAssertEqual(
      machine.reply(channel, serviceWire(12, response: true), transaction: 12, on: 0), .notFound)
    machine.endCall(service: service, transaction: 12)
    XCTAssertEqual(machine.space.bindingCount, 1)
    // With nothing left to receive, the server's next receive says so.
    XCTAssertEqual(machine.pick(0), M.server)
    XCTAssertEqual(machine.receive(channel, on: 0), .failed(.peerClosed))

    machine.close(channel.b, on: 0)
    XCTAssertEqual(machine.space.bindingCount, 0)
    XCTAssertEqual(machine.host.channels.pointee.channelCount, 0)
  }

  func testADonatedCallPastItsDeadlineGivesTheContextBack() {
    let machine = M()
    machine.threads(server: 0, client: 0)
    let channel = machine.channel()
    parkServer(machine, channel, server: 0, client: 0)
    let deadline = machine.now + 100
    guard case .started(.switched(transaction: 2), _, _) =
      machine.call(channel, serviceWire(2, response: false), on: 0, deadline: deadline)
    else { return XCTFail("the call did not switch") }
    XCTAssertEqual(machine.space.nextDeadline(on: 0), deadline)
    XCTAssertEqual(machine.space.expire(cpu: &machine.cpus[0], on: 0, now: deadline - 1), 0)
    XCTAssertEqual(machine.cpus[0].charging, M.client)

    XCTAssertEqual(machine.space.expire(cpu: &machine.cpus[0], on: 0, now: deadline), 1)
    XCTAssertNil(machine.space.nextDeadline(on: 0))
    XCTAssertEqual(machine.cpus[0].charging, machine.cpus[0].running)
    XCTAssertEqual(
      machine.reply(channel, serviceWire(2, response: true), transaction: 2, on: 0), .notFound)
    // Nothing of the call is left for a close to find.
    machine.close(channel.b, on: 0)
    XCTAssertEqual(machine.notified, [])
    XCTAssertEqual(machine.space.bindingCount, 0)
  }

  func testExactDonatedCallerDeadlineEndsOnlyThatCallersDonation() {
    let machine = M()
    machine.threads(server: 0, client: 0)
    let channel = machine.channel()
    parkServer(machine, channel, server: 0, client: 0)
    let deadline = machine.now + 100
    guard case .started(.switched(transaction: 3), _, _) =
      machine.call(channel, serviceWire(3, response: false), on: 0, deadline: deadline)
    else { return XCTFail("the call did not switch") }

    XCTAssertFalse(
      machine.space.expire(
        thread: M.client, cpu: &machine.cpus[0], on: 0, now: deadline - 1, end: .deadline))
    XCTAssertEqual(machine.cpus[0].charging, M.client)
    XCTAssertEqual(machine.space.nextDeadline(on: 0), deadline)
    XCTAssertTrue(
      machine.space.expire(
        thread: M.client, cpu: &machine.cpus[0], on: 0, now: deadline, end: .deadline))
    XCTAssertNil(machine.space.nextDeadline(on: 0))
    XCTAssertEqual(machine.cpus[0].charging, machine.cpus[0].running)
    XCTAssertFalse(
      machine.space.expire(
        thread: M.client, cpu: &machine.cpus[0], on: 0, now: deadline, end: .deadline))
    XCTAssertEqual(
      machine.reply(channel, serviceWire(3, response: true), transaction: 3, on: 0), .notFound)
  }

  func testExactDonatedCallerCancellationDoesNotWaitForItsDeadline() {
    let machine = M()
    machine.threads(server: 0, client: 0)
    let channel = machine.channel()
    parkServer(machine, channel, server: 0, client: 0)
    let deadline = machine.now + 100
    guard case .started(.switched(transaction: 4), _, _) =
      machine.call(channel, serviceWire(4, response: false), on: 0, deadline: deadline)
    else { return XCTFail("the call did not switch") }

    XCTAssertTrue(
      machine.space.cancel(
        thread: M.client, cpu: &machine.cpus[0], on: 0, now: machine.now, end: .cancelled))
    XCTAssertNil(machine.space.nextDeadline(on: 0))
    XCTAssertEqual(machine.cpus[0].charging, machine.cpus[0].running)
    XCTAssertFalse(
      machine.space.cancel(
        thread: M.client, cpu: &machine.cpus[0], on: 0, now: machine.now, end: .cancelled))
    XCTAssertEqual(
      machine.reply(channel, serviceWire(4, response: true), transaction: 4, on: 0), .notFound)
  }

  func testAnExitingServerLeavesItsWaitAndItsDonatedCalls() {
    let machine = M()
    machine.threads(server: 0, client: 0)
    let waiting = machine.channel()
    let serving = machine.channel()
    func exit() {
      machine.space.threadExited(
        M.server, cpu: &machine.cpus[0], on: 0, now: machine.now, graph: &machine.graph.pointee,
        baseClass: { machine.base[$0] }, apply: { _, _ in true })
    }
    parkServer(machine, waiting, server: 0, client: 0)
    exit()
    XCTAssertEqual(machine.parked(waiting, on: 0), 0)
    // The receiver is no longer there to switch to.
    guard case .started(.blocked(_, wake: .none), _, _) =
      machine.call(waiting, serviceWire(1, response: false), on: 0)
    else { return XCTFail("the call found a receiver that left") }

    parkServer(machine, serving, server: 0, client: 0)
    guard case .started(.switched(transaction: 6), _, _) =
      machine.call(serving, serviceWire(6, response: false), on: 0)
    else { return XCTFail("the call did not switch") }
    exit()
    XCTAssertEqual(machine.cpus[0].charging, machine.cpus[0].running)
    XCTAssertEqual(
      machine.reply(serving, serviceWire(6, response: true), transaction: 6, on: 0), .notFound)
  }

  func testAWithdrawnReceiverIsNotSwitchedTo() {
    let machine = M()
    machine.threads(server: 0, client: 0)
    let channel = machine.channel()
    parkServer(machine, channel, server: 0, client: 0)
    XCTAssertTrue(machine.space.withdraw(thread: M.server, cpu: &machine.cpus[0], on: 0, now: 50))
    XCTAssertFalse(machine.space.withdraw(thread: M.server, cpu: &machine.cpus[0], on: 0, now: 51))
    XCTAssertEqual(machine.parked(channel, on: 0), 0)
    guard case .started(.blocked(_, wake: .none), _, _) =
      machine.call(channel, serviceWire(4, response: false), on: 0)
    else { return XCTFail("the call found a withdrawn receiver") }
  }

  func testAPoolOfReceiversServesTheMostRecentlyParkedFirst() {
    let machine = M()
    machine.threads(server: 0, client: 0)
    let channel = machine.channel()
    parkServer(machine, channel, server: 0, client: 0)
    // Park a second receiver thread on the same service: the newer wait
    // leads the pool while the harness server stays parked behind it.
    let peer: UInt64 = 10_000
    machine.base[peer] = SchedClass.interactive
    XCTAssertTrue(machine.cpus[0].create(id: peer, qos: SchedClass.interactive))
    machine.now += 1
    XCTAssertTrue(machine.cpus[0].wake(peer, now: machine.now))
    var spins = 0
    while machine.pick(0) != peer {
      spins += 1
      XCTAssertLessThan(spins, 64)
      if spins >= 64 { return XCTFail("the second receiver never ran") }
    }
    XCTAssertEqual(machine.receive(channel, on: 0, server: peer), .parked)
    XCTAssertEqual(machine.parked(channel, on: 0), 2)

    XCTAssertEqual(machine.pick(0), M.client)
    guard case .started(.switched(transaction: 21), let service, notify: nil) =
      machine.call(channel, serviceWire(21, response: false), on: 0)
    else { return XCTFail("the call did not switch") }
    // The most recently parked receiver serves first, on the caller's
    // scheduling context; its peer stays parked for the next call.
    XCTAssertEqual(machine.cpus[0].running, peer)
    XCTAssertEqual(machine.cpus[0].charging, M.client)
    XCTAssertEqual(machine.parked(channel, on: 0), 1)
    XCTAssertEqual(
      machine.reply(channel, serviceWire(21, response: true), transaction: 21, on: 0), .switched)
    machine.endCall(service: service, transaction: 21)

    guard case .started(.switched(transaction: 22), let next, notify: nil) =
      machine.call(channel, serviceWire(22, response: false), on: 0)
    else { return XCTFail("the second call did not switch") }
    XCTAssertEqual(machine.cpus[0].running, M.server)
    XCTAssertEqual(machine.parked(channel, on: 0), 0)
    XCTAssertEqual(
      machine.reply(channel, serviceWire(22, response: true), transaction: 22, on: 0), .switched)
    machine.endCall(service: next, transaction: 22)
  }

  func testAFullBindingTableRefusesANewServiceAndNothingElse() {
    let machine = M(channels: 4, bindings: 1)
    machine.threads(server: 0, client: 0)
    let first = machine.channel()
    let second = machine.channel()
    parkServer(machine, first, server: 0, client: 0)
    XCTAssertEqual(
      machine.call(second, serviceWire(1, response: false), on: 0), .failed(code: 30))
    guard case .started(.switched, _, _) = machine.call(first, serviceWire(1, response: false), on: 0)
    else { return XCTFail("the bound service stopped working") }
  }
}
