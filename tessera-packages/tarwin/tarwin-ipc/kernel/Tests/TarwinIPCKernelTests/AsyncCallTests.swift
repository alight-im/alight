import Foundation
import Synchronization
import TarwinABI
import TarwinCallKernel
import TarwinChannelCalls
import TarwinIPC
import TarwinIPCChannels
import TarwinIPCKernel
import TarwinIPCObservers
import TarwinObject
import TarwinObjectCalls
import TarwinSyscall
import XCTest

/// A host whose kernel has asynchronous `Channel.call`: a call space over
/// the host's channels, joined to its ports and its channel contexts.
final class CallHost {
  let host: Host
  let space: UnsafeMutablePointer<KernelCallSpace>
  let completionWaits: UnsafeMutablePointer<PortCompletionWaits>?
  let routing: KernelCallRouting
  private var storage: [UnsafeMutableRawPointer] = []

  init(
    channels: Int, messages: Int = 4, queueBytes: Int = 256, userWords: Int = 1024,
    ports: Int = 4, portCapacity: Int = 8, tables: Int = 4,
    callsPerEnd: Int = 4, processes: Int = 8, pollCPUs: Int = 0, channelTransfers: Bool = false,
    completionLending: Bool = false
  ) {
    host = Host(
      channels: channels, messages: messages, queueBytes: queueBytes, userWords: userWords,
      processes: processes, ports: ports, portCapacity: portCapacity, pollCPUs: pollCPUs,
      channelTransfers: channelTransfers)
    var kept: [UnsafeMutableRawPointer] = []
    func slab<T: ~Copyable>(_ type: T.Type, _ count: Int) -> UnsafeMutableBufferPointer<T> {
      let buffer = UnsafeMutableBufferPointer<T>.allocate(capacity: count)
      kept.append(UnsafeMutableRawPointer(buffer.baseAddress!))
      return buffer
    }
    space = .allocate(capacity: 1)
    space.initialize(
      to: KernelCallSpace(
        channels: UnsafePointer(host.channels),
        tables: slab(ChannelCallTable.self, tables), links: slab(KernelCallLink.self, tables),
        heap: slab(Int.self, tables),
        transactions: slab(ServiceTransactionSlot.self, tables * callsPerEnd),
        calls: slab(ChannelCallSlot.self, tables * callsPerEnd),
        bound: slab(Int.self, host.channels.pointee.endCount))!)
    if completionLending {
      let waits = UnsafeMutablePointer<PortCompletionWaits>.allocate(capacity: 1)
      waits.initialize(
        to: PortCompletionWaits(
          works: slab(PortCompletionWorkSlot.self, tables),
          waiters: slab(PortCompletionWaiterSlot.self, tables),
          ports: slab(PortCompletionPortSlot.self, 1))!)
      completionWaits = waits
    } else {
      completionWaits = nil
    }
    routing = KernelCallRouting(
      calls: UnsafePointer(space), ports: UnsafePointer(host.ports),
      completionWaits: completionWaits)
    storage = kept
  }

  deinit {
    completionWaits?.deallocate()
    space.deallocate()
    for pointer in storage { pointer.deallocate() }
  }
}

/// One completion as `Port.wait` returns it.
struct CallCompletion: Equatable {
  var key: UInt64
  var error: UInt32
  var result0: UInt64
  var result1: UInt64
  var detail: UInt64
  var subsystem: UInt16 = 0
  var errorFlags: UInt16 = 0
}

/// One thread of a process in such a kernel, with the calls composed the
/// way a kernel composes them: the port calls, `Port.wait` and `Port.enter`
/// over the joined ring context, the channel calls over a channel context
/// with the same routing.
final class CallUser {
  // Where this user keeps things in the shared user memory.
  static let requestAt = 4096
  static let responseAt = 4608
  static let responseNamesAt = 5120
  static let blockAt = 5632
  static let completionsAt = 6144
  let host: Host
  let ring: ChannelRingUser
  var context: RingPorts
  var portCalls: PortCalls<RingPorts>
  var waitCalls: PortWaitCalls<RingPorts, PortMemory, KernelPortWaiter<Host.Machine>>

  init(_ kernel: CallHost, _ process: UnsafeMutablePointer<ProcessCallState>, thread: Int = 0) {
    host = kernel.host
    ring = ChannelRingUser(host, process, thread: thread, routing: kernel.routing)
    context = ChannelRingUser.ringPorts(host, process, thread: thread, routing: kernel.routing)
    portCalls = PortCalls(context: context)
    waitCalls = PortWaitCalls(
      space: context, memory: PortMemory(host: host), scheduler: context.ports.waiter())
  }

  var memory: UnsafeMutableRawPointer { UnsafeMutableRawPointer(host.words) }

  func createPort(file: StaticString = #filePath, line: UInt = #line) -> UInt64 {
    let made = portCalls.call(TarwinCall.portCreate, [0])
    XCTAssertEqual(made.status, 0, file: file, line: line)
    return made.first
  }

  /// A service message header for `transaction` followed by `body`.
  static func message(_ transaction: UInt64, reply: Bool, body: [UInt8] = []) -> [UInt8] {
    var bytes = [UInt8](repeating: 0, count: 24)
    for index in 0..<8 { bytes[index] = UInt8(truncatingIfNeeded: transaction >> (index * 8)) }
    bytes[16] = reply ? 1 : 0
    return bytes + body
  }

  private func storeRequest(_ transaction: UInt64, _ body: [UInt8]) -> Int {
    let request = Self.message(transaction, reply: false, body: body)
    for (index, byte) in request.enumerated() {
      memory.storeBytes(of: byte, toByteOffset: Self.requestAt + index, as: UInt8.self)
    }
    return request.count
  }

  /// `Channel.call` with a completion port: the status of the submission.
  func call(
    _ channel: UInt64, transaction: UInt64, body: [UInt8] = [], port: UInt64, key: UInt64,
    deadline: UInt64 = .max, capacity: Int = 256, handles: Int = 4,
    responseHandleShift: UInt64 = 0, requestBytes: Int? = nil
  ) -> UInt64 {
    let written = storeRequest(transaction, body)
    let count = requestBytes ?? written
    let words: [UInt64] = [
      channel, Host.userBase + UInt64(Self.requestAt), UInt64(count), 0, 0,
      Host.userBase + UInt64(Self.responseAt), UInt64(capacity),
      Host.userBase + UInt64(Self.responseNamesAt) + responseHandleShift,
      UInt64(handles), deadline, port, key,
    ]
    return words.withUnsafeBufferPointer { context.callChannel(words: $0).status }
  }

  /// Submit a `Channel.call` record to this user's ring.
  func ringCall(
    _ channel: UInt64, transaction: UInt64, body: [UInt8] = [], key: UInt64,
    deadline: UInt64 = .max, capacity: Int = 256, handles: Int = 4,
    responseHandleShift: UInt64 = 0, requestBytes: Int? = nil
  ) {
    let written = storeRequest(transaction, body)
    let count = requestBytes ?? written
    let block: [UInt64] = [
      Host.userBase + UInt64(Self.requestAt), UInt64(count), 0, 0,
      Host.userBase + UInt64(Self.responseAt), UInt64(capacity),
      Host.userBase + UInt64(Self.responseNamesAt) + responseHandleShift, UInt64(handles),
    ]
    for (index, word) in block.enumerated() {
      memory.storeBytes(of: word, toByteOffset: Self.blockAt + index * 8, as: UInt64.self)
    }
    ring.push(
      .channelCall, key: key, channel: channel, Host.userBase + UInt64(Self.blockAt), 64, 0, 0,
      deadline: deadline)
  }

