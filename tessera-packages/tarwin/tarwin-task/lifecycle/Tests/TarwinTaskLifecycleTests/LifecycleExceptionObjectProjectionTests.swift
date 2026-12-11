import TarwinCallKernel
import TarwinObject
import TarwinObjectCalls
import TarwinSync
import TarwinSyncCalls
import TarwinSyscall
import TarwinTaskCore
import XCTest

import TarwinTaskLifecycle

private struct ProjectionCopy: UserCopyPrimitive {
  func loadUserByte(from address: UInt64) -> UInt8? { nil }
  func storeUserByte(_ value: UInt8, to address: UInt64) -> Bool { false }
}

private struct ProjectionWaitWord: PinnedWaitWord {
  var physical: WaitAddress { WaitAddress(frame: 0, offset: 0) }
  func load() -> UInt64? { nil }
}

private final class ProjectionMachineState {
  var offerCount = 0
  var offeredExchange: UInt64 = 0
  var offeredLane: ExceptionDestination?
  var offeredThread: UInt64 = 0
  var offeredProcess: UInt64 = 0
  var offeredFaultingAddress: UInt64 = 0
  var offeredFirstRegister: UInt64 = 0
  var offeredBacktraceCount = -1
  var offerResult = true
  var reporterCount = 0
  var reporterResult = true
  var recordedCount = 0
}

/// Minimal machine whose exception edges record the exact projected object
/// evidence. None of the scheduler or object-owner edges is reachable in these
/// projection tests.
private struct ProjectionExceptionMachine: ExceptionMachine {
  let state: ProjectionMachineState

  var copy: ProjectionCopy { ProjectionCopy() }
  var userRange: Range<UInt64> { 0x1000..<0x1_0000_0000 }
  var cpuSlot: Int { 0 }
  var threadSlot: Int { 0 }

  func withWaitWord<R>(_ address: UInt64, width: UInt32, _ body: (ProjectionWaitWord) -> R) -> R? {
    nil
  }
  func critical<R>(_ body: () -> R) -> R { body() }
  func monotonic() -> UInt64 { 0 }
  func liveOwner32(encodedWord: UInt32) -> UInt64 { 0 }
  func schedule(_ event: AddressChange, deadline: UInt64) {}
  func park(_ ticket: SleepTicket) -> WaitEnd { .cancelled }
  func destroy(_ header: UnsafePointer<ObjectHeader>) {}
  func objectInfo(
    _ object: UnsafePointer<ObjectHeader>, version: UInt32, address: UInt64,
    bytesAvailable: UInt64
  ) -> ObjectInfoOutcome { .unsupported }
  func lastHandleClosed(koid: UInt64, kind: UInt32) {}
  func invalidated(process: UInt64, name: UInt64) {}
  func signalsChanged(_ object: UnsafePointer<ObjectHeader>) {}
  func kick(process: UnsafeMutablePointer<ProcessCallState>) {}
  func stop(thread: UInt64, of process: UnsafeMutablePointer<ProcessCallState>) {}
  func exitCurrentThread(code: Int64) {}
  func terminated(process: UnsafeMutablePointer<ProcessCallState>) {}
  func prepareThread(
    _ thread: UnsafePointer<ObjectHeader>, launch: ThreadLaunch,
    of process: UnsafeMutablePointer<ProcessCallState>
  ) -> ThreadPreparation { .invalidArgument }
  func discardThread(_ thread: UInt64, of process: UnsafeMutablePointer<ProcessCallState>) {}
  func started(thread: UInt64, of process: UnsafeMutablePointer<ProcessCallState>) {}
  func apply(
    _ policy: ThreadPolicy, toThread thread: UInt64,
    of process: UnsafeMutablePointer<ProcessCallState>
  ) -> ThreadApplyResult { .unsupported }

  func offerException(
    _ message: borrowing TarwinObject.ExceptionMessage,
    exchange: UInt64,
    lane: ExceptionDestination,
    to handler: UnsafePointer<ObjectHeader>
  ) -> Bool {
    state.offerCount += 1
    state.offeredExchange = exchange
    state.offeredLane = lane
    state.offeredThread = message.threadKoid
    state.offeredProcess = message.processKoid
    state.offeredFaultingAddress = message.faultingAddress
    state.offeredFirstRegister = (unsafe message.registers)[0]
    state.offeredBacktraceCount = (unsafe message.backtrace).count
    return state.offerResult
  }

  func recordCrash(_ message: borrowing TarwinObject.ExceptionMessage) {
    state.recordedCount += 1
  }

