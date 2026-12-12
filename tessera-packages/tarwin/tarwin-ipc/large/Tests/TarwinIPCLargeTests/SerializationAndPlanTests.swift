import TarwinABI
import TarwinChannelCalls
import TarwinIPC
import TarwinIPCChannels
import TarwinIPCObservers
import TarwinIPCLarge
import TarwinObject
import TarwinObjectCalls
import TarwinSyscall
import XCTest

private final class SerializationWitness: LargeMessageSerialization {
  var depth = 0
  var entries = 0
  var refuses = false

  func largeMessageSerialized<R: ~Copyable>(_ body: () -> R) -> R? {
    guard !refuses else { return nil }
    entries += 1
    depth += 1
    let result = body()
    depth -= 1
    return result
  }
}

private struct ProbeProvider: CallProvider {
  let witness: SerializationWitness
  var invocations = 0
  var sawSerialized = false

  func argumentCount(for number: UInt64) -> UInt32? { number == 7 ? 0 : nil }
  func copyUserWords(from: UInt64, into: UnsafeMutableBufferPointer<UInt64>) -> Bool { true }

  mutating func invoke(number: UInt64, words: UnsafeBufferPointer<UInt64>) -> CallResult {
    invocations += 1
    sawSerialized = witness.depth == 1
    return CallResult(first: 11, second: 22)
  }
}

private struct ProbeSubmitter: ChannelCallSubmitter {
  mutating func callChannel(
    process: UInt64, object: UInt64, parameters: ChannelCallParameters, deadline: UInt64,
    key: UInt64, table: inout HandleTable, at now: UInt64,
    port: UInt64, queue: inout CompletionPort
  ) -> RingOperationOutcome {
    .failure(2)
  }
}

private struct ProbePortNotes: PortNotifications {
  mutating func portEvent(_ event: PortQueueEvent) {}
  mutating func wakeOne(port: UInt64) {}
  mutating func scheduleCancel(port: UInt64, source: UInt64, operation: PortOperation) {}
}

private struct ProbeAsyncCaller: ChannelCallCaller {
  typealias Calls = ProbeSubmitter
  typealias Notifications = ProbePortNotes
  var userRange: Range<UInt64> { 4096..<8192 }
  var portUses = 0

  mutating func authorizeChannel(_ name: UInt64) -> UInt32 { 0 }

  mutating func withCallPort(
    named: UInt64,
    _ body: (
      inout PortObject, inout HandleTable, UInt64, inout ProbeSubmitter,
      inout ProbePortNotes, UInt64
    ) -> CallResult
  ) -> CallResult {
    portUses += 1
    return CallResult(status: syscallStatus(2, 1))
  }
}

private struct ProbeBlockingCaller: BlockingChannelCallCaller {
  var userRange: Range<UInt64> { 4096..<8192 }
  var witness: SerializationWitness? = nil
  var start: BlockingCallStart = .failed(code: 23)
  var wake: BlockingCallWake = .cancelled
  var collect: BlockingCallCollect = .failed(code: 23, detail: 0)
  var starts = 0
  var parks = 0
  var ends = 0
  var parkSawUnserialized = false
  var startDepth = -1
  var seenParameters: ChannelCallParameters?
  var seenDeadline: UInt64?

  mutating func authorizeChannel(_ name: UInt64) -> UInt32 { 0 }

  mutating func startCall(
    channel: UInt64, parameters: ChannelCallParameters, deadline: UInt64
  ) -> BlockingCallStart {
    starts += 1
    startDepth = witness?.depth ?? -1
    seenParameters = parameters
    seenDeadline = deadline
    return start
  }

  mutating func parkCaller(_ wait: BlockingCallWait) -> BlockingCallWake {
    parks += 1
    parkSawUnserialized = witness?.depth == 0
    return wake
  }

  mutating func collectCall(_ wait: BlockingCallWait) -> BlockingCallCollect {
    collect
  }

  mutating func endCall(_ wait: BlockingCallWait) { ends += 1 }
}

private struct ProbeRingWork: PortRingWork {
  mutating func capture(
    process: UInt64, port: UInt64, record: borrowing RingRecord,
    table: inout HandleTable, at now: UInt64, queue: inout CompletionPort
  ) -> Bool { true }
  mutating func portEvent(_ event: PortQueueEvent) {}
  mutating func wakeOne(port: UInt64) {}
  mutating func scheduleCancel(port: UInt64, source: UInt64, operation: PortOperation) {}
}

private struct ProbeEnterScheduler: PortWaitScheduler {
  mutating func enrollWaiter(
    on port: UnsafePointer<ObjectHeader>, deadline: UInt64, now: UInt64
  ) -> Int? { 1 }
  mutating func parkWaiter(_ ticket: Int) -> PortWaitEnd { .woken }
}

private struct ProbePortEnterCaller: PortEnterCaller {
  typealias Work = ProbeRingWork
  typealias Scheduler = ProbeEnterScheduler

