import TarwinABI
import TarwinIPC
import TarwinIPCChannels
import TarwinIPCObservers
import TarwinObject
import TarwinSched
import TarwinSyscall
import XCTest

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

private let serverThread: UInt64 = 1
private let clientThread: UInt64 = 2

/// Snapshot owner used to observe whether a service message took the §16.1
/// copy-on-write path. It copies the host allocation once at capture, as a
/// memory manager snapshot would keep the pages stable.
private struct ServiceSnapshotTransfers: ChannelPageTransfers {
  var pageSize: UInt64 = 4096
  var next: UInt64 = 1
  var snapshots: [UInt64: [UInt8]] = [:]
  var released: [UInt64] = []
  var captured: [(address: UInt64, byteCount: Int)] = []

  mutating func captureCopyOnWrite(address: UInt64, byteCount: Int) -> ChannelCaptureResult {
    guard let base = UnsafeRawPointer(bitPattern: UInt(address)) else { return .invalidUser }
    let token = next
    next += 1
    snapshots[token] = Array(UnsafeRawBufferPointer(start: base, count: byteCount))
    captured.append((address: address, byteCount: byteCount))
    return .captured(token)
  }

  mutating func readCopyOnWrite(
    _ token: UInt64, byteCount: Int, into output: UnsafeMutableRawBufferPointer
  ) -> Bool {
    guard let snapshot = snapshots[token], snapshot.count == byteCount, output.count >= byteCount
    else { return false }
    for index in 0..<byteCount { output[index] = snapshot[index] }
    return true
  }

  mutating func releaseCopyOnWrite(_ token: UInt64) {
    snapshots.removeValue(forKey: token)
    released.append(token)
  }
}