  func recordCrash(
    _ message: borrowing TarwinObject.ExceptionMessage,
    of process: UnsafeMutablePointer<ProcessCallState>
  ) {
    state.recordedCount += 1
  }

  func sendCrashReport(
    _ message: borrowing TarwinObject.ExceptionMessage,
    to reporter: UnsafePointer<ObjectHeader>
  ) -> Bool {
    state.reporterCount += 1
    return state.reporterResult
  }
}

private func withProjectionMessage<Result>(
  kind: SynchronousFaultKind = .breakpoint,
  faultingAddress: UInt64 = 0x2000,
  _ body: (TarwinTaskCore.ExceptionMessage) throws -> Result
) rethrows -> Result {
  let registers: [UInt64] = [0x1111, 0x2222, 0x3333]
  let backtrace: [UInt64] = [0x4000, 0x5000]
  return try registers.withUnsafeBufferPointer { registerBuffer in
    try backtrace.withUnsafeBufferPointer { backtraceBuffer in
      let message = TarwinTaskCore.ExceptionMessage(
        kind: kind,
        faultingAddress: faultingAddress,
        registers: registerBuffer,
        backtrace: backtraceBuffer)
      return try body(message!)
    }
  }
}

private func withChannelHeader<Result>(
  _ body: (UnsafePointer<ObjectHeader>) throws -> Result
) rethrows -> Result {
  let ids = KoidSource()
  let storage = UnsafeMutablePointer<ObjectHeader>.allocate(capacity: 1)
  storage.initialize(
    to: ObjectHeader(
      source: ids, ownerJob: 1, kind: TarwinKind.channel,
      maximumRights: TarwinRights.defaultCreated)!)
  defer {
    storage.deinitialize(count: 1)
    storage.deallocate()
  }
  return try body(UnsafePointer(storage))
}

final class LifecycleExceptionObjectProjectionTests: XCTestCase {
  func testCauseProjectionIsTotalAndPreservesRuntimeMeaning() {
    let cases: [(SynchronousFaultKind, ExceptionCause)] = [
      (.unmappedPage, .pageNotMapped),
      (.permission, .permission),
      (.alignment, .alignment),
      (.undefinedInstruction, .undefinedInstruction),
      (.breakpoint, .breakpoint),
      (.tirTrap(code: 77), .tirTrap(code: 77)),
      (.pointerAuthentication, .pointerAuthentication),
      (.controlFlow, .controlFlow),
      (.forwardEdgeIntegrity, .forwardEdgeIntegrity),
      (.returnAddressIntegrity, .returnAddressIntegrity),
      (.stackProtector, .stackProtector),
      (.stackOverflowGuard, .stackOverflowGuard),
      (.tagCheck, .tagCheck),
      (.shadowStack, .shadowStack),
    ]
    for (task, object) in cases {
      XCTAssertEqual(LifecycleExceptionObjectProjection.cause(task), object)
      XCTAssertEqual(object.tirRuntimeCode.map(UInt32.init), task.runtimeCode)
    }
  }

  func testObjectMessagePreservesIdentityFaultAndBorrowedVectors() {
    withProjectionMessage { message in
      let projected = LifecycleExceptionObjectProjection.message(
        message, threadKoid: 41, processKoid: 42)
      XCTAssertNotNil(projected)
      XCTAssertEqual(projected?.cause, .breakpoint)
      XCTAssertEqual(projected?.threadKoid, 41)
      XCTAssertEqual(projected?.processKoid, 42)
      XCTAssertEqual(projected?.faultingAddress, 0x2000)
      XCTAssertEqual((unsafe projected!.registers).count, 3)
      XCTAssertEqual((unsafe projected!.registers)[0], 0x1111)
      XCTAssertEqual((unsafe projected!.backtrace).count, 2)
      XCTAssertEqual((unsafe projected!.backtrace)[1], 0x5000)
    }
  }

  func testLaneProjectionValidatesExactSubjects() {
    XCTAssertEqual(
      LifecycleExceptionObjectProjection.lane(
        .thread(threadKoid: 41), threadKoid: 41, processKoid: 42),
      .thread(threadKoid: 41))
    XCTAssertNil(
      LifecycleExceptionObjectProjection.lane(
        .thread(threadKoid: 40), threadKoid: 41, processKoid: 42))
    XCTAssertEqual(
      LifecycleExceptionObjectProjection.lane(
        .process(processKoid: 42), threadKoid: 41, processKoid: 42),
      .process(processKoid: 42))
    XCTAssertNil(
      LifecycleExceptionObjectProjection.lane(
        .process(processKoid: 43), threadKoid: 41, processKoid: 42))
    XCTAssertEqual(
      LifecycleExceptionObjectProjection.lane(
        .job(jobKoid: 9), threadKoid: 41, processKoid: 42),
      .job(jobKoid: 9))
    XCTAssertNil(
      LifecycleExceptionObjectProjection.lane(
        .job(jobKoid: 0), threadKoid: 41, processKoid: 42))
    XCTAssertEqual(
      LifecycleExceptionObjectProjection.lane(
        .systemCrashHandler, threadKoid: 41, processKoid: 42),
      .systemCrashHandler)
  }