  let witness: SerializationWitness
  var withPorts = 0
  var sawSerialized = false
  var parkDepth = -1

  mutating func withPort(
    named name: UInt64,
    _ body: (
      inout PortObject, inout HandleTable, UInt64, inout ProbeRingWork,
      inout ProbeEnterScheduler, UInt64
    ) -> PortEnterOutcome<Int>
  ) -> PortEnterOutcome<Int> {
    withPorts += 1
    sawSerialized = witness.depth == 1
    return .completed(CallResult(first: 33))
  }

  mutating func park(_ ticket: Int) -> PortWaitEnd {
    parkDepth = witness.depth
    return .woken
  }
}

private struct ProbeRingPollMachine: RingPollMachine {
  typealias Work = ProbeRingWork

  let witness: SerializationWitness
  let cpu: UInt32 = 3
  var polls = 0
  var sawSerialized = false
  var begins = 0
  var finishes = 0
  var beginDepth = -1
  var finishDepth = -1

  mutating func withDirectory<R>(_ body: (inout RingPollDirectory) -> R) -> R {
    fatalError("this probe never enters the polling directory")
  }

  mutating func withPolledPort(
    _ port: UInt64, process: UInt64,
    _ body: (inout PortObject, inout HandleTable, inout ProbeRingWork, UInt64) -> RingPollTurn
  ) -> RingPollTurn? {
    polls += 1
    sawSerialized = witness.depth == 1
    return RingPollTurn(decision: .wouldSleep, consumed: 0)
  }

  mutating func beginRingPollPass() -> Bool {
    begins += 1
    beginDepth = witness.depth
    return true
  }

  mutating func finishRingPollPass() {
    finishes += 1
    finishDepth = witness.depth
  }
}

extension ProbeRingPollMachine: KernelLargeRingPollPassMachine {}

private struct ProbeChannelNamespace: ChannelNamespace {
  mutating func withPair(
    named: UInt64,
    _ body: (inout ChannelPair, inout HandleTable, (UnsafePointer<ObjectHeader>) -> Void)
      -> CallResult
  ) -> CallResult {
    CallResult(status: syscallStatus(2, 1))
  }
}

private final class CountingChannelNamespace: ChannelNamespace {
  var uses = 0

  func withPair(
    named: UInt64,
    _ body: (inout ChannelPair, inout HandleTable, (UnsafePointer<ObjectHeader>) -> Void)
      -> CallResult
  ) -> CallResult {
    uses += 1
    return CallResult(status: syscallStatus(2, 1))
  }
}

private struct ProbeUserInput: ChannelUserInput {
  var userRange: Range<UInt64> { 4096..<8192 }
  mutating func withCaptured(
    names: Range<UInt64>, bytes: Range<UInt64>?,
    _ body: (UnsafeBufferPointer<UInt64>, UnsafeRawBufferPointer?) -> CallResult
  ) -> CallResult? { nil }
}

private struct CopyingUserInput: ChannelUserInput {
  var words: [UInt64: UInt64]
  var captures = 0
  var range: Range<UInt64> = 4096..<8192
  var userRange: Range<UInt64> { range }

  mutating func withCaptured(
    names: Range<UInt64>, bytes: Range<UInt64>?,
    _ body: (UnsafeBufferPointer<UInt64>, UnsafeRawBufferPointer?) -> CallResult
  ) -> CallResult? {
    captures += 1
    guard names.lowerBound >= userRange.lowerBound,
      names.upperBound <= userRange.upperBound, names.count % 8 == 0
    else { return nil }
    var copy: [UInt64] = []
    var address = names.lowerBound
    while address < names.upperBound {
      guard let word = words[address] else { return nil }
      copy.append(word)
      address += 8
    }
    return copy.withUnsafeBufferPointer { body($0, nil) }
  }
}

private struct ProbeUserOutput: ChannelUserOutput {
  var userRange: Range<UInt64> { 4096..<8192 }
  mutating func withWritable(
    bytes: Range<UInt64>, names: Range<UInt64>,
    _ body: (UnsafeMutableRawBufferPointer, UnsafeMutableBufferPointer<UInt64>) -> CallResult
  ) -> CallResult? { nil }
}

private struct ProbeLifecycle: HandleRetirement {
  func retire(_ header: UnsafePointer<ObjectHeader>) {}
  func invalidate(_ name: UInt64) {}
  func lastHandleClosed(koid: UInt64, kind: UInt32) {}
}

private struct ProbeTransfers: ChannelPageTransfers {
  var pageSize: UInt64 { 4096 }
  mutating func captureCopyOnWrite(address: UInt64, byteCount: Int) -> ChannelCaptureResult {
    .internalFailure
  }
  mutating func readCopyOnWrite(
    _ token: UInt64, byteCount: Int, into output: UnsafeMutableRawBufferPointer
  ) -> Bool { false }
  mutating func releaseCopyOnWrite(_ token: UInt64) {}
}

