import TarwinABI
import TarwinObject
import TarwinObjectCalls
import TarwinSyscall
import XCTest

@testable import TarwinTaskLifecycle

private final class CanonicalThreadCreationContext {
  var controlBlock = [UInt8](repeating: 0, count: 64)
  var copySucceeds = true
  var reads: [UInt64] = []
  var launches: [ThreadLaunch] = []
  var starts: [UInt64] = []
  var createOutcome: ThreadCreateOutcome = .created(91)
  var startOutcome: TarwinObjectCalls.ThreadStartOutcome = .started

  init(selfAddress: UInt64) {
    for index in 0..<8 {
      controlBlock[index] = UInt8(truncatingIfNeeded: selfAddress >> UInt64(index * 8))
    }
  }
}

extension CanonicalThreadCreationContext: ThreadCreationContext {
  var userRange: Range<UInt64> { 0..<0x100000 }

  func readThreadControlBlock(
    at address: UInt64, into destination: UnsafeMutableRawBufferPointer
  ) -> Bool {
    reads.append(address)
    guard copySucceeds, destination.count == 64 else { return false }
    for index in 0..<64 { unsafe destination[index] = controlBlock[index] }
    return true
  }

  func createThread(_ launch: ThreadLaunch) -> ThreadCreateOutcome {
    launches.append(launch)
    return createOutcome
  }

  func startThread(named: UInt64) -> TarwinObjectCalls.ThreadStartOutcome {
    starts.append(named)
    return startOutcome
  }
}

private enum CanonicalCreationGeometry {
  static let entry: UInt64 = 0x5000
  static let argument: UInt64 = 0x1234
  static let stackBase: UInt64 = 0x20000
  static let stackSize: UInt64 = 0x10000
  static let controlBlock: UInt64 = 0x40000
}

private func creationInput(
  entry: UInt64 = CanonicalCreationGeometry.entry,
  argument: UInt64 = CanonicalCreationGeometry.argument,
  stackBase: UInt64 = CanonicalCreationGeometry.stackBase,
  stackSize: UInt64 = CanonicalCreationGeometry.stackSize,
  controlBlock: UInt64 = CanonicalCreationGeometry.controlBlock
) -> [UInt64] {
  [entry, argument, stackBase, stackSize, controlBlock]
}

private func invokeCreate(
  _ calls: inout LifecycleThreadCreationCalls<CanonicalThreadCreationContext>,
  input: [UInt64] = creationInput()
) -> CallResult {
  input.withUnsafeBufferPointer { buffer in
    calls.invoke(number: TarwinCall.threadCreate, words: buffer)
  }
}

final class LifecycleThreadCreationCallsTests: XCTestCase {
  func testValidScalarGeometryAndControlBlockReachAtomicCreationOnce() {
    let base = CanonicalThreadCreationContext(selfAddress: CanonicalCreationGeometry.controlBlock)
    for offset in 8..<48 { base.controlBlock[offset] = UInt8(offset + 3) }
    var calls = LifecycleThreadCreationCalls(context: base)

    let result = invokeCreate(&calls)

    XCTAssertEqual(result.status, 0)
    XCTAssertEqual(result.first, 91)
    XCTAssertEqual(base.reads, [CanonicalCreationGeometry.controlBlock])
    XCTAssertEqual(base.launches.count, 1)
    let launch = base.launches[0]
    XCTAssertEqual(launch.entry, CanonicalCreationGeometry.entry)
    XCTAssertEqual(launch.argument, CanonicalCreationGeometry.argument)
    XCTAssertEqual(launch.stackBase, CanonicalCreationGeometry.stackBase)
    XCTAssertEqual(launch.stackSize, CanonicalCreationGeometry.stackSize)
    XCTAssertEqual(launch.threadControlBlock, CanonicalCreationGeometry.controlBlock)
    XCTAssertEqual(launch.shadowBytes, 16 * 1024)
  }

  func testLargeStackShadowPayloadReachesCreationOwnerExactly() {
    let control: UInt64 = 0xe0000
    let input = creationInput(stackSize: 512 * 1024, controlBlock: control)
    let base = CanonicalThreadCreationContext(selfAddress: control)
    var calls = LifecycleThreadCreationCalls(context: base)

    XCTAssertEqual(invokeCreate(&calls, input: input).status, 0)
    XCTAssertEqual(base.launches.count, 1)
    XCTAssertEqual(base.launches[0].shadowBytes, 64 * 1024)
  }

  func testMalformedScalarGeometryIsRefusedBeforeUserCopyOrCreation() {
    let malformedInputs: [[UInt64]] = [
      creationInput(entry: 0),
      creationInput(stackBase: 0),
      creationInput(stackSize: 0),
      creationInput(controlBlock: CanonicalCreationGeometry.controlBlock + 1),
      creationInput(controlBlock: CanonicalCreationGeometry.stackBase),
      creationInput(controlBlock: CanonicalCreationGeometry.stackBase - 64),
    ]
    for input in malformedInputs {
      let base = CanonicalThreadCreationContext(selfAddress: CanonicalCreationGeometry.controlBlock)
      var calls = LifecycleThreadCreationCalls(context: base)

      let result = invokeCreate(&calls, input: input)

      XCTAssertEqual(result.code, 1, "malformed input \(input) was not refused")
      XCTAssertTrue(base.reads.isEmpty, "malformed input \(input) copied user memory")
      XCTAssertTrue(base.launches.isEmpty, "malformed input \(input) consumed creation authority")
    }
  }

