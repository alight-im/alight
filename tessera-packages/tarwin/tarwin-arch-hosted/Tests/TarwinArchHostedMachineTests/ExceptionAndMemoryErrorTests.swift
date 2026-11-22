import Foundation
import KCore
import XCTest

@testable import TarwinArchHostedMachine

/// Page-aligned host memory for user mappings.
private final class Pages {
  let base: UnsafeMutableRawPointer
  let pageBytes: Int
  init(_ count: Int) {
    pageBytes = hostPageBytes()
    base = .allocate(byteCount: count * pageBytes, alignment: pageBytes)
    base.initializeMemory(as: UInt8.self, repeating: 0, count: count * pageBytes)
  }
  deinit { base.deallocate() }
  func page(_ index: Int) -> UnsafeMutableRawPointer { base + index * pageBytes }
  func address(_ index: Int) -> UInt { UInt(bitPattern: page(index)) }
}

final class MemoryErrorTests: XCTestCase {
  func testCorrectedErrorsCountPerPageAndRetireAtTheThreshold() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1))
    let memory = Pages(2)
    let space = HostedAddressSpace(machine: machine)
    XCTAssertTrue(space.map(0x10000 * 4, host: memory.base, pageCount: 2, access: [.read, .write]))
    let seen = Recorder<HostedInterrupt>()
    machine.setInterruptHandler { seen.append($0) }
    machine.run(cpu: 0) {
      machine.activate(space)
      let copy = HostedUserCopy(machine: machine)
      XCTAssertTrue(copy.storeUserWord(7, to: 0x40000))
      let threshold: UInt64 = 3
      for round in 1...3 as ClosedRange<UInt64> {
        // An address inside the page names the page.
        XCTAssertTrue(machine.injectMemoryError(at: memory.address(0) + 100, severity: .corrected))
        XCTAssertEqual(seen.count, Int(round) - 1, "a corrected error waits for the mask")
        machine.restoreInterrupts(0)
        _ = machine.maskInterrupts()
        XCTAssertEqual(seen.values.last?.source, .correctedError)
        XCTAssertEqual(seen.values.last?.nonMaskable, false)
        let record = machine.takeMemoryErrorRecord()!
        XCTAssertEqual(record.hostPage, memory.address(0))
        let action = machine.resolveMemoryError(record, retirementThreshold: threshold)!
        XCTAssertTrue(action.countCorrected)
        XCTAssertFalse(action.panic || action.terminateUserMappings)
        XCTAssertEqual(action.retirePage, round == threshold)
        XCTAssertEqual(machine.correctedErrorCount(ofHostAddress: memory.address(0)), round)
      }
      XCTAssertNil(machine.takeMemoryErrorRecord())
      XCTAssertEqual(machine.correctedErrorCount(ofHostAddress: memory.address(1)), 0, "counts are per page")
      // A corrected error leaves the data usable until the page is retired.
      XCTAssertEqual(copy.loadUserWord(from: 0x40000), 7)
      let removed = machine.retirePage(atHostAddress: memory.address(0))
      XCTAssertEqual(removed, [HostedPageMapper(spaceIdentity: space.identity, userAddress: 0x40000)])
      XCTAssertNil(copy.loadUserWord(from: 0x40000), "a retired page is unmapped everywhere")
      XCTAssertTrue(copy.storeUserWord(9, to: 0x40000 + UInt64(memory.pageBytes)), "its neighbour is untouched")
      XCTAssertNil(machine.retirePage(atHostAddress: memory.address(0)), "retired once")
      XCTAssertTrue(machine.isRetired(hostAddress: memory.address(0) + 1))
      XCTAssertEqual(machine.retiredPageCount, 1)
    }
    XCTAssertFalse(
      space.map(0x80000, host: memory.page(0), pageCount: 1, access: .read), "a retired page is never mapped again")
    XCTAssertFalse(
      space.map(0x80000, host: memory.base, pageCount: 2, access: .read),
      "nor as part of a larger range, which then maps nothing")
    XCTAssertTrue(space.map(0x80000, host: memory.page(1), pageCount: 1, access: .read))
  }

  func testAnUncorrectedErrorInAUserPageIsContainedAndNamesItsMappers() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1))
    let memory = Pages(1)
    let first = HostedAddressSpace(machine: machine)
    let second = HostedAddressSpace(machine: machine)
    XCTAssertTrue(first.map(0x40000, host: memory.base, pageCount: 1, access: [.read, .write]))
    XCTAssertTrue(second.map(0x100000, host: memory.base, pageCount: 1, access: .read))
    let seen = Recorder<HostedInterrupt>()
    machine.setInterruptHandler { seen.append($0) }
    machine.run(cpu: 0) {
      let copy = HostedUserCopy(machine: machine)
      machine.activate(first)
      XCTAssertTrue(copy.storeUserWord(11, to: 0x40000))
      XCTAssertEqual(copy.loadUserWord(from: 0x40000), 11, "the translation is now cached")
      XCTAssertTrue(machine.interruptsMasked)
      XCTAssertTrue(machine.injectMemoryError(at: memory.address(0), severity: .uncorrected))
      // Poison is in force before any handler has run.
      XCTAssertNil(copy.loadUserWord(from: 0x40000), "poisoned memory is never read as data")
      XCTAssertFalse(copy.storeUserWord(1, to: 0x40000))
      var word: UInt64 = 0
      XCTAssertFalse(withUnsafeMutableBytes(of: &word) { copy.copyIn(from: 0x40000, to: $0) })
      machine.pollInterrupts()
      XCTAssertEqual(seen.values.map(\.source), [.machineCheck], "a machine check ignores the mask")
      XCTAssertEqual(seen.values.first?.nonMaskable, true)
      let record = machine.takeMemoryErrorRecord()!
      XCTAssertEqual(record.severity, .uncorrected)
      XCTAssertEqual(machine.memoryErrorOwnership(ofHostAddress: memory.address(0)), .userOnly)
      let action = machine.resolveMemoryError(record, retirementThreshold: 100)!
      XCTAssertTrue(action.retirePage && action.terminateUserMappings)
      XCTAssertFalse(action.panic)
      let expected: Set = [
        HostedPageMapper(spaceIdentity: first.identity, userAddress: 0x40000),
        HostedPageMapper(spaceIdentity: second.identity, userAddress: 0x100000),
      ]
      XCTAssertEqual(Set(machine.userMappers(ofHostAddress: memory.address(0))), expected)
      XCTAssertEqual(Set(machine.retirePage(atHostAddress: memory.address(0)) ?? []), expected)
      XCTAssertTrue(machine.userMappers(ofHostAddress: memory.address(0)).isEmpty)
      machine.activate(second)
      XCTAssertNil(copy.loadUserByte(from: 0x100000))
    }
  }

  func testAnUncorrectedErrorTheKernelCannotContainPanics() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1))
    let memory = Pages(4)
    let space = HostedAddressSpace(machine: machine)
    XCTAssertTrue(machine.declareKernelMemory(host: memory.page(1), pageCount: 2))
    XCTAssertFalse(machine.declareKernelMemory(host: memory.page(2), pageCount: 2), "overlap")
    XCTAssertFalse(machine.declareKernelMemory(host: memory.page(0) + 8, pageCount: 1), "misaligned")
    // A kernel page a process also maps is still the kernel's.
    XCTAssertTrue(space.map(0x40000, host: memory.page(2), pageCount: 1, access: .read))
    XCTAssertTrue(space.map(0x80000, host: memory.page(3), pageCount: 1, access: .read))
    XCTAssertEqual(machine.memoryErrorOwnership(ofHostAddress: memory.address(0)), .unknown)
    XCTAssertEqual(machine.memoryErrorOwnership(ofHostAddress: memory.address(1)), .kernel)
    XCTAssertEqual(machine.memoryErrorOwnership(ofHostAddress: memory.address(2)), .kernel)
    XCTAssertEqual(machine.memoryErrorOwnership(ofHostAddress: memory.address(3)), .userOnly)

    func resolve(_ address: UInt?, _ severity: HostedMemoryErrorSeverity) -> HostedMemoryErrorAction {
      machine.injectMemoryError(at: address, severity: severity)
      return machine.resolveMemoryError(machine.takeMemoryErrorRecord()!, retirementThreshold: 2)!
    }
    XCTAssertTrue(resolve(memory.address(1), .uncorrected).panic)
    XCTAssertTrue(resolve(memory.address(2), .uncorrected).panic)
    XCTAssertTrue(resolve(memory.address(0), .uncorrected).panic, "no proof that only users hold it")
    XCTAssertTrue(resolve(nil, .uncorrected).panic, "an unlocated uncorrected error")
    let contained = resolve(memory.address(3), .uncorrected)
    XCTAssertFalse(contained.panic)
    XCTAssertTrue(contained.terminateUserMappings)
    // Corrected errors never panic, wherever they are.
    XCTAssertFalse(resolve(memory.address(1), .corrected).panic)
    let unlocated = resolve(nil, .corrected)
    XCTAssertTrue(unlocated.diagnosticOnly)
    XCTAssertFalse(unlocated.countCorrected || unlocated.retirePage || unlocated.panic)
    XCTAssertNil(
      machine.resolveMemoryError(
        HostedMemoryErrorRecord(severity: .corrected, hostPage: memory.address(1), sequence: 1),
        retirementThreshold: 0))

    XCTAssertFalse(machine.releaseKernelMemory(host: memory.page(1), pageCount: 1), "not what was declared")
    XCTAssertTrue(machine.releaseKernelMemory(host: memory.page(1), pageCount: 2))
    XCTAssertEqual(machine.memoryErrorOwnership(ofHostAddress: memory.address(2)), .userOnly)
  }

  func testUnmappingAndSpaceTeardownDropOwnership() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1))
    let memory = Pages(2)
    var space: HostedAddressSpace? = HostedAddressSpace(machine: machine)
    XCTAssertTrue(space!.map(0x40000, host: memory.base, pageCount: 2, access: .read))
    XCTAssertEqual(space!.unmap(0x40000, pageCount: 1), 1)
    XCTAssertEqual(machine.memoryErrorOwnership(ofHostAddress: memory.address(0)), .unknown)
    XCTAssertEqual(machine.memoryErrorOwnership(ofHostAddress: memory.address(1)), .userOnly)
    space = nil
    XCTAssertEqual(machine.memoryErrorOwnership(ofHostAddress: memory.address(1)), .unknown)
    XCTAssertEqual(machine.retirePage(atHostAddress: memory.address(1)), [], "nothing left to unmap")
  }

  func testAFullBankKeepsUncorrectedErrorsAndCountsWhatItLoses() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1))
    let memory = Pages(1)
    var accepted = 0
    while machine.injectMemoryError(at: memory.address(0), severity: .corrected) { accepted += 1 }
    XCTAssertEqual(machine.pendingMemoryErrorCount, accepted)
    XCTAssertEqual(machine.memoryErrorsLost.corrected, 1)
    XCTAssertTrue(
      machine.injectMemoryError(at: memory.address(0), severity: .uncorrected),
      "an uncorrected error takes a corrected record's place")
    XCTAssertEqual(machine.pendingMemoryErrorCount, accepted)
    XCTAssertEqual(machine.memoryErrorsLost.corrected, 2)
    XCTAssertEqual(machine.memoryErrorsLost.uncorrected, 0)
    for _ in 1..<accepted { XCTAssertTrue(machine.injectMemoryError(at: nil, severity: .uncorrected)) }
    XCTAssertFalse(machine.injectMemoryError(at: nil, severity: .uncorrected), "nothing left to displace")
    XCTAssertEqual(machine.memoryErrorsLost.uncorrected, 1)
    var sequences: [UInt64] = []
    while let record = machine.takeMemoryErrorRecord() {
      XCTAssertEqual(record.severity, .uncorrected)
      sequences.append(record.sequence)
    }
    XCTAssertEqual(sequences.count, accepted)
    XCTAssertEqual(sequences, sequences.sorted(), "records are read in the order they were reported")
    XCTAssertTrue(machine.injectMemoryError(at: nil, severity: .corrected), "a drained bank records again")
  }

  func testAMachineCheckReachesTheNamedCPUWhileItIsMasked() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 2))
    let seen = Recorder<HostedInterrupt>()
    machine.setInterruptHandler { seen.append($0) }
    XCTAssertFalse(machine.injectMemoryError(at: nil, severity: .uncorrected, cpu: 2))
    let done = Flag()
    let thread = try XCTUnwrap(machine.start(cpu: 1) {
      while !done.isSet { machine.waitForInterrupt() }
    })
    XCTAssertTrue(machine.injectMemoryError(at: nil, severity: .uncorrected, cpu: 1))
    while seen.count == 0 { usleep(100) }
    done.set()
    machine.sendReschedule(to: 1)
    thread.join()
    XCTAssertEqual(seen.values.first?.cpu, 1)
    XCTAssertEqual(seen.values.first?.source, .machineCheck)
  }

  func testPoisonReachesACPUThatCachedThePage() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 2))
    let memory = Pages(1)
    let space = HostedAddressSpace(machine: machine)
    XCTAssertTrue(space.map(0x40000, host: memory.base, pageCount: 1, access: .read))
    let copy = HostedUserCopy(machine: machine)
    let cached = Flag()
    let poisoned = Flag()
    let results = Recorder<UInt8?>()
    let thread = try XCTUnwrap(machine.start(cpu: 1) {
      machine.activate(space)
      results.append(copy.loadUserByte(from: 0x40000))
      cached.set()
      while !poisoned.isSet { usleep(100) }
      results.append(copy.loadUserByte(from: 0x40000))
    })
    while !cached.isSet { usleep(100) }
    machine.injectMemoryError(at: memory.address(0), severity: .uncorrected, cpu: 0)
    poisoned.set()
    thread.join()
    XCTAssertEqual(results.values, [0, nil])
  }
}

