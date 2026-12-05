import TarwinABI
import TarwinSyscall
import TarwinSyscallEdge
import TarwinSyscallExact
import XCTest

private final class RestartTestPrimitive: UserCopyPrimitive {
  var bytes: [UInt64: UInt8] = [:]
  var blockedReads: Set<UInt64> = []
  var blockedWrites: Set<UInt64> = []
  var byteReadAttempts = 0
  var byteWriteAttempts = 0
  var bulkWritePasses = 0

  func loadUserByte(from address: UInt64) -> UInt8? {
    byteReadAttempts += 1
    guard !blockedReads.contains(address) else { return nil }
    return bytes[address] ?? 0
  }

  func storeUserByte(_ value: UInt8, to address: UInt64) -> Bool {
    byteWriteAttempts += 1
    guard !blockedWrites.contains(address) else { return false }
    bytes[address] = value
    return true
  }

  // Invariant: The test copies only inside the buffer's own indices.
  func loadUserBytes(
    from address: UInt64, into destination: UnsafeMutableRawBufferPointer
  ) -> Bool {
    for index in destination.indices {
      let at = address + UInt64(index)
      guard !blockedReads.contains(at) else { return false }
      destination[index] = bytes[at] ?? 0
    }
    return true
  }

  // Invariant: The test copies only inside the buffer's own indices. A
  // deliberately partial write models the architecture routine's fault edge.
  func storeUserBytes(_ source: UnsafeRawBufferPointer, to address: UInt64) -> Bool {
    bulkWritePasses += 1
    for index in source.indices {
      let at = address + UInt64(index)
      guard !blockedWrites.contains(at) else { return false }
      bytes[at] = source[index]
    }
    return true
  }
}

private struct RestartTestResolver: UserCopyFaultResolver {
  var body: (UInt64, UserCopyAccess) -> Bool
  func resolveUserCopyFault(at address: UInt64, access: UserCopyAccess) -> Bool {
    body(address, access)
  }
}

final class RestartTests: XCTestCase {
  func testShapeSeparatesAsyncSubmissionBlockingTerminalAndUnassigned() {
    XCTAssertEqual(syscallExecutionShape(of: 0), .unassigned)
    XCTAssertEqual(syscallExecutionShape(of: TarwinCall.fileRead), .asynchronousSubmission)
    XCTAssertEqual(syscallExecutionShape(of: TarwinCall.channelCall), .asynchronousSubmission)
    XCTAssertEqual(syscallExecutionShape(of: TarwinCall.syncWait32), .blocking)
    XCTAssertEqual(syscallExecutionShape(of: TarwinCall.portWait), .blocking)
    XCTAssertEqual(syscallExecutionShape(of: TarwinCall.objectWait), .blocking)
    XCTAssertEqual(syscallExecutionShape(of: TarwinCall.processExit), .terminalCaller)
    XCTAssertEqual(syscallExecutionShape(of: TarwinCall.threadExit), .terminalCaller)
    XCTAssertEqual(syscallExecutionShape(of: TarwinCall.handleClose), .synchronousNonblocking)
  }

  func testChannelCallShapeIsSelectedByThePortWord() {
    // IP-056: a handle name is never zero, so the zero port word cannot be a
    // completion port; it selects the blocking form, anything else the
    // asynchronous submission.
    XCTAssertEqual(syscallChannelCallShape(port: 0), .blocking)
    XCTAssertEqual(syscallChannelCallShape(port: 1), .asynchronousSubmission)
    XCTAssertEqual(syscallChannelCallShape(port: UInt64.max), .asynchronousSubmission)
  }

  func testFreezeDoesNotCancelAndTerminationHasNoUserResult() {
    XCTAssertEqual(
      syscallRestartDisposition(shape: .blocking, event: .freeze), .remainParked)
    XCTAssertEqual(
      syscallRestartDisposition(shape: .blocking, event: .terminateThread), .terminateNoResult)
    XCTAssertEqual(
      syscallRestartDisposition(shape: .blocking, event: .terminateProcess), .terminateNoResult)
    XCTAssertEqual(
      syscallRestartDisposition(shape: .blocking, event: .explicitCancel), .notApplicable)
    XCTAssertEqual(
      syscallRestartDisposition(shape: .blocking, event: .deadline), .finishTimeout)
    XCTAssertEqual(
      syscallRestartDisposition(shape: .blocking, event: .spuriousSchedulerWake),
      .revalidateCondition)
    XCTAssertEqual(
      syscallRestartDisposition(shape: .asynchronousSubmission, event: .deadline), .notApplicable)
  }

