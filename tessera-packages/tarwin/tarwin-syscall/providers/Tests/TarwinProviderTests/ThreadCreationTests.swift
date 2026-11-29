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
  var controlBytes: [UInt64: UInt8] = [:]
  var controlReadFault = false

  init() {
    writeControlBlock(at: 0x500000)
  }

  func writeControlBlock(
    at address: UInt64, selfAddress: UInt64? = nil, stackProtector: UInt64 = 0,
    stackLimit: UInt64 = 0, runtimeState: UInt64 = 0, libraryState: UInt64 = 0,
    shadowStackBase: UInt64 = 0, reserved48: UInt64 = 0, reserved56: UInt64 = 0
  ) {
    for index in 0..<64 { controlBytes[address + UInt64(index)] = 0 }
    func put(_ value: UInt64, _ offset: UInt64) {
      for index in 0..<8 {
        controlBytes[address + offset + UInt64(index)] =
          UInt8(truncatingIfNeeded: value >> UInt64(index * 8))
      }
    }
    put(selfAddress ?? address, 0)
    put(stackProtector, 8)
    put(stackLimit, 16)
    put(runtimeState, 24)
    put(libraryState, 32)
    put(shadowStackBase, 40)
    put(reserved48, 48)
    put(reserved56, 56)
  }

  func readThreadControlBlock(
    at address: UInt64, into destination: UnsafeMutableRawBufferPointer
  ) -> Bool {
    guard !controlReadFault, destination.count == 64 else { return false }
    for index in 0..<64 {
      guard let byte = controlBytes[address + UInt64(index)] else { return false }
      destination[index] = byte
    }
    return true
  }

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
    context.writeControlBlock(at: afterStack)
    context.writeControlBlock(at: beforeGuard)
    let statuses = [afterStack, beforeGuard].map {
      invoke(&calls, TarwinCall.threadCreate, [0x1000, 0, stack, size, $0]).status
    }
    XCTAssertEqual(statuses, [0, 0])
  }

  /// The runtime-owned words are layout state, not kernel-invariant input;
  /// a wrong self pointer, nonzero reserved word or unreadable block refuses
  /// creation before the composition is asked for resources.
  func testCreateValidatesInitialControlBlockContentsBeforeContext() {
    let arguments: [UInt64] = [0x1000, 0, 0x400000, 128 * 1024, 0x500000]

    let mutable = CreationContext()
    mutable.writeControlBlock(
      at: 0x500000, stackProtector: 0x1111, stackLimit: 0x400000,
      runtimeState: 0x2222, libraryState: 0x3333, shadowStackBase: 0x4444)
    var mutableCalls = ThreadCreationCalls(context: mutable)
    XCTAssertEqual(invoke(&mutableCalls, TarwinCall.threadCreate, arguments).status, 0)
    XCTAssertNotNil(mutable.plan)

    for (selfAddress, reserved48, reserved56) in [
      (UInt64(0x500040), UInt64(0), UInt64(0)),
      (UInt64(0x500000), UInt64(1), UInt64(0)),
      (UInt64(0x500000), UInt64(0), UInt64(1)),
    ] {
      let context = CreationContext()
      context.writeControlBlock(
        at: 0x500000, selfAddress: selfAddress, reserved48: reserved48,
        reserved56: reserved56)
      var calls = ThreadCreationCalls(context: context)
      XCTAssertEqual(invoke(&calls, TarwinCall.threadCreate, arguments).code, 1)
      XCTAssertNil(context.plan)
    }

    let faulting = CreationContext()
    faulting.controlReadFault = true
    var faultingCalls = ThreadCreationCalls(context: faulting)
    XCTAssertEqual(invoke(&faultingCalls, TarwinCall.threadCreate, arguments).code, 1)
    XCTAssertNil(faulting.plan)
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