private struct PrecaptureTransfers: ChannelPageTransfers {
  var captures = 0
  var releases = 0
  var pageSize: UInt64 { 4096 }

  mutating func captureCopyOnWrite(address: UInt64, byteCount: Int) -> ChannelCaptureResult {
    captures += 1
    return .captured(UInt64(76 + captures))
  }

  mutating func readCopyOnWrite(
    _ token: UInt64, byteCount: Int, into output: UnsafeMutableRawBufferPointer
  ) -> Bool { false }

  mutating func releaseCopyOnWrite(_ token: UInt64) {
    XCTAssertEqual(token, 77)
    releases += 1
  }
}

private struct OwnerProbeTransfers: ChannelPageTransfers {
  var captures = 0
  var releases: [UInt64] = []
  var pageSize: UInt64 { 4096 }

  mutating func captureCopyOnWrite(address: UInt64, byteCount: Int) -> ChannelCaptureResult {
    captures += 1
    return .captured(UInt64(100 + captures))
  }

  mutating func readCopyOnWrite(
    _ token: UInt64, byteCount: Int, into output: UnsafeMutableRawBufferPointer
  ) -> Bool { false }

  mutating func releaseCopyOnWrite(_ token: UInt64) {
    releases.append(token)
  }
}

private struct PrecaptureBlockingCaller: BlockingChannelCallCaller, LargeMessageTransferCarrier {
  var transfers: LargeMessagePrecapturingTransfers<OwnerProbeTransfers>
  let witness: SerializationWitness
  var starts = 0
  var startDepth = -1
  var consumed: ChannelCaptureResult?

  var userRange: Range<UInt64> { 4096..<(64 * 1024) }

  mutating func authorizeChannel(_ name: UInt64) -> UInt32 { 0 }

  mutating func startCall(
    channel: UInt64, parameters: ChannelCallParameters, deadline: UInt64
  ) -> BlockingCallStart {
    starts += 1
    startDepth = witness.depth
    consumed = transfers.captureCopyOnWrite(
      address: parameters.requestAddress, byteCount: Int(parameters.requestByteCount))
    return .failed(code: 23)
  }

  mutating func parkCaller(_ wait: BlockingCallWait) -> BlockingCallWake { .cancelled }
  mutating func collectCall(_ wait: BlockingCallWait) -> BlockingCallCollect {
    .failed(code: 23, detail: 0)
  }
  mutating func endCall(_ wait: BlockingCallWait) {}
}

private func makeLargePrecaptureState() -> UnsafeMutablePointer<LargeMessageTransferPrecaptureState> {
  let state = UnsafeMutablePointer<LargeMessageTransferPrecaptureState>.allocate(capacity: 1)
  unsafe state.initialize(to: LargeMessageTransferPrecaptureState())
  return unsafe state
}

private func destroyLargePrecaptureState(
  _ state: UnsafeMutablePointer<LargeMessageTransferPrecaptureState>
) {
  unsafe state.deinitialize(count: 1)
  unsafe state.deallocate()
}

final class SerializationAndPlanTests: XCTestCase {
  func testProviderRunsInsideMemorySerialization() {
    let witness = SerializationWitness()
    var provider = SerializedLargeMessageProvider(
      provider: ProbeProvider(witness: witness), serialization: witness)
    let empty = UnsafeBufferPointer<UInt64>(start: nil, count: 0)
    let result = provider.invoke(number: 7, words: empty)
    XCTAssertEqual(result.first, 11)
    XCTAssertEqual(result.second, 22)
    XCTAssertEqual(witness.entries, 1)
    XCTAssertEqual(witness.depth, 0)
    XCTAssertTrue(provider.provider.sawSerialized)
  }

  func testSerializationRefusalDoesNotInvokeProvider() {
    let witness = SerializationWitness()
    witness.refuses = true
    var provider = SerializedLargeMessageProvider(
      provider: ProbeProvider(witness: witness), serialization: witness)
    let empty = UnsafeBufferPointer<UInt64>(start: nil, count: 0)
    let result = provider.invoke(number: 7, words: empty)
    XCTAssertNotEqual(result.status, 0)
    XCTAssertEqual(provider.provider.invocations, 0)
  }

  func testPortEnterRunsInsideMemorySerializationButParkDoesNot() {
    let witness = SerializationWitness()
    var caller = SerializedLargePortEnterCaller(
      context: ProbePortEnterCaller(witness: witness), serialization: witness)

    let outcome = caller.withPort(named: 1) { _, _, _, _, _, _ in
      fatalError("the probe does not run the ring body")
    }

    guard case .completed(let result) = outcome else { return XCTFail("the probe completes") }
    XCTAssertEqual(result.first, 33)
    XCTAssertTrue(caller.context.sawSerialized)
    _ = caller.park(1)
    XCTAssertEqual(caller.context.parkDepth, 0)
    XCTAssertEqual(witness.entries, 1)
  }