final class ExceptionTests: XCTestCase {
  func testDispositionSeparatesUserFaultsFromKernelFaults() {
    let causes: [HostedExceptionCause] = [
      .systemCall, .pageFault(address: 8, access: .read), .pageFault(address: 8, access: .execute),
      .alignment(address: 3), .undefinedInstruction, .breakpoint, .controlFlow, .shadowStack,
      .tagCheck(address: 16), .floatingPoint,
    ]
    var kinds: Set<UInt8> = []
    for cause in causes {
      XCTAssertEqual(hostedExceptionDisposition(origin: .kernel, cause: cause), .kernelPanic, "\(cause)")
      switch hostedExceptionDisposition(origin: .user, cause: cause) {
      case .systemCall: XCTAssertEqual(cause, .systemCall)
      case .userFault(let kind): kinds.insert(kind.rawValue)
      default: XCTFail("\(cause) from user code is the process's fault")
      }
    }
    XCTAssertEqual(kinds.count, causes.count - 1, "each fault keeps its own kind")
    XCTAssertEqual(
      hostedExceptionDisposition(origin: .user, cause: .pageFault(address: 8, access: .write)),
      hostedExceptionDisposition(origin: .user, cause: .pageFault(address: 8, access: .read)),
      "both data accesses are one kind")
    for origin in [HostedExceptionOrigin.user, .kernel] {
      XCTAssertEqual(hostedExceptionDisposition(origin: origin, cause: .memoryError(address: 0)), .machineCheck)
    }
  }