/// A one-CPU kernel around the real tables: a client process holding end A,
/// a server process holding end B with a Service bound to it, and the
/// scheduler harness. It is the `BlockingChannelCallCaller` a kernel
/// composition writes: each method is the engine call under "its locks".
/// What happens while the caller is parked is scripted per test.
private final class Kernel: BlockingChannelCallCaller {
  let heads = UnsafeMutablePointer<ObjectHeader>.allocate(capacity: 3)
  let clientCells = UnsafeMutableBufferPointer<HandleCell>.allocate(capacity: 8)
  let serverCells = UnsafeMutableBufferPointer<HandleCell>.allocate(capacity: 8)
  let lengths = UnsafeMutableBufferPointer<ChannelSize>.allocate(capacity: 8)
  let payload = UnsafeMutableRawBufferPointer.allocate(byteCount: 32 * 1024, alignment: 8)
  let grants = UnsafeMutableBufferPointer<ObjectGrant>.allocate(capacity: 8 * 64)
  let serverBytes = UnsafeMutableRawBufferPointer.allocate(byteCount: 17 * 1024, alignment: 8)
  let serverNames = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: 8)
  let sizes = UnsafeMutableBufferPointer<ChannelSize>.allocate(capacity: 2)
  let response = UnsafeMutableRawBufferPointer.allocate(byteCount: 17 * 1024, alignment: 8)
  let responseNames = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: 8)
  let transferSlots = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: 8)
  let waiterSlots = UnsafeMutableBufferPointer<ServiceWaiterSlot<DirectSwitchHarness>>.allocate(
    capacity: 2)
  let activeSlots = UnsafeMutableBufferPointer<ActiveServiceCallSlot<DirectSwitchHarness>>
    .allocate(capacity: 4)
  let parkSlots = UnsafeMutableBufferPointer<ServiceParkSlot>.allocate(capacity: 4)
  let queuedSlots: UnsafeMutableBufferPointer<QueuedServiceWaitSlot>
  let edges = UnsafeMutableBufferPointer<WaitPropagationSlot>.allocate(capacity: 16)
  let waiterIndex = UnsafeMutableBufferPointer<Int>.allocate(capacity: 16)
  let ownerIndex = UnsafeMutableBufferPointer<Int>.allocate(capacity: 16)

  var client: HandleTable
  var server: HandleTable
  var pair: ChannelPair
  var cpu = DirectSwitchHarness(now: 0, identity: 1)
  var waiters: ServiceWaiters<DirectSwitchHarness>
  var active: ActiveServiceCalls<DirectSwitchHarness>
  var parking: ServiceParking
  var queued: QueuedServiceWaits
  var graph: WaitPropagation
  var transfers = ServiceSnapshotTransfers()
  let largeChannels: Bool

  var now: UInt64 = 10
  var denied: UInt32 = 0
  var touchedMemory = false
  var ended = 0
  var serverClosed = false
  var base: [UInt64: UInt8] = [
    clientThread: SchedClass.interactive, serverThread: SchedClass.background,
  ]
  var inherited: [UInt64: UInt8] = [:]
  /// One entry per park of the caller: what the rest of the system does
  /// meanwhile, and why the caller runs again.
  var script: [(Kernel) -> BlockingCallWake] = []

  init(queuedCapacity: Int = 4, largeChannels: Bool = false) {
    self.largeChannels = largeChannels
    for index in 0..<2 {
      (heads + index).initialize(
        to: ObjectHeader(
          source: KoidSource(), ownerJob: 1, kind: TarwinKind.channel, maximumRights: 15)!)
    }
    (heads + 2).initialize(
      to: ObjectHeader(
        source: KoidSource(), ownerJob: 1, kind: TarwinKind.service, maximumRights: 0)!)
    lengths.initialize(repeating: ChannelSize())
    transferSlots.initialize(repeating: 0)
    serverNames.initialize(repeating: 0)
    responseNames.initialize(repeating: 0)
    sizes.initialize(repeating: ChannelSize())
    response.initializeMemory(as: UInt8.self, repeating: 0xcc)
    serverBytes.initializeMemory(as: UInt8.self, repeating: 0xcc)
    client = HandleTable(storage: clientCells, salt: 11)!
    server = HandleTable(storage: serverCells, salt: 12)!
    let lengths = self.lengths
    let payload = self.payload
    let grants = self.grants
    let transferSlots = self.transferSlots
    let large = largeChannels
    func queue(_ index: Int) -> ChannelQueue {
      let quantum = large ? 16 * 1024 : 2048
      return ChannelQueue(
        lengths: .init(start: lengths.baseAddress! + index * 4, count: 4),
        bytes: .init(start: payload.baseAddress! + index * quantum, count: quantum),
        grants: .init(start: grants.baseAddress! + index * 256, count: 256),
        transfers: large
          ? .init(start: transferSlots.baseAddress! + index * 4, count: 4) : nil)!
    }
    pair = ChannelPair(a: .init(heads), b: .init(heads + 1), toA: queue(0), toB: queue(1))!
    waiterSlots.initialize(repeating: ServiceWaiterSlot())
    waiters = ServiceWaiters(slots: waiterSlots)!
    for index in activeSlots.indices { (activeSlots.baseAddress! + index).initialize(to: .init()) }
    active = ActiveServiceCalls(slots: activeSlots)!
    parkSlots.initialize(repeating: ServiceParkSlot())
    parking = ServiceParking(slots: parkSlots)!
    queuedSlots = .allocate(capacity: queuedCapacity)
    queuedSlots.initialize(repeating: QueuedServiceWaitSlot())
    queued = QueuedServiceWaits(slots: queuedSlots)!
    edges.initialize(repeating: WaitPropagationSlot())
    waiterIndex.initialize(repeating: -1)
    ownerIndex.initialize(repeating: -1)
    graph = WaitPropagation(storage: edges, waiterIndex: waiterIndex, ownerIndex: ownerIndex)
    XCTAssertTrue(cpu.create(id: serverThread, qos: 5))
    XCTAssertTrue(cpu.create(id: clientThread, qos: 1))
    XCTAssertTrue(cpu.wake(serverThread, now: 0))
    XCTAssertTrue(cpu.wake(clientThread, now: 0))
  }

  deinit {
    pair.close(.a, transfers: &transfers, retire: { _ in XCTFail() }, notify: { _ in })
    if !serverClosed {
      pair.close(.b, transfers: &transfers, retire: { _ in XCTFail() }, notify: { _ in })
    }
    client.drain { _ in XCTFail() }
    server.drain { _ in XCTFail() }
    for index in 0..<3 { XCTAssertEqual((heads + index).pointee.release(), .destroy) }
    heads.deinitialize(count: 3)
    heads.deallocate()
    clientCells.deinitialize()
    clientCells.deallocate()
    serverCells.deinitialize()
    serverCells.deallocate()
    lengths.deallocate()
    transferSlots.deinitialize()
    transferSlots.deallocate()
    payload.deallocate()
    grants.deallocate()
    serverBytes.deallocate()
    serverNames.deallocate()
    sizes.deallocate()
    response.deallocate()
    responseNames.deallocate()
    waiterSlots.deinitialize()
    waiterSlots.deallocate()
    activeSlots.deinitialize()
    activeSlots.deallocate()
    parkSlots.deallocate()
    queuedSlots.deallocate()
    edges.deallocate()
    waiterIndex.deallocate()
    ownerIndex.deallocate()
  }

  var service: ServiceEnd { ServiceEnd(object: .init(heads + 2), pair: pair, end: .b)! }
  func effective(_ thread: UInt64) -> UInt8 { max(base[thread] ?? 0, inherited[thread] ?? 0) }

  // MARK: The server's side

  /// The server thread runs, parks in Service.receive and the client runs.
  func parkServer() {
    XCTAssertEqual(cpu.select(now: now), serverThread)
    let area = ServiceArea(
      bytes: .init(rebasing: serverBytes[0..<128]), names: .init(rebasing: serverNames[0..<4]),
      size: sizes.baseAddress!, table: server)
    XCTAssertTrue(
      waiters.receive(
        service: service, pair: pair, into: area, cpu: &cpu, now: now, parking: &parking, on: 0))
    XCTAssertEqual(cpu.select(now: now), clientThread)
  }

  /// The server thread is busy elsewhere (asleep, not in Service.receive) and
  /// the client runs.
  func runClient() {
    XCTAssertEqual(cpu.select(now: now), serverThread)
    XCTAssertTrue(cpu.sleepRunning(now: now))
    XCTAssertEqual(cpu.select(now: now), clientThread)
  }

  func replyDirect(_ transaction: UInt64, byteCount: Int = 64, fill: UInt8 = 7) -> ActiveServiceReply {
    replyDirectMessage(wireReplyMessage(transaction, byteCount: byteCount, fill: fill), transaction)
  }

  func replyDirectMessage(_ message: ServiceMessage, _ transaction: UInt64) -> ActiveServiceReply {
    active.reply(
      service: service, transaction: transaction, channel: &pair, now: now, cpu: &cpu,
      message: message, sender: &server, receiver: &client, transfers: &transfers,
      invalidate: { _ in XCTFail() })
  }

  /// Service.receive finding a request in the queue; the server thread now
  /// works on it.
  func receiveQueued() -> UInt64? {
    var size = ChannelSize()
    guard
      case .received(let transaction) = ServiceQueuedReceiver.receive(
        service: service, pair: &pair, into: serverBytes, names: serverNames, table: &server,
        size: &size, transfers: &transfers, notify: { _ in })
    else { return nil }
    _ = queued.serve(
      service: service.service, transaction: transaction, server: serverThread, graph: &graph,
      baseClass: { self.base[$0] },
      apply: {
        self.inherited[$0] = $1
        return true
      })
    return transaction
  }

  func replyQueued(_ transaction: UInt64, byteCount: Int = 64, fill: UInt8 = 9) -> QueuedCallReply {
    BlockingChannelCall<DirectSwitchHarness>.replyQueued(
      service: service, transaction: transaction, pair: &pair, queued: queued,
      message: wireReplyMessage(transaction, byteCount: byteCount, fill: fill),
      sender: &server, transfers: &transfers, invalidate: { _ in XCTFail() },
      retire: { _ in XCTFail() }, notify: { _ in })
  }

  /// An ordinary channel write from the server end: an event.
  func sendEvent(byteCount: Int) -> ChannelStatus {
    let bytes = [UInt8](repeating: 0xee, count: byteCount)
    return bytes.withUnsafeBytes {
      pair.send(
        from: .b, $0, names: .init(start: nil, count: 0), table: &server,
        invalidate: { _ in XCTFail() }, retire: { _ in XCTFail() }, notify: { _ in })
    }
  }

  /// Channel.read on the client's end.
  func readClient() -> Int? {
    let scratch = UnsafeMutableRawBufferPointer.allocate(byteCount: 1024, alignment: 8)
    defer { scratch.deallocate() }
    var size = ChannelSize()
    guard
      pair.receive(
        at: .a, into: scratch, names: .init(start: nil, count: 0), table: &client, size: &size,
        notify: { _ in }) == .ok
    else { return nil }
    return size.bytes
  }

  // MARK: BlockingChannelCallCaller

  var userRange: Range<UInt64> { 0..<UInt64.max }
  func authorizeChannel(_ name: UInt64) -> UInt32 { denied }

  private func output(_ parameters: ChannelCallParameters) -> BlockingCallOutput {
    BlockingCallOutput(
      bytes: .init(
        start: UnsafeMutableRawPointer(bitPattern: UInt(parameters.responseAddress)),
        count: Int(parameters.responseByteCapacity)),
      names: .init(
        start: UnsafeMutablePointer(bitPattern: UInt(parameters.responseHandlesAddress)),
        count: Int(parameters.responseHandleCapacity)),
      size: sizes.baseAddress! + 1)
  }

  func startCall(
    channel: UInt64, parameters: ChannelCallParameters, deadline: UInt64
  ) -> BlockingCallStart {
    touchedMemory = true
    let requestByteCount = parameters.requestByteCount <= UInt64(Int.max)
      ? Int(parameters.requestByteCount) : 0
    let copyOnWriteAddress = channelCopyOnWriteEligible(
      address: parameters.requestAddress, byteCount: requestByteCount,
      pageSize: transfers.pageSize) ? parameters.requestAddress : nil
    let message = ServiceMessage(
      bytes: .init(
        start: UnsafeRawPointer(bitPattern: UInt(parameters.requestAddress)),
        count: Int(parameters.requestByteCount)),
      names: .init(start: nil, count: 0), copyOnWriteAddress: copyOnWriteAddress)
    return BlockingChannelCall.start(
      service: service, pair: &pair, from: .a, caller: clientThread, deadline: deadline,
      now: now, cpu: &cpu, on: 0, waiters: &waiters, active: &active, parking: &parking,
      queued: &queued, message: message, output: output(parameters),
      sender: &client, receiver: &server, transfers: &transfers,
      invalidate: { _ in XCTFail() }, retire: { _ in XCTFail() }, notify: { _ in })
  }

  func parkCaller(_ wait: BlockingCallWait) -> BlockingCallWake {
    guard !script.isEmpty else {
      XCTFail("the caller parked with nothing left to happen")
      return .cancelled
    }
    return script.removeFirst()(self)
  }

  func collectCall(_ wait: BlockingCallWait) -> BlockingCallCollect {
    BlockingChannelCall<DirectSwitchHarness>.collect(
      pair: &pair, at: .a, transaction: wait.transaction, deadline: wait.deadline, now: now,
      donated: wait.donated, output: output(wait.parameters), table: &client,
      transfers: &transfers, notify: { _ in })
  }

  func endCall(_ wait: BlockingCallWait) {
    ended += 1
    queued.end(
      service: service.service, transaction: wait.transaction, graph: &graph,
      baseClass: { self.base[$0] },
      apply: {
        self.inherited[$0] = $1
        return true
      })
  }

  // MARK: The system call

  func call(
    _ request: ServiceMessage, responseCapacity: Int = 1024, deadline: UInt64 = .max,
    port: UInt64 = 0, key: UInt64 = 0, requestAddress: UInt64? = nil
  ) -> CallResult {
    var provider = BlockingChannelCalls(context: self)
    let words: [UInt64] = [
      7, requestAddress ?? UInt64(UInt(bitPattern: request.bytes.baseAddress)),
      UInt64(request.bytes.count), 0, 0,
      UInt64(UInt(bitPattern: response.baseAddress)), UInt64(responseCapacity),
      UInt64(UInt(bitPattern: responseNames.baseAddress)), 4, deadline, port, key,
    ]
    return words.withUnsafeBufferPointer {
      provider.invoke(number: TarwinCall.channelCall, words: $0)
    }
  }

  func responseBytes(_ count: Int) -> [UInt8] { Array(response[0..<count]) }
}

