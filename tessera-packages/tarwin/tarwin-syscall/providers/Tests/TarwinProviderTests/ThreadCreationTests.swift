import XCTest
import TarwinABI
import TarwinObject
import TarwinObjectCalls
import TarwinSyscall

private final class CreationContext: ThreadCreationContext {
  var userRange: Range<UInt64> = 0x1000..<0x1_0000_0000
  var plan: ThreadLaunch?
  var createOutcome: ThreadCreateOutcome = .created(99)
  var startOutcome: ThreadStartOutcome = .started
  var started: [UInt64] = []
  func createThread(_ launch: ThreadLaunch) -> ThreadCreateOutcome {
    plan = launch
    return createOutcome
  }
  func startThread(named: UInt64) -> ThreadStartOutcome {
    started.append(named)
    return startOutcome
  }
}

final class ThreadCreationTests: XCTestCase {
  private func invoke(
    _ calls: inout ThreadCreationCalls<CreationContext>, _ number: UInt64, _ words: [UInt64]
  ) -> CallResult {
    words.withUnsafeBufferPointer { calls.invoke(number: number, words: $0) }
  }

  func testWireShapeAndEntryValidation() {
    let context = CreationContext()
    var calls = ThreadCreationCalls(context: context)
    XCTAssertEqual(calls.argumentCount(for: TarwinCall.threadCreate), 5)
    XCTAssertEqual(calls.argumentCount(for: TarwinCall.threadStart), 1)
    XCTAssertEqual(invoke(&calls, TarwinCall.threadCreate, []).code, 1)
    XCTAssertEqual(invoke(&calls, TarwinCall.threadStart, []).code, 1)
    XCTAssertEqual(invoke(&calls, TarwinCall.threadCreate, [0, 0, 0x400000, 4096, 0x500000]).code, 1)
    XCTAssertEqual(invoke(&calls, TarwinCall.threadCreate, [0x1000, 0, 0, 4096, 0x500000]).code, 1)
    XCTAssertEqual(invoke(&calls, TarwinCall.threadCreate, [0x1000, 0, 0x400000, 0, 0x500000]).code, 1)
    XCTAssertEqual(invoke(&calls, TarwinCall.threadCreate, [0x1000, 0, 0x400000, 4096, 0]).code, 1)
    XCTAssertEqual(
      invoke(&calls, TarwinCall.threadCreate, [0x1000, 0, UInt64.max - 10, 4096, 0x500000]).code, 1)
    XCTAssertNil(context.plan)
  }

  /// TVISA §19: exact TCB adjacency is valid. The control block may end at
  /// the guard's first byte and may start at the stack's first byte after it.
  func testCreateAcceptsAdjacentControlBlockGeometry() {
    let context = CreationContext()
    var calls = ThreadCreationCalls(context: context)
    let stack: UInt64 = 0x40_0000
    let size: UInt64 = 128 * 1024
    let afterStack = stack + size
    let beforeGuard = stack - ThreadLaunch.minimumGuardBytes - 64
    let statuses = [afterStack, beforeGuard].map {
      invoke(&calls, TarwinCall.threadCreate, [0x1000, 0, stack, size, $0]).status
    }
    XCTAssertEqual(statuses, [0, 0])
  }

  /// TVISA §19 and Tarwin §11.3: alignment, user-range containment and
  /// overlap with the stack or its guard are input refusals before the
  /// composition is asked to prove memory.
  func testCreateRejectsInvalidControlBlockGeometryBeforeContext() {
    let context = CreationContext()
    var calls = ThreadCreationCalls(context: context)
    let stack: UInt64 = 0x40_0000
    let size: UInt64 = 128 * 1024
    var inputs = [
      stack, // Inside the stack.
      stack - 64, // Inside the guard, although adjacent to the stack.
      0x50_0001, // Misaligned.
      0x800, // Below the user range.
    ]
    var observed: [UInt64] = []
    for input in inputs {
      context.plan = nil
      observed.append(
        UInt64(invoke(&calls, TarwinCall.threadCreate, [0x1000, 0, stack, size, input]).code))
      observed.append(context.plan == nil ? 1 : 0)
    }
    context.userRange = 0x1000..<0x50_0020
    context.plan = nil
    observed.append(
      UInt64(invoke(&calls, TarwinCall.threadCreate, [0x1000, 0, stack, size, 0x50_0000]).code))
    observed.append(context.plan == nil ? 1 : 0)
    inputs.append(0x50_0000)
    XCTAssertEqual(observed, Array(repeating: [1, 1], count: inputs.count).flatMap { $0 })
  }

  func testCreatePassesTheNormativeLaunchPlanAndMapsFailure() {
    let context = CreationContext()
    var calls = ThreadCreationCalls(context: context)
    let result = invoke(
      &calls, TarwinCall.threadCreate,
      [0x1000, 0xabcd, 0x400000, 128 * 1024 + 1, 0x500000])
    XCTAssertEqual(result.status, 0)
    XCTAssertEqual(result.first, 99)
    let plan = context.plan
    XCTAssertEqual(plan?.entry, 0x1000)
    XCTAssertEqual(plan?.argument, 0xabcd)
    XCTAssertEqual(plan?.stackBase, 0x400000)
    XCTAssertEqual(plan?.stackSize, 128 * 1024 + 1)
    XCTAssertEqual(plan?.threadControlBlock, 0x500000)
    // One eighth rounded up to a byte: (128 KiB + 1) / 8 = 16 KiB + 1.
    XCTAssertEqual(plan?.shadowBytes, 16 * 1024 + 1)
    context.createOutcome = .outOfMemory
    XCTAssertEqual(
      invoke(&calls, TarwinCall.threadCreate, [0x1000, 0, 0x400000, 4096, 0x500000]).code, 30)
    context.createOutcome = .quotaExceeded
    XCTAssertEqual(
      invoke(&calls, TarwinCall.threadCreate, [0x1000, 0, 0x400000, 4096, 0x500000]).code, 32)
    context.createOutcome = .badState
    XCTAssertEqual(
      invoke(&calls, TarwinCall.threadCreate, [0x1000, 0, 0x400000, 4096, 0x500000]).code, 23)
  }

  func testStartResolutionIsExactAndFailureIsWireError() {
    let context = CreationContext()
    var calls = ThreadCreationCalls(context: context)
    XCTAssertEqual(invoke(&calls, TarwinCall.threadStart, [77]).status, 0)
    XCTAssertEqual(context.started, [77])
    let cases: [(ThreadStartOutcome, UInt32)] = [
      (.invalidHandle, 2), (.wrongType, 3), (.accessDenied, 4), (.badState, 23),
    ]
    for (outcome, code) in cases {
      context.startOutcome = outcome
      XCTAssertEqual(invoke(&calls, TarwinCall.threadStart, [77]).code, code)
    }
  }
}
