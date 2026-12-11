import Foundation
import Synchronization
import TarwinArchHostedMachine
import TarwinSync
import TarwinSyncHosted
import XCTest

private final class PageMemory: @unchecked Sendable {
  let base: UnsafeMutableRawPointer
  let pageBytes: Int

  init(pageBytes: Int) {
    self.pageBytes = pageBytes
    base = UnsafeMutableRawPointer.allocate(byteCount: pageBytes, alignment: pageBytes)
    base.initializeMemory(as: UInt8.self, repeating: 81, count: pageBytes)
  }

  deinit { base.deallocate() }
}

private func readByte(_ unit: HostedTranslationUnit, _ address: UInt64) -> UInt8? {
  var byte: UInt8 = 0
  return withUnsafeMutableBytes(of: &byte) { unit.copyIn(from: address, to: $0) } ? byte : nil
}

final class HostedTranslationShootdownTests: XCTestCase {
  private let user: UInt64 = 0x4000_0000
  private let identifier: UInt16 = 7

  /// A target CPU's cached translation survives a table edit exactly as
  /// hardware caching allows, and the non-broadcast shootdown is complete
  /// only after the remote CPU has invalidated its own cache through the
  /// machine's inter-processor delivery.
  func testNonBroadcastRangeShootdownInvalidatesRemoteCacheBeforeCompletion() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 2))
    let unit = try XCTUnwrap(HostedTranslationUnit(machine: machine, broadcast: false))
    let shootdown = try XCTUnwrap(HostedTranslationShootdown(machine: machine, unit: unit))
    let table = unit.makeTable()
    let memory = PageMemory(pageBytes: unit.pageBytes)
    XCTAssertTrue(table.map(user, host: memory.base, pageCount: 1, access: .read))

    let ready = Atomic<Bool>(false)
    let remoteLoaded = Atomic<Bool>(false)
    let done = Atomic<Bool>(false)
    let userAddress = user
    let remote = try XCTUnwrap(machine.start(cpu: 1) {
      machine.restoreInterrupts(0)
      let installed = unit.install(table, identifier: 7, flushLocal: true)
      remoteLoaded.store(installed && readByte(unit, userAddress) == 81, ordering: .releasing)
      ready.store(true, ordering: .releasing)
      while !done.load(ordering: .acquiring) {
        machine.waitForInterrupt()
      }
    })
    while !ready.load(ordering: .acquiring) {
      Thread.sleep(forTimeInterval: 0.0001)
    }
    XCTAssertTrue(remoteLoaded.load(ordering: .acquiring))

    var completed = false
    let entered: Void? = machine.run(cpu: 0) {
      machine.restoreInterrupts(0)
      XCTAssertTrue(unit.install(table, identifier: identifier, flushLocal: true))
      XCTAssertEqual(readByte(unit, user), 81)
      XCTAssertEqual(table.unmap(user, pageCount: 1), 1)
      XCTAssertEqual(unit.staleTranslationCount(cpu: 0), 1)
      XCTAssertEqual(unit.staleTranslationCount(cpu: 1), 1)

      let targets = [0, 1]
      let start = targets.withUnsafeBufferPointer { targetList in
        unsafe shootdown.beginRangeInvalidation(
          identifier: identifier, address: user, pageCount: 1,
          initiatingCpu: 0, targets: targetList)
      }
      switch start {
      case .complete:
        completed = unit.staleTranslationCount == 0
      case .pending(let ticket):
        var outcome = shootdown.completion()
        var attempts = 0
        while case .pending = outcome, attempts < 1_000 {
          Thread.sleep(forTimeInterval: 0.0001)
          outcome = shootdown.completion()
          attempts += 1
        }
        if case .complete(let completedTicket) = outcome {
          completed = completedTicket == ticket && unit.staleTranslationCount == 0
        }
      case .busy, .invalid, .failed:
        XCTFail("shootdown did not start: \(start)")
      }
    }
    XCTAssertEqual(entered != nil, true)
    done.store(true, ordering: .releasing)
    XCTAssertTrue(machine.sendReschedule(to: 1))
    remote.join()
    XCTAssertTrue(completed)
  }

  /// On broadcast hardware the machine operation itself is synchronous
  /// completion evidence: no remote call is needed even when the other
  /// target CPU is offline, and a stale cache entry disappears before the
  /// generation is reported complete.
  func testBroadcastIdentifierShootdownIsSynchronousCompletionEvidence() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 2))
    let unit = try XCTUnwrap(HostedTranslationUnit(machine: machine, broadcast: true))
    let shootdown = try XCTUnwrap(HostedTranslationShootdown(machine: machine, unit: unit))
    let table = unit.makeTable()
    let memory = PageMemory(pageBytes: unit.pageBytes)
    XCTAssertTrue(table.map(user, host: memory.base, pageCount: 1, access: .read))

    let remoteEntered: Void? = machine.run(cpu: 1) {
      machine.restoreInterrupts(0)
      XCTAssertTrue(unit.install(table, identifier: identifier, flushLocal: true))
      XCTAssertEqual(readByte(unit, user), 81)
    }
    XCTAssertEqual(remoteEntered != nil, true)

    let entered: Void? = machine.run(cpu: 0) {
      machine.restoreInterrupts(0)
      XCTAssertTrue(unit.install(table, identifier: identifier, flushLocal: true))
      XCTAssertEqual(readByte(unit, user), 81)
      XCTAssertEqual(table.unmap(user, pageCount: 1), 1)
      XCTAssertEqual(unit.staleTranslationCount, 2)

      let targets = [0, 1]
      let start = targets.withUnsafeBufferPointer { targetList in
        unsafe shootdown.beginIdentifierInvalidation(
          identifier: identifier, initiatingCpu: 0, targets: targetList)
      }
      guard case .complete = start else {
        XCTFail("broadcast invalidation was not synchronous completion evidence: \(start)")
        return
      }
      XCTAssertEqual(unit.staleTranslationCount, 0)
      XCTAssertEqual(shootdown.completion(), .idle)
    }
    XCTAssertEqual(entered != nil, true)
  }

  /// Interrupt-masking is not accidental completion evidence. A masked
  /// target leaves its generation pending; explicit abandonment admits a
  /// repair generation, and the repair is complete only after real target
  /// invalidation removes the stale cache entry.
  func testMaskedTargetCanBeAbandonedAndRepairCompletesInvalidation() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 2))
    let unit = try XCTUnwrap(HostedTranslationUnit(machine: machine, broadcast: false))
    let shootdown = try XCTUnwrap(HostedTranslationShootdown(machine: machine, unit: unit))
    let table = unit.makeTable()
    let memory = PageMemory(pageBytes: unit.pageBytes)
    XCTAssertTrue(table.map(user, host: memory.base, pageCount: 1, access: .read))

    let ready = Atomic<Bool>(false)
    let releaseService = Atomic<Bool>(false)
    let done = Atomic<Bool>(false)
    let userAddress = user
    let remote = try XCTUnwrap(machine.start(cpu: 1) {
      machine.restoreInterrupts(0)
      _ = unit.install(table, identifier: 7, flushLocal: true)
      _ = readByte(unit, userAddress)
      let interruptToken = machine.maskInterrupts()
      ready.store(true, ordering: .releasing)
      while !releaseService.load(ordering: .acquiring) {
        Thread.sleep(forTimeInterval: 0.0001)
      }
      machine.restoreInterrupts(interruptToken)
      while !done.load(ordering: .acquiring) {
        machine.waitForInterrupt()
      }
    })
    while !ready.load(ordering: .acquiring) {
      Thread.sleep(forTimeInterval: 0.0001)
    }

    var completed = false
    let entered: Void? = machine.run(cpu: 0) {
      machine.restoreInterrupts(0)
      XCTAssertTrue(unit.install(table, identifier: identifier, flushLocal: true))
      XCTAssertEqual(readByte(unit, user), 81)
      XCTAssertEqual(table.unmap(user, pageCount: 1), 1)

      let targets = [0, 1]
      let start = targets.withUnsafeBufferPointer { targetList in
        unsafe shootdown.beginRangeInvalidation(
          identifier: identifier, address: user, pageCount: 1,
          initiatingCpu: 0, targets: targetList)
      }
      guard case .pending(let ticket) = start else {
        XCTFail("masked target was not pending evidence: \(start)")
        return
      }
      XCTAssertEqual(
        shootdown.abandon(), .abandoned(ticket: ticket, unacknowledged: 1),
        "exactly the masked remote target is missing from the pre-withdrawal snapshot")
      releaseService.store(true, ordering: .releasing)

      let repair = targets.withUnsafeBufferPointer { targetList in
        unsafe shootdown.beginRangeInvalidation(
          identifier: identifier, address: user, pageCount: 1,
          initiatingCpu: 0, targets: targetList)
      }
      switch repair {
      case .complete:
        completed = unit.staleTranslationCount == 0
      case .pending(let repairTicket):
        var outcome = shootdown.completion()
        var attempts = 0
        while case .pending = outcome, attempts < 1_000 {
          Thread.sleep(forTimeInterval: 0.0001)
          outcome = shootdown.completion()
          attempts += 1
        }
        if case .complete(let completedTicket) = outcome {
          completed = completedTicket == repairTicket && unit.staleTranslationCount == 0
        }
      case .busy, .invalid, .failed:
        XCTFail("repair did not start: \(repair)")
      }
    }
    XCTAssertEqual(entered != nil, true)
    done.store(true, ordering: .releasing)
    XCTAssertTrue(machine.sendReschedule(to: 1))
    remote.join()
    XCTAssertTrue(completed)
  }

  /// Architectural input is validated before a generation is reserved: a
  /// misaligned range or unknown identifier neither invalidates a cache nor
  /// disturbs the coordinator, so the correctly formed operation that follows
  /// still starts and produces exact completion evidence.
  func testMalformedInvalidationIsRejectedBeforeStartingGeneration() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1))
    let unit = try XCTUnwrap(
      HostedTranslationUnit(machine: machine, identifierBits: 2, broadcast: false))
    let shootdown = try XCTUnwrap(HostedTranslationShootdown(machine: machine, unit: unit))
    let table = unit.makeTable()
    let memory = PageMemory(pageBytes: unit.pageBytes)
    XCTAssertTrue(table.map(user, host: memory.base, pageCount: 1, access: .read))

    let entered: Void? = machine.run(cpu: 0) {
      machine.restoreInterrupts(0)
      XCTAssertTrue(unit.install(table, identifier: 1, flushLocal: true))
      XCTAssertEqual(readByte(unit, user), 81)
      XCTAssertEqual(table.unmap(user, pageCount: 1), 1)
      XCTAssertEqual(unit.staleTranslationCount, 1)

      let targets = [0]
      let misaligned = targets.withUnsafeBufferPointer { targetList in
        unsafe shootdown.beginRangeInvalidation(
          identifier: 1, address: user + 1, pageCount: 1,
          initiatingCpu: 0, targets: targetList)
      }
      XCTAssertEqual(misaligned, .invalid)
      let unknownIdentifier = targets.withUnsafeBufferPointer { targetList in
        unsafe shootdown.beginIdentifierInvalidation(
          identifier: 7, initiatingCpu: 0, targets: targetList)
      }
      XCTAssertEqual(unknownIdentifier, .invalid)
      XCTAssertEqual(unit.staleTranslationCount, 1)
      XCTAssertEqual(shootdown.completion(), .idle)

      var pauses = 0
      let valid = targets.withUnsafeBufferPointer { targetList in
        unsafe shootdown.beginRangeInvalidation(
          pause: { pauses += 1 },
          identifier: 1, address: user, pageCount: 1,
          initiatingCpu: 0, targets: targetList)
      }
      guard case .complete = valid else {
        XCTFail("valid invalidation did not complete: \(valid)")
        return
      }
      XCTAssertEqual(pauses, 0, "an uncontended hosted shootdown fast path remains silent")
      XCTAssertEqual(unit.staleTranslationCount, 0)
    }
    XCTAssertEqual(entered != nil, true)
  }

  /// An offline target cannot accept inter-processor service. Delivery
  /// failure is explicit and unpublished rather than completion evidence, and
  /// the reservation is released so a generation over only reachable targets
  /// can complete afterwards.
  func testOfflineTargetFailsClosedAndAdmitsReachableRepair() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 2))
    let unit = try XCTUnwrap(HostedTranslationUnit(machine: machine, broadcast: false))
    let shootdown = try XCTUnwrap(HostedTranslationShootdown(machine: machine, unit: unit))
    let table = unit.makeTable()
    let memory = PageMemory(pageBytes: unit.pageBytes)
    XCTAssertTrue(table.map(user, host: memory.base, pageCount: 1, access: .read))

    let entered: Void? = machine.run(cpu: 0) {
      machine.restoreInterrupts(0)
      XCTAssertTrue(unit.install(table, identifier: identifier, flushLocal: true))
      XCTAssertEqual(readByte(unit, user), 81)
      XCTAssertEqual(table.unmap(user, pageCount: 1), 1)
      XCTAssertEqual(unit.staleTranslationCount, 1)

      let unreachable = [0, 1]
      let failed = unreachable.withUnsafeBufferPointer { targetList in
        unsafe shootdown.beginRangeInvalidation(
          identifier: identifier, address: user, pageCount: 1,
          initiatingCpu: 0, targets: targetList)
      }
      XCTAssertEqual(failed, .failed)
      // Failure is not a rollback promise: the initiating CPU's local
      // invalidation has already happened, but without completion evidence
      // the memory owner still cannot reuse backing for the generation.
      XCTAssertEqual(unit.staleTranslationCount, 0)
      XCTAssertEqual(shootdown.completion(), .idle)

      let reachable = [0]
      let repair = reachable.withUnsafeBufferPointer { targetList in
        unsafe shootdown.beginRangeInvalidation(
          identifier: identifier, address: user, pageCount: 1,
          initiatingCpu: 0, targets: targetList)
      }
      guard case .complete = repair else {
        XCTFail("reachable repair did not complete: \(repair)")
        return
      }
      XCTAssertEqual(unit.staleTranslationCount, 0)
    }
    XCTAssertEqual(entered != nil, true)
  }

  /// The binding is exact machine ownership: a translation unit cannot be
  /// composed through another machine's CPU table or interrupt delivery.
  func testUnitFromAnotherMachineIsRejected() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1))
    let other = try XCTUnwrap(HostedMachine(cpuCount: 1))
    let unit = try XCTUnwrap(HostedTranslationUnit(machine: machine, broadcast: false))
    XCTAssertNil(HostedTranslationShootdown(machine: other, unit: unit))
  }
}
