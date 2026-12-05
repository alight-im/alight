import TarwinABI
import TarwinIPC
import TarwinIPCChannels
import TarwinIPCObservers
import TarwinObject
import TarwinSyscall
import XCTest

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

private final class CallSubmitter: ChannelCallSubmitter {
  var executor: CallExecutor
  init(_ executor: consuming CallExecutor) { self.executor = executor }
  func callChannel(
    process: UInt64, object: UInt64, parameters: ChannelCallParameters, deadline: UInt64,
    key: UInt64, table: inout HandleTable, at now: UInt64,
    port: UInt64, queue: inout CompletionPort
  ) -> RingOperationOutcome {
    executor.callChannel(
      process: process, object: object, parameters: parameters, deadline: deadline,
      key: key, table: &table, at: now, port: port, queue: &queue)
  }
}

private final class CallPortNotes: PortNotifications {
  var wakes: [UInt64] = []
  func portEvent(_ event: PortQueueEvent) {}
  func wakeOne(port: UInt64) { wakes.append(port) }
  func scheduleCancel(port: UInt64, source: UInt64, operation: PortOperation) {}
}

/// One process holding a channel end and a port, entered through the
/// system-call providers only.
private final class CallCaller: ChannelCallCaller, PortNamespace {
  let fixture = RingCallFixture()
  let header = UnsafeMutablePointer<ObjectHeader>.allocate(capacity: 1)
  let slab = UnsafeMutableBufferPointer<PortSlot>.allocate(capacity: 4)
  var entry: PortObject
  var calls: CallSubmitter
  var notes = CallPortNotes()
  var now: UInt64 = 10
  var memoryReads = 0

  init() {
    header.initialize(
      to: ObjectHeader(
        source: KoidSource(), ownerJob: 1, kind: TarwinKind.port,
        maximumRights: PortObject.initialRights)!)
    slab.initialize(repeating: PortSlot())
    entry = PortObject(header: .init(header), storage: slab)!
    calls = CallSubmitter(makeCallExecutor(fixture))
  }

  deinit {
    fixture.finish()
    XCTAssertEqual(header.pointee.release(), .destroy)
    header.deinitialize(count: 1)
    header.deallocate()
    slab.deinitialize()
    slab.deallocate()
  }

  var userRange: Range<UInt64> { fixture.userBase..<fixture.userBase + 4096 }

  func authorizeChannel(_ name: UInt64) -> UInt32 {
    switch fixture.table.reader.pinWithinEpoch(
      name, kind: TarwinKind.channel, need: TarwinRights.write)
    {
    case .invalidHandle: return 2
    case .wrongType: return 3
    case .accessDenied: return 4
    case .found(let grant):
      grant.drop { _ in }
      return 0
    }
  }

  func withCallPort(
    named: UInt64,
    _ body: (
      inout PortObject, inout HandleTable, UInt64, inout CallSubmitter, inout CallPortNotes, UInt64
    ) -> CallResult
  ) -> CallResult {
    body(&entry, &fixture.table, 9, &calls, &notes, now)
  }

  func withNewPort(_ body: (inout PortObject, inout HandleTable) -> CallResult) -> CallResult {
    body(&entry, &fixture.table)
  }
  func withPort(
    named: UInt64,
    _ body: (inout PortObject, borrowing HandleTable, inout CallPortNotes, UInt64) -> CallResult
  ) -> CallResult {
    body(&entry, fixture.table, &notes, now)
  }
  func readWords(from: UInt64, into: UnsafeMutableBufferPointer<UInt64>) -> Bool { false }

  func nextCompletion() -> PortPacket? {
    entry.withQueue(notify: { _ in }) { $0.take() }
  }
}

private func invoke<P: CallProvider>(_ provider: inout P, _ number: UInt64, _ words: [UInt64])
  -> CallResult
{
  words.withUnsafeBufferPointer { provider.invoke(number: number, words: $0) }
}

private func code(_ result: CallResult) -> UInt32 { UInt32(truncatingIfNeeded: result.status) }