private func bytes(of message: ServiceMessage) -> [UInt8] { Array(message.bytes) }

final class BlockingChannelCallTests: XCTestCase {
  func testCallToAParkedServerSwitchesDirectlyAndTheReplySwitchesBack() {
    let kernel = Kernel()
    kernel.parkServer()
    let request = wireRequestMessage(41, byteCount: 64, fill: 3)
    kernel.script = [
      { kernel in
        // The server runs now, on the caller's scheduling context, with the
        // request in its message area and nothing in the channel.
        XCTAssertEqual(kernel.cpu.running, serverThread)
        XCTAssertEqual(kernel.cpu.charging, clientThread)
        XCTAssertNil(kernel.pair.peek(at: .b))
        XCTAssertEqual(Array(kernel.serverBytes[0..<64]), bytes(of: request))
        XCTAssertEqual(kernel.replyDirect(41), .replied)
        XCTAssertEqual(kernel.cpu.running, clientThread)
        return .resumed
      }
    ]
    let result = kernel.call(request)
    XCTAssertEqual(result.status, 0)
    XCTAssertEqual(result.first, 64)
    XCTAssertEqual(result.second, 0)
    XCTAssertEqual(kernel.responseBytes(64), bytes(of: wireReplyMessage(41, byteCount: 64, fill: 7)))
    XCTAssertNil(kernel.pair.peek(at: .a), "an inline reply never enters the channel")
    XCTAssertEqual(kernel.active.count, 0)
    XCTAssertEqual(kernel.queued.count, 0)
    XCTAssertEqual(kernel.ended, 1)
    XCTAssertTrue(kernel.script.isEmpty)
  }