  /// `Port.wait`: the completions returned, or nil with the call's status.
  func wait(_ port: UInt64, max: Int = 4, deadline: UInt64 = 0)
    -> (status: UInt64, done: [CallCompletion])
  {
    let result = waitCalls.call(
      TarwinCall.portWait,
      [port, Host.userBase + UInt64(Self.completionsAt), UInt64(max), deadline])
    guard result.status == 0 else { return (result.status, []) }
    return (
      0,
      (0..<Int(result.first)).map { index in
        let at = Self.completionsAt + index * 64
        return CallCompletion(
          key: memory.load(fromByteOffset: at, as: UInt64.self),
          error: memory.load(fromByteOffset: at + 8, as: UInt32.self),
          result0: memory.load(fromByteOffset: at + 32, as: UInt64.self),
          result1: memory.load(fromByteOffset: at + 40, as: UInt64.self),
          detail: memory.load(fromByteOffset: at + 16, as: UInt64.self),
          subsystem: memory.load(fromByteOffset: at + 12, as: UInt16.self),
          errorFlags: memory.load(fromByteOffset: at + 14, as: UInt16.self))
      }
    )
  }

  func response(_ count: Int) -> [UInt8] {
    (0..<count).map { memory.load(fromByteOffset: Self.responseAt + $0, as: UInt8.self) }
  }

  /// A second name of `name`, with every right the caller may give.
  func duplicate(_ name: UInt64, file: StaticString = #filePath, line: UInt = #line) -> UInt64 {
    let copy = ring.kernel.call(TarwinCall.handleDuplicate, [name, .max])
    XCTAssertEqual(copy.status, 0, file: file, line: line)
    return copy.first
  }

  /// The server's side: take the request and answer it.
  func serve(
    _ end: UInt64, body: [UInt8] = [], handles: [UInt64] = [], file: StaticString = #filePath,
    line: UInt = #line
  ) {
    let request = ring.kernel.take(end)
    XCTAssertEqual(request.status, 0, file: file, line: line)
    guard request.bytes.count >= 24 else { return }
    var transaction: UInt64 = 0
    for index in 0..<8 { transaction |= UInt64(request.bytes[index]) << UInt64(index * 8) }
    XCTAssertEqual(
      ring.kernel.send(
        end, Self.message(transaction, reply: true, body: body), handles: handles
      ).status, 0, file: file, line: line)
  }
}

private func status(_ code: UInt32) -> UInt64 { syscallStatus(code, 1) }

private enum LargeCallLayout {
  static let requestAt = 4096
  static let blockAt = 32768
  static let responseAt = 40960
  static let responseNamesAt = 45056
  static let requestBytes = 16 * 1024
}

private func writeLargeRequest(_ user: CallUser, transaction: UInt64) {
  let header = CallUser.message(transaction, reply: false)
  for (index, byte) in header.enumerated() {
    user.memory.storeBytes(of: byte, toByteOffset: LargeCallLayout.requestAt + index, as: UInt8.self)
  }
}

private func largeCallWords(channel: UInt64, port: UInt64, key: UInt64) -> [UInt64] {
  [
    channel, Host.userBase + UInt64(LargeCallLayout.requestAt),
    UInt64(LargeCallLayout.requestBytes), 0, 0,
    Host.userBase + UInt64(LargeCallLayout.responseAt), 256,
    Host.userBase + UInt64(LargeCallLayout.responseNamesAt), 4,
    .max, port, key,
  ]
}

private func submitLargeRingCall(_ user: CallUser, channel: UInt64, key: UInt64) {
  let block = Array(largeCallWords(channel: channel, port: 0, key: key)[1..<9])
  for (index, word) in block.enumerated() {
    user.memory.storeBytes(
      of: word, toByteOffset: LargeCallLayout.blockAt + index * 8, as: UInt64.self)
  }
  user.ring.push(
    .channelCall, key: key, channel: channel,
    Host.userBase + UInt64(LargeCallLayout.blockAt), 64, 0, 0, deadline: .max)
}

/// A blocking side the asynchronous dispatch test never selects. The port
/// word is nonzero there, so any use of this context is a test failure.
private struct UnusedBlockingCaller: BlockingChannelCallCaller {
  var userRange: Range<UInt64> { 0..<0 }
  mutating func authorizeChannel(_ name: UInt64) -> UInt32 { 1 }
  mutating func startCall(
    channel: UInt64, parameters: ChannelCallParameters, deadline: UInt64
  ) -> BlockingCallStart { .failed(code: 1) }
  mutating func parkCaller(_ wait: BlockingCallWait) -> BlockingCallWake { .cancelled }
  mutating func collectCall(_ wait: BlockingCallWait) -> BlockingCallCollect {
    .failed(code: 1, detail: 0)
  }
  mutating func endCall(_ wait: BlockingCallWait) {}
}

final class AsyncCallTests: XCTestCase {
  /// Appendix A.3 and §16.4: the native kernel's `Channel.call` provider
  /// copies the five argument words beyond aarch64's register split before
  /// invocation, and the copied port and key select and complete the call.
  func testChannelCallSystemCallCopiesItsArgumentTail() {
    let kernel = CallHost(channels: 2)
    let process = kernel.host.process(handles: 16)
    let user = CallUser(kernel, process)
    let (a, b) = user.ring.kernel.createPair()
    let port = user.createPort()
    let request = CallUser.message(31, reply: false, body: [9])
    for (index, byte) in request.enumerated() {
      user.memory.storeBytes(of: byte, toByteOffset: CallUser.requestAt + index, as: UInt8.self)
    }
    let tailAt = 6656
    let tail: [UInt64] = [
      Host.userBase + UInt64(CallUser.responseNamesAt), 4, .max, port, 71,
    ]
    for (index, word) in tail.enumerated() {
      user.memory.storeBytes(of: word, toByteOffset: tailAt + index * 8, as: UInt64.self)
    }
    var provider = KernelChannelCalls(
      asynchronous: snapshotRingPorts(kernel.host, process, thread: 0, routing: kernel.routing),
      blocking: UnusedBlockingCaller())
    let registers = CallRegisters(
      a, Host.userBase + UInt64(CallUser.requestAt), UInt64(request.count), 0, 0,
      Host.userBase + UInt64(CallUser.responseAt), 256,
      Host.userBase + UInt64(tailAt))
    var scratch = [UInt64](repeating: 0, count: 12)

    let outcome = scratch.withUnsafeMutableBufferPointer { storage in
      dispatchCall(
        isa: .aarch64, savedPC: 0x1004, libraryCode: 0x1000..<0x1010,
        userRange: Memory(host: kernel.host).userRange, number: TarwinCall.channelCall,
        registers: registers, scratch: storage, provider: &provider)
    }

    guard case .returned(let submitted) = outcome else {
      return XCTFail("the channel call returns")
    }
    XCTAssertEqual(submitted.status, 0)
    user.serve(b, body: [6])
    let waited = user.wait(port)
    XCTAssertEqual(waited.status, 0)
    XCTAssertEqual(waited.done.first?.key, 71)
    XCTAssertEqual(waited.done.first?.error, 0)
  }

  /// §16.1 and §16.4: the system-call form of an asynchronous large call
  /// prepares its sleeping capture before the channel commit and consumes
  /// that one preparation in the commit.
  func testLargeSystemCallConsumesOnePreparedCapture() {
    let kernel = CallHost(
      channels: 2, queueBytes: 65_536, userWords: 8192, channelTransfers: true)
    let process = kernel.host.process(handles: 16)
    let user = CallUser(kernel, process)
    var context = snapshotRingPorts(kernel.host, process, thread: 0, routing: kernel.routing)
    let (a, _) = user.ring.kernel.createPair()
    let port = user.createPort()
    writeLargeRequest(user, transaction: 91)

    let words = largeCallWords(channel: a, port: port, key: 17)
    let submitted = words.withUnsafeBufferPointer { context.callChannel(words: $0) }.status

    XCTAssertEqual(submitted, 0)
    XCTAssertEqual(kernel.host.snapshotBox.events, ["prepare", "capture", "finish"])
    XCTAssertEqual(kernel.host.snapshotBox.snapshots.count, 1)
  }