  func testEntryMasksSavesTheContextAndTheHandlerChoosesTheResumption() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1))
    let interrupts = Flag()
    let maskedInHandler = Recorder<Bool>()
    machine.setInterruptHandler { _ in interrupts.add() }
    machine.setExceptionHandler { frame, cause, disposition in
      maskedInHandler.append(machine.interruptsMasked)
      XCTAssertEqual(machine.exceptionDepth, 1)
      XCTAssertFalse(frame.interruptsMasked, "the interrupted context ran unmasked")
      guard disposition == .systemCall else { return XCTFail("\(cause)") }
      // An interrupt arriving during the handler waits for the return.
      machine.sendReschedule(to: 0)
      machine.pollInterrupts()
      XCTAssertEqual(interrupts.total, 0)
      frame[0] = frame[0] + frame[1]
      frame.programCounter += 4
    }
    machine.run(cpu: 0) {
      machine.restoreInterrupts(0)
      var frame = HostedTrapFrame(origin: .user)
      frame[0] = 40
      frame[1] = 2
      frame[30] = 0xfeed
      frame.programCounter = 0x1000
      frame.stackPointer = 0x7000
      XCTAssertEqual(machine.takeException(&frame, cause: .systemCall), .systemCall)
      XCTAssertEqual(frame[0], 42)
      XCTAssertEqual(frame[30], 0xfeed)
      XCTAssertEqual(frame.programCounter, 0x1004)
      XCTAssertEqual(frame.stackPointer, 0x7000)
      XCTAssertEqual(maskedInHandler.values, [true])
      XCTAssertFalse(machine.interruptsMasked)
      XCTAssertEqual(interrupts.total, 1, "the return unmasks and delivers")
      XCTAssertEqual(machine.exceptionDepth, 0)
      XCTAssertEqual(machine.exceptionCount, 1)

      // A context that was masked resumes masked, with nothing delivered.
      _ = machine.maskInterrupts()
      machine.setExceptionHandler { frame, _, _ in
        XCTAssertTrue(frame.interruptsMasked)
        machine.sendReschedule(to: 0)
      }
      var kernel = HostedTrapFrame(origin: .kernel)
      XCTAssertEqual(machine.takeException(&kernel, cause: .breakpoint), .kernelPanic)
      XCTAssertTrue(machine.interruptsMasked)
      XCTAssertEqual(interrupts.total, 1)
      machine.restoreInterrupts(0)
      XCTAssertEqual(interrupts.total, 2)
    }
    var orphan = HostedTrapFrame(origin: .user)
    XCTAssertNil(machine.takeException(&orphan, cause: .systemCall), "no CPU, no exception")
    orphan[31] = 5
    orphan[-1] = 5
    XCTAssertEqual(orphan[31], 0)
    XCTAssertEqual(orphan[-1], 0)
  }

  func testNestingIsBoundedByTheStack() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1))
    let deepest = Flag()
    let refused = Recorder<HostedExceptionDisposition?>()
    machine.setExceptionHandler { _, _, _ in
      deepest.add()
      var nested = HostedTrapFrame(origin: .kernel)
      let depth = machine.exceptionDepth
      let result = machine.takeException(&nested, cause: .pageFault(address: 0, access: .write))
      if machine.exceptionOverflowCount != 0, refused.count == 0 {
        refused.append(result)
        XCTAssertEqual(depth, HostedMachine.maximumExceptionDepth)
      }
    }
    machine.run(cpu: 0) {
      var frame = HostedTrapFrame(origin: .user)
      machine.takeException(&frame, cause: .undefinedInstruction)
      XCTAssertEqual(deepest.total, UInt64(HostedMachine.maximumExceptionDepth), "the handler ran once per level")
      XCTAssertEqual(refused.values, [.kernelPanic])
      XCTAssertEqual(machine.exceptionOverflowCount, 1)
      XCTAssertEqual(machine.exceptionDepth, 0)
      // The stack is whole again afterwards.
      deepest.add(1000)
      machine.setExceptionHandler { _, _, _ in deepest.add() }
      machine.takeException(&frame, cause: .undefinedInstruction)
      XCTAssertEqual(machine.exceptionOverflowCount, 1)
    }
  }

  func testAHandlerThatBlocksResumesOnItsOwnStackDepth() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1))
    let home = Recorder<HostedMachineContext>()
    let depths = Recorder<Int>()
    machine.setExceptionHandler { _, _, _ in
      // The handler blocks: another thread runs on this CPU meanwhile.
      depths.append(machine.exceptionDepth)
      _ = machine.switchContext(to: home.values[1])
      depths.append(machine.exceptionDepth)
    }
    machine.run(cpu: 0) {
      let boot = machine.currentContext!
      home.append(boot)
      let other = HostedMachineContext(stack: HostedKernelStack()!) {
        depths.append(machine.exceptionDepth)
        return home.values[0]
      }!
      home.append(other)
      var frame = HostedTrapFrame(origin: .user)
      machine.takeException(&frame, cause: .systemCall)
      other.join()
      XCTAssertEqual(depths.values, [1, 0, 1], "the depth belongs to the stack, not the CPU")
      XCTAssertEqual(machine.exceptionDepth, 0)
    }
  }
}