  func testCallWithNoServerWaitingQueuesLendsItsClassAndTakesTheQueuedReply() {
    let kernel = Kernel()
    kernel.runClient()
    let request = wireRequestMessage(42, byteCount: 64, fill: 3)
    kernel.script = [
      { kernel in
        XCTAssertEqual(kernel.effective(serverThread), SchedClass.background)
        XCTAssertEqual(kernel.receiveQueued(), 42)
        XCTAssertEqual(Array(kernel.serverBytes[0..<64]), bytes(of: request))
        XCTAssertEqual(kernel.effective(serverThread), SchedClass.interactive)
        XCTAssertEqual(kernel.replyQueued(42), .delivered(caller: clientThread))
        return .resumed
      }
    ]
    let result = kernel.call(request)
    XCTAssertEqual(result.status, 0)
    XCTAssertEqual(result.first, 64)
    XCTAssertEqual(kernel.responseBytes(64), bytes(of: wireReplyMessage(42, byteCount: 64, fill: 9)))
    XCTAssertEqual(kernel.effective(serverThread), SchedClass.background)
    XCTAssertNil(kernel.pair.peek(at: .a))
    XCTAssertEqual(kernel.queued.count, 0)
    XCTAssertEqual(kernel.ended, 1)
  }

  func testQueuedLargeAlignedCallAndReplyUseCopyOnWriteSnapshots() {
    let kernel = Kernel(largeChannels: true)
    kernel.runClient()
    let requestPage = UnsafeMutableRawBufferPointer.allocate(byteCount: 16 * 1024, alignment: 4096)
    let replyPage = UnsafeMutableRawBufferPointer.allocate(byteCount: 16 * 1024, alignment: 4096)
    defer {
      requestPage.deallocate()
      replyPage.deallocate()
    }
    requestPage.copyMemory(from: wireRequestMessage(61, byteCount: 16 * 1024, fill: 3).bytes)
    replyPage.copyMemory(from: wireReplyMessage(61, byteCount: 16 * 1024, fill: 9).bytes)
    let emptyNames = UnsafeBufferPointer<UInt64>(start: nil, count: 0)
    let requestAddress = UInt64(UInt(bitPattern: requestPage.baseAddress!))
    let replyAddress = UInt64(UInt(bitPattern: replyPage.baseAddress!))
    let request = ServiceMessage(
      bytes: UnsafeRawBufferPointer(requestPage), names: emptyNames,
      copyOnWriteAddress: requestAddress)
    let reply = ServiceMessage(
      bytes: UnsafeRawBufferPointer(replyPage), names: emptyNames,
      copyOnWriteAddress: replyAddress)
    kernel.script = [
      { kernel in
        XCTAssertEqual(kernel.transfers.captured.count, 1)
        XCTAssertEqual(kernel.transfers.captured[0].address, requestAddress)
        XCTAssertEqual(kernel.pair.peek(at: .b)?.bytes, 16 * 1024)
        XCTAssertEqual(kernel.receiveQueued(), 61)
        XCTAssertEqual(kernel.transfers.released.count, 1)
        XCTAssertEqual(Array(kernel.serverBytes[24..<64]), Array(request.bytes[24..<64]))
        XCTAssertEqual(
          BlockingChannelCall<DirectSwitchHarness>.replyQueued(
            service: kernel.service, transaction: 61, pair: &kernel.pair,
            queued: kernel.queued, message: reply, sender: &kernel.server,
            transfers: &kernel.transfers,
            invalidate: { _ in XCTFail() }, retire: { _ in XCTFail() }, notify: { _ in }),
          .delivered(caller: clientThread))
        XCTAssertEqual(kernel.transfers.captured.count, 2)
        XCTAssertEqual(kernel.transfers.captured[1].address, replyAddress)
        return .resumed
      }
    ]
    let result = kernel.call(request, responseCapacity: 17 * 1024)
    XCTAssertEqual(result.status, 0)
    XCTAssertEqual(result.first, 16 * 1024)
    XCTAssertEqual(kernel.responseBytes(16 * 1024), Array(reply.bytes))
    XCTAssertEqual(kernel.transfers.captured.count, 2)
    XCTAssertEqual(kernel.transfers.released.count, 2)
    XCTAssertTrue(kernel.transfers.snapshots.isEmpty)
    XCTAssertNil(kernel.pair.peek(at: .a))
    XCTAssertEqual(kernel.queued.count, 0)
    XCTAssertEqual(kernel.ended, 1)
  }

