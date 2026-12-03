import TarwinABI
import TarwinIPCObservers
import TarwinSyscall
import XCTest

private final class ServiceProviderFixture: ServiceReceiveContext, ServiceReplyContext {
  let userRange: Range<UInt64> = 0x1000..<0x2000
  var preflightError: ServiceCallError?
  var preflighted: [UInt64] = []
  var receiveOutcome: ServiceReceiveOutcome = .failed(.timeout)
  var replyOutcome: ServiceReplyOutcome = .failed(.peerClosed)
  var receiveArguments: [UInt64] = []
  var replyArguments: [UInt64] = []

  func preflightReceive(channel: UInt64) -> ServiceCallError? {
    preflighted.append(channel)
    return preflightError
  }

  func preflightReply(channel: UInt64) -> ServiceCallError? {
    preflighted.append(channel)
    return preflightError
  }

  func receive(
    channel: UInt64, request: UInt64, requestCapacity: UInt64,
    requestHandles: UInt64, requestHandleCapacity: UInt32, deadline: UInt64
  ) -> ServiceReceiveOutcome {
    receiveArguments = [
      channel, request, requestCapacity, requestHandles,
      UInt64(requestHandleCapacity), deadline,
    ]
    return receiveOutcome
  }

  func reply(
    channel: UInt64, transaction: UInt64, response: UInt64, responseCount: UInt64,
    responseHandles: UInt64, responseHandleCount: UInt32
  ) -> ServiceReplyOutcome {
    replyArguments = [
      channel, transaction, response, responseCount, responseHandles,
      UInt64(responseHandleCount),
    ]
    return replyOutcome
  }

  var replyReceiveOutcome: ServiceReplyReceiveOutcome = .failed(.notFound)
  var replyReceiveArguments: [UInt64] = []

  func replyAndReceive(
    channel: UInt64, transaction: UInt64, response: UInt64, responseCount: UInt64,
    responseHandles: UInt64, responseHandleCount: UInt32,
    request: UInt64, requestCapacity: UInt64,
    requestHandles: UInt64, requestHandleCapacity: UInt32
  ) -> ServiceReplyReceiveOutcome {
    replyReceiveArguments = [
      channel, transaction, response, responseCount, responseHandles,
      UInt64(responseHandleCount), request, requestCapacity, requestHandles,
      UInt64(requestHandleCapacity),
    ]
    return replyReceiveOutcome
  }

  func invokeReceive(_ calls: inout ServiceReceiveCalls<ServiceProviderFixture>, _ words: [UInt64])
    -> CallResult
  {
    words.withUnsafeBufferPointer { calls.invoke(number: TarwinCall.serviceReceive, words: $0) }
  }

  func invokeReply(_ calls: inout ServiceReplyCalls<ServiceProviderFixture>, _ words: [UInt64])
    -> CallResult
  {
    words.withUnsafeBufferPointer { calls.invoke(number: TarwinCall.serviceReply, words: $0) }
  }
}

final class ServiceCallProviderTests: XCTestCase {
  private let validReceive: [UInt64] = [44, 0x1000, 128, 0x1800, 4, 900]
  private let validReply: [UInt64] = [44, 9, 0x1000, 24, 0x1800, 2]

  func testProviderShapeAndValidationOrdering() {
    let fixture = ServiceProviderFixture()
    var receive = ServiceReceiveCalls(context: fixture)
    var reply = ServiceReplyCalls(context: fixture)
    XCTAssertEqual(receive.argumentCount(for: TarwinCall.serviceReceive), 6)
    XCTAssertNil(receive.argumentCount(for: TarwinCall.serviceReply))
    XCTAssertEqual(reply.argumentCount(for: TarwinCall.serviceReply), 6)
    XCTAssertNil(reply.argumentCount(for: TarwinCall.serviceReceive))
    var scratch = [UInt64](repeating: 0, count: 6)
    XCTAssertFalse(scratch.withUnsafeMutableBufferPointer { receive.copyUserWords(from: 0, into: $0) })
    XCTAssertFalse(scratch.withUnsafeMutableBufferPointer { reply.copyUserWords(from: 0, into: $0) })

    XCTAssertEqual(fixture.invokeReceive(&receive, []).code, 1)
    XCTAssertEqual(fixture.invokeReply(&reply, []).code, 1)
    fixture.preflightError = .wrongType
    XCTAssertEqual(fixture.invokeReceive(&receive, validReceive).code, 3)
    XCTAssertEqual(fixture.invokeReply(&reply, validReply).code, 3)
    XCTAssertEqual(fixture.preflighted, [44, 44])

    // Handle authorization happens before either user range is rejected, as
    // required for object-before-user-memory syscall validation ordering.
    fixture.preflighted.removeAll()
    fixture.preflightError = nil
    var badRange = validReceive
    badRange[1] = 0x9000
    XCTAssertEqual(fixture.invokeReceive(&receive, badRange).code, 1)
    var badReplyRange = validReply
    badReplyRange[2] = 0x9000
    XCTAssertEqual(fixture.invokeReply(&reply, badReplyRange).code, 1)
    XCTAssertEqual(fixture.preflighted, [44, 44])
    XCTAssertTrue(fixture.receiveArguments.isEmpty)
    XCTAssertTrue(fixture.replyArguments.isEmpty)
  }