  func testPortEnterSerializationRefusalDoesNotInvokeThePort() {
    let witness = SerializationWitness()
    witness.refuses = true
    var caller = SerializedLargePortEnterCaller(
      context: ProbePortEnterCaller(witness: witness), serialization: witness)

    let outcome = caller.withPort(named: 1) { _, _, _, _, _, _ in
      fatalError("the probe does not run the ring body")
    }

    guard case .completed(let result) = outcome else { return XCTFail("refusal completes in place") }
    XCTAssertNotEqual(result.status, 0)
    XCTAssertEqual(caller.context.withPorts, 0)
  }

  func testRingPollingTurnRunsInsideMemorySerialization() {
    let witness = SerializationWitness()
    var machine = SerializedLargeRingPollMachine(
      machine: ProbeRingPollMachine(witness: witness), serialization: witness)

    let turn = machine.withPolledPort(7, process: 8) { _, _, _, _ in
      fatalError("the probe does not run the ring body")
    }

    XCTAssertEqual(turn, RingPollTurn(decision: .wouldSleep, consumed: 0))
    XCTAssertTrue(machine.machine.sawSerialized)
    XCTAssertEqual(witness.entries, 1)
    XCTAssertEqual(witness.depth, 0)
  }

  func testRingPollingSerializationRefusalFailsTheTurnClosed() {
    let witness = SerializationWitness()
    witness.refuses = true
    var machine = SerializedLargeRingPollMachine(
      machine: ProbeRingPollMachine(witness: witness), serialization: witness)

    let turn = machine.withPolledPort(7, process: 8) { _, _, _, _ in
      RingPollTurn(decision: .ready, consumed: 1)
    }

    XCTAssertEqual(turn, RingPollTurn(decision: .error(90), consumed: 0))
    XCTAssertEqual(machine.machine.polls, 0)
  }

  func testSerializedRingPollingPassPairsTheLeafPassEdgesOutsideSerialization() {
    let witness = SerializationWitness()
    var machine = SerializedLargeRingPollMachine(
      machine: ProbeRingPollMachine(witness: witness), serialization: witness)

    // A zero budget never enters the polling directory, so this isolates the
    // pass-edge composition the production wrapper adds around the generic
    // ring loop.
    let result = machine.pass(budget: 0)

    XCTAssertEqual(result, .busy(consumed: 0))
    XCTAssertEqual(machine.machine.begins, 1)
    XCTAssertEqual(machine.machine.finishes, 1)
    XCTAssertEqual(machine.machine.beginDepth, 0)
    XCTAssertEqual(machine.machine.finishDepth, 0)
    XCTAssertEqual(witness.entries, 0)
  }

  func testSerializedTransferOwnerPreparesThroughTheChannelHook() {
    let witness = SerializationWitness()
    let state = makeLargePrecaptureState()
    defer { destroyLargePrecaptureState(state) }
    var owner = unsafe SerializedLargeMessagePrecapturingTransfers(
      base: OwnerProbeTransfers(), state: state, serialization: witness)

    owner.prepareChannelCapture(address: 4096, byteCount: 16 * 1024)
    var copy = owner
    let consumed = copy.captureCopyOnWrite(address: 4096, byteCount: 16 * 1024)
    owner.finishChannelCapture()

    XCTAssertEqual(consumed, .captured(101))
    XCTAssertEqual(owner.base.captures, 1)
    XCTAssertEqual(owner.base.releases, [])
    XCTAssertEqual(witness.entries, 1)
  }

  func testSerializedTransferOwnerReleasesAnUnusedHookCapture() {
    let witness = SerializationWitness()
    let state = makeLargePrecaptureState()
    defer { destroyLargePrecaptureState(state) }
    var owner = unsafe SerializedLargeMessagePrecapturingTransfers(
      base: OwnerProbeTransfers(), state: state, serialization: witness)

    owner.prepareChannelCapture(address: 4096, byteCount: 16 * 1024)
    owner.finishChannelCapture()

    XCTAssertEqual(owner.base.captures, 1)
    XCTAssertEqual(owner.base.releases, [101])
    XCTAssertEqual(witness.entries, 2)
    XCTAssertEqual(witness.depth, 0)
  }

  /// Deferred close settlement uses the serialization carried by the
  /// production transfer owner and receives that same owner inout, so the
  /// captures a close releases remain one value-owned account.
  func testSerializedTransferOwnerSerializesSettlementAroundTheSameOwner() {
    let witness = SerializationWitness()
    let state = makeLargePrecaptureState()
    defer { destroyLargePrecaptureState(state) }
    var owner = unsafe SerializedLargeMessagePrecapturingTransfers(
      base: OwnerProbeTransfers(), state: state, serialization: witness)
    var depthInside = 0

    let captured = owner.channelSettlementSerialized { settlement in
      depthInside = witness.depth
      return settlement.captureCopyOnWrite(address: 4096, byteCount: 16 * 1024)
    }

    XCTAssertEqual(captured, .captured(101))
    XCTAssertEqual(depthInside, 1)
    XCTAssertEqual(owner.base.captures, 1)
    XCTAssertEqual(witness.entries, 1)
    XCTAssertEqual(witness.depth, 0)

    witness.refuses = true
    XCTAssertNil(owner.channelSettlementSerialized { _ in 1 })
    XCTAssertEqual(owner.base.captures, 1)
    XCTAssertEqual(witness.entries, 1)
  }