final class ExceptionAndMemoryErrorBenchmarks: XCTestCase {
  private func nanosPerOperation(_ iterations: Int, _ body: () -> Void) -> Double {
    var best = Double.infinity
    for _ in 0..<5 {
      let start = hostMonotonicNanos()
      for _ in 0..<iterations { body() }
      best = min(best, Double(hostMonotonicNanos() - start) / Double(iterations))
    }
    return best
  }

  private func assertFlat(_ name: String, small: Double, large: Double) {
    print("benchmark \(name): small \(Int(small)) ns/op, large \(Int(large)) ns/op")
    XCTAssertLessThan(large, small * 8 + 2_000, "\(name) grows with size")
  }

  func testTakingAnExceptionDoesNotGrowWithMachineSize() throws {
    func measure(cpus: Int) throws -> Double {
      let machine = try XCTUnwrap(HostedMachine(cpuCount: cpus))
      machine.setExceptionHandler { frame, _, _ in frame[0] &+= 1 }
      return machine.run(cpu: cpus - 1) {
        var frame = HostedTrapFrame(origin: .user)
        return nanosPerOperation(200_000) { machine.takeException(&frame, cause: .systemCall) }
      }!
    }
    assertFlat(
      "exception round trip", small: try measure(cpus: 1),
      large: try measure(cpus: HostedMachine.maximumCPUCount))
  }