  func testReceivePacksTransactionAndExactSize() {
    let fixture = ServiceProviderFixture()
    var calls = ServiceReceiveCalls(context: fixture)
    fixture.receiveOutcome = .received(transaction: 9, bytes: 64, handles: 2)
    let result = fixture.invokeReceive(&calls, validReceive)
    XCTAssertEqual(result.status, 0)
    XCTAssertEqual(result.first, 9)
    XCTAssertEqual(result.second, UInt64(64) << 32 | 2)
    XCTAssertEqual(fixture.receiveArguments, validReceive)

    fixture.receiveOutcome = .received(transaction: 0, bytes: 64, handles: 2)
    XCTAssertEqual(fixture.invokeReceive(&calls, validReceive).code, 90)
    fixture.receiveOutcome = .received(transaction: 9, bytes: 129, handles: 2)
    XCTAssertEqual(fixture.invokeReceive(&calls, validReceive).code, 90)
    fixture.receiveOutcome = .received(transaction: 9, bytes: 64, handles: 5)
    XCTAssertEqual(fixture.invokeReceive(&calls, validReceive).code, 90)

    fixture.receiveOutcome = .failed(.bufferTooSmall(requiredBytes: 512))
    let small = fixture.invokeReceive(&calls, validReceive)
    XCTAssertEqual(small.code, 7)
    XCTAssertEqual(small.detail, 512)
    fixture.receiveOutcome = .failed(.peerClosed)
    XCTAssertEqual(fixture.invokeReceive(&calls, validReceive).code, 27)
  }

  func testReceiveRejectsOversizedCapacitiesBeforeReachingComposition() {
    let fixture = ServiceProviderFixture()
    var calls = ServiceReceiveCalls(context: fixture)
    for (index, value) in [(2, UInt64(65_537)), (4, UInt64(65))] {
      var words = validReceive
      words[index] = value
      XCTAssertEqual(fixture.invokeReceive(&calls, words).code, 1)
    }
    var misalignedHandles = validReceive
    misalignedHandles[3] += 1
    XCTAssertEqual(fixture.invokeReceive(&calls, misalignedHandles).code, 1)
    // Zero-length output buffers perform no access, so a zero address is valid.
    XCTAssertEqual(fixture.invokeReceive(&calls, [44, 0, 0, 0, 0, .max]).code, 25)
    XCTAssertEqual(fixture.receiveArguments, [44, 0, 0, 0, 0, .max])
  }

  func testReplyValidationSuccessAndFailure() {
    let fixture = ServiceProviderFixture()
    var calls = ServiceReplyCalls(context: fixture)
    for (index, value) in [
      (1, UInt64(0)), (3, UInt64(23)), (3, UInt64(65_537)), (5, UInt64(65)),
    ] {
      var words = validReply
      words[index] = value
      XCTAssertEqual(fixture.invokeReply(&calls, words).code, 1)
    }
    var misalignedHandles = validReply
    misalignedHandles[4] += 1
    XCTAssertEqual(fixture.invokeReply(&calls, misalignedHandles).code, 1)
    XCTAssertTrue(fixture.replyArguments.isEmpty)

    fixture.replyOutcome = .replied
    let result = fixture.invokeReply(&calls, validReply)
    XCTAssertEqual(result.status, 0)
    XCTAssertEqual(fixture.replyArguments, validReply)

    fixture.replyOutcome = .failed(.cancelled)
    XCTAssertEqual(fixture.invokeReply(&calls, validReply).code, 26)
    fixture.replyOutcome = .failed(.tooManyHandles)
    XCTAssertEqual(fixture.invokeReply(&calls, validReply).code, 33)
  }
  /// The waiting form: the count words carry the reply's counts and the
  /// buffers' capacities, and the same buffers serve both halves.
  func testReplyThatWaitsHandsBothHalvesToTheContextAndReturnsTheRequest() {
    let fixture = ServiceProviderFixture()
    var calls = ServiceReplyCalls(context: fixture)
    let words: [UInt64] = [
      44, 9, 0x1000, ServiceReplyWait.byteWord(count: 24, capacity: 128), 0x1800,
      ServiceReplyWait.handleWord(count: 2, capacity: 4),
    ]
    fixture.replyReceiveOutcome = .received(transaction: 10, bytes: 88, handles: 3)
    let result = fixture.invokeReply(&calls, words)
    XCTAssertEqual(result.status, 0)
    XCTAssertEqual(result.first, 10)
    XCTAssertEqual(result.second, 88 << 32 | 3)
    XCTAssertEqual(fixture.replyReceiveArguments, [44, 9, 0x1000, 24, 0x1800, 2, 0x1000, 128, 0x1800, 4])
    XCTAssertTrue(fixture.replyArguments.isEmpty)

    // A request larger than the room the caller gave is never reported.
    fixture.replyReceiveOutcome = .received(transaction: 10, bytes: 129, handles: 0)
    XCTAssertEqual(fixture.invokeReply(&calls, words).code, 90)
  }