  func testRequestTooLargeForTheRegisterPathUsesTheChannelEvenWithAServerParked() {
    let kernel = Kernel()
    kernel.parkServer()
    kernel.script = [
      { kernel in
        XCTAssertEqual(kernel.pair.peek(at: .b)?.bytes, 300)
        XCTAssertEqual(kernel.receiveQueued(), 43)
        XCTAssertEqual(kernel.replyQueued(43, byteCount: 400), .delivered(caller: clientThread))
        return .resumed
      }
    ]
    let result = kernel.call(wireRequestMessage(43, byteCount: 300))
    XCTAssertEqual(result.status, 0)
    XCTAssertEqual(result.first, 400)
    XCTAssertEqual(
      kernel.responseBytes(400), bytes(of: wireReplyMessage(43, byteCount: 400, fill: 9)))
  }

  func testLargeReplyToADirectCallComesBackThroughTheChannel() {
    let kernel = Kernel()
    kernel.parkServer()
    kernel.script = [
      { kernel in
        XCTAssertEqual(kernel.replyDirect(44, byteCount: 200), .replied)
        XCTAssertEqual(kernel.cpu.running, clientThread)
        return .resumed
      }
    ]
    let result = kernel.call(wireRequestMessage(44, byteCount: 64))
    XCTAssertEqual(result.status, 0)
    XCTAssertEqual(result.first, 200)
    XCTAssertEqual(
      kernel.responseBytes(200), bytes(of: wireReplyMessage(44, byteCount: 200, fill: 7)))
    XCTAssertNil(kernel.pair.peek(at: .a))
    XCTAssertEqual(kernel.active.count, 0)
  }