  /// The submission-ring form is the same operation: one prepared capture,
  /// consumed exactly once when the ring drain commits the request.
  func testLargeRingCallConsumesOnePreparedCapture() {
    let kernel = CallHost(
      channels: 2, queueBytes: 65_536, userWords: 8192, channelTransfers: true)
    let process = kernel.host.process(handles: 16)
    let user = CallUser(kernel, process)
    var enterCalls = snapshotRingEnter(kernel.host, process, routing: kernel.routing)
    let (a, _) = user.ring.kernel.createPair()
    writeLargeRequest(user, transaction: 92)
    submitLargeRingCall(user, channel: a, key: 18)

    let words: [UInt64] = [user.ring.port, 0]
    let entered = words.withUnsafeBufferPointer {
      enterCalls.invoke(number: TarwinCall.portEnter, words: $0)
    }.status

    XCTAssertEqual(entered, timedOut)
    XCTAssertEqual(kernel.host.snapshotBox.events, ["prepare", "capture", "finish"])
    XCTAssertEqual(kernel.host.snapshotBox.snapshots.count, 1)
    XCTAssertEqual(user.ring.completions(), [])
  }

  /// A malformed large request never reaches the channel commit: finishing
  /// the operation releases its unused prepared capture exactly once.
  func testLargeCallRefusalReleasesItsPreparedCapture() {
    let kernel = CallHost(
      channels: 2, queueBytes: 65_536, userWords: 8192, channelTransfers: true)
    let process = kernel.host.process(handles: 16)
    let user = CallUser(kernel, process)
    var context = snapshotRingPorts(kernel.host, process, thread: 0, routing: kernel.routing)
    let (a, _) = user.ring.kernel.createPair()
    let port = user.createPort()
    writeLargeRequest(user, transaction: 0)

    let words = largeCallWords(channel: a, port: port, key: 19)
    let submitted = words.withUnsafeBufferPointer { context.callChannel(words: $0) }

    XCTAssertEqual(submitted.status, status(1))
    XCTAssertEqual(kernel.host.snapshotBox.events, ["prepare", "finish"])
    XCTAssertTrue(kernel.host.snapshotBox.snapshots.isEmpty)
  }

  /// Close settlement routes the pair with the same transfer-owner value it
  /// later stores back in the context. This owner is deliberately value
  /// state: if settlement made a second owner for routing, the copy-on-write
  /// read needed to classify the queued large reply would disappear with
  /// that copy and the assertion below would be zero.
  func testCloseSettlementPreservesTransferOwnerValueState() {
    let kernel = CallHost(
      channels: 2, queueBytes: 65_536, userWords: 8192, channelTransfers: true)
    let process = kernel.host.process(handles: 16)
    let user = CallUser(kernel, process)
    let (a, b) = user.ring.kernel.createPair()
    let port = user.createPort()
    XCTAssertEqual(user.call(a, transaction: 9, port: port, key: 31), 0)
    XCTAssertEqual(user.call(a, transaction: 10, port: port, key: 32), 0)
    XCTAssertEqual(user.ring.kernel.take(b).status, 0)

    // A large reply to the first call. The write's own routing matches and
    // parks that call but leaves the reply at the caller end for a thread of
    // the caller to collect; the second call keeps the end bound.
    let replyAt = 0xC000
    let replyBytes = 16 * 1024
    let reply = CallUser.message(9, reply: true)
    for (index, byte) in reply.enumerated() {
      user.memory.storeBytes(of: byte, toByteOffset: replyAt + index, as: UInt8.self)
    }
    var writeSpace = KernelChannelContext<Host.Machine, HostSnapshotTransfers>(
      calls: kernel.host.context(process, thread: 0, objectWait: true),
      channels: UnsafePointer(kernel.host.channels),
      transfers: HostSnapshotTransfers(host: kernel.host))
    writeSpace.routing = kernel.routing
    var write = ChannelWriteCalls(
      space: writeSpace, memory: Memory(host: kernel.host),
      lifecycle: writeSpace.retirement(), transfers: HostSnapshotTransfers(host: kernel.host))
    XCTAssertEqual(
      write.call(
        TarwinCall.channelWrite,
        [b, Host.userBase + UInt64(replyAt), UInt64(replyBytes), 0, 0]
      ).status, 0)
    XCTAssertEqual(kernel.host.snapshotBox.snapshots.count, 1)

    var closeSpace = KernelChannelContext<Host.Machine, ValueAccountingTransfers>(
      calls: kernel.host.context(process, thread: 0, objectWait: true),
      channels: UnsafePointer(kernel.host.channels),
      transfers: ValueAccountingTransfers(host: kernel.host))
    closeSpace.routing = kernel.routing
    var closes = HandleCalls(context: closeSpace)

    XCTAssertEqual(closes.call(TarwinCall.handleClose, [b]).status, 0)

    XCTAssertEqual(closes.context.transfers.reads, 1)
    XCTAssertEqual(closes.context.transfers.settlementEntries, 1)
    XCTAssertEqual(closes.context.transfers.serializedReads, 1)
    XCTAssertEqual(kernel.host.snapshotBox.snapshots.count, 1)
  }

  /// A refusal of the transfer owner's memory serialization does not drop
  /// the close. The end stays pending with its queued capture untouched until
  /// a later settlement edge can enter that serialization.
  func testRefusedCloseSettlementLeavesCloseQueuedForLaterEdge() {
    let kernel = CallHost(
      channels: 2, queueBytes: 65_536, userWords: 8192, channelTransfers: true)
    let process = kernel.host.process(handles: 16)
    let user = CallUser(kernel, process)
    let (a, b) = user.ring.kernel.createPair()
    let port = user.createPort()
    XCTAssertEqual(user.call(a, transaction: 9, port: port, key: 31), 0)
    XCTAssertEqual(user.call(a, transaction: 10, port: port, key: 32), 0)
    XCTAssertEqual(user.ring.kernel.take(b).status, 0)

    let replyAt = 0xC000
    let replyBytes = 16 * 1024
    let reply = CallUser.message(9, reply: true)
    for (index, byte) in reply.enumerated() {
      user.memory.storeBytes(of: byte, toByteOffset: replyAt + index, as: UInt8.self)
    }
    var writeSpace = KernelChannelContext<Host.Machine, HostSnapshotTransfers>(
      calls: kernel.host.context(process, thread: 0, objectWait: true),
      channels: UnsafePointer(kernel.host.channels),
      transfers: HostSnapshotTransfers(host: kernel.host))
    writeSpace.routing = kernel.routing
    var write = ChannelWriteCalls(
      space: writeSpace, memory: Memory(host: kernel.host),
      lifecycle: writeSpace.retirement(), transfers: HostSnapshotTransfers(host: kernel.host))
    XCTAssertEqual(
      write.call(
        TarwinCall.channelWrite,
        [b, Host.userBase + UInt64(replyAt), UInt64(replyBytes), 0, 0]
      ).status, 0)
    XCTAssertEqual(kernel.host.snapshotBox.snapshots.count, 1)

    var closeSpace = KernelChannelContext<Host.Machine, ValueAccountingTransfers>(
      calls: kernel.host.context(process, thread: 0, objectWait: true),
      channels: UnsafePointer(kernel.host.channels),
      transfers: ValueAccountingTransfers(host: kernel.host))
    closeSpace.routing = kernel.routing
    closeSpace.transfers.refusesSettlement = true
    var closes = HandleCalls(context: closeSpace)

    XCTAssertEqual(closes.call(TarwinCall.handleClose, [b]).status, 0)
    XCTAssertEqual(closes.context.transfers.settlementRefusals, 1)
    XCTAssertEqual(closes.context.transfers.settlementEntries, 0)
    XCTAssertEqual(closes.context.transfers.reads, 0)
    XCTAssertEqual(kernel.host.channels.pointee.pendingCount, 1)

    closes.context.transfers.refusesSettlement = false
    XCTAssertEqual(closes.context.settle(), 1)

    XCTAssertEqual(kernel.host.channels.pointee.pendingCount, 0)
    XCTAssertEqual(closes.context.transfers.settlementEntries, 1)
    XCTAssertEqual(closes.context.transfers.reads, 1)
    XCTAssertEqual(closes.context.transfers.serializedReads, 1)
    XCTAssertEqual(kernel.host.snapshotBox.snapshots.count, 1)
  }

