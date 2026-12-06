import TarwinArchHostedMachine
import TarwinMM
import XCTest

@testable import TarwinArchHostedMM

/// Whole host pages for a translation test; page `n` is filled with `n + 1`.
private final class InvalidationPages: @unchecked Sendable {
  let base: UnsafeMutableRawPointer
  let pageBytes: Int

  init(_ count: Int, pageBytes: Int) {
    self.pageBytes = pageBytes
    base = UnsafeMutableRawPointer.allocate(byteCount: count * pageBytes, alignment: pageBytes)
    for index in 0..<count {
      (base + index * pageBytes).initializeMemory(
        as: UInt8.self, repeating: UInt8(index + 1), count: pageBytes)
    }
  }

  deinit { base.deallocate() }

  func page(_ index: Int) -> UnsafeMutableRawPointer { base + index * pageBytes }
  func byte(_ index: Int) -> UInt8 { page(index).load(as: UInt8.self) }
}

/// A tiny caller-owned table-frame source over the test's synthetic physical
/// range. The range maps one-to-one onto one aligned allocation, which is
/// the direct map the production table-memory generic reads and writes.
private struct HostedTableFrames: TableFrameSource {
  var next: UInt64
  let end: UInt64

  mutating func allocateTableFrame() -> UInt64? {
    guard next < end else { return nil }
    defer { next += 4096 }
    return next
  }

  mutating func releaseTableFrame(_ physical: UInt64) {}
}

/// A lock-protected edge count for CPUs caching concurrently in the
/// broadcastless remote-call test.
private final class InvalidationFlag: @unchecked Sendable {
  private let lock = NSLock()
  private var value = 0
  private var stopped = false

  func add() {
    lock.lock()
    value += 1
    lock.unlock()
  }

  var total: Int {
    lock.lock()
    defer { lock.unlock() }
    return value
  }

  func stop() {
    lock.lock()
    stopped = true
    lock.unlock()
  }

  var isStopped: Bool {
    lock.lock()
    defer { lock.unlock() }
    return stopped
  }
}

/// Tarwin §13.1 and §18.3 through tarwin-mm's `TranslationInvalidator`:
/// the hosted machine's own cached translations decide whether the port
/// completed, not a simulated cache beside it.
final class UserInvalidationTests: XCTestCase {
  private let user: UInt64 = 0x4000_0000

  private func load(_ unit: HostedTranslationUnit, _ address: UInt64) -> UInt8? {
    var byte: UInt8 = 0
    return withUnsafeMutableBytes(of: &byte) { unit.copyIn(from: address, to: $0) } ? byte : nil
  }