  func testLargeAlignedReplyToADirectCallUsesCopyOnWriteSnapshot() {
    let kernel = Kernel(largeChannels: true)
    kernel.parkServer()
    let replyPage = UnsafeMutableRawBufferPointer.allocate(byteCount: 16 * 1024, alignment: 4096)
    defer { replyPage.deallocate() }
    replyPage.copyMemory(from: wireReplyMessage(60, byteCount: 16 * 1024, fill: 7).bytes)
    let replyAddress = UInt64(UInt(bitPattern: replyPage.baseAddress!))
    let reply = ServiceMessage(
      bytes: UnsafeRawBufferPointer(replyPage),
      names: UnsafeBufferPointer<UInt64>(start: nil, count: 0),
      copyOnWriteAddress: replyAddress)
    kernel.script = [
      { kernel in
        XCTAssertEqual(kernel.cpu.running, serverThread)
        XCTAssertEqual(kernel.replyDirectMessage(reply, 60), .replied)
        XCTAssertEqual(kernel.cpu.running, clientThread)
        XCTAssertEqual(kernel.transfers.captured.count, 1)
        XCTAssertEqual(kernel.transfers.captured[0].address, replyAddress)
        return .resumed
      }
    ]
    let result = kernel.call(wireRequestMessage(60, byteCount: 64), responseCapacity: 17 * 1024)
    XCTAssertEqual(result.status, 0)
    XCTAssertEqual(result.first, 16 * 1024)
    XCTAssertEqual(kernel.responseBytes(16 * 1024), Array(reply.bytes))
    XCTAssertEqual(kernel.transfers.released.count, 1)
    XCTAssertTrue(kernel.transfers.snapshots.isEmpty)
    XCTAssertNil(kernel.pair.peek(at: .a))
    XCTAssertEqual(kernel.active.count, 0)
  }

  func testDeadlineEndsAQueuedCallAndTheLateReplyIsDiscarded() {
    let kernel = Kernel()
    kernel.runClient()
    kernel.script = [
      { kernel in
        XCTAssertEqual(kernel.receiveQueued(), 45)
        kernel.now = 100
        return .timeout
      }
    ]
    let result = kernel.call(wireRequestMessage(45), deadline: 100)
    XCTAssertEqual(result.code, 25)
    XCTAssertEqual(kernel.queued.count, 0)
    XCTAssertEqual(kernel.effective(serverThread), SchedClass.background)
    XCTAssertEqual(kernel.replyQueued(45), .notWaiting)
    XCTAssertNil(kernel.pair.peek(at: .a), "a reply to a call that ended is not delivered")
  }

  func testReplyArrivingWithTheDeadlineIsTheResult() {
    let kernel = Kernel()
    kernel.runClient()
    kernel.script = [
      { kernel in
        XCTAssertEqual(kernel.receiveQueued(), 46)
        XCTAssertEqual(kernel.replyQueued(46), .delivered(caller: clientThread))
        kernel.now = 100
        return .timeout
      }
    ]
    let result = kernel.call(wireRequestMessage(46), deadline: 100)
    XCTAssertEqual(result.status, 0)
    XCTAssertEqual(result.first, 64)
  }

  func testDeadlineEndsADirectCallOnceItsDonationIsRevoked() {
    let kernel = Kernel()
    kernel.parkServer()
    kernel.script = [
      { kernel in
        kernel.now = 100
        XCTAssertEqual(
          kernel.active.expireNext(now: kernel.now, cpu: &kernel.cpu),
          .cancelled(transaction: 47))
        XCTAssertEqual(kernel.cpu.running, clientThread)
        return .resumed
      }
    ]
    let result = kernel.call(wireRequestMessage(47), deadline: 100)
    XCTAssertEqual(result.code, 25)
    XCTAssertEqual(kernel.replyDirect(47), .notFound)
    XCTAssertEqual(kernel.replyQueued(47), .notWaiting)
    XCTAssertNil(kernel.pair.peek(at: .a))
  }

  func testServerThreadLeavingWithoutReplyingCancelsADirectCall() {
    let kernel = Kernel()
    kernel.parkServer()
    kernel.script = [
      { kernel in
        XCTAssertEqual(
          kernel.active.cancelNextForServer(serverThread, now: kernel.now, cpu: &kernel.cpu),
          .cancelled(transaction: 48))
        return .resumed
      }
    ]
    XCTAssertEqual(kernel.call(wireRequestMessage(48)).code, 26)
    XCTAssertEqual(kernel.ended, 1)
  }

  func testClosingTheServerEndFailsAWaitingCallWithPeerClosed() {
    let kernel = Kernel()
    kernel.runClient()
    kernel.script = [
      { kernel in
        kernel.pair.close(.b, retire: { _ in XCTFail() }, notify: { _ in })
        kernel.serverClosed = true
        return .resumed
      }
    ]
    XCTAssertEqual(kernel.call(wireRequestMessage(49)).code, 27)
    XCTAssertEqual(kernel.queued.count, 0)
  }

  func testCancellingTheWaitEndsTheCall() {
    let kernel = Kernel()
    kernel.runClient()
    kernel.script = [{ _ in .cancelled }]
    XCTAssertEqual(kernel.call(wireRequestMessage(50)).code, 26)
    XCTAssertEqual(kernel.queued.count, 0)
    XCTAssertEqual(kernel.ended, 1)
  }