  /// Tarwin §16.4 rule 2: a call with a completion port returns at once;
  /// the reply completes it on the port, in the buffers the call named.
  func testACallCompletesWithItsReply() {
    let kernel = CallHost(channels: 2)
    let user = CallUser(kernel, kernel.host.process(handles: 16))
    let (a, b) = user.ring.kernel.createPair()
    let port = user.createPort()
    XCTAssertEqual(user.call(a, transaction: 9, body: [1, 2, 3], port: port, key: 77), 0)
    // Nothing has answered yet.
    XCTAssertEqual(user.wait(port).status, timedOut)
    XCTAssertFalse(user.ring.kernel.asserted(port, 1))
    // The server sees the request as a message and answers it.
    user.serve(b, body: [40, 41, 42, 43])
    // The port says so before anything waits on it.
    XCTAssertTrue(user.ring.kernel.asserted(port, 1))
    let waited = user.wait(port)
    XCTAssertEqual(waited.status, 0)
    XCTAssertEqual(
      waited.done, [CallCompletion(key: 77, error: 0, result0: 28, result1: 0, detail: 0)])
    XCTAssertEqual(
      user.response(28), CallUser.message(9, reply: true, body: [40, 41, 42, 43]))
    // The reply was consumed by the call: nothing is left to read, and the
    // call completes once.
    XCTAssertNotEqual(user.ring.kernel.take(a).status, 0)
    XCTAssertEqual(user.wait(port).status, timedOut)
    XCTAssertFalse(user.ring.kernel.asserted(port, 1))
    XCTAssertEqual(kernel.space.pointee.boundCount, 0)
  }

  /// A thread asleep in `Port.wait` is the one that collects the reply.
  func testASleepingWaiterIsWokenByTheReply() {
    let kernel = CallHost(channels: 2)
    let process = kernel.host.process(handles: 16)
    let user = CallUser(kernel, process)
    let sleeper = CallUser(kernel, process, thread: 1)
    let (a, b) = user.ring.kernel.createPair()
    let port = user.createPort()
    XCTAssertEqual(user.call(a, transaction: 5, port: port, key: 1), 0)
    let waiting = Running { sleeper.wait(port, deadline: .max) }
    waitUntil { kernel.host.isBlocked(1) }
    user.serve(b, body: [8])
    let waited = waiting.result()
    XCTAssertEqual(waited?.status, 0)
    XCTAssertEqual(waited?.done.map(\.key), [1])
    XCTAssertEqual(waited?.done.first?.result0, 25)
  }

  /// A reply's handles are installed in the caller's table.
  func testAReplyCarriesHandles() {
    let kernel = CallHost(channels: 3)
    let user = CallUser(kernel, kernel.host.process(handles: 16))
    let (a, b) = user.ring.kernel.createPair()
    let (c, d) = user.ring.kernel.createPair()
    let port = user.createPort()
    XCTAssertEqual(user.call(a, transaction: 3, port: port, key: 4), 0)
    user.serve(b, handles: [c])
    let waited = user.wait(port)
    XCTAssertEqual(waited.done.map(\.error), [0])
    XCTAssertEqual(waited.done.first?.result1, 1)
    let moved = user.memory.load(fromByteOffset: CallUser.responseNamesAt, as: UInt64.self)
    XCTAssertEqual(user.ring.kernel.send(moved, [42]).status, 0)
    XCTAssertEqual(user.ring.kernel.take(d).bytes, [42])
  }

  /// LibTessera §10.2: an exact error reply is the service's own structured
  /// completion error, not a successful byte copy. Handles a malformed service
  /// attached to it are consumed rather than becoming result objects.
  func testAnErrorReplyCompletesAsTheServiceError() {
    let kernel = CallHost(channels: 3)
    let user = CallUser(kernel, kernel.host.process(handles: 16))
    let (a, b) = user.ring.kernel.createPair()
    let (c, _) = user.ring.kernel.createPair()
    let port = user.createPort()
    XCTAssertEqual(
      user.call(a, transaction: 6, port: port, key: 9, capacity: 0, handles: 0), 0)
    XCTAssertEqual(user.ring.kernel.take(b).status, 0)
    // Taking the request writes through the server's user output. Measure
    // after it so only response delivery is covered by the assertion below.
    let writableBefore = user.host.writableAccesses

    var body = [UInt8](repeating: 0, count: 16)
    // ShouldWait (24), subsystem 6, its required retryable flag and no detail.
    body[0] = 24
    body[4] = 6
    body[6] = 4
    var reply = CallUser.message(6, reply: true, body: body)
    reply[16] = 3
    XCTAssertEqual(user.ring.kernel.send(b, reply, handles: [c]).status, 0)

    let waited = user.wait(port)
    XCTAssertEqual(waited.status, 0)
    XCTAssertEqual(waited.done.count, 1)
    let completion = waited.done.first
    XCTAssertEqual(completion?.key, 9)
    XCTAssertEqual(completion?.error, 24)
    XCTAssertEqual(completion?.subsystem, 6)
    XCTAssertEqual(completion?.errorFlags, 4)
    XCTAssertEqual(completion?.result0, 0)
    XCTAssertEqual(completion?.result1, 0)
    XCTAssertEqual(
      user.host.writableAccesses, writableBefore,
      "an exact error completes without pinning response memory")
    XCTAssertEqual(user.memory.load(fromByteOffset: CallUser.responseNamesAt, as: UInt64.self), 0)
    XCTAssertNotEqual(user.ring.kernel.send(c, [1]).status, 0)
    XCTAssertEqual(kernel.space.pointee.boundCount, 0)
  }

  /// The submission-ring form of the same exact error is completion metadata
  /// too: no response capacities are consulted, no response memory is pinned
  /// and an attached transport handle is consumed rather than returned.
  func testARingErrorReplyCompletesAsTheServiceErrorWithoutResponseCapacity() {
    let kernel = CallHost(channels: 3)
    let user = CallUser(kernel, kernel.host.process(handles: 16))
    let (a, b) = user.ring.kernel.createPair()
    let (c, _) = user.ring.kernel.createPair()
    user.ringCall(a, transaction: 22, key: 6, capacity: 0, handles: 0)
    XCTAssertEqual(user.ring.enter(), timedOut)
    XCTAssertEqual(user.ring.kernel.take(b).status, 0)
    // As above, request delivery is server input and is not part of the
    // response-memory measurement.
    let writableBefore = user.host.writableAccesses

    var body = [UInt8](repeating: 0, count: 16)
    body[0] = 24
    body[4] = 6
    body[6] = 4
    var reply = CallUser.message(22, reply: true, body: body)
    reply[16] = 3
    XCTAssertEqual(user.ring.kernel.send(b, reply, handles: [c]).status, 0)

    XCTAssertEqual(user.ring.enter(), 0)
    XCTAssertEqual(
      user.ring.completions(),
      [
        RingCompletion(
          key: 6, error: 24, result0: 0, result1: 0, detail: 0,
          subsystem: 6, errorFlags: 4)
      ])
    XCTAssertEqual(
      user.host.writableAccesses, writableBefore,
      "an exact error completes without pinning response memory")
    XCTAssertNotEqual(user.ring.kernel.send(c, [1]).status, 0)
    XCTAssertEqual(kernel.space.pointee.boundCount, 0)
  }

