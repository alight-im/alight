import TarwinABI
import TarwinCallKernel
import TarwinChannelCalls
import TarwinIPC
import TarwinIPCKernel
import TarwinMemoryKernel
import TarwinIPCChannels
import TarwinObject
import TarwinObjectCalls
import TarwinIPCObservers
import TarwinIPCLarge
import TarwinKernelCalls
import TarwinSyscall
import XCTest

private final class ServiceSerializationWitness: LargeMessageSerialization {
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

private struct ServiceOwnerProbeTransfers: ChannelPageTransfers {
  var captures = 0
  var releases: [UInt64] = []
  var reads = 0
  var pageSize: UInt64 { 4096 }

  mutating func captureCopyOnWrite(address: UInt64, byteCount: Int) -> ChannelCaptureResult {
    captures += 1
    return .captured(101)
  }

  mutating func readCopyOnWrite(
    _ token: UInt64, byteCount: Int, into output: UnsafeMutableRawBufferPointer
  ) -> Bool {
    reads += 1
    return true
  }

  mutating func releaseCopyOnWrite(_ token: UInt64) {
    releases.append(token)
  }
}


private struct ServiceProbeSubmitter: ChannelCallSubmitter {
  mutating func callChannel(
    process: UInt64, object: UInt64, parameters: ChannelCallParameters, deadline: UInt64,
    key: UInt64, table: inout HandleTable, at now: UInt64,
    port: UInt64, queue: inout CompletionPort
  ) -> RingOperationOutcome {
    .failure(2)
  }
}

private struct ServiceProbeNotifications: PortNotifications {
  mutating func portEvent(_ event: PortQueueEvent) {}
  mutating func wakeOne(port: UInt64) {}
  mutating func scheduleCancel(port: UInt64, source: UInt64, operation: PortOperation) {}
}

private struct ServiceProbeAsyncCaller: ChannelCallCaller {
  typealias Calls = ServiceProbeSubmitter
  typealias Notifications = ServiceProbeNotifications
  var userRange: Range<UInt64> { 4096..<65_536 }
  var portUses = 0

  mutating func authorizeChannel(_ name: UInt64) -> UInt32 { 0 }

  mutating func withCallPort(
    named: UInt64,
    _ body: (
      inout PortObject, inout HandleTable, UInt64, inout ServiceProbeSubmitter,
      inout ServiceProbeNotifications, UInt64
    ) -> CallResult
  ) -> CallResult {
    portUses += 1
    return CallResult(status: syscallStatus(2, 1))
  }
}

private struct ServiceProbeContext: ServiceReceiveContext, ServiceReplyContext,
  LargeMessageTransferCarrier, LargeMessageMemoryCarrier, LargeChannelSettlementContext
{
  var transfers: SerializedLargeMessagePrecapturingTransfers<
    ServiceOwnerProbeTransfers, ServiceSerializationWitness
  >
  var memory = ServiceCopyingUserInput(words: [:])
  let witness: ServiceSerializationWitness
  var handles: ServiceProbeHandleState? = nil
  var channels: LargeChannelHarness? = nil
  var userRange: Range<UInt64> { 4096..<65_536 }
  var receiveCount = 0
  var replyCount = 0
  var receiveMarker = 0
  var replySawMarker = 0
  var replyDepth = -1
  var consumed: ChannelCaptureResult? = nil
  var consumeInReply = false
  var blockingStarts = 0
  var pairAccesses = 0
  var writerAccesses = 0
  var readAccesses = 0
  var createAccesses = 0
  var settlementCalls = 0
  var settlementDepths: [Int] = []

  mutating func settleLargeChannelCloses() -> Int {
    settlementCalls += 1
    settlementDepths.append(witness.depth)
    return 0
  }

  mutating func preflightReceive(channel: UInt64) -> ServiceCallError? { nil }
  mutating func preflightReply(channel: UInt64) -> ServiceCallError? { nil }

  mutating func receive(
    channel: UInt64, request: UInt64, requestCapacity: UInt64,
    requestHandles: UInt64, requestHandleCapacity: UInt32, deadline: UInt64
  ) -> ServiceReceiveOutcome {
    receiveCount += 1
    receiveMarker += 1
    return .failed(.shouldWait)
  }

  mutating func reply(
    channel: UInt64, transaction: UInt64, response: UInt64, responseCount: UInt64,
    responseHandles: UInt64, responseHandleCount: UInt32
  ) -> ServiceReplyOutcome {
    replyCount += 1
    replySawMarker = receiveMarker
    replyDepth = witness.depth
    // A production reply writes through the context's pinned output owner.
    // Mutating the probe owner here is the value-state evidence that the
    // complete surface must publish back to its activation memory name.
    memory.outputUses += 1
    if consumeInReply {
      consumed = transfers.captureCopyOnWrite(
        address: response, byteCount: Int(responseCount))
    }
    return .replied
  }

  mutating func replyAndReceive(
    channel: UInt64, transaction: UInt64, response: UInt64, responseCount: UInt64,
    responseHandles: UInt64, responseHandleCount: UInt32,
    request: UInt64, requestCapacity: UInt64,
    requestHandles: UInt64, requestHandleCapacity: UInt32
  ) -> ServiceReplyReceiveOutcome {
    switch reply(
      channel: channel, transaction: transaction, response: response,
      responseCount: responseCount, responseHandles: responseHandles,
      responseHandleCount: responseHandleCount)
    {
    case .failed(let error): return .failed(error)
    case .replied: break
    }
    switch receive(
      channel: channel, request: request, requestCapacity: requestCapacity,
      requestHandles: requestHandles, requestHandleCapacity: requestHandleCapacity,
      deadline: .max)
    {
    case .received(let transaction, let bytes, let handles):
      return .received(transaction: transaction, bytes: bytes, handles: handles)
    case .failed(let error): return .replied(error)
    }
  }
}


extension ServiceProbeContext: BlockingChannelCallCaller {
  mutating func authorizeChannel(_ name: UInt64) -> UInt32 { 0 }

