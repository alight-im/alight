import TarwinABI
import TarwinObject
import TarwinObjectCalls
import TarwinSyscall
import XCTest

@testable import TarwinTaskLifecycle

private final class ThreadCreationBoundaryContext {
  var controlBlock = [UInt8](repeating: 0, count: 64)
  var copySucceeds = true
  var reads = 0
  var launches: [ThreadLaunch] = []
  var starts: [UInt64] = []

  init(selfAddress: UInt64) {
    for index in 0..<8 {
      controlBlock[index] = UInt8(truncatingIfNeeded: selfAddress >> UInt64(index * 8))
    }
  }
}

extension ThreadCreationBoundaryContext: ThreadCreationContext {
  var userRange: Range<UInt64> { 0..<0x100000 }

  func readThreadControlBlock(
    at address: UInt64, into destination: UnsafeMutableRawBufferPointer
  ) -> Bool {
    reads += 1
    guard copySucceeds, destination.count == 64 else { return false }
    for index in 0..<64 { unsafe destination[index] = controlBlock[index] }
    return true
  }

  func createThread(_ launch: ThreadLaunch) -> ThreadCreateOutcome {
    launches.append(launch)
    return .created(91)
  }

  func startThread(named: UInt64) -> TarwinObjectCalls.ThreadStartOutcome {
    starts.append(named)
    return .started
  }
}

private enum CreationBoundaryGeometry {
  static let entry: UInt64 = 0x5000
  static let argument: UInt64 = 0x1234
  static let stackBase: UInt64 = 0x20000
  static let stackSize: UInt64 = 0x10000
  static let controlBlock: UInt64 = 0x40000
}

private func makeCreationCalls(
  _ base: ThreadCreationBoundaryContext
) -> ThreadCreationCalls<LifecycleThreadCreationContext<ThreadCreationBoundaryContext>> {
  ThreadCreationCalls(context: LifecycleThreadCreationContext(base: base))
}

private func invokeCreate(
  _ calls: inout ThreadCreationCalls<LifecycleThreadCreationContext<ThreadCreationBoundaryContext>>
) -> CallResult {
  let input = [
    CreationBoundaryGeometry.entry,
    CreationBoundaryGeometry.argument,
    CreationBoundaryGeometry.stackBase,
    CreationBoundaryGeometry.stackSize,
    CreationBoundaryGeometry.controlBlock,
  ]
  return input.withUnsafeBufferPointer { buffer in
    calls.invoke(number: TarwinCall.threadCreate, words: buffer)
  }
}

final class LifecycleThreadCreationContextTests: XCTestCase {
  func testValidInitialControlBlockReachesAtomicCreationVerbatim() {
    let base = ThreadCreationBoundaryContext(selfAddress: CreationBoundaryGeometry.controlBlock)
    for offset in 8..<48 { base.controlBlock[offset] = UInt8(offset + 17) }
    var calls = makeCreationCalls(base)

    let result = invokeCreate(&calls)

    XCTAssertEqual(result.status, 0)
    XCTAssertEqual(result.first, 91)
    XCTAssertEqual(base.reads, 1)
    XCTAssertEqual(base.launches.count, 1)
    XCTAssertEqual(base.launches[0].entry, CreationBoundaryGeometry.entry)
    XCTAssertEqual(base.launches[0].argument, CreationBoundaryGeometry.argument)
    XCTAssertEqual(base.launches[0].threadControlBlock, CreationBoundaryGeometry.controlBlock)
  }

  func testMismatchedSelfPointerIsRefusedBeforeCreation() {
    let base = ThreadCreationBoundaryContext(selfAddress: CreationBoundaryGeometry.controlBlock + 64)
    var calls = makeCreationCalls(base)

    let result = invokeCreate(&calls)

    XCTAssertEqual(result.code, 1)
    XCTAssertEqual(base.reads, 1)
    XCTAssertTrue(base.launches.isEmpty)
  }

  func testNonzeroKernelReservedControlBlockWordsAreRefusedBeforeCreation() {
    let base = ThreadCreationBoundaryContext(selfAddress: CreationBoundaryGeometry.controlBlock)
    base.controlBlock[56] = 1
    var calls = makeCreationCalls(base)

    let result = invokeCreate(&calls)

    XCTAssertEqual(result.code, 1)
    XCTAssertEqual(base.reads, 1)
    XCTAssertTrue(base.launches.isEmpty)
  }

  func testBaseCopyFailureBehaviorIsPreserved() {
    let base = ThreadCreationBoundaryContext(selfAddress: CreationBoundaryGeometry.controlBlock)
    base.copySucceeds = false
    var calls = makeCreationCalls(base)

    let result = invokeCreate(&calls)

    XCTAssertEqual(result.code, 1)
    XCTAssertEqual(base.reads, 1)
    XCTAssertTrue(base.launches.isEmpty)
  }

  func testStartThreadStillReachesTheBaseContextVerbatim() {
    let base = ThreadCreationBoundaryContext(selfAddress: CreationBoundaryGeometry.controlBlock)
    var calls = makeCreationCalls(base)
    let input: [UInt64] = [77]

    let result = input.withUnsafeBufferPointer { buffer in
      calls.invoke(number: TarwinCall.threadStart, words: buffer)
    }

    XCTAssertEqual(result.status, 0)
    XCTAssertEqual(base.starts, [77])
  }
}
