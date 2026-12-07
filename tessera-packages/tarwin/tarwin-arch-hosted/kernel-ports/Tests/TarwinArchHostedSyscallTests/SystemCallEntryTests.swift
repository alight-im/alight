import Darwin
import TarwinABI
import TarwinArchHostedMachine
import TarwinSyscall
import XCTest

@testable import TarwinArchHostedSyscall

/// Recording domain provider. Its tail copies deliberately fail; the tests
/// compose it in production `UserCopyProvider`, so every tail byte must come
/// through the hosted fault-recoverable primitive.
private struct EntryDomainProvider: CallProvider {
  var counts: [UInt64: UInt32]
  var invocations: [(number: UInt64, words: [UInt64])] = []
  var result = CallResult(status: 0, detail: 11, first: 22, second: 33)

  func argumentCount(for number: UInt64) -> UInt32? { counts[number] }

  mutating func copyUserWords(
    from address: UInt64, into destination: UnsafeMutableBufferPointer<UInt64>
  ) -> Bool { false }

  mutating func invoke(number: UInt64, words: UnsafeBufferPointer<UInt64>) -> CallResult {
    invocations.append((number, Array(words)))
    return result
  }
}

private struct EntryObserver: CallObserver {
  var entries: [(number: UInt64, words: [UInt64])] = []
  var exits: [(number: UInt64, result: CallResult)] = []

  mutating func callEntered(number: UInt64, words: UnsafeBufferPointer<UInt64>) {
    entries.append((number, Array(words)))
  }

  mutating func callExited(
    number: UInt64, words: UnsafeBufferPointer<UInt64>, result: CallResult
  ) {
    exits.append((number, result))
  }
}

/// Single-owner test state behind the machine's `@Sendable` exception
/// handler. The tests drive one CPU at a time; the production composition
/// question exercised here is the frame/dispatcher boundary, not locking of
/// a test recorder.
private final class EntryState: @unchecked Sendable {
  var provider: UserCopyProvider<EntryDomainProvider, HostedUserCopy>
  var observer = EntryObserver()
  var outcomes: [DispatchResult] = []

  init(machine: HostedMachine, counts: [UInt64: UInt32], userRange: Range<UInt64>) {
    provider = UserCopyProvider(
      domain: EntryDomainProvider(counts: counts),
      primitive: HostedUserCopy(machine: machine), userRange: userRange)
  }
}

/// The hosted system-call exception row joined to the production portable
/// dispatcher. These tests enter through `HostedMachine.executeSystemCall`:
/// a passing result exists only because the machine took a real exception,
/// the handler dispatched it, and the machine compared the resumed frame and
/// thread state after the handler returned.
final class HostedSystemCallEntryTests: XCTestCase {
  private let libraryCode: Range<UInt64> = 0x1_0000..<0x1_1000
  private let userRange: Range<UInt64> = 0x2_0000..<0x3_0000

  private func install(
    machine: HostedMachine, scratch: HostedSystemCallScratch, state: EntryState
  ) {
    let libraryCode = self.libraryCode
    let userRange = self.userRange
    machine.setExceptionHandler { frame, cause, disposition in
      guard cause == .systemCall, disposition == .systemCall,
        let words = scratch.scratch(on: machine)
      else { return }
      let outcome = dispatchHostedSystemCall(
        frame: &frame,
        libraryCode: libraryCode, userRange: userRange,
        scratch: words, provider: &state.provider, observer: &state.observer)
      state.outcomes.append(outcome)
    }
  }

  private func makeFrame(instruction: UInt64) -> HostedTrapFrame {
    var frame = HostedTrapFrame(origin: .user)
    frame.programCounter = instruction
    frame.stackPointer = 0x2_f000
    frame.flags = 0x1234
    frame.threadPointer = 0x2_e000
    for index in 4..<31 { frame[index] = UInt64(0x5000 + index) }
    return frame
  }