  func testProjectionRefusesMalformedIdentityLaneAndRegisterEvidence() {
    withProjectionMessage { message in
      XCTAssertEqual(
        LifecycleExceptionObjectProjection.refusal(
          in: message, threadKoid: 0, processKoid: 42),
        .zeroThreadKoid)
      XCTAssertEqual(
        LifecycleExceptionObjectProjection.refusal(
          in: message, threadKoid: 41, processKoid: 0),
        .zeroProcessKoid)
      XCTAssertEqual(
        LifecycleExceptionObjectProjection.refusal(
          in: message, threadKoid: 41, processKoid: 42,
          lane: .thread(threadKoid: 40)),
        .invalidLane)
      XCTAssertNil(
        LifecycleExceptionObjectProjection.refusal(
          in: message, threadKoid: 41, processKoid: 42,
          lane: .job(jobKoid: 9)))
    }

    let backtrace: [UInt64] = [0x4000]
    backtrace.withUnsafeBufferPointer { backtraceBuffer in
      let emptyRegisters = UnsafeBufferPointer<UInt64>(start: nil, count: 0)
      XCTAssertNil(
        TarwinTaskCore.ExceptionMessage(
          kind: .breakpoint,
          faultingAddress: 0,
          registers: emptyRegisters,
          backtrace: backtraceBuffer))
    }
  }

  func testOfferProjectsExactlyOnceAndPreservesTransportRefusal() {
    withProjectionMessage { message in
      withChannelHeader { handler in
        let state = ProjectionMachineState()
        let machine = ProjectionExceptionMachine(state: state)
        let offered = LifecycleExceptionObjectProjection.offer(
          machine: machine,
          message: message,
          exchange: 77,
          lane: .process(processKoid: 42),
          threadKoid: 41,
          processKoid: 42,
          to: handler)
        XCTAssertEqual(offered, .offered)
        XCTAssertEqual(state.offerCount, 1)
        XCTAssertEqual(state.offeredExchange, 77)
        XCTAssertEqual(state.offeredLane, .process(processKoid: 42))
        XCTAssertEqual(state.offeredThread, 41)
        XCTAssertEqual(state.offeredProcess, 42)
        XCTAssertEqual(state.offeredFaultingAddress, 0x2000)
        XCTAssertEqual(state.offeredFirstRegister, 0x1111)
        XCTAssertEqual(state.offeredBacktraceCount, 2)

        state.offerResult = false
        let refusedTransport = LifecycleExceptionObjectProjection.offer(
          machine: machine,
          message: message,
          exchange: 78,
          lane: .process(processKoid: 42),
          threadKoid: 41,
          processKoid: 42,
          to: handler)
        XCTAssertEqual(refusedTransport, .transportRefused)
        XCTAssertEqual(state.offerCount, 2)
      }
    }
  }

  func testOfferRefusesInvalidEvidenceBeforeEnteringMachine() {
    withProjectionMessage { message in
      withChannelHeader { handler in
        let state = ProjectionMachineState()
        let machine = ProjectionExceptionMachine(state: state)
        XCTAssertEqual(
          LifecycleExceptionObjectProjection.offer(
            machine: machine,
            message: message,
            exchange: 77,
            lane: .thread(threadKoid: 99),
            threadKoid: 41,
            processKoid: 42,
            to: handler),
          .refused(.invalidLane))
        XCTAssertEqual(state.offerCount, 0)

        XCTAssertEqual(
          LifecycleExceptionObjectProjection.offer(
            machine: machine,
            message: message,
            exchange: 0,
            lane: .thread(threadKoid: 41),
            threadKoid: 41,
            processKoid: 42,
            to: handler),
          .transportRefused)
        XCTAssertEqual(state.offerCount, 0)
      }
    }
  }