  /// A reply that was accepted is a success even when the wait took no
  /// request: the server learns how the wait ended and must not reply again.
  func testReplyThatWaitsTellsAnAcceptedReplyFromARefusedOne() {
    let fixture = ServiceProviderFixture()
    var calls = ServiceReplyCalls(context: fixture)
    let words: [UInt64] = [
      44, 9, 0x1000, ServiceReplyWait.byteWord(count: 24, capacity: 128), 0x1800,
      ServiceReplyWait.handleWord(count: 0, capacity: 4),
    ]
    fixture.replyReceiveOutcome = .replied(.peerClosed)
    var result = fixture.invokeReply(&calls, words)
    XCTAssertEqual(result.status, 0)
    XCTAssertEqual(result.first, 0)
    XCTAssertEqual(result.second & 0xFFFF_FFFF, 27)

    fixture.replyReceiveOutcome = .replied(.bufferTooSmall(requiredBytes: 4096))
    result = fixture.invokeReply(&calls, words)
    XCTAssertEqual(result.status, 0)
    XCTAssertEqual(result.first, 0)
    XCTAssertEqual(result.second & 0xFFFF_FFFF, 7)
    XCTAssertEqual(result.second >> 32, 4096)

    fixture.replyReceiveOutcome = .failed(.notFound)
    result = fixture.invokeReply(&calls, words)
    XCTAssertNotEqual(result.status, 0)
    XCTAssertEqual(result.code, 20)
  }

  func testReplyThatWaitsChecksBothHalvesBeforeReachingTheContext() {
    let fixture = ServiceProviderFixture()
    var calls = ServiceReplyCalls(context: fixture)
    fixture.replyReceiveOutcome = .received(transaction: 10, bytes: 24, handles: 0)
    let shapes: [(bytes: UInt64, handles: UInt64, at: UInt64, handlesAt: UInt64)] = [
      // The reply itself is malformed.
      (ServiceReplyWait.byteWord(count: 23, capacity: 128), ServiceReplyWait.handleWord(count: 0, capacity: 0), 0x1000, 0x1800),
      (ServiceReplyWait.byteWord(count: 24, capacity: 128), ServiceReplyWait.handleWord(count: 65, capacity: 0), 0x1000, 0x1800),
      // The request has more room than a message can use.
      (ServiceReplyWait.byteWord(count: 24, capacity: 65_537), ServiceReplyWait.handleWord(count: 0, capacity: 0), 0x1000, 0x1800),
      (ServiceReplyWait.byteWord(count: 24, capacity: 128), ServiceReplyWait.handleWord(count: 0, capacity: 65), 0x1000, 0x1800),
      // The request's room, not the reply, leaves the user range.
      (ServiceReplyWait.byteWord(count: 24, capacity: 128), ServiceReplyWait.handleWord(count: 0, capacity: 0), 0x1FC0, 0x1800),
      (ServiceReplyWait.byteWord(count: 24, capacity: 128), ServiceReplyWait.handleWord(count: 0, capacity: 4), 0x1000, 0x1FF0),
      // Handle room at an address that cannot hold names.
      (ServiceReplyWait.byteWord(count: 24, capacity: 128), ServiceReplyWait.handleWord(count: 0, capacity: 4), 0x1000, 0x1801),
    ]
    for shape in shapes {
      XCTAssertEqual(
        fixture.invokeReply(&calls, [44, 9, shape.at, shape.bytes, shape.handlesAt, shape.handles]).code, 1)
    }
    XCTAssertTrue(fixture.replyReceiveArguments.isEmpty)
    XCTAssertTrue(fixture.replyArguments.isEmpty)
    // A reply with no room for a request still waits: the wait reports what
    // the request needs.
    fixture.replyReceiveOutcome = .replied(.bufferTooSmall(requiredBytes: 24))
    XCTAssertEqual(
      fixture.invokeReply(
        &calls,
        [44, 9, 0x1000, ServiceReplyWait.byteWord(count: 24, capacity: 0), 0,
         ServiceReplyWait.handleWord(count: 0, capacity: 0)]
      ).status, 0)
    XCTAssertEqual(fixture.replyReceiveArguments, [44, 9, 0x1000, 24, 0, 0, 0x1000, 0, 0, 0])
  }
}