  func testParkTokenIsExactlyOnceAndMapsWireErrorsExactly() {
    let token = SyscallParkToken()
    XCTAssertTrue(token.isPending())
    XCTAssertFalse(token.claim(.pending))
    XCTAssertTrue(token.claim(.timeout))
    XCTAssertFalse(token.claim(.completed))
    XCTAssertFalse(token.claim(.cancelled))
    XCTAssertEqual(token.end(), .timeout)

    guard case .error(let timeout) = syscallParkResolution(.timeout) else {
      return XCTFail("timeout did not produce an error")
    }
    XCTAssertEqual(timeout.code, SyscallErrorCode.timeout.rawValue)
    XCTAssertEqual(timeout.subsystem, SyscallSubsystem.kernel.rawValue)
    XCTAssertEqual(timeout.detail, 0)
    XCTAssertNil(kernelErrorExactnessIssue(of: timeout))

    guard case .error(let cancelled) = syscallParkResolution(.cancelled) else {
      return XCTFail("cancel did not produce an error")
    }
    XCTAssertEqual(cancelled.code, SyscallErrorCode.cancelled.rawValue)
    if case .terminateNoResult = syscallParkResolution(.terminated) {} else {
      XCTFail("termination produced a user result")
    }
    let operation = CallResult(first: 41, second: 42)
    guard case .operationResult(let completed) = syscallParkResolution(
      .completed, operationResult: operation)
    else { return XCTFail("completion lost the operation result") }
    XCTAssertEqual(completed.first, 41)
    XCTAssertEqual(completed.second, 42)
  }

  func testRestartingWordReadResolvesTheExactFaultingByteAndRetries() {
    let primitive = RestartTestPrimitive()
    let base: UInt64 = 0x2000
    for offset in 0..<8 { primitive.bytes[base + UInt64(offset)] = UInt8(offset + 1) }
    primitive.blockedReads.insert(base + 1)
    var resolved: [(UInt64, UserCopyAccess)] = []
    let resolver = RestartTestResolver { address, access in
      resolved.append((address, access))
      primitive.blockedReads.remove(address)
      return true
    }
    let copy = RestartingUserCopy(
      primitive: primitive, resolver: resolver, userRange: base..<(base + 0x1000))
    let word = copy.loadUserWord(from: base)
    XCTAssertEqual(word, 0x0807_0605_0403_0201)
    XCTAssertEqual(resolved.count, 1)
    XCTAssertEqual(resolved.first?.0, base + 1)
    XCTAssertEqual(resolved.first?.1, .read)
  }

  func testRestartingBulkWriteRepublishesFromTheSameSourceAfterAFault() {
    let primitive = RestartTestPrimitive()
    let base: UInt64 = 0x3000
    primitive.blockedWrites.insert(base + 3)
    var resolved: [UInt64] = []
    let resolver = RestartTestResolver { address, access in
      XCTAssertEqual(access, .write)
      resolved.append(address)
      primitive.blockedWrites.remove(address)
      return true
    }
    let copy = RestartingUserCopy(
      primitive: primitive, resolver: resolver, userRange: base..<(base + 0x1000))
    let sourceBytes: [UInt8] = [9, 8, 7, 6, 5, 4, 3, 2]
    let written = sourceBytes.withUnsafeBytes { source in
      copy.storeUserBytes(source, to: base)
    }
    XCTAssertTrue(written)
    XCTAssertEqual(resolved, [base + 3])
    for offset in sourceBytes.indices {
      XCTAssertEqual(primitive.bytes[base + UInt64(offset)], sourceBytes[offset])
    }
  }

  func testUnresolvedFaultRemainsFailureRatherThanSuccess() {
    let primitive = RestartTestPrimitive()
    let base: UInt64 = 0x4000
    primitive.blockedReads.insert(base)
    let resolver = RestartTestResolver { _, _ in false }
    let copy = RestartingUserCopy(
      primitive: primitive, resolver: resolver, userRange: base..<(base + 0x1000))
    XCTAssertNil(copy.loadUserByte(from: base))
    XCTAssertNil(copy.loadUserByte(from: base - 1))
  }
}