  /// The exact-error pre-pass is not a length-only classifier: an ordinary
  /// successful response of the same 40-byte size is copied as payload.
  func testAFortyByteSuccessfulReplyRemainsPayload() {
    let kernel = CallHost(channels: 2)
    let user = CallUser(kernel, kernel.host.process(handles: 8))
    let (a, b) = user.ring.kernel.createPair()
    let port = user.createPort()
    XCTAssertEqual(user.call(a, transaction: 8, port: port, key: 11, handles: 0), 0)
    XCTAssertEqual(user.ring.kernel.take(b).status, 0)

    var body = [UInt8](repeating: 0, count: 16)
    body[0] = 24
    body[4] = 6
    body[6] = 4
    let reply = CallUser.message(8, reply: true, body: body)
    XCTAssertEqual(user.ring.kernel.send(b, reply).status, 0)

    let waited = user.wait(port)
    XCTAssertEqual(waited.done.count, 1)
    XCTAssertEqual(waited.done.first?.error, 0)
    XCTAssertEqual(waited.done.first?.result0, 40)
    XCTAssertEqual(waited.done.first?.result1, 0)
  }

  /// A reply only shaped like an error remains payload: exactness is part of
  /// the service-error contract, so malformed error bodies still complete by
  /// copied byte and handle counts and their handles remain owned results.
  func testAnInexactErrorReplyRemainsOrdinaryPayload() {
    let kernel = CallHost(channels: 3)
    let user = CallUser(kernel, kernel.host.process(handles: 16))
    let (a, b) = user.ring.kernel.createPair()
    let (c, d) = user.ring.kernel.createPair()
    let port = user.createPort()
    XCTAssertEqual(user.call(a, transaction: 7, port: port, key: 10), 0)
    XCTAssertEqual(user.ring.kernel.take(b).status, 0)

    var body = [UInt8](repeating: 0, count: 17)
    body[0] = 24
    body[4] = 6
    body[6] = 4
    // The first 40 bytes look like the strict error shape, but the wire
    // message is longer; truncating it must not turn payload into a kernel
    // completion error.
    var reply = CallUser.message(7, reply: true, body: body)
    reply[16] = 3
    XCTAssertEqual(user.ring.kernel.send(b, reply, handles: [c]).status, 0)

    let waited = user.wait(port)
    XCTAssertEqual(waited.done.count, 1)
    XCTAssertEqual(waited.done.first?.error, 0)
    XCTAssertEqual(waited.done.first?.result0, 41)
    XCTAssertEqual(waited.done.first?.result1, 1)
    let moved = user.memory.load(fromByteOffset: CallUser.responseNamesAt, as: UInt64.self)
    XCTAssertEqual(user.ring.kernel.send(moved, [42]).status, 0)
    XCTAssertEqual(user.ring.kernel.take(d).bytes, [42])
  }

  /// A reply the call's buffer cannot hold fails the call, saying what it
  /// needed, and is not left behind as a message.
  func testAReplyTooLargeFailsTheCall() {
    let kernel = CallHost(channels: 2)
    let user = CallUser(kernel, kernel.host.process(handles: 16))
    let (a, b) = user.ring.kernel.createPair()
    let (c, _) = user.ring.kernel.createPair()
    let port = user.createPort()
    XCTAssertEqual(
      user.call(a, transaction: 3, port: port, key: 4, capacity: 24, handles: 0), 0)
    user.serve(b, body: [UInt8](repeating: 7, count: 16), handles: [c])
    let waited = user.wait(port)
    XCTAssertEqual(waited.done.map(\.error), [7])
    XCTAssertEqual(waited.done.first?.detail, 40)
    XCTAssertEqual(waited.done.first?.result1, 1)
    XCTAssertNotEqual(user.ring.kernel.take(a).status, 0)
  }

  /// Replies complete the calls they answer, whatever order they come in.
  func testRepliesAreMatchedByTransaction() {
    let kernel = CallHost(channels: 2)
    let user = CallUser(kernel, kernel.host.process(handles: 16))
    let (a, b) = user.ring.kernel.createPair()
    let port = user.createPort()
    XCTAssertEqual(user.call(a, transaction: 11, port: port, key: 1), 0)
    XCTAssertEqual(user.call(a, transaction: 12, port: port, key: 2), 0)
    XCTAssertEqual(user.ring.kernel.take(b).status, 0)
    XCTAssertEqual(user.ring.kernel.take(b).status, 0)
    XCTAssertEqual(
      user.ring.kernel.send(b, CallUser.message(12, reply: true, body: [2])).status, 0)
    XCTAssertEqual(
      user.ring.kernel.send(b, CallUser.message(11, reply: true, body: [1, 1])).status, 0)
    var done: [CallCompletion] = []
    while done.count < 2 {
      let waited = user.wait(port)
      guard waited.status == 0 else { return XCTFail("a call never completed") }
      done += waited.done
    }
    done.sort { $0.key < $1.key }
    XCTAssertEqual(done.map(\.key), [1, 2])
    XCTAssertEqual(done.map(\.result0), [26, 25])
    XCTAssertEqual(done.map(\.error), [0, 0])
  }

  /// Tarwin §10.5 rule 2 and §16.4: a service response written through the
  /// submission ring is the same channel mutation as one written by the
  /// system call, so it completes the `Channel.call` it answers rather than
  /// stranding as ordinary queued input behind the write's own completion.
  func testARingWrittenReplyCompletesTheCall() {
    let kernel = CallHost(channels: 2)
    let user = CallUser(kernel, kernel.host.process(handles: 16))
    let (a, b) = user.ring.kernel.createPair()
    let port = user.createPort()
    XCTAssertEqual(user.call(a, transaction: 9, body: [1, 2, 3], port: port, key: 77), 0)
    XCTAssertEqual(user.wait(port).status, timedOut)
    // The server reads the request, then answers through the submission
    // ring rather than the write system call.
    XCTAssertEqual(user.ring.kernel.take(b).status, 0)
    let reply = CallUser.message(9, reply: true, body: [40, 41, 42, 43])
    user.ring.store(reply)
    user.ring.write(key: 5, b, count: reply.count)
    XCTAssertEqual(user.ring.enter(), 0)
    // The write operation itself completes in the ring with its counts.
    XCTAssertEqual(
      user.ring.completions(),
      [RingCompletion(key: 5, error: 0, result0: UInt64(reply.count), result1: 0, detail: 0)])
    // And the response it published completed the call on its port, exactly
    // as a response written by the system call does.
    let waited = user.wait(port)
    XCTAssertEqual(waited.status, 0)
    XCTAssertEqual(
      waited.done, [CallCompletion(key: 77, error: 0, result0: 28, result1: 0, detail: 0)])
    XCTAssertEqual(
      user.response(28), CallUser.message(9, reply: true, body: [40, 41, 42, 43]))
    // The reply was consumed by the call: nothing is left to read.
    XCTAssertNotEqual(user.ring.kernel.take(a).status, 0)
    XCTAssertEqual(kernel.space.pointee.boundCount, 0)
  }

  /// A ring-written message that is no live call's reply is not taken for
  /// one: it stays ordinary ordered input the process can read.
  func testARingWrittenStrangerReplyStaysAMessage() {
    let kernel = CallHost(channels: 2)
    let user = CallUser(kernel, kernel.host.process(handles: 16))
    let (a, b) = user.ring.kernel.createPair()
    let port = user.createPort()
    XCTAssertEqual(user.call(a, transaction: 9, port: port, key: 77), 0)
    XCTAssertEqual(user.ring.kernel.take(b).status, 0)
    let stranger = CallUser.message(444, reply: true, body: [7])
    user.ring.store(stranger)
    user.ring.write(key: 5, b, count: stranger.count)
    XCTAssertEqual(user.ring.enter(), 0)
    XCTAssertEqual(user.ring.completions().map(\.key), [5])
    XCTAssertEqual(user.wait(port).status, timedOut)
    XCTAssertEqual(user.ring.kernel.take(a).bytes, stranger)
  }