/// A blocking-form context that refuses every channel and remembers which
/// ones it was asked about: enough to see which form a call reached.
private final class RefusingBlockingCaller: BlockingChannelCallCaller {
  var asked: [UInt64] = []
  var userRange: Range<UInt64> { 0..<UInt64.max }
  func authorizeChannel(_ name: UInt64) -> UInt32 {
    asked.append(name)
    return 2
  }
  func startCall(channel: UInt64, parameters: ChannelCallParameters, deadline: UInt64)
    -> BlockingCallStart
  { .failed(code: 2) }
  func parkCaller(_ wait: BlockingCallWait) -> BlockingCallWake { .cancelled }
  func collectCall(_ wait: BlockingCallWait) -> BlockingCallCollect { .pending }
  func endCall(_ wait: BlockingCallWait) {}
}

final class AsyncChannelCallsTests: XCTestCase {
  private func open() -> (CallCaller, channel: UInt64, port: UInt64) {
    let caller = CallCaller()
    let channel = caller.fixture.install(0)
    var ports = PortCalls(context: caller)
    let created = invoke(&ports, TarwinCall.portCreate, [0])
    XCTAssertEqual(created.status, 0)
    return (caller, channel, created.first)
  }

  private func words(
    _ caller: CallCaller, channel: UInt64, port: UInt64, deadline: UInt64 = .max,
    request: UInt64? = nil, key: UInt64 = 55
  ) -> [UInt64] {
    let base = caller.fixture.userBase
    return [channel, request ?? base, 24, 0, 0, base + 1024, 128, 0, 0, deadline, port, key]
  }

  /// One call number carries both forms: a completion port selects the
  /// asynchronous one, no port the blocking one.
  func testThePortWordSelectsTheFormOfTheCall() {
    let (caller, channel, port) = open()
    caller.fixture.request(transaction: 77)
    let blocking = RefusingBlockingCaller()
    var provider = ChannelCalls(asynchronous: caller, blocking: blocking)

    let withoutPort = invoke(
      &provider, TarwinCall.channelCall, words(caller, channel: channel, port: 0, key: 0))
    XCTAssertEqual(code(withoutPort), 2)
    XCTAssertEqual(blocking.asked, [channel])
    XCTAssertNil(caller.fixture.pair.peek(at: .b))
    XCTAssertEqual(caller.fixture.calls.count, 0)

    let withPort = invoke(
      &provider, TarwinCall.channelCall, words(caller, channel: channel, port: port))
    XCTAssertEqual(withPort.status, 0)
    XCTAssertEqual(blocking.asked, [channel])
    XCTAssertEqual(caller.fixture.pair.peek(at: .b)?.bytes, 24)
    XCTAssertEqual(caller.fixture.calls.count, 1)
  }

  func testCallSendsTheRequestAndOwesOneCompletion() {
    let (caller, channel, port) = open()
    caller.fixture.request(transaction: 77)
    var provider = AsyncChannelCalls(context: caller)

    let result = invoke(
      &provider, TarwinCall.channelCall, words(caller, channel: channel, port: port))

    XCTAssertEqual(result.status, 0)
    XCTAssertEqual(caller.fixture.pair.peek(at: .b)?.bytes, 24)
    XCTAssertEqual(caller.fixture.calls.count, 1)
    XCTAssertNil(caller.nextCompletion())
    XCTAssertEqual(caller.notes.wakes.count, 0)
  }

  func testRequestTheChannelCannotTakeIsTheCallsCompletion() {
    let (caller, channel, port) = open()
    caller.fixture.fillQueue()
    caller.fixture.request(transaction: 78)
    var provider = AsyncChannelCalls(context: caller)

    let result = invoke(
      &provider, TarwinCall.channelCall, words(caller, channel: channel, port: port, key: 91))

    XCTAssertEqual(result.status, 0)
    XCTAssertEqual(caller.fixture.calls.count, 0)
    let packet = caller.nextCompletion()
    XCTAssertEqual(packet?.key, 91)
    XCTAssertNotEqual(packet?.error, 0)
    XCTAssertNil(caller.nextCompletion())
  }