  private func machineAndUnit(
    cpus: Int = 2, broadcast: Bool = true, identifierBits: Int = 16
  ) throws -> (HostedMachine, HostedTranslationUnit) {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: cpus, counter: .manual(start: 0)))
    let unit = try XCTUnwrap(
      HostedTranslationUnit(machine: machine, identifierBits: identifierBits, broadcast: broadcast))
    return (machine, unit)
  }

  /// Cache two pages on two CPUs, unmap one, and invalidate only that page
  /// through the tarwin-mm port. The exact range leaves the other
  /// translation cached while the removed page faults again on both CPUs.
  func testAnExactRangeRemovesOnlyThatRangeFromEveryHostedCPU() throws {
    let (machine, unit) = try machineAndUnit()
    let memory = InvalidationPages(2, pageBytes: unit.pageBytes)
    let page = UInt64(unit.pageBytes)
    let table = unit.makeTable()
    XCTAssertTrue(table.map(user, host: memory.page(0), pageCount: 1, access: .read))
    XCTAssertTrue(table.map(user + page, host: memory.page(1), pageCount: 1, access: .read))
    for cpu in 0..<machine.cpuCount {
      machine.run(cpu: cpu) {
        XCTAssertTrue(unit.install(table, identifier: 7))
        XCTAssertEqual(load(unit, user), 1)
        XCTAssertEqual(load(unit, user + page), 2)
      }
    }

    XCTAssertEqual(table.unmap(user, pageCount: 1), 1)
    XCTAssertEqual(unit.staleTranslationCount, machine.cpuCount)
    var invalidator = try XCTUnwrap(HostedUserInvalidator(unit: unit, identifier: 7))
    invalidator.invalidate(base: user, size: page, tables: false)
    XCTAssertTrue(invalidator.intact)
    XCTAssertEqual(unit.staleTranslationCount, 0)

    for cpu in 0..<machine.cpuCount {
      machine.run(cpu: cpu) {
        XCTAssertNil(load(unit, user), "the exact page is gone on cpu \(cpu)")
        XCTAssertEqual(load(unit, user + page), 2, "the neighbor stays cached on cpu \(cpu)")
      }
    }
  }

  /// A range that cannot be the architecture's exact page form must widen
  /// to the whole identifier. The evidence is behavioral: both the named
  /// page and a page outside any honest interpretation of the malformed
  /// range are gone, so nothing stale can survive by escaping arithmetic.
  func testAMalformedRangeWidensToTheWholeAddressSpace() throws {
    let (machine, unit) = try machineAndUnit()
    let memory = InvalidationPages(2, pageBytes: unit.pageBytes)
    let page = UInt64(unit.pageBytes)
    let table = unit.makeTable()
    XCTAssertTrue(table.map(user, host: memory.page(0), pageCount: 1, access: .read))
    XCTAssertTrue(table.map(user + page, host: memory.page(1), pageCount: 1, access: .read))
    machine.run(cpu: 0) {
      XCTAssertTrue(unit.install(table, identifier: 3))
      XCTAssertEqual(load(unit, user), 1)
      XCTAssertEqual(load(unit, user + page), 2)
    }
    XCTAssertEqual(table.unmap(user, pageCount: 2), 2)
    XCTAssertEqual(unit.staleTranslationCount, 2)

    var invalidator = try XCTUnwrap(HostedUserInvalidator(unit: unit, identifier: 3))
    machine.run(cpu: 0) {
      invalidator.invalidate(base: user + 1, size: page, tables: true)
    }
    XCTAssertTrue(invalidator.intact)
    XCTAssertEqual(unit.staleTranslationCount, 0)
    machine.run(cpu: 0) {
      XCTAssertNil(load(unit, user))
      XCTAssertNil(load(unit, user + page))
    }
  }

  /// A page-aligned range crossing the hosted user boundary is not exact
  /// even though both ends are page arithmetic. The part below the boundary
  /// is real user memory, so the port must widen rather than accepting the
  /// machine's exact-range refusal as success.
  func testARangeCrossingTheUserBoundaryWidensToTheWholeAddressSpace() throws {
    let (machine, unit) = try machineAndUnit()
    let memory = InvalidationPages(2, pageBytes: unit.pageBytes)
    let page = UInt64(unit.pageBytes)
    let boundary = UInt64(HostedAddressSpace.userLimit) - page
    let table = unit.makeTable()
    XCTAssertTrue(table.map(boundary, host: memory.page(0), pageCount: 1, access: .read))
    XCTAssertTrue(table.map(user, host: memory.page(1), pageCount: 1, access: .read))
    machine.run(cpu: 0) {
      XCTAssertTrue(unit.install(table, identifier: 4))
      XCTAssertEqual(load(unit, boundary), 1)
      XCTAssertEqual(load(unit, user), 2)
    }
    XCTAssertEqual(table.unmap(boundary, pageCount: 1), 1)
    XCTAssertEqual(table.unmap(user, pageCount: 1), 1)
    XCTAssertEqual(unit.staleTranslationCount, 2)

    var invalidator = try XCTUnwrap(HostedUserInvalidator(unit: unit, identifier: 4))
    machine.run(cpu: 0) {
      invalidator.invalidate(base: boundary, size: 2 * page, tables: false)
    }
    XCTAssertTrue(invalidator.intact)
    XCTAssertEqual(unit.staleTranslationCount, 0)
    machine.run(cpu: 0) {
      XCTAssertNil(load(unit, boundary), "the inside half of the crossing range is gone")
      XCTAssertNil(load(unit, user), "the widened identifier invalidation removes unrelated stale entries")
    }
  }

  /// Without broadcast invalidation the port uses the hosted machine's
  /// remote-call interrupt and waits for every online CPU. The test keeps
  /// three secondary CPUs cache-and-waiting, withdraws the mapping, then
  /// invalidates from CPU zero. No CPU may still reach the unmapped page
  /// when the port returns.
  func testABroadcastlessUnitCompletesThroughTheHostedRemoteCallPath() throws {
    let (machine, unit) = try machineAndUnit(cpus: 4, broadcast: false)
    let memory = InvalidationPages(1, pageBytes: unit.pageBytes)
    let table = unit.makeTable()
    XCTAssertTrue(table.map(user, host: memory.page(0), pageCount: 1, access: .read))
    let cached = InvalidationFlag()
    let done = InvalidationFlag()
    let address = user
    let threads = try (1..<machine.cpuCount).map { cpu in
      try XCTUnwrap(machine.start(cpu: cpu) {
        _ = unit.install(table, identifier: 5)
        var byte: UInt8 = 0
        if withUnsafeMutableBytes(of: &byte, { unit.copyIn(from: address, to: $0) }) { cached.add() }
        machine.restoreInterrupts(0)
        while !done.isStopped { machine.waitForInterrupt() }
      })
    }
    while cached.total < machine.cpuCount - 1 { sched_yield() }

    var invalidator = try XCTUnwrap(HostedUserInvalidator(unit: unit, identifier: 5))
    machine.run(cpu: 0) {
      XCTAssertTrue(unit.install(table, identifier: 5))
      XCTAssertEqual(load(unit, user), 1)
      XCTAssertEqual(table.unmap(user, pageCount: 1), 1)
      XCTAssertEqual(unit.staleTranslationCount, machine.cpuCount)
      invalidator.invalidate(base: user, size: UInt64(unit.pageBytes), tables: false)
    }

    XCTAssertTrue(invalidator.intact)
    XCTAssertEqual(unit.staleTranslationCount, 0)
    machine.run(cpu: 0) { XCTAssertNil(load(unit, user)) }
    done.stop()
    for cpu in 0..<machine.cpuCount { machine.sendReschedule(to: cpu) }
    threads.forEach { $0.join() }
  }

  /// A caller outside the hosted machine cannot prove even the remote-call
  /// completion on a broadcastless unit. The port reports the machine's
  /// refusal exactly once through `intact`; it does not fabricate success
  /// from a local flush or silently clear the evidence.
  func testABroadcastlessInvalidationOffTheMachineIsTerminalEvidence() throws {
    let (_, unit) = try machineAndUnit(cpus: 2, broadcast: false, identifierBits: 2)
    let memory = InvalidationPages(1, pageBytes: unit.pageBytes)
    let table = unit.makeTable()
    XCTAssertTrue(table.map(user, host: memory.page(0), pageCount: 1, access: .read))

    var invalidator = try XCTUnwrap(HostedUserInvalidator(unit: unit, identifier: 2))
    invalidator.invalidate(base: user, size: UInt64(unit.pageBytes), tables: false)
    XCTAssertFalse(invalidator.intact)
    invalidator.invalidate(base: user, size: 0, tables: false)
    XCTAssertFalse(invalidator.intact, "terminal cache evidence never becomes intact again")
    XCTAssertNil(HostedUserInvalidator(unit: unit, identifier: UInt16(unit.identifierCount)))
  }

  /// The invalidator composes with tarwin-mm's production table-memory
  /// generic rather than only standing beside it. Table frames really are
  /// cleared and written through the direct map here; the invalidation call
  /// reaches the hosted port as the table memory's one architecture operation.
  func testThePortComposesWithTarwinMMTableMemory() throws {
    let (machine, unit) = try machineAndUnit()
    typealias Memory = DirectMapTableMemory<
      HostedTableFrames, DirectMapEntryWriter, HostedUserInvalidator
    >
    let frameBytes = 4096
    let frameCount = 2
    let physicalBase: UInt64 = 0x8000_0000
    let physicalEnd = physicalBase + UInt64(frameCount * frameBytes)
    let ram = UnsafeMutableRawPointer.allocate(byteCount: frameCount * frameBytes, alignment: frameBytes)
    defer { ram.deallocate() }
    ram.initializeMemory(as: UInt8.self, repeating: 0xd7, count: frameCount * frameBytes)
    let invalidator = try XCTUnwrap(HostedUserInvalidator(unit: unit, identifier: 1))
    guard
      var memory = unsafe Memory(
        frames: HostedTableFrames(next: physicalBase, end: physicalEnd),
        writer: DirectMapEntryWriter(), invalidator: invalidator,
        directMapBase: UInt(bitPattern: ram), physicalBase: physicalBase,
        physicalEnd: physicalEnd, pageShift: 12, indexBits: 9)
    else {
      XCTFail("direct-map table memory")
      return
    }

    let table = try XCTUnwrap(memory.allocateTable())
    XCTAssertEqual(table, physicalBase)
    XCTAssertEqual(memory.liveTables, 1)
    XCTAssertEqual(memory.load(table: table, index: 3), 0, "the frame was cleared before use")
    XCTAssertTrue(memory.store(table: table, index: 3, depth: 0, entry: 0x9000_0000_0000_0001))
    XCTAssertEqual(memory.load(table: table, index: 3), 0x9000_0000_0000_0001)

    machine.run(cpu: 0) {
      memory.invalidate(base: user, size: UInt64(unit.pageBytes), tables: true)
    }
    XCTAssertEqual(memory.invalidations, 1)
    XCTAssertTrue(memory.invalidator.intact)
    memory.releaseTable(table)
    XCTAssertEqual(memory.liveTables, 0)
  }
}