  mutating func startCall(
    channel: UInt64, parameters: ChannelCallParameters, deadline: UInt64
  ) -> BlockingCallStart {
    blockingStarts += 1
    receiveMarker += 1
    return .failed(code: 23)
  }

  mutating func parkCaller(_ wait: BlockingCallWait) -> BlockingCallWake { .cancelled }
  mutating func collectCall(_ wait: BlockingCallWait) -> BlockingCallCollect {
    .failed(code: 23, detail: 0)
  }
  mutating func endCall(_ wait: BlockingCallWait) {}
}

private final class ServiceProbeLifecycle: HandleRetirement {
  var invalidated: [UInt64] = []
  var lastClosed: [UInt64] = []

  func retire(_ header: UnsafePointer<ObjectHeader>) {}
  func invalidate(_ name: UInt64) { invalidated.append(name) }
  func lastHandleClosed(koid: UInt64, kind: UInt32) { lastClosed.append(koid) }
}

/// A small real handle table behind the probe context. The table is class
/// state because the probe exercises provider writeback of the context value,
/// not HandleTable allocation or object destruction; those leaf behaviors are
/// covered by the object-provider and channel tests.
private final class ServiceProbeHandleState {
  let cells = UnsafeMutableBufferPointer<HandleCell>.allocate(capacity: 4)
  var table: HandleTable
  var lifecycle = ServiceProbeLifecycle()

  init?() {
    guard let table = HandleTable(storage: cells, salt: 11) else {
      cells.deallocate()
      return nil
    }
    self.table = table
  }

  deinit {
    table.drain { _ in }
    cells.deinitialize()
    cells.deallocate()
  }

  func withWriter<R>(_ body: (inout HandleTable, inout ServiceProbeLifecycle) -> R) -> R {
    body(&table, &lifecycle)
  }

  func withRead<R>(_ body: (HandleReadView, inout ServiceProbeLifecycle) -> R) -> R {
    body(table.reader, &lifecycle)
  }
}

extension ServiceProbeContext: ChannelCreateContext {
  /// The probe has no fresh channel pool. Resource exhaustion is a legal
  /// creation outcome and keeps this composition test focused on routing and
  /// context ownership rather than duplicating channel-pool behavior.
  mutating func withNewChannel(
    _ body: (UnsafePointer<ObjectHeader>, UnsafePointer<ObjectHeader>, inout HandleTable) ->
      CallResult
  ) -> CallResult {
    createAccesses += 1
    return CallResult(status: syscallStatus(30, 1))
  }
}

extension ServiceProbeContext: ChannelNamespace {
  /// When the test supplies the shared channel harness, forward to its real
  /// pair and table. Without it no channel is bound; incrementing the
  /// value-backed counter before that refusal is deliberate because a
  /// complete-surface invocation must write the mutation back either way.
  mutating func withPair(
    named: UInt64,
    _ body: (inout ChannelPair, inout HandleTable, (UnsafePointer<ObjectHeader>) -> Void) ->
      CallResult
  ) -> CallResult {
    pairAccesses += 1
    guard let channels else { return CallResult(status: syscallStatus(2, 1)) }
    return channels.withPair(named: named, body)
  }
}

extension ServiceProbeContext: HandleCallContext {
  typealias Retirement = ServiceProbeLifecycle

  mutating func readWords(
    from address: UInt64, into destination: UnsafeMutableBufferPointer<UInt64>
  ) -> Bool { false }

  mutating func writeBytes(to address: UInt64, from source: UnsafeRawBufferPointer) -> Bool {
    false
  }

  mutating func withWriter<R>(
    _ body: (inout HandleTable, inout ServiceProbeLifecycle) -> R
  ) -> R {
    writerAccesses += 1
    guard let handles else { preconditionFailure("probe handle operation without its table") }
    return handles.withWriter(body)
  }