  func testPayloadPathChoosesChannelCopySnapshotAndMemoryObject() {
    XCTAssertEqual(
      largeMessagePayloadPath(address: 4096, byteCount: 16 * 1024 - 1, pageSize: 4096),
      .channelCopy)
    XCTAssertEqual(
      largeMessagePayloadPath(address: 8192, byteCount: 16 * 1024, pageSize: 4096),
      .channelCopyOnWrite)
    XCTAssertEqual(
      largeMessagePayloadPath(address: 8193, byteCount: 16 * 1024, pageSize: 4096),
      .channelCopy)
    XCTAssertEqual(
      largeMessagePayloadPath(address: 4096, byteCount: 65_536, pageSize: 4096),
      .channelCopyOnWrite)
    XCTAssertEqual(
      largeMessagePayloadPath(address: 4096, byteCount: 65_537, pageSize: 4096),
      .memoryObject)
    XCTAssertEqual(
      largeMessagePayloadPath(
        address: 4096, byteCount: largeMessageMemoryObjectByteLimit + 1, pageSize: 4096),
      .unrepresentable)
  }

  func testMemoryObjectPageCountRoundsOnlyTheFinalPageUp() {
    XCTAssertEqual(largeMessageMemoryObjectPages(byteCount: 65_537, pageSize: 4096), 17)
    XCTAssertEqual(largeMessageMemoryObjectPages(byteCount: 65_536, pageSize: 4096), 16)
    XCTAssertNil(largeMessageMemoryObjectPages(byteCount: 1, pageSize: 0))
    XCTAssertNil(largeMessageMemoryObjectPages(byteCount: UInt64.max, pageSize: 4096))
  }

  func testMemoryObjectPlanUsesOnePageGranularObjectUpToTheKernelLimit() {
    guard let plan = largeMessageMemoryObjectPlan(byteCount: 65_537, pageSize: 4096)
    else { return XCTFail("a minimal oversized payload must fit one memory object") }
    XCTAssertEqual(plan.pageCount, 17)
    XCTAssertEqual(plan.objectBytes, 17 * 4096)
    XCTAssertEqual(plan.finalPageBytes, 1)
    XCTAssertEqual(plan.slackBytes, 4095)

    let limit = largeMessageMemoryObjectByteLimit
    XCTAssertNotNil(largeMessageMemoryObjectPlan(byteCount: limit, pageSize: 4096))
    XCTAssertNil(largeMessageMemoryObjectPlan(byteCount: limit + 1, pageSize: 4096))
    XCTAssertNil(largeMessageMemoryObjectPlan(byteCount: 65_536, pageSize: 4096))
  }

  func testWritePlanCarriesExactCopyOnWriteAndOversizedGeometry() {
    let copyOnWrite = largeMessageWritePlan(
      address: 8192, byteCount: 16 * 1024 + 1, pageSize: 4096)
    guard case .channelCopyOnWrite(let byteCount, let capturePages) = copyOnWrite else {
      return XCTFail("an aligned large channel payload must use copy-on-write")
    }
    XCTAssertEqual(byteCount, 16 * 1024 + 1)
    XCTAssertEqual(capturePages, 5)

    let oversized = largeMessageWritePlan(address: 8192, byteCount: 65_537, pageSize: 4096)
    guard case .memoryObject(let object) = oversized else {
      return XCTFail("an oversized payload must plan a memory object")
    }
    XCTAssertEqual(object.pageCount, 17)

    XCTAssertEqual(
      largeMessageWritePlan(
        address: 8192, byteCount: largeMessageMemoryObjectByteLimit + 1, pageSize: 4096),
      .unrepresentable)
    XCTAssertEqual(
      largeMessageWritePlan(address: 8193, byteCount: 16 * 1024, pageSize: 4096),
      .channelCopy(byteCount: 16 * 1024))
  }