  func testDeadlineAlreadyPassedCompletesWithTimeoutAndSendsNothing() {
    let (caller, channel, port) = open()
    caller.fixture.request(transaction: 79)
    caller.now = 500
    var provider = AsyncChannelCalls(context: caller)

    let result = invoke(
      &provider, TarwinCall.channelCall,
      words(caller, channel: channel, port: port, deadline: 100, key: 12))

    XCTAssertEqual(result.status, 0)
    XCTAssertNil(caller.fixture.pair.peek(at: .b))
    XCTAssertEqual(caller.fixture.calls.count, 0)
    let packet = caller.nextCompletion()
    XCTAssertEqual(packet?.key, 12)
    XCTAssertEqual(packet?.error, code(CallResult(status: syscallStatus(25, 1))))
    XCTAssertEqual(caller.notes.wakes.count, 1)
    XCTAssertNil(caller.nextCompletion())
  }

  func testHandlesAreJudgedBeforeUserMemory() {
    let (caller, channel, port) = open()
    caller.fixture.request(transaction: 80)
    var provider = AsyncChannelCalls(context: caller)
    let outside = caller.userRange.upperBound + 4096

    let noChannel = invoke(
      &provider, TarwinCall.channelCall,
      words(caller, channel: channel ^ 0xff00, port: port, request: outside))
    let portIsChannel = invoke(
      &provider, TarwinCall.channelCall,
      words(caller, channel: channel, port: channel, request: outside))
    let badMemory = invoke(
      &provider, TarwinCall.channelCall,
      words(caller, channel: channel, port: port, request: outside))

    XCTAssertEqual(code(noChannel), 2)
    XCTAssertEqual(code(portIsChannel), 3)
    XCTAssertEqual(code(badMemory), 1)
    XCTAssertEqual(caller.fixture.calls.count, 0)
    XCTAssertNil(caller.fixture.pair.peek(at: .b))
    XCTAssertNil(caller.nextCompletion())
  }

  func testRequestThatIsNotACallIsRefusedWithoutACompletion() {
    let (caller, channel, port) = open()
    caller.fixture.request(transaction: 81, flags: 1)
    var provider = AsyncChannelCalls(context: caller)

    let result = invoke(
      &provider, TarwinCall.channelCall, words(caller, channel: channel, port: port))

    XCTAssertEqual(code(result), 1)
    XCTAssertEqual(caller.fixture.calls.count, 0)
    XCTAssertNil(caller.fixture.pair.peek(at: .b))
    XCTAssertNil(caller.nextCompletion())
  }

  /// A nonempty handle array whose address is not eight-aligned is malformed
  /// in the register form exactly as in the ring parameter-block form: the
  /// kernel indexes handle arrays as words. Nothing is sent and no
  /// completion is owed.
  func testMisalignedHandleArraysAreRefusedWithoutASubmission() {
    let (caller, channel, port) = open()
    caller.fixture.request(transaction: 85)
    var provider = AsyncChannelCalls(context: caller)
    let base = caller.fixture.userBase

    var misalignedRequest = words(caller, channel: channel, port: port)
    misalignedRequest[3] = base + 4
    misalignedRequest[4] = 1
    let requestHandles = invoke(&provider, TarwinCall.channelCall, misalignedRequest)

    var misalignedResponse = words(caller, channel: channel, port: port)
    misalignedResponse[7] = base + 4
    misalignedResponse[8] = 1
    let responseHandles = invoke(&provider, TarwinCall.channelCall, misalignedResponse)

    XCTAssertEqual(code(requestHandles), 1)
    XCTAssertEqual(code(responseHandles), 1)
    XCTAssertEqual(caller.fixture.calls.count, 0)
    XCTAssertNil(caller.fixture.pair.peek(at: .b))
    XCTAssertNil(caller.nextCompletion())
  }