  mutating func withRead<R>(_ body: (HandleReadView, inout ServiceProbeLifecycle) -> R) -> R {
    readAccesses += 1
    guard let handles else { preconditionFailure("probe handle operation without its table") }
    return handles.withRead(body)
  }
}

private func makeServiceProbeState() -> UnsafeMutablePointer<LargeMessageTransferPrecaptureState> {
  let state = UnsafeMutablePointer<LargeMessageTransferPrecaptureState>.allocate(capacity: 1)
  state.initialize(to: LargeMessageTransferPrecaptureState())
  return state
}

private func destroyServiceProbeState(
  _ state: UnsafeMutablePointer<LargeMessageTransferPrecaptureState>
) {
  state.deinitialize(count: 1)
  state.deallocate()
}

private func serviceProbeContext(
  witness: ServiceSerializationWitness,
  state: UnsafeMutablePointer<LargeMessageTransferPrecaptureState>
) -> ServiceProbeContext {
  ServiceProbeContext(
    transfers: unsafe SerializedLargeMessagePrecapturingTransfers(
      base: ServiceOwnerProbeTransfers(), state: state, serialization: witness),
    witness: witness)
}


/// A user-input probe whose captured words come from a test-controlled
/// memory image, so the argument-tail gather can be exacted end to end.
private struct ServiceCopyingUserInput: ChannelUserInput {
  var words: [UInt64: UInt64]
  var captures = 0
  var outputUses = 0
  var range: Range<UInt64> = 4096..<65_536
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

extension ServiceCopyingUserInput: ChannelUserOutput {
  /// Output memory is zeroed scratch for the duration of the leaf operation.
  /// The complete-surface tests use failing channel namespaces, so exact pin
  /// and writeback behavior remains the responsibility of the memory-boundary
  /// tests rather than being duplicated here.
  mutating func withWritable(
    bytes: Range<UInt64>, names: Range<UInt64>,
    _ body: (UnsafeMutableRawBufferPointer, UnsafeMutableBufferPointer<UInt64>) -> CallResult
  ) -> CallResult? {
    outputUses += 1
    guard bytes.lowerBound >= userRange.lowerBound,
      bytes.upperBound <= userRange.upperBound,
      names.lowerBound >= userRange.lowerBound,
      names.upperBound <= userRange.upperBound,
      names.count % 8 == 0
    else { return nil }
    var byteScratch = [UInt8](repeating: 0, count: bytes.count)
    var nameScratch = [UInt64](repeating: 0, count: names.count / 8)
    return byteScratch.withUnsafeMutableBytes { byteBuffer in
      nameScratch.withUnsafeMutableBufferPointer { nameBuffer in
        body(byteBuffer, nameBuffer)
      }
    }
  }
}

/// Type-level proof that the production aliases and constructors accept the
/// machine intersection they document. The body is compiled but never run:
/// constructing the pinned kernel spaces is the integration harness's job.
private func productionServiceCompositionShape<M: MemoryCallMachine & ServiceCallMachine>(
  calls: KernelCallContext<M>,
  services: UnsafePointer<KernelServiceSpace<M.CPU>>,
  areas: KernelServiceAreas,
  memory: KernelLargeChannelMemory<M>
) -> (KernelLargeServiceCalls<M>, KernelLargeBlockingServiceCallCaller<M>) {
  let context = unsafe kernelLargeServiceContext(
    calls: calls, services: services, areas: areas, memory: memory)
  return (
    kernelLargeServiceCalls(context: context),
    kernelLargeBlockingServiceCallCaller(context: context, memory: memory)
  )
}


private func productionCallServiceCompositionShape<
  M: MemoryCallMachine & ServiceCallMachine, Async: ChannelCallCaller
>(
  asynchronous: Async,
  calls: KernelCallContext<M>,
  services: UnsafePointer<KernelServiceSpace<M.CPU>>,
  areas: KernelServiceAreas,
  memory: KernelLargeChannelMemory<M>
) -> KernelLargeCallServiceCalls<M, Async> {
  let context = unsafe kernelLargeServiceContext(
    calls: calls, services: services, areas: areas, memory: memory)
  return kernelLargeCallServiceCalls(
    asynchronous: asynchronous, context: context, memory: memory)
}

/// Type-level proof that the complete surface factory accepts the production
/// kernel service context, including its transfer-carrier conformance and
/// exact retirement stream type.
private func productionChannelServiceCompositionShape<
  M: MemoryCallMachine & ServiceCallMachine, Async: ChannelCallCaller
>(
  asynchronous: Async,
  calls: KernelCallContext<M>,
  services: UnsafePointer<KernelServiceSpace<M.CPU>>,
  areas: KernelServiceAreas,
  memory: KernelLargeChannelMemory<M>
) -> KernelLargeChannelServiceCalls<M, Async> {
  let context = unsafe kernelLargeServiceContext(
    calls: calls, services: services, areas: areas, memory: memory)
  return kernelLargeChannelServiceCalls(
    asynchronous: asynchronous, context: context, memory: memory)
}

final class LargeServiceCallsTests: XCTestCase {
  func testSharedProviderPreservesOneContextAcrossReceiveAndReply() {
    let witness = ServiceSerializationWitness()
    let state = makeServiceProbeState()
    defer { destroyServiceProbeState(state) }
    var provider = LargeServiceCalls(context: serviceProbeContext(witness: witness, state: state))
    let receiveWords: [UInt64] = [1, 8192, 128, 0, 0, .max]
    let receiveResult = receiveWords.withUnsafeBufferPointer {
      unsafe provider.invoke(number: TarwinCall.serviceReceive, words: $0)
    }

    XCTAssertEqual(provider.context.receiveCount, 1)
    XCTAssertEqual(provider.context.receiveMarker, 1)
    XCTAssertEqual(receiveResult.status, syscallStatus(24, 1))

    let replyWords: [UInt64] = [1, 77, 4096, 24, 0, 0]
    let replyResult = replyWords.withUnsafeBufferPointer {
      unsafe provider.invoke(number: TarwinCall.serviceReply, words: $0)
    }

    XCTAssertEqual(replyResult.status, 0)
    XCTAssertEqual(provider.context.replyCount, 1)
    XCTAssertEqual(provider.context.replySawMarker, 1)
  }