  /// A message that is not a reply is not taken for one: the process reads
  /// it, and the reply behind it then completes the call.
  func testAnOrdinaryMessageAheadOfTheReplyStaysAMessage() {
    let kernel = CallHost(channels: 2)
    let user = CallUser(kernel, kernel.host.process(handles: 16))
    let (a, b) = user.ring.kernel.createPair()
    let port = user.createPort()
    XCTAssertEqual(user.call(a, transaction: 6, port: port, key: 1), 0)
    XCTAssertEqual(user.ring.kernel.send(b, [1, 2, 3]).status, 0)
    user.serve(b)
    XCTAssertEqual(user.wait(port).status, timedOut)
    XCTAssertEqual(user.ring.kernel.take(a).bytes, [1, 2, 3])
    XCTAssertEqual(user.wait(port).done.map(\.key), [1])
  }

  /// §16.5: a caller's deadline expiring cancels its call, and the reply to
  /// it is discarded.
  func testADeadlineEndsTheCall() {
    let kernel = CallHost(channels: 2)
    let host = kernel.host
    host.manualClock.store(1000, ordering: .relaxed)
    let user = CallUser(kernel, host.process(handles: 16))
    let (a, b) = user.ring.kernel.createPair()
    let (c, d) = user.ring.kernel.createPair()
    let port = user.createPort()
    XCTAssertEqual(user.call(a, transaction: 6, port: port, key: 1, deadline: 5000), 0)
    XCTAssertEqual(user.call(c, transaction: 7, port: port, key: 2, deadline: 5000), 0)
    // The kernel's timer was asked for the deadline, and nothing ends early.
    XCTAssertEqual(kernel.space.pointee.nextDeadline, 5000)
    XCTAssertEqual(host.callPrograms.first, 5000)
    host.manualClock.store(4999, ordering: .relaxed)
    XCTAssertEqual(user.context.expireCalls(), 0)
    host.manualClock.store(5000, ordering: .relaxed)
    // One reply arrives after the deadline but before the timer ran: the
    // deadline has won all the same.
    user.serve(b)
    XCTAssertEqual(user.context.expireCalls(), 1)
    var done: [CallCompletion] = []
    while done.count < 2 {
      let waited = user.wait(port)
      guard waited.status == 0 else { return XCTFail("a call never timed out") }
      done += waited.done
    }
    XCTAssertEqual(Set(done.map(\.key)), [1, 2])
    XCTAssertEqual(done.map(\.error), [25, 25])
    XCTAssertNotEqual(user.ring.kernel.take(a).status, 0)
    XCTAssertEqual(kernel.space.pointee.boundCount, 0)
    _ = d
  }

  /// Entering the completion port is itself a deadline point: a caller need
  /// not run the kernel's timer hook by hand before `Port.wait` can observe
  /// Timeout, and a reply that arrived after the deadline cannot win.
  func testWaitingOnThePortExpiresADeadlineFirst() {
    let kernel = CallHost(channels: 2)
    let host = kernel.host
    host.manualClock.store(1000, ordering: .relaxed)
    let user = CallUser(kernel, host.process(handles: 16))
    let (a, b) = user.ring.kernel.createPair()
    let port = user.createPort()
    XCTAssertEqual(user.call(a, transaction: 6, port: port, key: 1, deadline: 5000), 0)
    host.manualClock.store(4999, ordering: .relaxed)
    XCTAssertEqual(user.wait(port).status, timedOut)
    host.manualClock.store(5000, ordering: .relaxed)
    user.serve(b)
    // No explicit expireCalls: the wait itself retires the deadline before
    // it looks for completions.
    XCTAssertEqual(
      user.wait(port).done,
      [CallCompletion(key: 1, error: 25, result0: 0, result1: 0, detail: 0, subsystem: 1)])
    XCTAssertNotEqual(user.ring.kernel.take(a).status, 0)
    XCTAssertEqual(kernel.space.pointee.boundCount, 0)
  }

  /// A call whose deadline had passed when it was made is taken on, sends
  /// nothing and completes as Timeout.
  func testACallMadeAfterItsDeadlineTimesOut() {
    let kernel = CallHost(channels: 2)
    kernel.host.manualClock.store(1000, ordering: .relaxed)
    let user = CallUser(kernel, kernel.host.process(handles: 16))
    let (a, b) = user.ring.kernel.createPair()
    let port = user.createPort()
    XCTAssertEqual(user.call(a, transaction: 6, port: port, key: 1, deadline: 500), 0)
    XCTAssertEqual(user.wait(port).done.map(\.error), [25])
    XCTAssertNotEqual(user.ring.kernel.take(b).status, 0)
  }

  /// End capacity is measured only after deadline and duplicate evidence.
  /// A full end therefore still reports an already-passed deadline as the
  /// call's Timeout completion, and still rejects a duplicate as malformed
  /// submission rather than as lack of room.
  func testDeadlineAndDuplicateEvidencePrecedeEndCapacity() {
    let kernel = CallHost(channels: 2, callsPerEnd: 1)
    kernel.host.manualClock.store(1000, ordering: .relaxed)
    let user = CallUser(kernel, kernel.host.process(handles: 16))
    let (a, b) = user.ring.kernel.createPair()
    let port = user.createPort()
    XCTAssertEqual(user.call(a, transaction: 6, port: port, key: 1), 0)
    XCTAssertEqual(user.call(a, transaction: 6, port: port, key: 2), status(1))
    XCTAssertEqual(user.call(a, transaction: 7, port: port, key: 3, deadline: 500), 0)
    XCTAssertEqual(user.call(a, transaction: 6, port: port, key: 4, deadline: 500), 0)

    let done = user.wait(port).done
    XCTAssertEqual(done.map(\.key), [3, 4])
    XCTAssertEqual(done.map(\.error), [25, 25])
    XCTAssertEqual(kernel.space.pointee.boundCount, 1)
    XCTAssertEqual(user.ring.kernel.take(b).bytes.count, 24)
    XCTAssertNotEqual(user.ring.kernel.take(b).status, 0)
  }

  /// §16.5: `Port.cancel` ends a call as Cancelled, and the reply to a
  /// cancelled call is discarded, whether it came before or after.
  func testACancelledCallIsCancelledOnceAndItsReplyDiscarded() {
    let kernel = CallHost(channels: 2)
    let user = CallUser(kernel, kernel.host.process(handles: 16))
    let (a, b) = user.ring.kernel.createPair()
    let port = user.createPort()
    // Cancelled before the reply.
    XCTAssertEqual(user.call(a, transaction: 6, port: port, key: 1), 0)
    XCTAssertEqual(user.portCalls.call(TarwinCall.portCancel, [port, 1]).status, 0)
    XCTAssertEqual(user.wait(port).done.map(\.error), [26])
    XCTAssertEqual(kernel.space.pointee.boundCount, 0)
    // Cancelled after the reply arrived, before anything collected it.
    XCTAssertEqual(user.ring.kernel.take(b).status, 0)
    XCTAssertEqual(user.call(a, transaction: 7, port: port, key: 2), 0)
    user.serve(b)
    XCTAssertEqual(user.portCalls.call(TarwinCall.portCancel, [port, 2]).status, 0)
    XCTAssertEqual(user.wait(port).done.map(\.error), [26])
    XCTAssertNotEqual(user.ring.kernel.take(a).status, 0)
    XCTAssertEqual(user.wait(port).status, timedOut)
    // The transaction is free again.
    XCTAssertEqual(user.call(a, transaction: 7, port: port, key: 3), 0)
    user.serve(b)
    XCTAssertEqual(user.wait(port).done.map(\.error), [0])
  }

  /// Closing the name a call was made through cancels the call.
  func testClosingTheNameCancelsItsCalls() {
    let kernel = CallHost(channels: 2)
    let user = CallUser(kernel, kernel.host.process(handles: 16))
    let (a, b) = user.ring.kernel.createPair()
    let port = user.createPort()
    XCTAssertEqual(user.call(a, transaction: 6, port: port, key: 1), 0)
    user.ring.kernel.close(a)
    XCTAssertEqual(user.wait(port).done.map(\.error), [26])
    XCTAssertEqual(kernel.space.pointee.boundCount, 0)
    _ = b
  }