  /// An empty handle array performs no access, so its address is never
  /// examined: a misaligned but unused handle-array address submits exactly
  /// as an aligned one does.
  func testEmptyHandleArraysExemptTheirAddresses() {
    let (caller, channel, port) = open()
    caller.fixture.request(transaction: 86)
    var provider = AsyncChannelCalls(context: caller)
    let base = caller.fixture.userBase

    var operands = words(caller, channel: channel, port: port)
    operands[3] = base + 4
    operands[7] = base + 4
    let result = invoke(&provider, TarwinCall.channelCall, operands)

    XCTAssertEqual(result.status, 0)
    XCTAssertEqual(caller.fixture.calls.count, 1)
  }

  func testCallBeyondTheEndpointsOutstandingCallsWaitsAndLeavesTheFirstAlone() {
    let (caller, channel, port) = open()
    caller.fixture.request(transaction: 82)
    caller.fixture.request(transaction: 83, at: 256)
    var provider = AsyncChannelCalls(context: caller)
    let first = invoke(
      &provider, TarwinCall.channelCall, words(caller, channel: channel, port: port))

    let second = invoke(
      &provider, TarwinCall.channelCall,
      words(caller, channel: channel, port: port, request: caller.fixture.userBase + 256))

    XCTAssertEqual(first.status, 0)
    XCTAssertEqual(code(second), 24)
    XCTAssertEqual(caller.fixture.calls.count, 1)
    XCTAssertNil(caller.nextCompletion())
  }

  func testRegistersAndParameterBlockSubmitTheSameCall() {
    let (caller, channel, port) = open()
    let ring = RingCallFixture()
    defer { ring.finish() }
    let ringChannel = ring.install(0)
    var executor = makeCallExecutor(ring)
    caller.fixture.request(transaction: 84)
    ring.request(transaction: 84)
    var provider = AsyncChannelCalls(context: caller)

    let call = invoke(
      &provider, TarwinCall.channelCall, words(caller, channel: channel, port: port))
    let submitted = executor.callChannel(
      process: 9, object: ringChannel, parameterBlock: ring.parameters(), deadline: .max,
      key: 55, table: &ring.table, at: 10, port: 70, queue: &ring.queue)

    XCTAssertEqual(call.status, 0)
    XCTAssertEqual(submitted, .submitted)
    XCTAssertEqual(caller.fixture.pair.peek(at: .b)?.bytes, ring.pair.peek(at: .b)?.bytes)
    XCTAssertEqual(caller.fixture.calls.count, ring.calls.count)
  }

  /// Each call is taken on and completed (the request queue is full), and the
  /// worker takes the completion, so the endpoint's call table, the port and
  /// the transaction index turn over on every iteration.
  func testCallCostDoesNotGrowWithCallsAlreadyMade() {
    func nanoseconds() -> UInt64 {
      var ts = timespec()
      clock_gettime(CLOCK_MONOTONIC, &ts)
      return UInt64(ts.tv_sec) &* 1_000_000_000 &+ UInt64(ts.tv_nsec)
    }
    let (caller, channel, port) = open()
    caller.fixture.fillQueue()
    caller.fixture.request(transaction: 90)
    var provider = AsyncChannelCalls(context: caller)
    let iterations = 20_000
    let batch = 1_000
    var batchTimes: [UInt64] = []
    var failures = 0
    var start = nanoseconds()
    for iteration in 0..<iterations {
      let key = UInt64(iteration + 1)
      let result = invoke(
        &provider, TarwinCall.channelCall, words(caller, channel: channel, port: port, key: key))
      if result.status != 0 || caller.nextCompletion()?.key != key { failures &+= 1 }
      if (iteration + 1) % batch == 0 {
        let end = nanoseconds()
        batchTimes.append(end - start)
        start = end
      }
    }
    XCTAssertEqual(failures, 0)
    XCTAssertEqual(caller.fixture.calls.count, 0)
    if let (first, last) = steadyEnds(batchTimes) {
      print("Channel.call system call: \(Double(last) / Double(batch)) ns per call and completion")
      print("Channel.call batch times (ns per \(batch)): \(batchTimes)")
      XCTAssertLessThanOrEqual(last, first * 3)
    }
  }
}