  func testPrecapturedReplyConsumesCaptureOutsideMemorySerialization() {
    let witness = ServiceSerializationWitness()
    let state = makeServiceProbeState()
    defer { destroyServiceProbeState(state) }
    var context = serviceProbeContext(witness: witness, state: state)
    context.consumeInReply = true
    var provider = precapturedLargeServiceCalls(context: context, serialization: witness)
    let words: [UInt64] = [1, 77, 4096, 16 * 1024, 0, 0]

    let result = words.withUnsafeBufferPointer {
      unsafe provider.invoke(number: TarwinCall.serviceReply, words: $0)
    }

    XCTAssertEqual(result.status, 0)
    XCTAssertEqual(provider.context.context.replyCount, 1)
    XCTAssertEqual(provider.context.context.replyDepth, 0)
    XCTAssertEqual(provider.context.context.consumed, .captured(101))
    XCTAssertEqual(provider.context.context.transfers.base.captures, 1)
    XCTAssertEqual(provider.context.context.transfers.base.releases, [])
    XCTAssertEqual(witness.entries, 1)
    XCTAssertEqual(witness.depth, 0)
  }

  func testPrecapturedWaitingReplyReleasesUnusedCaptureAfterReceiveHalf() {
    let witness = ServiceSerializationWitness()
    let state = makeServiceProbeState()
    defer { destroyServiceProbeState(state) }
    let context = serviceProbeContext(witness: witness, state: state)
    var provider = precapturedLargeServiceCalls(context: context, serialization: witness)
    let words: [UInt64] = [
      1, 77, 4096,
      ServiceReplyWait.byteWord(count: 16 * 1024, capacity: 16 * 1024),
      8192,
      ServiceReplyWait.handleWord(count: 0, capacity: 4),
    ]

    let result = words.withUnsafeBufferPointer {
      unsafe provider.invoke(number: TarwinCall.serviceReply, words: $0)
    }

    XCTAssertEqual(result.status, 0)
    XCTAssertEqual(result.first, 0)
    XCTAssertEqual(result.second, 24)
    XCTAssertEqual(provider.context.context.replyCount, 1)
    XCTAssertEqual(provider.context.context.receiveCount, 1)
    XCTAssertEqual(provider.context.context.transfers.base.captures, 1)
    XCTAssertEqual(provider.context.context.transfers.base.releases, [101])
    XCTAssertEqual(witness.entries, 2)
    XCTAssertEqual(witness.depth, 0)
  }

  func testReceiveHalfOfPrecapturedProviderAddsNoSerialization() {
    let witness = ServiceSerializationWitness()
    let state = makeServiceProbeState()
    defer { destroyServiceProbeState(state) }
    let context = serviceProbeContext(witness: witness, state: state)
    var provider = precapturedLargeServiceCalls(context: context, serialization: witness)
    let words: [UInt64] = [1, 8192, 128, 0, 0, .max]

    let result = words.withUnsafeBufferPointer {
      unsafe provider.invoke(number: TarwinCall.serviceReceive, words: $0)
    }

    XCTAssertEqual(result.status, syscallStatus(24, 1))
    XCTAssertEqual(provider.context.context.receiveCount, 1)
    XCTAssertEqual(provider.context.context.transfers.base.captures, 0)
    XCTAssertEqual(witness.entries, 0)
  }
  func testCompleteProviderSharesBlockingAndServiceContext() {
    let witness = ServiceSerializationWitness()
    let state = makeServiceProbeState()
    defer { destroyServiceProbeState(state) }
    let context = serviceProbeContext(witness: witness, state: state)
    var provider = LargeCallServiceCalls(
      asynchronous: ServiceProbeAsyncCaller(), context: context, serialization: witness,
      input: ServiceCopyingUserInput(words: [:]))
    let words: [UInt64] = [1, 4096, 24, 0, 0, 8192, 128, 0, 0, 0, 0, 0]

    let result = words.withUnsafeBufferPointer {
      unsafe provider.invoke(number: TarwinCall.channelCall, words: $0)
    }

    XCTAssertEqual(result.status, syscallStatus(23, 1))
    XCTAssertEqual(provider.context.blockingStarts, 1)
    XCTAssertEqual(provider.context.receiveMarker, 1)
    XCTAssertEqual(provider.asynchronous.portUses, 0)

    let replyWords: [UInt64] = [1, 77, 4096, 24, 0, 0]
    _ = replyWords.withUnsafeBufferPointer {
      unsafe provider.invoke(number: TarwinCall.serviceReply, words: $0)
    }
    XCTAssertEqual(provider.context.replySawMarker, 1)
  }

  func testCompleteProviderRoutesAsynchronousCallWithoutTouchingServiceContext() {
    let witness = ServiceSerializationWitness()
    let state = makeServiceProbeState()
    defer { destroyServiceProbeState(state) }
    let context = serviceProbeContext(witness: witness, state: state)
    var provider = LargeCallServiceCalls(
      asynchronous: ServiceProbeAsyncCaller(), context: context, serialization: witness,
      input: ServiceCopyingUserInput(words: [:]))
    let words: [UInt64] = [1, 4096, 24, 0, 0, 8192, 128, 0, 0, 0, 9, 4]

    let result = words.withUnsafeBufferPointer {
      unsafe provider.invoke(number: TarwinCall.channelCall, words: $0)
    }

    XCTAssertEqual(result.status, syscallStatus(2, 1))
    XCTAssertEqual(provider.asynchronous.portUses, 1)
    XCTAssertEqual(provider.context.blockingStarts, 0)
    XCTAssertEqual(provider.context.receiveMarker, 0)
    XCTAssertEqual(witness.entries, 1)
    XCTAssertEqual(witness.depth, 0)
  }