  func testOtherTrafficAheadOfTheReplyKeepsItsPlaceAndTheCallerWaitsBehindIt() {
    let kernel = Kernel()
    kernel.runClient()
    kernel.script = [
      { kernel in
        XCTAssertEqual(kernel.receiveQueued(), 51)
        XCTAssertEqual(kernel.sendEvent(byteCount: 48), .ok)
        XCTAssertEqual(kernel.replyQueued(51), .delivered(caller: clientThread))
        return .resumed
      },
      { kernel in
        // The call did not take or drop the event; a reader takes it.
        XCTAssertEqual(kernel.pair.peek(at: .a)?.bytes, 48)
        XCTAssertEqual(kernel.readClient(), 48)
        return .resumed
      },
    ]
    let result = kernel.call(wireRequestMessage(51))
    XCTAssertEqual(result.status, 0)
    XCTAssertEqual(result.first, 64)
    XCTAssertTrue(kernel.script.isEmpty)
    XCTAssertNil(kernel.pair.peek(at: .a))
  }

  func testReplyLargerThanTheResponseBufferReportsItsSizeAndStaysReadable() {
    let kernel = Kernel()
    kernel.runClient()
    kernel.script = [
      { kernel in
        XCTAssertEqual(kernel.receiveQueued(), 52)
        XCTAssertEqual(kernel.replyQueued(52, byteCount: 100), .delivered(caller: clientThread))
        return .resumed
      }
    ]
    let result = kernel.call(wireRequestMessage(52), responseCapacity: 40)
    XCTAssertEqual(result.code, 7)
    XCTAssertEqual(result.detail, 100)
    XCTAssertEqual(kernel.queued.count, 0)
    XCTAssertEqual(kernel.readClient(), 100)
  }

  func testAnOversizedMessageThatIsNotTheReplyDoesNotEndTheCall() {
    let kernel = Kernel()
    kernel.runClient()
    kernel.script = [
      { kernel in
        XCTAssertEqual(kernel.receiveQueued(), 53)
        XCTAssertEqual(kernel.sendEvent(byteCount: 100), .ok)
        return .resumed
      },
      { kernel in
        XCTAssertEqual(kernel.readClient(), 100)
        XCTAssertEqual(kernel.replyQueued(53, byteCount: 32), .delivered(caller: clientThread))
        return .resumed
      },
    ]
    let result = kernel.call(wireRequestMessage(53), responseCapacity: 40)
    XCTAssertEqual(result.status, 0)
    XCTAssertEqual(result.first, 32)
  }

  func testHandleIsCheckedBeforeAnyAddressAndBadShapesSendNothing() {
    let kernel = Kernel()
    kernel.runClient()
    kernel.denied = 4
    XCTAssertEqual(kernel.call(wireRequestMessage(54), requestAddress: 1).code, 4)
    XCTAssertFalse(kernel.touchedMemory)
    kernel.denied = 0

    // A key without a port, and a request that is not a request.
    XCTAssertEqual(kernel.call(wireRequestMessage(54), key: 5).code, 1)
    XCTAssertEqual(kernel.call(wireReplyMessage(54)).code, 1)
    XCTAssertEqual(kernel.call(wireRequestMessage(0)).code, 1)
    XCTAssertNil(kernel.pair.peek(at: .b))
    XCTAssertEqual(kernel.queued.count, 0)
    XCTAssertEqual(kernel.ended, 0)
  }

  /// The blocking form refuses the same malformed operands the asynchronous
  /// form and the ring parameter block refuse: a nonempty handle array the
  /// kernel cannot index as words. Nothing is captured, sent or recorded.
  func testMisalignedHandleArraysSendNothing() {
    let kernel = Kernel()
    kernel.runClient()
    let request = wireRequestMessage(59)
    let requestBase = UInt64(UInt(bitPattern: request.bytes.baseAddress))
    let responseBase = UInt64(UInt(bitPattern: kernel.response.baseAddress))
    let namesBase = UInt64(UInt(bitPattern: kernel.responseNames.baseAddress))
    var provider = BlockingChannelCalls(context: kernel)

    let misalignedRequest: [UInt64] = [
      7, requestBase, UInt64(request.bytes.count), namesBase + 4, 1,
      responseBase, 1024, namesBase, 4, .max, 0, 0,
    ]
    let first = misalignedRequest.withUnsafeBufferPointer {
      provider.invoke(number: TarwinCall.channelCall, words: $0)
    }
    let misalignedResponse: [UInt64] = [
      7, requestBase, UInt64(request.bytes.count), 0, 0,
      responseBase, 1024, namesBase + 4, 1, .max, 0, 0,
    ]
    let second = misalignedResponse.withUnsafeBufferPointer {
      provider.invoke(number: TarwinCall.channelCall, words: $0)
    }

    XCTAssertEqual(first.code, 1)
    XCTAssertEqual(second.code, 1)
    XCTAssertFalse(kernel.touchedMemory)
    XCTAssertNil(kernel.pair.peek(at: .b))
    XCTAssertEqual(kernel.queued.count, 0)
    XCTAssertEqual(kernel.ended, 0)
  }

  func testSecondCallWithALiveTransactionIsRefusedAndTheFirstStillCompletes() {
    let kernel = Kernel()
    kernel.runClient()
    kernel.script = [
      { kernel in
        // Another thread of the caller's process reuses the transaction.
        XCTAssertEqual(kernel.call(wireRequestMessage(55)).code, 1)
        XCTAssertEqual(kernel.pair.peek(at: .b)?.bytes, 24)
        XCTAssertEqual(kernel.receiveQueued(), 55)
        XCTAssertNil(kernel.pair.peek(at: .b), "the refused call queued nothing")
        XCTAssertEqual(kernel.replyQueued(55), .delivered(caller: clientThread))
        return .resumed
      }
    ]
    XCTAssertEqual(kernel.call(wireRequestMessage(55)).status, 0)
  }