  func testCrashReportProjectionPreservesTransportOutcome() {
    withProjectionMessage { message in
      withChannelHeader { reporter in
        let state = ProjectionMachineState()
        let machine = ProjectionExceptionMachine(state: state)
        XCTAssertEqual(
          LifecycleExceptionObjectProjection.sendCrashReport(
            machine: machine,
            message: message,
            threadKoid: 41,
            processKoid: 42,
            to: reporter),
          .written)
        XCTAssertEqual(state.reporterCount, 1)

        state.reporterResult = false
        XCTAssertEqual(
          LifecycleExceptionObjectProjection.sendCrashReport(
            machine: machine,
            message: message,
            threadKoid: 41,
            processKoid: 42,
            to: reporter),
          .transportRefused)
        XCTAssertEqual(state.reporterCount, 2)

        XCTAssertEqual(
          LifecycleExceptionObjectProjection.sendCrashReport(
            machine: machine,
            message: message,
            threadKoid: 0,
            processKoid: 42,
            to: reporter),
          .refused(.zeroThreadKoid))
        XCTAssertEqual(state.reporterCount, 2)
      }
    }
  }
  func testOfferWireProjectionUsesTheProductionCanonicalBytes() {
    withProjectionMessage(kind: .tirTrap(code: 77)) { message in
      var objectBytes = [UInt8](repeating: 0xA5, count: 160)
      var taskBytes = [UInt8](repeating: 0x5A, count: 160)
      let objectOutcome = objectBytes.withUnsafeMutableBytes { output in
        LifecycleExceptionObjectProjection.writeOffer(
          message,
          exchange: 77,
          lane: .process(processKoid: 42),
          threadKoid: 41,
          processKoid: 42,
          into: output)
      }
      let taskOutcome = taskBytes.withUnsafeMutableBytes { output in
        ExceptionOfferWire.write(
          exchange: 77,
          kind: message.kind,
          lane: .process(processKoid: 42),
          threadKoid: 41,
          processKoid: 42,
          faultingAddress: message.faultingAddress,
          registers: unsafe message.registers,
          backtrace: unsafe message.backtrace,
          into: output)
      }
      XCTAssertEqual(objectOutcome, .written(128))
      XCTAssertEqual(taskOutcome, .written(128))
      XCTAssertEqual(Array(objectBytes[..<128]), Array(taskBytes[..<128]))

      let decoded = objectBytes[..<128].withUnsafeBytes { bytes in
        decodeExceptionMessage(bytes: UnsafeRawBufferPointer(bytes))
      }
      XCTAssertNotNil(decoded)
      XCTAssertEqual(decoded?.cause, .tirTrap(code: 77))
      XCTAssertEqual(decoded?.exchange, 77)
      XCTAssertEqual(decoded?.lane, .process(processKoid: 42))
      XCTAssertEqual(decoded?.threadKoid, 41)
      XCTAssertEqual(decoded?.processKoid, 42)
      XCTAssertEqual(decoded?.faultingAddress, 0x2000)
      XCTAssertEqual(decoded?.registers.count, 3)
      XCTAssertEqual(decoded?.registers.word(at: 1), 0x2222)
      XCTAssertEqual(decoded?.backtrace.count, 2)
      XCTAssertEqual(decoded?.backtrace.word(at: 1), 0x5000)
    }
  }

  func testOfferWireProjectionRefusesTransportShapeBeforeWriting() {
    withProjectionMessage { message in
      var small = [UInt8](repeating: 0xA5, count: 127)
      let tooSmall = small.withUnsafeMutableBytes { output in
        LifecycleExceptionObjectProjection.writeOffer(
          message,
          exchange: 77,
          lane: .thread(threadKoid: 41),
          threadKoid: 41,
          processKoid: 42,
          into: output)
      }
      XCTAssertEqual(tooSmall, .outputTooSmall(required: 128, actual: 127))
      XCTAssertTrue(small.allSatisfy { $0 == 0xA5 })

      var zeroExchangeBytes = [UInt8](repeating: 0xA5, count: 160)
      let zeroExchange = zeroExchangeBytes.withUnsafeMutableBytes { output in
        LifecycleExceptionObjectProjection.writeOffer(
          message,
          exchange: 0,
          lane: .thread(threadKoid: 41),
          threadKoid: 41,
          processKoid: 42,
          into: output)
      }
      XCTAssertEqual(zeroExchange, .zeroExchange)
      XCTAssertTrue(zeroExchangeBytes.allSatisfy { $0 == 0xA5 })

      var badLaneBytes = [UInt8](repeating: 0xA5, count: 160)
      let badLane = badLaneBytes.withUnsafeMutableBytes { output in
        LifecycleExceptionObjectProjection.writeOffer(
          message,
          exchange: 77,
          lane: .thread(threadKoid: 99),
          threadKoid: 41,
          processKoid: 42,
          into: output)
      }
      XCTAssertEqual(badLane, .refused(.invalidLane))
      XCTAssertTrue(badLaneBytes.allSatisfy { $0 == 0xA5 })
    }
  }

}