  /// The complete surface is composition glue, so its central invariant is
  /// canonical-context ownership: even operations that fail in their leaf
  /// provider write back the value-backed context state they advanced. This
  /// test deliberately uses failing namespace/table probes; exact successful
  /// byte transfer, service parking and handle destruction behavior remains
  /// covered by the leaf-provider tests.
  func testCompleteSurfaceSharesOneContextAcrossByteCallServiceAndHandleHalves() {
    let witness = ServiceSerializationWitness()
    let state = makeServiceProbeState()
    defer { destroyServiceProbeState(state) }
    guard let handles = ServiceProbeHandleState() else {
      return XCTFail("probe handle table was refused")
    }
    var context = serviceProbeContext(witness: witness, state: state)
    context.handles = handles
    var provider = LargeChannelServiceCalls(
      asynchronous: ServiceProbeAsyncCaller(), context: context,
      lifecycle: handles.lifecycle, serialization: witness)

    let writeWords: [UInt64] = [999, 0, 0, 0, 0]
    let writeResult = writeWords.withUnsafeBufferPointer {
      unsafe provider.invoke(number: TarwinCall.channelWrite, words: $0)
    }
    XCTAssertEqual(writeResult.status, syscallStatus(2, 1))
    XCTAssertEqual(provider.context.pairAccesses, 1)
    XCTAssertEqual(provider.memory.captures, 0)

    let callWords: [UInt64] = [1, 4096, 24, 0, 0, 8192, 128, 0, 0, 0, 0, 0]
    let callResult = callWords.withUnsafeBufferPointer {
      unsafe provider.invoke(number: TarwinCall.channelCall, words: $0)
    }
    XCTAssertEqual(callResult.status, syscallStatus(23, 1))
    XCTAssertEqual(provider.context.blockingStarts, 1)
    XCTAssertEqual(provider.context.receiveMarker, 1)
    XCTAssertEqual(provider.asynchronous.portUses, 0)

    let replyWords: [UInt64] = [1, 77, 4096, 24, 0, 0]
    let replyResult = replyWords.withUnsafeBufferPointer {
      unsafe provider.invoke(number: TarwinCall.serviceReply, words: $0)
    }
    XCTAssertEqual(replyResult.status, 0)
    XCTAssertEqual(provider.context.replyCount, 1)
    XCTAssertEqual(provider.context.replySawMarker, 1)
    XCTAssertEqual(provider.context.memory.outputUses, 1)
    XCTAssertEqual(provider.memory.outputUses, 1)

    let closeResult = [UInt64(77)].withUnsafeBufferPointer {
      unsafe provider.invoke(number: TarwinCall.handleClose, words: $0)
    }
    XCTAssertEqual(closeResult.status, syscallStatus(2, 1))
    XCTAssertEqual(provider.context.writerAccesses, 1)

    let empty = UnsafeBufferPointer<UInt64>(start: nil, count: 0)
    let createResult = unsafe provider.invoke(number: TarwinCall.channelCreate, words: empty)
    XCTAssertEqual(createResult.status, syscallStatus(30, 1))
    XCTAssertEqual(provider.context.createAccesses, 1)

    XCTAssertEqual(provider.context.pairAccesses, 1)
    XCTAssertEqual(provider.context.readAccesses, 0)
    XCTAssertEqual(handles.lifecycle.invalidated, [])
  }

  /// A real byte-channel write/read pair proves the piece independent leaf
  /// compositions cannot preserve: the transfer owner advanced by capture,
  /// consumption, read and release is written back into the same canonical
  /// context value after every invocation.
  func testCompleteSurfaceWritesBackByteTransferOwnerAcrossWriteAndRead() {
    let witness = ServiceSerializationWitness()
    let state = makeServiceProbeState()
    defer { destroyServiceProbeState(state) }
    guard let handles = ServiceProbeHandleState() else {
      return XCTFail("probe handle table was refused")
    }
    let harness = LargeChannelHarness()
    var context = serviceProbeContext(witness: witness, state: state)
    context.handles = handles
    context.channels = harness
    context.memory = ServiceCopyingUserInput(words: [:], range: 0..<(UInt64(1) << 47))
    var provider = LargeChannelServiceCalls(
      asynchronous: ServiceProbeAsyncCaller(), context: context,
      lifecycle: handles.lifecycle, serialization: witness)
    let writeEnd = harness.handle(0)
    let readEnd = harness.handle(1)
    let payload = UnsafeMutableRawBufferPointer.allocate(byteCount: 16 * 1024, alignment: 4096)
    defer { payload.deallocate() }
    payload.initializeMemory(as: UInt8.self, repeating: 41)
    let address = UInt64(UInt(bitPattern: payload.baseAddress))

    let writeResult = [writeEnd, address, 16 * 1024, 0, 0].withUnsafeBufferPointer {
      unsafe provider.invoke(number: TarwinCall.channelWrite, words: $0)
    }

    XCTAssertEqual(writeResult.status, 0)
    XCTAssertEqual(provider.context.transfers.base.captures, 1)
    XCTAssertEqual(provider.context.transfers.base.releases, [])

    let readResult = [readEnd, 8192, 16 * 1024, 0, 0].withUnsafeBufferPointer {
      unsafe provider.invoke(number: TarwinCall.channelRead, words: $0)
    }

    XCTAssertEqual(readResult.status, 0)
    XCTAssertEqual(readResult.first, 16 * 1024)
    XCTAssertEqual(readResult.second, 0)
    XCTAssertEqual(provider.context.transfers.base.captures, 1)
    XCTAssertEqual(provider.context.transfers.base.releases, [101])
    XCTAssertEqual(provider.memory.outputUses, 1)
    XCTAssertEqual(provider.context.memory.outputUses, 1)
    XCTAssertEqual(provider.context.settlementCalls, 2)
    XCTAssertEqual(provider.context.settlementDepths, [0, 0])
  }