  func testDispatchCopiesChannelCallArgumentTailIntoLargeProvider() {
    let witness = SerializationWitness()
    let tail: UInt64 = 6144
    let input = CopyingUserInput(words: [
      tail: 0,
      tail + 8: 0,
      tail + 16: UInt64.max,
      tail + 24: 0,
      tail + 32: 0,
    ])
    let transfers = ProbeTransfers()
    let write = ChannelWriteCalls(
      space: ProbeChannelNamespace(), memory: input,
      lifecycle: ProbeLifecycle(), transfers: transfers)
    let receive = LargeChannelReceiveCalls(
      space: ProbeChannelNamespace(), memory: ProbeUserOutput(), transfers: transfers)
    let bytes = LargeChannelCalls(write: write, receive: receive, serialization: witness)
    var provider = LargeIPCCalls(
      bytes: bytes, asynchronous: ProbeAsyncCaller(), blocking: ProbeBlockingCaller(),
      serialization: witness)
    let registers = CallRegisters(1, 4096, 24, 0, 0, 4224, 128, tail)
    var scratch = [UInt64](repeating: 0, count: 12)

    let outcome = scratch.withUnsafeMutableBufferPointer { storage in
      dispatchCall(
        isa: .aarch64, savedPC: 0x1004, libraryCode: 0x1000..<0x1010,
        userRange: 4096..<8192, number: TarwinCall.channelCall,
        registers: registers, scratch: storage, provider: &provider)
    }

    guard case .returned(let result) = outcome else { return XCTFail("the call returns") }
    XCTAssertEqual(result.status, syscallStatus(23, 1))
    XCTAssertEqual(provider.blocking.starts, 1)
    XCTAssertEqual(provider.blocking.seenDeadline, UInt64.max)
    XCTAssertEqual(provider.blocking.seenParameters?.responseHandlesAddress, 0)
    XCTAssertEqual(provider.blocking.seenParameters?.responseHandleCapacity, 0)
    XCTAssertEqual(provider.bytes.write.memory.captures, 1)
  }

  func testChannelCallArgumentTailMayStartAtZeroWhenUserRangeDoes() {
    let input = CopyingUserInput(
      words: [0: 11, 8: 22, 16: 33, 24: 44, 32: 55], range: 0..<8192)
    let transfers = ProbeTransfers()
    let write = ChannelWriteCalls(
      space: ProbeChannelNamespace(), memory: input,
      lifecycle: ProbeLifecycle(), transfers: transfers)
    let receive = LargeChannelReceiveCalls(
      space: ProbeChannelNamespace(), memory: ProbeUserOutput(), transfers: transfers)
    let witness = SerializationWitness()
    let bytes = LargeChannelCalls(write: write, receive: receive, serialization: witness)
    var provider = LargeIPCCalls(
      bytes: bytes, asynchronous: ProbeAsyncCaller(), blocking: ProbeBlockingCaller(),
      serialization: witness)
    var copiedWords = [UInt64](repeating: 0, count: 5)

    let copied = copiedWords.withUnsafeMutableBufferPointer { storage in
      provider.copyUserWords(from: 0, into: storage)
    }

    XCTAssertTrue(copied)
    XCTAssertEqual(copiedWords, [11, 22, 33, 44, 55])
  }

  func testCombinedProviderDoesNotSerializeBlockingStartAndPreservesContextMutation() {
    let witness = SerializationWitness()
    let transfers = ProbeTransfers()
    let write = ChannelWriteCalls(
      space: ProbeChannelNamespace(), memory: ProbeUserInput(),
      lifecycle: ProbeLifecycle(), transfers: transfers)
    let receive = LargeChannelReceiveCalls(
      space: ProbeChannelNamespace(), memory: ProbeUserOutput(), transfers: transfers)
    let bytes = LargeChannelCalls(write: write, receive: receive, serialization: witness)
    var provider = LargeIPCCalls(
      bytes: bytes, asynchronous: ProbeAsyncCaller(),
      blocking: ProbeBlockingCaller(witness: witness), serialization: witness)
    let words: [UInt64] = [1, 4096, 24, 0, 0, 4224, 128, 0, 0, UInt64.max, 0, 0]
    let result = words.withUnsafeBufferPointer {
      provider.invoke(number: TarwinCall.channelCall, words: $0)
    }
    XCTAssertNotEqual(result.status, 0)
    XCTAssertEqual(provider.blocking.starts, 1)
    XCTAssertEqual(provider.blocking.startDepth, 0)
    XCTAssertEqual(provider.blocking.parks, 0)
    XCTAssertEqual(witness.entries, 0)
    XCTAssertEqual(witness.depth, 0)
  }

  func testBlockingParkIsNeverInsideMemorySerialization() {
    let witness = SerializationWitness()
    let transfers = ProbeTransfers()
    let write = ChannelWriteCalls(
      space: ProbeChannelNamespace(), memory: ProbeUserInput(),
      lifecycle: ProbeLifecycle(), transfers: transfers)
    let receive = LargeChannelReceiveCalls(
      space: ProbeChannelNamespace(), memory: ProbeUserOutput(), transfers: transfers)
    let bytes = LargeChannelCalls(write: write, receive: receive, serialization: witness)
    let blocking = ProbeBlockingCaller(
      witness: witness, start: .blocked(transaction: 44, wake: .none),
      wake: .timeout, collect: .pending)
    var provider = LargeIPCCalls(
      bytes: bytes, asynchronous: ProbeAsyncCaller(), blocking: blocking,
      serialization: witness)
    let words: [UInt64] = [1, 4096, 24, 0, 0, 4224, 128, 0, 0, UInt64.max, 0, 0]
    let result = words.withUnsafeBufferPointer {
      provider.invoke(number: TarwinCall.channelCall, words: $0)
    }

    XCTAssertNotEqual(result.status, 0)
    XCTAssertEqual(provider.blocking.starts, 1)
    XCTAssertEqual(provider.blocking.parks, 1)
    XCTAssertEqual(provider.blocking.ends, 1)
    XCTAssertTrue(provider.blocking.parkSawUnserialized)
    // Start may direct-switch and is outside the memory mutex; collect and
    // end touch pins or captures and are serialized. The sleep itself is not.
    XCTAssertEqual(witness.entries, 2)
    XCTAssertEqual(witness.depth, 0)
  }