  /// Reporting, resolving and retiring an error must not depend on how many
  /// pages are mapped, how many were retired before or how many kernel
  /// ranges are declared.
  func testErrorHandlingDoesNotGrowWithMappedOrRetiredPages() throws {
    func measure(pages: Int) throws -> (report: Double, retire: Double, map: Double) {
      let machine = try XCTUnwrap(HostedMachine(cpuCount: 1))
      let space = HostedAddressSpace(machine: machine)
      let page = UInt(space.pageBytes)
      // Host addresses are only named, never touched: nothing reads through
      // these mappings.
      let host = UnsafeMutableRawPointer(bitPattern: UInt(1) << 40)!
      XCTAssertTrue(space.map(0x100000, host: host, pageCount: pages, access: .read))
      for index in 0..<(pages / 64) {
        XCTAssertTrue(
          machine.declareKernelMemory(host: host + (pages + index * 2) * Int(page), pageCount: 1))
      }
      var next: UInt = 0
      let report = nanosPerOperation(2_000) {
        machine.injectMemoryError(at: UInt(bitPattern: host) + next * page, severity: .corrected)
        _ = machine.resolveMemoryError(machine.takeMemoryErrorRecord()!, retirementThreshold: 1 << 40)
        next = (next + 1) % UInt(pages)
      }
      var victim: UInt = 0
      let retire = machine.run(cpu: 0) {
        nanosPerOperation(200) {
          _ = machine.retirePage(atHostAddress: UInt(bitPattern: host) + victim * page)
          victim += 1
        }
      }!
      var slot: UInt = 0
      let map = nanosPerOperation(2_000) {
        _ = space.map(0x4000_0000 + slot * page, host: host + Int((victim + slot) * page), pageCount: 1, access: .read)
        slot += 1
      }
      return (report, retire, map)
    }
    let small = try measure(pages: 4_096)
    let large = try measure(pages: 262_144)
    assertFlat("report+resolve corrected error", small: small.report, large: large.report)
    assertFlat("retire a mapped page", small: small.retire, large: large.retire)
    assertFlat("map with retired pages present", small: small.map, large: large.map)
  }

  func testAWidelySharedPageMapsAndUnmapsAtTheSameCost() throws {
    func measure(sharers: Int) throws -> Double {
      let machine = try XCTUnwrap(HostedMachine(cpuCount: 1))
      let space = HostedAddressSpace(machine: machine)
      let page = UInt(space.pageBytes)
      let host = UnsafeMutableRawPointer(bitPattern: UInt(1) << 40)!
      for index in 0..<UInt(sharers) {
        XCTAssertTrue(space.map(0x100000 + index * page, host: host, pageCount: 1, access: .read))
      }
      return nanosPerOperation(2_000) {
        _ = space.map(0x4000_0000, host: host, pageCount: 1, access: .read)
        _ = space.unmap(0x4000_0000, pageCount: 1)
      }
    }
    assertFlat("map+unmap of a shared page", small: try measure(sharers: 4), large: try measure(sharers: 100_000))
  }
}