  /// Creation and handle leaf operations touch no message memory: their user
  /// copies happen outside object locks and closing a channel only enqueues
  /// settlement. They therefore do not enter memory serialization, but they
  /// still run the deferred settlement edge afterward. A serialization
  /// refusal cannot refuse an operation that never needed serialization.
  func testCompleteSurfaceLeavesCreateAndHandleOutsideMemorySerialization() {
    let witness = ServiceSerializationWitness()
    let state = makeServiceProbeState()
    defer { destroyServiceProbeState(state) }
    guard let handles = ServiceProbeHandleState() else {
      return XCTFail("probe handle table was refused")
    }
    var context = serviceProbeContext(witness: witness, state: state)
    context.handles = handles
    var provider = LargeChannelServiceCalls(
      asynchronous: ServiceProbeAsyncCaller(), context: context,
      lifecycle: handles.lifecycle, serialization: witness)

    let closeResult = [UInt64(77)].withUnsafeBufferPointer {
      unsafe provider.invoke(number: TarwinCall.handleClose, words: $0)
    }
    XCTAssertEqual(closeResult.status, syscallStatus(2, 1))
    XCTAssertEqual(provider.context.writerAccesses, 1)
    XCTAssertEqual(witness.entries, 0)
    XCTAssertEqual(provider.context.settlementCalls, 1)

    let empty = UnsafeBufferPointer<UInt64>(start: nil, count: 0)
    let createResult = unsafe provider.invoke(number: TarwinCall.channelCreate, words: empty)
    XCTAssertEqual(createResult.status, syscallStatus(30, 1))
    XCTAssertEqual(provider.context.createAccesses, 1)
    XCTAssertEqual(witness.entries, 0)
    XCTAssertEqual(provider.context.settlementCalls, 2)

    witness.refuses = true
    let refusedClose = [UInt64(77)].withUnsafeBufferPointer {
      unsafe provider.invoke(number: TarwinCall.handleClose, words: $0)
    }
    XCTAssertEqual(refusedClose.status, syscallStatus(2, 1))
    XCTAssertEqual(provider.context.writerAccesses, 2)
    XCTAssertEqual(provider.context.settlementCalls, 3)

    let refusedCreate = unsafe provider.invoke(number: TarwinCall.channelCreate, words: empty)
    XCTAssertEqual(refusedCreate.status, syscallStatus(30, 1))
    XCTAssertEqual(provider.context.createAccesses, 2)
    XCTAssertEqual(witness.entries, 0)
    XCTAssertEqual(witness.depth, 0)
    XCTAssertEqual(provider.context.settlementCalls, 4)
  }

  /// The complete surface publishes the exact wire arities of every leaf it
  /// owns and no arity for foreign calls.
  func testCompleteSurfacePublishesExactArgumentCounts() {
    let witness = ServiceSerializationWitness()
    let state = makeServiceProbeState()
    defer { destroyServiceProbeState(state) }
    guard let handles = ServiceProbeHandleState() else {
      return XCTFail("probe handle table was refused")
    }
    var context = serviceProbeContext(witness: witness, state: state)
    context.handles = handles
    let provider = LargeChannelServiceCalls(
      asynchronous: ServiceProbeAsyncCaller(), context: context,
      lifecycle: handles.lifecycle, serialization: witness)

    XCTAssertEqual(provider.argumentCount(for: TarwinCall.channelCreate), 0)
    XCTAssertEqual(provider.argumentCount(for: TarwinCall.channelWrite), 5)
    XCTAssertEqual(provider.argumentCount(for: TarwinCall.channelRead), 5)
    XCTAssertEqual(provider.argumentCount(for: TarwinCall.channelPeek), 1)
    XCTAssertEqual(provider.argumentCount(for: TarwinCall.channelCall), 12)
    XCTAssertEqual(provider.argumentCount(for: TarwinCall.serviceReceive), 6)
    XCTAssertEqual(provider.argumentCount(for: TarwinCall.serviceReply), 6)
    XCTAssertEqual(provider.argumentCount(for: TarwinCall.handleClose), 1)
    XCTAssertEqual(provider.argumentCount(for: TarwinCall.handleCloseMany), 2)
    XCTAssertEqual(provider.argumentCount(for: TarwinCall.handleDuplicate), 2)
    XCTAssertEqual(provider.argumentCount(for: TarwinCall.handleInfo), 2)
    XCTAssertEqual(provider.argumentCount(for: TarwinCall.handleReplace), 2)
    XCTAssertNil(provider.argumentCount(for: TarwinCall.portCreate))
    XCTAssertEqual(provider.ownership(of: TarwinCall.channelCall), .unique)
    XCTAssertEqual(provider.ownership(of: TarwinCall.portCreate), .absent)
  }