  /// Tarwin §9.1 names operations by the exact handle they were started
  /// through, not merely by their object. Closing one duplicate cancels the
  /// calls made through it while a call made through another name of the
  /// same end remains live and completes.
  func testClosingOneDuplicateCancelsOnlyTheCallsMadeThroughIt() {
    let kernel = CallHost(channels: 2)
    let user = CallUser(kernel, kernel.host.process(handles: 16))
    let (a, b) = user.ring.kernel.createPair()
    let copy = user.duplicate(a)
    let port = user.createPort()
    XCTAssertEqual(user.call(copy, transaction: 6, port: port, key: 1), 0)
    XCTAssertEqual(user.call(a, transaction: 7, port: port, key: 2), 0)

    user.ring.kernel.close(copy)
    user.context.ports.settle()

    let cancelled = user.wait(port)
    XCTAssertEqual(cancelled.done.map(\.key), [1])
    XCTAssertEqual(cancelled.done.first?.error, 26)
    XCTAssertEqual(user.wait(port).status, timedOut)
    // The cancelled call's request is taken but not answered, so no orphan
    // reply can become ambiguous ordinary input ahead of the surviving call's
    // reply. The other name's call still takes its own reply.
    let cancelledRequest = user.ring.kernel.take(b)
    XCTAssertEqual(cancelledRequest.status, 0)
    XCTAssertEqual(cancelledRequest.bytes.first, 6)
    user.serve(b, body: [8])
    let waited = user.wait(port)
    XCTAssertEqual(waited.done.map(\.key), [2])
    XCTAssertEqual(waited.done.first?.error, 0)
    XCTAssertEqual(kernel.space.pointee.boundCount, 0)
  }

  /// A `Channel.call` consumed from a submission ring is owned by the
  /// channel name in its record exactly as the system-call form is: closing
  /// that duplicate cancels it without cancelling the call made through the
  /// surviving name.
  func testClosingOneDuplicateCancelsOnlyTheRingCallsMadeThroughIt() {
    let kernel = CallHost(channels: 2)
    let user = CallUser(kernel, kernel.host.process(handles: 16))
    let (a, b) = user.ring.kernel.createPair()
    let copy = user.duplicate(a)
    user.ringCall(copy, transaction: 8, key: 3)
    XCTAssertEqual(user.ring.enter(), timedOut)
    // Ring capture is deferred, so the second request is written only after
    // the first enter has copied the first request out of the shared test
    // buffer.
    user.ringCall(a, transaction: 9, key: 4)
    XCTAssertEqual(user.ring.enter(), timedOut)

    user.ring.kernel.close(copy)
    user.context.ports.settle()

    XCTAssertEqual(user.ring.enter(), 0)
    let cancelled = user.ring.completions()
    XCTAssertEqual(cancelled.map(\.key), [3])
    XCTAssertEqual(cancelled.first?.error, 26)
    // Leave the cancelled transaction unanswered; answer only the surviving
    // name's request.
    let cancelledRequest = user.ring.kernel.take(b)
    XCTAssertEqual(cancelledRequest.status, 0)
    XCTAssertEqual(cancelledRequest.bytes.first, 8)
    user.serve(b, body: [9])
    XCTAssertEqual(user.ring.enter(), 0)
    XCTAssertEqual(
      user.ring.completions(),
      [RingCompletion(key: 4, error: 0, result0: 25, result1: 0, detail: 0)])
    XCTAssertEqual(kernel.space.pointee.boundCount, 0)
  }

  /// §16.5: closing a channel end fails the pending calls of the other end
  /// with PeerClosed.
  func testClosingThePeerFailsPendingCalls() {
    let kernel = CallHost(channels: 2)
    let user = CallUser(kernel, kernel.host.process(handles: 16))
    let (a, b) = user.ring.kernel.createPair()
    let port = user.createPort()
    XCTAssertEqual(user.call(a, transaction: 6, port: port, key: 1), 0)
    XCTAssertEqual(user.call(a, transaction: 7, port: port, key: 2), 0)
    user.ring.kernel.close(b)
    let waited = user.wait(port)
    XCTAssertEqual(waited.done.map(\.error), [27, 27])
    XCTAssertEqual(Set(waited.done.map(\.key)), [1, 2])
    // A call made on the end afterwards fails the same way.
    XCTAssertEqual(user.call(a, transaction: 8, port: port, key: 3), 0)
    XCTAssertEqual(user.wait(port).done.map(\.error), [27])
    XCTAssertEqual(kernel.space.pointee.boundCount, 0)
  }

  /// A reply written before the peer closed still completes its call.
  func testAReplyWrittenBeforeTheCloseIsDelivered() {
    let kernel = CallHost(channels: 2)
    let user = CallUser(kernel, kernel.host.process(handles: 16))
    let (a, b) = user.ring.kernel.createPair()
    let port = user.createPort()
    XCTAssertEqual(user.call(a, transaction: 6, port: port, key: 1), 0)
    XCTAssertEqual(user.call(a, transaction: 7, port: port, key: 2), 0)
    user.serve(b, body: [5])
    user.ring.kernel.close(b)
    var done: [CallCompletion] = []
    while done.count < 2 {
      let waited = user.wait(port)
      guard waited.status == 0 else { return XCTFail("a call never completed") }
      done += waited.done
    }
    done.sort { $0.key < $1.key }
    XCTAssertEqual(done.map(\.error), [0, 27])
    XCTAssertEqual(done.first?.result0, 25)
  }

  /// A request shorter than the fixed v1 service header is refused before
  /// the kernel reads the transaction. The memory at the request address is
  /// deliberately a complete header while its declared length is 23 bytes:
  /// the refusal must come from the length, not from incidentally readable
  /// bytes beyond the message.
  func testSystemCallRefusesAShortRequestBeforeReadingItsHeader() {
    let kernel = CallHost(channels: 2)
    let user = CallUser(kernel, kernel.host.process(handles: 16))
    let (a, b) = user.ring.kernel.createPair()
    let port = user.createPort()

    let submitted = user.call(a, transaction: 11, port: port, key: 7, requestBytes: 23)

    XCTAssertEqual(submitted, status(1))
    XCTAssertEqual(kernel.space.pointee.boundCount, 0)
    XCTAssertNotEqual(user.ring.kernel.take(b).status, 0)
    XCTAssertEqual(user.wait(port).status, timedOut)
  }

  /// The submission-ring form is the same input contract and reports the
  /// refusal as the operation's completion rather than trusting the bytes
  /// that happen to follow a short message.
  func testRingCallRefusesAShortRequestBeforeReadingItsHeader() {
    let kernel = CallHost(channels: 2)
    let user = CallUser(kernel, kernel.host.process(handles: 16))
    let (a, b) = user.ring.kernel.createPair()
    user.ringCall(a, transaction: 14, key: 10, requestBytes: 23)

    XCTAssertEqual(user.ring.enter(), 0)

    XCTAssertEqual(user.ring.completions().map(\.error), [1])
    XCTAssertEqual(kernel.space.pointee.boundCount, 0)
    XCTAssertNotEqual(user.ring.kernel.take(b).status, 0)
  }

  /// A nonempty response handle array is read as words. The system-call
  /// form refuses a misaligned array before the request can be sent.
  func testSystemCallRefusesAMisalignedResponseHandleArray() {
    let kernel = CallHost(channels: 2)
    let user = CallUser(kernel, kernel.host.process(handles: 16))
    let (a, b) = user.ring.kernel.createPair()
    let port = user.createPort()

    let submitted = user.call(
      a, transaction: 12, port: port, key: 8, handles: 1, responseHandleShift: 1)

    XCTAssertEqual(submitted, status(1))
    XCTAssertEqual(kernel.space.pointee.boundCount, 0)
    XCTAssertNotEqual(user.ring.kernel.take(b).status, 0)
    XCTAssertEqual(user.wait(port).status, timedOut)
  }