  func testMalformedWriteWordCountIsRefusedBeforeCaptureOrAuthorization() {
    let witness = SerializationWitness()
    let transfers = ProbeTransfers()
    let write = ChannelWriteCalls(
      space: ProbeChannelNamespace(), memory: ProbeUserInput(),
      lifecycle: ProbeLifecycle(), transfers: transfers)
    let receive = LargeChannelReceiveCalls(
      space: ProbeChannelNamespace(), memory: ProbeUserOutput(), transfers: transfers)
    var provider = LargeChannelCalls(write: write, receive: receive, serialization: witness)
    let empty = UnsafeBufferPointer<UInt64>(start: nil, count: 0)

    let result = provider.invoke(number: TarwinCall.channelWrite, words: empty)

    XCTAssertNotEqual(result.status, 0)
    XCTAssertEqual(witness.entries, 0)
  }

  func testWriteOperandRefusalPrecedesTheExtraAuthorizationPreflight() {
    let witness = SerializationWitness()
    let namespace = CountingChannelNamespace()
    let transfers = ProbeTransfers()
    let write = ChannelWriteCalls(
      space: namespace, memory: ProbeUserInput(),
      lifecycle: ProbeLifecycle(), transfers: transfers)
    let receive = LargeChannelReceiveCalls(
      space: namespace, memory: ProbeUserOutput(), transfers: transfers)
    var provider = LargeChannelCalls(write: write, receive: receive, serialization: witness)
    let words: [UInt64] = [1, 4096, 16 * 1024, 4096, 65]

    let result = words.withUnsafeBufferPointer {
      provider.invoke(number: TarwinCall.channelWrite, words: $0)
    }

    XCTAssertNotEqual(result.status, 0)
    XCTAssertEqual(namespace.uses, 0)
    XCTAssertEqual(witness.entries, 0)
  }

  func testPrecapturedTransferConsumesItsPreparedCaptureExactlyOnce() {
    let witness = SerializationWitness()
    var transfers = PrecaptureTransfers()
    var captured: ChannelCaptureResult? = nil
    var entriesInside = 0
    let answer = largeMessageWithPrecapture(
      address: 8192, byteCount: 16 * 1024, transfers: &transfers, serialization: witness
    ) { prepared in
      entriesInside = witness.entries
      captured = prepared.captureCopyOnWrite(address: 8192, byteCount: 16 * 1024)
      return 42
    }

    XCTAssertEqual(answer, 42)
    XCTAssertEqual(captured, .captured(77))
    XCTAssertEqual(entriesInside, 1)
    XCTAssertEqual(transfers.captures, 1)
    XCTAssertEqual(transfers.releases, 0)
    XCTAssertEqual(witness.entries, 1)
  }

  func testPrecapturedTransferCopiesShareOneConsumption() {
    let witness = SerializationWitness()
    var transfers = PrecaptureTransfers()
    var first: ChannelCaptureResult? = nil
    var second: ChannelCaptureResult? = nil
    largeMessageWithPrecapture(
      address: 8192, byteCount: 16 * 1024, transfers: &transfers, serialization: witness
    ) { prepared in
      var copy = prepared
      first = copy.captureCopyOnWrite(address: 8192, byteCount: 16 * 1024)
      second = prepared.captureCopyOnWrite(address: 8192, byteCount: 16 * 1024)
    }

    XCTAssertEqual(first, .captured(77))
    XCTAssertEqual(second, .captured(78))
    XCTAssertEqual(transfers.captures, 2)
    XCTAssertEqual(transfers.releases, 0)
  }

  func testPrecapturedTransferReleasesAnUnusedCaptureAfterTheOperation() {
    let witness = SerializationWitness()
    var transfers = PrecaptureTransfers()
    var entriesInside = 0
    largeMessageWithPrecapture(
      address: 8192, byteCount: 16 * 1024, transfers: &transfers, serialization: witness
    ) { _ in
      entriesInside = witness.entries
    }

    XCTAssertEqual(entriesInside, 1)
    XCTAssertEqual(transfers.captures, 1)
    XCTAssertEqual(transfers.releases, 1)
    XCTAssertEqual(witness.entries, 2)
    XCTAssertEqual(witness.depth, 0)
  }