  /// The number-aware tail hook copies only Channel.call's Appendix A.3
  /// tail. Service, byte-channel and handle calls have no dispatcher tail;
  /// copying one for them would extend the ABI rather than implement it.
  func testCompleteSurfaceCopiesOnlyTheChannelCallArgumentTail() {
    let witness = ServiceSerializationWitness()
    let state = makeServiceProbeState()
    defer { destroyServiceProbeState(state) }
    guard let handles = ServiceProbeHandleState() else {
      return XCTFail("probe handle table was refused")
    }
    var context = serviceProbeContext(witness: witness, state: state)
    context.handles = handles
    let tail: UInt64 = 6144
    let input = ServiceCopyingUserInput(words: [
      tail: 11, tail + 8: 22, tail + 16: 33, tail + 24: 44, tail + 32: 55,
    ])
    context.memory = input
    var provider = LargeChannelServiceCalls(
      asynchronous: ServiceProbeAsyncCaller(), context: context,
      lifecycle: handles.lifecycle, serialization: witness)
    var copiedWords = [UInt64](repeating: 0, count: 5)

    let copied = copiedWords.withUnsafeMutableBufferPointer { storage in
      unsafe provider.copyUserWords(
        number: TarwinCall.channelCall, from: tail, into: storage)
    }

    XCTAssertTrue(copied)
    XCTAssertEqual(copiedWords, [11, 22, 33, 44, 55])
    XCTAssertEqual(provider.memory.captures, 1)
    XCTAssertEqual(provider.context.memory.captures, 1)

    for number in [
      TarwinCall.channelWrite, TarwinCall.channelRead, TarwinCall.channelPeek,
      TarwinCall.serviceReceive, TarwinCall.serviceReply, TarwinCall.handleClose,
      TarwinCall.handleCloseMany,
    ] {
      let refused = copiedWords.withUnsafeMutableBufferPointer { storage in
        unsafe provider.copyUserWords(number: number, from: tail, into: storage)
      }
      XCTAssertFalse(refused)
    }
    XCTAssertEqual(provider.memory.captures, 1)
  }

  /// End-to-end dispatch of the complete surface uses the number-aware hook:
  /// aarch64's eight direct words put the tail address in logical word seven,
  /// and the zero port word inside that tail selects the blocking form.
  func testDispatchGathersChannelCallTailThroughCompleteSurface() {
    let witness = ServiceSerializationWitness()
    let state = makeServiceProbeState()
    defer { destroyServiceProbeState(state) }
    guard let handles = ServiceProbeHandleState() else {
      return XCTFail("probe handle table was refused")
    }
    var context = serviceProbeContext(witness: witness, state: state)
    context.handles = handles
    let tail: UInt64 = 6144
    let input = ServiceCopyingUserInput(words: [
      tail: 0,
      tail + 8: 0,
      tail + 16: 999,
      tail + 24: 0,
      tail + 32: 0,
    ])
    context.memory = input
    var provider = LargeChannelServiceCalls(
      asynchronous: ServiceProbeAsyncCaller(), context: context,
      lifecycle: handles.lifecycle, serialization: witness)
    let registers = CallRegisters(1, 4096, 24, 0, 0, 8192, 128, tail)
    var scratch = [UInt64](repeating: 0, count: 12)

    let outcome = scratch.withUnsafeMutableBufferPointer { storage in
      dispatchCall(
        isa: .aarch64, savedPC: 0x1004, libraryCode: 0x1000..<0x1010,
        userRange: 4096..<65_536, number: TarwinCall.channelCall,
        registers: registers, scratch: storage, provider: &provider)
    }

    guard case .returned(let result) = outcome else {
      return XCTFail("the complete surface must dispatch Channel.call")
    }
    XCTAssertEqual(result.status, syscallStatus(23, 1))
    XCTAssertEqual(provider.context.blockingStarts, 1)
    XCTAssertEqual(provider.memory.captures, 1)
    XCTAssertEqual(provider.asynchronous.portUses, 0)
  }

  /// Channel.call's twelve logical words never fit one target's register
  /// contract, so the complete provider must gather the user-memory argument
  /// tail or dispatch refuses every form of the call before invocation.
  /// aarch64 carries eight direct words: the tail holds words seven to
  /// eleven, and the zero port word selecting the blocking form is in it.
  func testDispatchGathersBlockingChannelCallTailThroughCompleteProvider() {
    let witness = ServiceSerializationWitness()
    let state = makeServiceProbeState()
    defer { destroyServiceProbeState(state) }
    let context = serviceProbeContext(witness: witness, state: state)
    let tail: UInt64 = 6144
    let input = ServiceCopyingUserInput(words: [
      tail: 0,
      tail + 8: 0,
      tail + 16: 999,
      tail + 24: 0,
      tail + 32: 0,
    ])
    var provider = LargeCallServiceCalls(
      asynchronous: ServiceProbeAsyncCaller(), context: context, serialization: witness,
      input: input)
    let registers = CallRegisters(1, 4096, 24, 0, 0, 8192, 128, tail)
    var scratch = [UInt64](repeating: 0, count: 12)

    let outcome = scratch.withUnsafeMutableBufferPointer { storage in
      dispatchCall(
        isa: .aarch64, savedPC: 0x1004, libraryCode: 0x1000..<0x1010,
        userRange: 4096..<65_536, number: TarwinCall.channelCall,
        registers: registers, scratch: storage, provider: &provider)
    }

    guard case .returned(let result) = outcome else {
      return XCTFail("the blocking call must dispatch, not be refused")
    }
    XCTAssertEqual(result.status, syscallStatus(23, 1))
    XCTAssertEqual(provider.context.blockingStarts, 1)
    XCTAssertEqual(provider.input.captures, 1)
    XCTAssertEqual(provider.asynchronous.portUses, 0)
  }