  func testNoRoomToRecordTheWaitSendsNothing() {
    let kernel = Kernel(queuedCapacity: 1)
    kernel.runClient()
    kernel.script = [
      { kernel in
        XCTAssertEqual(kernel.call(wireRequestMessage(57)).code, 24)
        XCTAssertEqual(kernel.receiveQueued(), 56)
        XCTAssertNil(kernel.pair.peek(at: .b))
        XCTAssertEqual(kernel.replyQueued(56), .delivered(caller: clientThread))
        return .resumed
      }
    ]
    XCTAssertEqual(kernel.call(wireRequestMessage(56)).status, 0)
  }

  func testSplitFormStopsAtEachWaitAndFinishesOnResume() {
    let kernel = Kernel()
    kernel.parkServer()
    var calls = SplitBlockingChannelCalls(context: kernel)
    let request = wireRequestMessage(58, byteCount: 64)
    let words: [UInt64] = [
      7, UInt64(UInt(bitPattern: request.bytes.baseAddress)), 64, 0, 0,
      UInt64(UInt(bitPattern: kernel.response.baseAddress)), 1024,
      UInt64(UInt(bitPattern: kernel.responseNames.baseAddress)), 4, .max, 0, 0,
    ]
    guard case .waiting(let wait) = words.withUnsafeBufferPointer({ calls.begin(words: $0) })
    else { return XCTFail("a direct call has to wait for its reply") }
    XCTAssertTrue(wait.donated)
    XCTAssertEqual(kernel.cpu.running, serverThread)
    XCTAssertEqual(kernel.replyDirect(58), .replied)
    guard case .completed(let result) = calls.resume(wait, wake: .resumed) else {
      return XCTFail("the reply was delivered")
    }
    XCTAssertEqual(result.first, 64)
    XCTAssertEqual(kernel.ended, 1)
  }
}

/// A blocking call sits on the request-reply path of every RIDL service. Its
/// cost must not depend on how many other callers are blocked on queued
/// requests anywhere in the machine.
final class BlockingChannelCallBenchmarkTests: XCTestCase {
  private static func nanoseconds() -> UInt64 {
    var ts = timespec()
    clock_gettime(CLOCK_MONOTONIC, &ts)
    return UInt64(ts.tv_sec) &* 1_000_000_000 &+ UInt64(ts.tv_nsec)
  }

  /// Nanoseconds per direct call + reply and per queued call + reply through
  /// the system call while `population` unrelated callers stay blocked.
  private func measure(population: Int) -> (direct: Double, queued: Double) {
    let kernel = Kernel(queuedCapacity: population + 8)
    for index in 0..<population {
      XCTAssertEqual(
        kernel.queued.admit(
          service: UInt64(1_000_000 + index / 8), transaction: UInt64(1 + index % 8),
          caller: UInt64(5_000_000 + index)), .admitted)
    }
    let request = wireRequestMessage(9, byteCount: 64)
    // The host is shared: a preemption only adds time, so the fastest of
    // several equal batches is the figure closest to the real cost.
    let batches = 30
    let rounds = 1_000
    var replied: UInt64 = 0
    var direct = UInt64.max
    var queued = UInt64.max

    for _ in 0..<batches {
      let directStart = Self.nanoseconds()
      for _ in 0..<rounds {
        kernel.parkServer()
        kernel.script = [
          { kernel in
            _ = kernel.replyDirect(9)
            return .resumed
          }
        ]
        replied &+= kernel.call(request).first
      }
      direct = min(direct, Self.nanoseconds() - directStart)

      let queuedStart = Self.nanoseconds()
      for _ in 0..<rounds {
        kernel.script = [
          { kernel in
            _ = kernel.receiveQueued()
            _ = kernel.replyQueued(9)
            return .resumed
          }
        ]
        replied &+= kernel.call(request).first
      }
      queued = min(queued, Self.nanoseconds() - queuedStart)
    }
    // Every call of either kind returned its 64-byte reply.
    XCTAssertEqual(replied, UInt64(2 * batches * rounds) * 64)
    XCTAssertEqual(kernel.queued.count, population)
    return (Double(direct) / Double(rounds), Double(queued) / Double(rounds))
  }

  func testCallCostDoesNotGrowWithBlockedCallers() {
    let small = measure(population: 16)
    let large = measure(population: 65_536)
    print(
      "Blocking Channel.call round trip: direct \(small.direct) ns at 16 blocked callers, "
        + "\(large.direct) ns at 65536; queued \(small.queued) ns, \(large.queued) ns")
    XCTAssertLessThan(large.direct, max(small.direct * 4, 20_000))
    XCTAssertLessThan(large.queued, max(small.queued * 4, 20_000))
  }
}