  func testSmallOrUnalignedTransfersDoNotPrepareACapture() {
    let witness = SerializationWitness()
    var transfers = PrecaptureTransfers()
    largeMessageWithPrecapture(
      address: 8193, byteCount: 16 * 1024, transfers: &transfers, serialization: witness
    ) { _ in }

    XCTAssertEqual(transfers.captures, 0)
    XCTAssertEqual(transfers.releases, 0)
    XCTAssertEqual(witness.entries, 0)
  }

  func testPersistentPrecaptureCopiesShareOneConsumption() {
    let witness = SerializationWitness()
    let state = makeLargePrecaptureState()
    defer { destroyLargePrecaptureState(state) }
    var owner = unsafe LargeMessagePrecapturingTransfers(
      base: OwnerProbeTransfers(), state: state)

    XCTAssertEqual(
      owner.prepareLargeMessageCapture(
        address: 4096, byteCount: 16 * 1024, serialization: witness),
      .captured(101))
    var copy = owner
    XCTAssertEqual(
      copy.captureCopyOnWrite(address: 4096, byteCount: 16 * 1024), .captured(101))
    owner.finishLargeMessageCapture(serialization: witness)

    XCTAssertEqual(owner.base.captures, 1)
    XCTAssertEqual(owner.base.releases, [])
    XCTAssertEqual(witness.entries, 1)
  }

  func testPersistentPrecaptureReleasesAnUnusedCapture() {
    let witness = SerializationWitness()
    let state = makeLargePrecaptureState()
    defer { destroyLargePrecaptureState(state) }
    var owner = unsafe LargeMessagePrecapturingTransfers(
      base: OwnerProbeTransfers(), state: state)

    XCTAssertEqual(
      owner.prepareLargeMessageCapture(
        address: 4096, byteCount: 16 * 1024, serialization: witness),
      .captured(101))
    owner.finishLargeMessageCapture(serialization: witness)

    XCTAssertEqual(owner.base.captures, 1)
    XCTAssertEqual(owner.base.releases, [101])
    XCTAssertEqual(witness.entries, 2)
    XCTAssertEqual(witness.depth, 0)
  }

  func testBlockingStartConsumesPrecaptureOutsideMemorySerialization() {
    let witness = SerializationWitness()
    let state = makeLargePrecaptureState()
    defer { destroyLargePrecaptureState(state) }
    let owner = unsafe LargeMessagePrecapturingTransfers(
      base: OwnerProbeTransfers(), state: state)
    let caller = PrecaptureBlockingCaller(transfers: owner, witness: witness)
    var wrapper = PrecapturedLargeBlockingChannelCallCaller(
      context: caller, serialization: witness)
    guard
      let parameters = ChannelCallParameters(
        requestAddress: 4096, requestByteCount: 16 * 1024,
        requestHandlesAddress: 0, requestHandleCount: 0,
        responseAddress: 8192, responseByteCapacity: 128,
        responseHandlesAddress: 0, responseHandleCapacity: 0)
    else { return XCTFail("valid call dimensions must build") }

    let started = wrapper.startCall(channel: 1, parameters: parameters, deadline: 0)

    XCTAssertEqual(started, .failed(code: 23))
    XCTAssertEqual(wrapper.context.starts, 1)
    XCTAssertEqual(wrapper.context.startDepth, 0)
    XCTAssertEqual(wrapper.context.consumed, .captured(101))
    XCTAssertEqual(wrapper.context.transfers.base.captures, 1)
    XCTAssertEqual(wrapper.context.transfers.base.releases, [])
    XCTAssertEqual(witness.entries, 1)
    XCTAssertEqual(witness.depth, 0)
  }

  func testCaptureTableGeometryCoversEveryQueueSlotWithoutAllocation() {
    XCTAssertEqual(largeMessageCaptureTableCapacity(channelCount: 3, messagesPerChannel: 4), 24)
    XCTAssertTrue(
      largeMessageCaptureTableCovers(capacity: 24, channelCount: 3, messagesPerChannel: 4))
    XCTAssertFalse(
      largeMessageCaptureTableCovers(capacity: 23, channelCount: 3, messagesPerChannel: 4))
    XCTAssertNil(largeMessageCaptureTableCapacity(channelCount: Int.max, messagesPerChannel: 2))
    XCTAssertFalse(
      largeMessageCaptureTableCovers(capacity: -1, channelCount: 3, messagesPerChannel: 4))
  }

  func testPayloadPlanningCostDoesNotGrowWithSize() {
    var checksum: UInt64 = 0
    for index in 0..<4096 {
      let size = UInt64(index) &+ (1 << 30)
      if largeMessagePayloadPath(address: 4096, byteCount: size, pageSize: 4096) == .memoryObject {
        checksum &+= 1
      }
      if case .memoryObject = largeMessageWritePlan(
        address: 4096, byteCount: size, pageSize: 4096)
      {
        checksum &+= 1
      }
    }
    XCTAssertEqual(checksum, 8192)
  }
}