  /// x64 carries six direct words: the tail holds words five to eleven, and
  /// a nonzero port word in it selects the asynchronous form. The gather is
  /// the dispatcher's argument copy and never enters the large-message
  /// serialization.
  func testDispatchGathersAsynchronousChannelCallTailOnX64() {
    let witness = ServiceSerializationWitness()
    let state = makeServiceProbeState()
    defer { destroyServiceProbeState(state) }
    let context = serviceProbeContext(witness: witness, state: state)
    let tail: UInt64 = 6144
    let input = ServiceCopyingUserInput(words: [
      tail: 4224,
      tail + 8: 128,
      tail + 16: 0,
      tail + 24: 0,
      tail + 32: 0,
      tail + 40: 9,
      tail + 48: 4,
    ])
    var provider = LargeCallServiceCalls(
      asynchronous: ServiceProbeAsyncCaller(), context: context, serialization: witness,
      input: input)
    let registers = CallRegisters(1, 4096, 24, 0, 0, tail)
    var scratch = [UInt64](repeating: 0, count: 12)

    let outcome = scratch.withUnsafeMutableBufferPointer { storage in
      dispatchCall(
        isa: .x64, savedPC: 0x1002, libraryCode: 0x1000..<0x1010,
        userRange: 4096..<65_536, number: TarwinCall.channelCall,
        registers: registers, scratch: storage, provider: &provider)
    }

    guard case .returned(let result) = outcome else {
      return XCTFail("the asynchronous call must dispatch, not be refused")
    }
    XCTAssertEqual(result.status, syscallStatus(2, 1))
    XCTAssertEqual(provider.asynchronous.portUses, 1)
    XCTAssertEqual(provider.context.blockingStarts, 0)
    XCTAssertEqual(provider.input.captures, 1)
    XCTAssertEqual(witness.entries, 1)
  }

  /// rv64 carries seven direct words: the tail holds words six to eleven.
  /// The same blocking call reaches its start with the tail's deadline word
  /// exactly where the wire contract puts it.
  func testDispatchGathersBlockingChannelCallTailOnRv64() {
    let witness = ServiceSerializationWitness()
    let state = makeServiceProbeState()
    defer { destroyServiceProbeState(state) }
    let context = serviceProbeContext(witness: witness, state: state)
    let tail: UInt64 = 6144
    let input = ServiceCopyingUserInput(words: [
      tail: 128,
      tail + 8: 0,
      tail + 16: 0,
      tail + 24: 777,
      tail + 32: 0,
      tail + 40: 0,
    ])
    var provider = LargeCallServiceCalls(
      asynchronous: ServiceProbeAsyncCaller(), context: context, serialization: witness,
      input: input)
    let registers = CallRegisters(1, 4096, 24, 0, 0, 8192, tail)
    var scratch = [UInt64](repeating: 0, count: 12)

    let outcome = scratch.withUnsafeMutableBufferPointer { storage in
      dispatchCall(
        isa: .rv64, savedPC: 0x1000, libraryCode: 0x1000..<0x1010,
        userRange: 4096..<65_536, number: TarwinCall.channelCall,
        registers: registers, scratch: storage, provider: &provider)
    }

    guard case .returned(let result) = outcome else {
      return XCTFail("the blocking call must dispatch, not be refused")
    }
    XCTAssertEqual(result.status, syscallStatus(23, 1))
    XCTAssertEqual(provider.context.blockingStarts, 1)
    XCTAssertEqual(provider.input.captures, 1)
    XCTAssertEqual(provider.asynchronous.portUses, 0)
  }

  /// The copy hook itself: exact words through the immutable-input boundary,
  /// written back whether the capture succeeds or fails, and a refusal for a
  /// span outside the user range or memory the image does not hold.
  func testCompleteProviderCopyUserWordsExactnessAndRefusals() {
    let witness = ServiceSerializationWitness()
    let state = makeServiceProbeState()
    defer { destroyServiceProbeState(state) }
    let context = serviceProbeContext(witness: witness, state: state)
    let input = ServiceCopyingUserInput(words: [
      4096: 11, 4104: 22, 4112: 33, 4120: 44, 4128: 55,
    ])
    var provider = LargeCallServiceCalls(
      asynchronous: ServiceProbeAsyncCaller(), context: context, serialization: witness,
      input: input)
    var copiedWords = [UInt64](repeating: 0, count: 5)

    let copied = copiedWords.withUnsafeMutableBufferPointer { storage in
      provider.copyUserWords(from: 4096, into: storage)
    }

    XCTAssertTrue(copied)
    XCTAssertEqual(copiedWords, [11, 22, 33, 44, 55])
    XCTAssertEqual(provider.input.captures, 1)

    // A span outside the user range is refused by the tail rule before any
    // capture is attempted: the input is never entered for it.
    let outOfRange = copiedWords.withUnsafeMutableBufferPointer { storage in
      provider.copyUserWords(from: 1024, into: storage)
    }
    XCTAssertFalse(outOfRange)
    XCTAssertEqual(provider.input.captures, 1)

    let unmapped = copiedWords.withUnsafeMutableBufferPointer { storage in
      provider.copyUserWords(from: 8192, into: storage)
    }
    XCTAssertFalse(unmapped)
    XCTAssertEqual(provider.input.captures, 2)
  }
}