  /// The submission-ring form is the same operand contract: malformed input
  /// is the record's refusal completion and nothing moves across the channel.
  func testRingCallRefusesAMisalignedResponseHandleArray() {
    let kernel = CallHost(channels: 2)
    let user = CallUser(kernel, kernel.host.process(handles: 16))
    let (a, b) = user.ring.kernel.createPair()
    user.ringCall(a, transaction: 13, key: 9, responseHandleShift: 1)

    XCTAssertEqual(user.ring.enter(), 0)

    XCTAssertEqual(user.ring.completions().map(\.error), [1])
    XCTAssertEqual(kernel.space.pointee.boundCount, 0)
    XCTAssertNotEqual(user.ring.kernel.take(b).status, 0)
  }

  /// The submission's own failures are the call's status, and take nothing.
  func testASubmissionThatCannotBeTakenOnFails() {
    let kernel = CallHost(channels: 2, callsPerEnd: 2)
    let user = CallUser(kernel, kernel.host.process(handles: 16))
    let (a, _) = user.ring.kernel.createPair()
    let port = user.createPort()
    XCTAssertEqual(user.call(0xdead_0000, transaction: 1, port: port, key: 1), status(2))
    XCTAssertEqual(user.call(port, transaction: 1, port: port, key: 1), status(3))
    XCTAssertEqual(user.call(a, transaction: 1, port: 0xdead_0000, key: 1), status(2))
    XCTAssertEqual(user.call(a, transaction: 1, port: a, key: 1), status(3))
    // A request without a transaction is not a call.
    XCTAssertEqual(user.call(a, transaction: 0, port: port, key: 1), status(1))
    XCTAssertEqual(kernel.space.pointee.boundCount, 0)
    // A transaction in flight cannot be used twice, and an end has room for
    // so many calls.
    XCTAssertEqual(user.call(a, transaction: 1, port: port, key: 1), 0)
    XCTAssertNotEqual(user.call(a, transaction: 1, port: port, key: 2), 0)
    XCTAssertEqual(user.call(a, transaction: 2, port: port, key: 2), 0)
    XCTAssertEqual(user.call(a, transaction: 3, port: port, key: 3), status(24))
    XCTAssertEqual(user.wait(port).status, timedOut)
  }

  /// §10.5 rule 2: a `Channel.call` record of a submission ring is the
  /// same call, completing in the completion ring.
  func testACallSubmittedThroughTheRingCompletesInTheRing() {
    let kernel = CallHost(channels: 2)
    let user = CallUser(kernel, kernel.host.process(handles: 16))
    let (a, b) = user.ring.kernel.createPair()
    user.ringCall(a, transaction: 21, body: [9, 9], key: 5)
    XCTAssertEqual(user.ring.enter(), timedOut)
    XCTAssertEqual(user.ring.completions(), [])
    let request = user.ring.kernel.take(b)
    XCTAssertEqual(request.bytes, CallUser.message(21, reply: false, body: [9, 9]))
    XCTAssertEqual(
      user.ring.kernel.send(b, CallUser.message(21, reply: true, body: [3, 4, 5])).status, 0)
    XCTAssertEqual(user.ring.enter(), 0)
    XCTAssertEqual(
      user.ring.completions(),
      [RingCompletion(key: 5, error: 0, result0: 27, result1: 0, detail: 0)])
    XCTAssertEqual(user.response(27), CallUser.message(21, reply: true, body: [3, 4, 5]))
    XCTAssertEqual(kernel.space.pointee.boundCount, 0)
  }

  /// A response written through a submission ring is the same channel
  /// mutation as one written by the system call: the asynchronous call it
  /// answers is routed, collected by the caller's own port entry and
  /// completed in the ring.
  func testAResponseWrittenThroughTheRingCompletesARingCall() {
    let kernel = CallHost(channels: 2)
    let user = CallUser(kernel, kernel.host.process(handles: 16))
    let (a, b) = user.ring.kernel.createPair()
    user.ringCall(a, transaction: 31, body: [9, 9], key: 5)
    XCTAssertEqual(user.ring.enter(), timedOut)
    let request = user.ring.kernel.take(b)
    XCTAssertEqual(request.bytes, CallUser.message(31, reply: false, body: [9, 9]))

    let reply = CallUser.message(31, reply: true, body: [3, 4, 5])
    user.ring.store(reply)
    user.ring.write(key: 7, b, count: reply.count)
    XCTAssertEqual(user.ring.enter(), 0)
    XCTAssertEqual(
      user.ring.completions(),
      [
        RingCompletion(key: 7, error: 0, result0: UInt64(reply.count), result1: 0, detail: 0),
        RingCompletion(key: 5, error: 0, result0: UInt64(reply.count), result1: 0, detail: 0),
      ])
    XCTAssertEqual(user.response(reply.count), reply)
    XCTAssertEqual(kernel.space.pointee.boundCount, 0)
  }

  /// A ring call fails in its completion the way the call fails.
  func testRingCallFailuresAreCompletions() {
    let kernel = CallHost(channels: 2)
    let user = CallUser(kernel, kernel.host.process(handles: 16))
    let (a, b) = user.ring.kernel.createPair()
    user.ringCall(0xdead_0000, transaction: 1, key: 1)
    user.ringCall(a, transaction: 0, key: 2)
    XCTAssertEqual(user.ring.enter(), 0)
    var done = user.ring.completions()
    done.sort { $0.key < $1.key }
    XCTAssertEqual(done.map(\.key), [1, 2])
    XCTAssertEqual(done.map(\.error), [2, 1])
    // Cancelled through the port before the reply.
    user.ringCall(a, transaction: 4, key: 3)
    XCTAssertEqual(user.ring.enter(), timedOut)
    XCTAssertEqual(user.portCalls.call(TarwinCall.portCancel, [user.ring.port, 3]).status, 0)
    XCTAssertEqual(user.ring.enter(), 0)
    XCTAssertEqual(user.ring.completions().map(\.error), [26])
    // The peer closing ends it too.
    XCTAssertEqual(user.ring.kernel.take(b).status, 0)
    user.ringCall(a, transaction: 5, key: 4)
    XCTAssertEqual(user.ring.enter(), timedOut)
    user.ring.kernel.close(b)
    XCTAssertEqual(user.ring.enter(), 0)
    XCTAssertEqual(user.ring.completions().map(\.error), [27])
    XCTAssertEqual(kernel.space.pointee.boundCount, 0)
  }

  /// A reply is copied into the caller's memory by a thread of the caller
  /// only: a thread of another process that waits on the same port leaves
  /// the work where it is, and the caller's own wait completes the call.
  func testAnotherProcessWaitingOnThePortDoesNotCollectTheReply() {
    let kernel = CallHost(channels: 2)
    let host = kernel.host
    let process = host.process(handles: 16)
    let other = host.process(handles: 16)
    let user = CallUser(kernel, process)
    let stranger = CallUser(kernel, other, thread: 1)
    let (a, b) = user.ring.kernel.createPair()
    let port = user.createPort()
    // The kernel gives the other process a handle to the same port.
    let machine = user.context.ports.calls.machine
    var calls = user.context.ports.calls
    let installed: UInt64? = {
      guard
        case .value(let name) = calls.withObject(
          named: port, need: 0,
          { header in
            other.pointee.withTable(space: UnsafePointer(host.space), machine: machine) {
              table, _ -> UInt64 in
              guard
                case .installed(let name) = table.install(
                  header, rights: header.pointee.maximumRights)
              else { return 0 }
              return name
            }
          })
      else { return nil }
      return name
    }()
    guard let shared = installed, shared != 0 else {
      return XCTFail("the port was not installed")
    }
    XCTAssertEqual(user.call(a, transaction: 6, port: port, key: 1), 0)
    user.serve(b, body: [1, 2])
    // The stranger learns nothing and collects nothing, however often.
    XCTAssertEqual(stranger.wait(shared).status, timedOut)
    XCTAssertEqual(stranger.wait(shared).status, timedOut)
    let waited = user.wait(port)
    XCTAssertEqual(waited.done.map(\.key), [1])
    XCTAssertEqual(waited.done.first?.result0, 26)
  }
}