  func testByteGranularExistingMappingGeometryReachesMemoryOwner() {
    // Thread.create names an existing user mapping. Its scalar boundary does
    // not impose allocation-page granularity: access and mapping shape are
    // memory-owner proofs, so byte-granular base and size reach that owner.
    let input = creationInput(
      stackBase: CanonicalCreationGeometry.stackBase + 1,
      stackSize: CanonicalCreationGeometry.stackSize + 1)
    let base = CanonicalThreadCreationContext(selfAddress: CanonicalCreationGeometry.controlBlock)
    var calls = LifecycleThreadCreationCalls(context: base)

    XCTAssertEqual(invokeCreate(&calls, input: input).status, 0)
    XCTAssertEqual(base.launches.count, 1)
    XCTAssertEqual(base.launches[0].stackBase, CanonicalCreationGeometry.stackBase + 1)
    XCTAssertEqual(base.launches[0].stackSize, CanonicalCreationGeometry.stackSize + 1)
  }

  func testMalformedCopiedControlBlockIsRefusedBeforeCreation() {
    let base = CanonicalThreadCreationContext(selfAddress: CanonicalCreationGeometry.controlBlock + 64)
    var calls = LifecycleThreadCreationCalls(context: base)

    let result = invokeCreate(&calls)

    XCTAssertEqual(result.code, 1)
    XCTAssertEqual(base.reads, [CanonicalCreationGeometry.controlBlock])
    XCTAssertTrue(base.launches.isEmpty)
  }

  func testCopyFailureIsRefusedBeforeCreation() {
    let base = CanonicalThreadCreationContext(selfAddress: CanonicalCreationGeometry.controlBlock)
    base.copySucceeds = false
    var calls = LifecycleThreadCreationCalls(context: base)

    let result = invokeCreate(&calls)

    XCTAssertEqual(result.code, 1)
    XCTAssertEqual(base.reads, [CanonicalCreationGeometry.controlBlock])
    XCTAssertTrue(base.launches.isEmpty)
  }

  func testCreateOutcomeMappingIsPreserved() {
    let outcomes: [(ThreadCreateOutcome, UInt32, UInt64)] = [
      (.created(77), 0, 77),
      (.invalidArgument, 1, 0),
      (.outOfMemory, 30, 0),
      (.quotaExceeded, 32, 0),
      (.badState, 23, 0),
    ]
    for (outcome, code, first) in outcomes {
      let base = CanonicalThreadCreationContext(selfAddress: CanonicalCreationGeometry.controlBlock)
      base.createOutcome = outcome
      var calls = LifecycleThreadCreationCalls(context: base)

      let result = invokeCreate(&calls)

      XCTAssertEqual(result.code, code)
      XCTAssertEqual(result.first, first)
    }
  }

  func testStartThreadAuthorityAndOutcomeMappingArePreserved() {
    let outcomes: [(TarwinObjectCalls.ThreadStartOutcome, UInt32)] = [
      (.started, 0),
      (.invalidHandle, 2),
      (.wrongType, 3),
      (.accessDenied, 4),
      (.badState, 23),
    ]
    for (outcome, code) in outcomes {
      let base = CanonicalThreadCreationContext(selfAddress: CanonicalCreationGeometry.controlBlock)
      base.startOutcome = outcome
      var calls = LifecycleThreadCreationCalls(context: base)
      let input: [UInt64] = [77]

      let result = input.withUnsafeBufferPointer { buffer in
        calls.invoke(number: TarwinCall.threadStart, words: buffer)
      }

      XCTAssertEqual(result.code, code)
      XCTAssertEqual(base.starts, [77])
    }
  }

  func testThreadStartMalformedScalarWidthIsRefusedBeforeDelegation() {
    for input in [[], [77, 77]] as [[UInt64]] {
      let base = CanonicalThreadCreationContext(selfAddress: CanonicalCreationGeometry.controlBlock)
      var calls = LifecycleThreadCreationCalls(context: base)

      let result = input.withUnsafeBufferPointer { buffer in
        calls.invoke(number: TarwinCall.threadStart, words: buffer)
      }

      XCTAssertEqual(result.code, 1)
      XCTAssertTrue(base.starts.isEmpty)
    }
  }

  func testArgumentCountsAndWrongShapesFailClosed() {
    let base = CanonicalThreadCreationContext(selfAddress: CanonicalCreationGeometry.controlBlock)
    var calls = LifecycleThreadCreationCalls(context: base)
    XCTAssertEqual(calls.argumentCount(for: TarwinCall.threadCreate), 5)
    XCTAssertEqual(calls.argumentCount(for: TarwinCall.threadStart), 1)
    XCTAssertNil(calls.argumentCount(for: 0xffff_ffff))

    let short: [UInt64] = [CanonicalCreationGeometry.entry]
    let shortResult = short.withUnsafeBufferPointer { buffer in
      calls.invoke(number: TarwinCall.threadCreate, words: buffer)
    }
    XCTAssertEqual(shortResult.code, 1)
    let unknown = short.withUnsafeBufferPointer { buffer in
      calls.invoke(number: 0xffff_ffff, words: buffer)
    }
    XCTAssertEqual(unknown.code, 10)
    XCTAssertTrue(base.reads.isEmpty)
    XCTAssertTrue(base.launches.isEmpty)
    XCTAssertTrue(base.starts.isEmpty)
  }
}