  func testMachineExceptionDispatchesProductionCallAndPreservesRegisterContract() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1, counter: .manual(start: 100)))
    let scratch = try XCTUnwrap(HostedSystemCallScratch(machine: machine, wordsPerCPU: 16))
    let state = EntryState(
      machine: machine, counts: [TarwinCall.timeRead: 2], userRange: userRange)
    install(machine: machine, scratch: scratch, state: state)
    var exceptionCount: UInt64 = 0

    try XCTUnwrap(machine.run(cpu: 0) {
      machine.userThreadPointer = 0x2_e000
      var frame = makeFrame(instruction: libraryCode.lowerBound + 0x20)
      let returned = machine.executeSystemCall(
        &frame, number: TarwinCall.timeRead,
        arguments: HostedSystemCallArguments(111, 222, 333, 444))
      guard let result = returned else {
        return XCTFail("the machine did not execute the hosted system-call entry")
      }
      XCTAssertEqual(result.status, 0)
      XCTAssertEqual(result.detail, 11)
      XCTAssertEqual(result.value0, 22)
      XCTAssertEqual(result.value1, 33)
      XCTAssertTrue(result.preservedState)
      XCTAssertEqual(frame[HostedSystemCallConvention.numberRegister], TarwinCall.timeRead)
      XCTAssertEqual(frame.stackPointer, 0x2_f000)
      XCTAssertEqual(frame.threadPointer, 0x2_e000)
      exceptionCount = machine.exceptionCount
    })

    XCTAssertEqual(state.outcomes.count, 1)
    guard case .returned(let outcome)? = state.outcomes.first else {
      return XCTFail("the machine entry did not produce an ordinary return")
    }
    XCTAssertEqual(outcome.detail, 11)
    XCTAssertEqual(state.provider.domain.invocations.count, 1)
    XCTAssertEqual(state.provider.domain.invocations[0].words, [111, 222])
    XCTAssertEqual(state.observer.entries.count, 1)
    XCTAssertEqual(state.observer.exits.count, 1)
    XCTAssertEqual(state.observer.entries[0].words, [111, 222])
    XCTAssertEqual(exceptionCount, 1)
  }

  func testArgumentTailReachesProviderThroughHostedUserCopy() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1, counter: .manual(start: 100)))
    let scratch = try XCTUnwrap(HostedSystemCallScratch(machine: machine, wordsPerCPU: 16))
    let state = EntryState(
      machine: machine, counts: [TarwinCall.memoryMap: 9], userRange: userRange)
    install(machine: machine, scratch: scratch, state: state)
    let space = HostedAddressSpace(machine: machine)
    let memory = UnsafeMutableRawPointer.allocate(
      byteCount: space.pageBytes, alignment: space.pageBytes)
    defer { memory.deallocate() }
    memory.initializeMemory(as: UInt8.self, repeating: 0, count: space.pageBytes)
    let tail = userRange.lowerBound + 0x100
    let tailPage = try XCTUnwrap(UInt(exactly: tail & ~UInt64(space.pageBytes - 1)))
    XCTAssertTrue(space.map(tailPage, host: memory, pageCount: 1, access: [.read, .write]))
    for index in 0..<2 {
      memory.storeBytes(
        of: UInt64(901 + index).littleEndian,
        toByteOffset: Int(tail & UInt64(space.pageBytes - 1)) + index * 8,
        as: UInt64.self)
    }

    try XCTUnwrap(machine.run(cpu: 0) {
      XCTAssertTrue(machine.activate(space))
      machine.userThreadPointer = 0x2_e000
      var frame = makeFrame(instruction: libraryCode.lowerBound + 0x24)
      let returned = machine.executeSystemCall(
        &frame, number: TarwinCall.memoryMap,
        arguments: HostedSystemCallArguments(1, 2, 3, 4, 5, 6, 7, tail))
      guard let result = returned else {
        return XCTFail("the machine did not execute the hosted system-call entry")
      }
      XCTAssertTrue(result.preservedState)
    })

    XCTAssertEqual(state.provider.domain.invocations.count, 1)
    XCTAssertEqual(
      state.provider.domain.invocations[0].words,
      [1, 2, 3, 4, 5, 6, 7, 901, 902],
      "the hosted aarch64-shaped row uses register seven as the tail pointer")
    XCTAssertEqual(state.observer.exits.count, 1)
  }

  func testSuccessfulExitStopsCallerWithoutFabricatingResultRegisters() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1, counter: .manual(start: 100)))
    let scratch = try XCTUnwrap(HostedSystemCallScratch(machine: machine, wordsPerCPU: 16))
    let state = EntryState(
      machine: machine, counts: [TarwinCall.processExit: 1], userRange: userRange)
    install(machine: machine, scratch: scratch, state: state)

    try XCTUnwrap(machine.run(cpu: 0) {
      machine.userThreadPointer = 0x2_e000
      var frame = makeFrame(instruction: libraryCode.lowerBound + 0x28)
      let returned = machine.executeSystemCall(
        &frame, number: TarwinCall.processExit,
        arguments: HostedSystemCallArguments(777))
      XCTAssertNotNil(returned)
      XCTAssertEqual(
        frame[HostedSystemCallConvention.statusRegister], 777,
        "a consumed exit context is not resumed with an ordinary-result overwrite")
    })

    XCTAssertEqual(state.outcomes.count, 1)
    guard case .stopCaller? = state.outcomes.first else {
      return XCTFail("successful process exit did not stop the caller")
    }
    XCTAssertEqual(state.provider.domain.invocations.count, 1)
    XCTAssertEqual(state.provider.domain.invocations[0].words, [777])
    XCTAssertEqual(state.observer.entries.count, 1)
    XCTAssertEqual(state.observer.exits.count, 1,
      "exit is a valid system call even though its successful result consumes the context")
  }

  func testBadOriginIsTerminalAndWritesNoResultOrObserverEvent() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1, counter: .manual(start: 100)))
    let scratch = try XCTUnwrap(HostedSystemCallScratch(machine: machine, wordsPerCPU: 16))
    let state = EntryState(
      machine: machine, counts: [TarwinCall.timeRead: 2], userRange: userRange)
    install(machine: machine, scratch: scratch, state: state)

    try XCTUnwrap(machine.run(cpu: 0) {
      machine.userThreadPointer = 0x2_e000
      var frame = makeFrame(instruction: userRange.lowerBound + 0x20)
      let returned = machine.executeSystemCall(
        &frame, number: TarwinCall.timeRead,
        arguments: HostedSystemCallArguments(111, 222))
      XCTAssertNotNil(returned, "the machine still reports the handler's resumed frame")
      XCTAssertEqual(frame[0], 111)
      XCTAssertEqual(frame[1], 222)
      XCTAssertEqual(frame[2], 0)
      XCTAssertEqual(frame[3], 0)
    })

    XCTAssertEqual(state.outcomes.count, 1)
    guard case .terminateBadOrigin? = state.outcomes.first else {
      return XCTFail("a non-LibTessera origin was dispatched as a system call")
    }
    XCTAssertTrue(state.provider.domain.invocations.isEmpty)
    XCTAssertTrue(state.observer.entries.isEmpty)
    XCTAssertTrue(state.observer.exits.isEmpty)
  }

  func testPerCPUScratchIsDistinctFixedMemoryWhoseLookupDoesNotScan() throws {
    let smallMachine = try XCTUnwrap(HostedMachine(cpuCount: 1, counter: .manual(start: 0)))
    let largeMachine = try XCTUnwrap(HostedMachine(cpuCount: 64, counter: .manual(start: 0)))
    XCTAssertNil(HostedSystemCallScratch(machine: smallMachine, wordsPerCPU: 0))
    let small = try XCTUnwrap(HostedSystemCallScratch(machine: smallMachine, wordsPerCPU: 16))
    let large = try XCTUnwrap(HostedSystemCallScratch(machine: largeMachine, wordsPerCPU: 16))

    var first: UnsafeMutableBufferPointer<UInt64>?
    var last: UnsafeMutableBufferPointer<UInt64>?
    try XCTUnwrap(largeMachine.run(cpu: 0) { first = large.scratch(on: largeMachine) })
    try XCTUnwrap(largeMachine.run(cpu: 63) { last = large.scratch(on: largeMachine) })
    let firstSlice = try XCTUnwrap(first)
    let lastSlice = try XCTUnwrap(last)
    XCTAssertEqual(firstSlice.count, 16)
    XCTAssertEqual(lastSlice.count, 16)
    firstSlice[0] = 0x1001
    firstSlice[15] = 0x100f
    lastSlice[0] = 0x3f01
    lastSlice[15] = 0x3f0f
    XCTAssertEqual(firstSlice[0], 0x1001)
    XCTAssertEqual(firstSlice[15], 0x100f)
    XCTAssertEqual(lastSlice[0], 0x3f01)
    XCTAssertEqual(lastSlice[15], 0x3f0f)

    func cost(machine: HostedMachine, scratch: HostedSystemCallScratch, cpu: Int) -> UInt64 {
      var elapsed: UInt64 = 0
      machine.run(cpu: cpu) {
        var checksum: UInt = 0
        let begin = clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW)
        for _ in 0..<4096 {
          if let buffer = scratch.scratch(on: machine), let base = buffer.baseAddress {
            checksum &+= UInt(bitPattern: base)
          }
        }
        elapsed = clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW) - begin
        withExtendedLifetime(checksum) {}
      }
      return elapsed / 4096
    }
    let smallCost = cost(machine: smallMachine, scratch: small, cpu: 0)
    let largeCost = cost(machine: largeMachine, scratch: large, cpu: 63)
    print("benchmark hosted syscall scratch lookup: \(smallCost) ns at 1 CPU, \(largeCost) ns at 64 CPUs")
    XCTAssertLessThan(
      largeCost, smallCost * 8 + 1_000,
      "the calling CPU's fixed slice must not be found by scanning the CPU population")
  }
}
