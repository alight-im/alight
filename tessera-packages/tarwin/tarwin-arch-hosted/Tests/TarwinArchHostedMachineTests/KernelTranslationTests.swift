import KCore
import XCTest

@testable import TarwinArchHostedMachine

/// Whole host pages for a test; page `n` is filled with `n + 1`.
private final class NumberedPages: @unchecked Sendable {
  let base: UnsafeMutableRawPointer
  let pageBytes = hostPageBytes()
  init(_ count: Int) {
    base = UnsafeMutableRawPointer.allocate(byteCount: count * pageBytes, alignment: pageBytes)
    for index in 0..<count {
      (base + index * pageBytes).initializeMemory(as: UInt8.self, repeating: UInt8(index + 1), count: pageBytes)
    }
  }
  deinit { base.deallocate() }
  func page(_ index: Int) -> UnsafeMutableRawPointer { base + index * pageBytes }
  func byte(_ index: Int) -> UInt8 { page(index).load(as: UInt8.self) }
}

final class KernelTranslationTests: XCTestCase {
  private let user: UInt64 = 0x4000_0000

  private func load(_ unit: HostedTranslationUnit, _ address: UInt64) -> UInt8? {
    var byte: UInt8 = 0
    return withUnsafeMutableBytes(of: &byte) { unit.copyIn(from: address, to: $0) } ? byte : nil
  }

  private func store(_ unit: HostedTranslationUnit, _ value: UInt8, _ address: UInt64) -> Bool {
    withUnsafeBytes(of: value) { unit.copyOut($0, to: address) }
  }

  /// Secondary CPUs that take interrupts until `done`.
  private func idlers(_ machine: HostedMachine, done: Flag) throws -> [HostedCPUThread] {
    try (1..<machine.cpuCount).map { cpu in
      try XCTUnwrap(machine.start(cpu: cpu) {
        machine.restoreInterrupts(0)
        while !done.isSet { machine.waitForInterrupt() }
      })
    }
  }

  private func finish(_ machine: HostedMachine, _ threads: [HostedCPUThread], done: Flag) {
    done.set()
    for cpu in 0..<machine.cpuCount { machine.sendReschedule(to: cpu) }
    threads.forEach { $0.join() }
  }

  func testSwitchingBetweenIdentifiersFlushesNothing() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1))
    let unit = try XCTUnwrap(HostedTranslationUnit(machine: machine))
    let memory = NumberedPages(2)
    let first = unit.makeTable()
    let second = unit.makeTable()
    XCTAssertTrue(first.map(user, host: memory.page(0), pageCount: 1, access: [.read, .write]))
    XCTAssertTrue(second.map(user, host: memory.page(1), pageCount: 1, access: .read))
    XCTAssertNil(load(unit, user), "no CPU")
    machine.run(cpu: 0) {
      XCTAssertNil(load(unit, user), "nothing installed")
      XCTAssertTrue(unit.install(first, identifier: 1))
      XCTAssertEqual(load(unit, user), 1)
      XCTAssertTrue(unit.install(second, identifier: 2))
      XCTAssertEqual(load(unit, user), 2)
      XCTAssertFalse(store(unit, 9, user), "read-only there")
      let before = unit.translationCacheCounts
      XCTAssertTrue(unit.install(first, identifier: 1))
      XCTAssertEqual(load(unit, user), 1)
      XCTAssertTrue(unit.install(second, identifier: 2))
      XCTAssertEqual(load(unit, user), 2)
      let after = unit.translationCacheCounts
      XCTAssertEqual(after.misses, before.misses, "both were still cached")
      XCTAssertEqual(after.hits, before.hits + 2)
      XCTAssertTrue(unit.install(nil, identifier: 0))
      XCTAssertNil(load(unit, user))
    }
  }

  func testACopyCrossesPagesAndWritesNothingWhenAnyByteIsRefused() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1))
    let unit = try XCTUnwrap(HostedTranslationUnit(machine: machine))
    let page = UInt64(unit.pageBytes)
    let memory = NumberedPages(3)
    let table = unit.makeTable()
    XCTAssertTrue(table.map(user, host: memory.page(2), pageCount: 1, access: [.read, .write]))
    XCTAssertTrue(table.map(user + page, host: memory.page(0), pageCount: 1, access: [.read, .write]))
    XCTAssertTrue(table.map(user + 2 * page, host: memory.page(1), pageCount: 1, access: .read))
    machine.run(cpu: 0) {
      XCTAssertTrue(unit.install(table, identifier: 0))
      var bytes = [UInt8](repeating: 0, count: 4)
      XCTAssertTrue(bytes.withUnsafeMutableBytes { unit.copyIn(from: user + page - 2, to: $0) })
      XCTAssertEqual(bytes, [3, 3, 1, 1])
      XCTAssertTrue(([7, 8] as [UInt8]).withUnsafeBytes { unit.copyOut($0, to: user + page - 1) })
      XCTAssertEqual(memory.page(2).load(fromByteOffset: unit.pageBytes - 1, as: UInt8.self), 7)
      XCTAssertEqual(memory.byte(0), 8)
      // The second byte lands on the read-only page: the first is not written.
      XCTAssertFalse(([5, 6] as [UInt8]).withUnsafeBytes { unit.copyOut($0, to: user + 2 * page - 1) })
      XCTAssertEqual(memory.page(0).load(fromByteOffset: unit.pageBytes - 1, as: UInt8.self), 1)
      XCTAssertFalse(bytes.withUnsafeMutableBytes { unit.copyIn(from: user + 3 * page - 2, to: $0) })
      XCTAssertFalse(bytes.withUnsafeMutableBytes { unit.copyIn(from: UInt64.max - 1, to: $0) })
      XCTAssertFalse(
        bytes.withUnsafeMutableBytes { unit.copyIn(from: UInt64(HostedAddressSpace.userLimit) - 2, to: $0) })
    }
  }

  func testAnUnmappedPageStaysReachableOnEachCPUThatCachedItUntilThatCPUInvalidates() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 3))
    let unit = try XCTUnwrap(HostedTranslationUnit(machine: machine))
    let memory = NumberedPages(1)
    let table = unit.makeTable()
    XCTAssertTrue(table.map(user, host: memory.page(0), pageCount: 1, access: [.read, .write]))
    // CPUs 0 and 1 cache the page, having stored to it; CPU 2 never
    // touches it.
    for cpu in 0..<3 {
      machine.run(cpu: cpu) {
        XCTAssertTrue(unit.install(table, identifier: 5))
        if cpu < 2 { XCTAssertTrue(store(unit, 1, user)) }
      }
    }
    XCTAssertEqual(table.unmap(user, pageCount: 1), 1)
    XCTAssertEqual(unit.staleTranslationCount(cpu: 0), 1)
    XCTAssertEqual(unit.staleTranslationCount(cpu: 1), 1)
    XCTAssertEqual(unit.staleTranslationCount(cpu: 2), 0)
    machine.run(cpu: 2) { XCTAssertNil(load(unit, user)) }
    machine.run(cpu: 0) {
      XCTAssertTrue(store(unit, 0x77, user), "still cached here")
      XCTAssertTrue(unit.invalidateLocal(identifier: 4, address: user, pageCount: 1))
      XCTAssertEqual(load(unit, user), 0x77, "another identifier's invalidation")
      XCTAssertTrue(unit.invalidateLocal(identifier: 5, address: user, pageCount: 1))
      XCTAssertNil(load(unit, user))
    }
    XCTAssertEqual(memory.byte(0), 0x77)
    XCTAssertEqual(unit.staleTranslationCount, 1)
    machine.run(cpu: 1) { XCTAssertEqual(load(unit, user), 0x77, "the other CPU was not told") }
    XCTAssertTrue(unit.invalidateBroadcast(identifier: 5, address: user, pageCount: 1))
    XCTAssertEqual(unit.staleTranslationCount, 0)
    machine.run(cpu: 1) { XCTAssertNil(load(unit, user)) }
  }

  func testWithoutBroadcastTheKernelReachesTheOtherCPUsItself() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 4))
    let unit = try XCTUnwrap(HostedTranslationUnit(machine: machine, broadcast: false))
    let memory = NumberedPages(1)
    let table = unit.makeTable()
    XCTAssertTrue(table.map(user, host: memory.page(0), pageCount: 1, access: .read))
    let address = user
    let done = Flag()
    let cached = Flag()
    let threads = try (1..<4).map { cpu in
      try XCTUnwrap(machine.start(cpu: cpu) {
        unit.install(table, identifier: 3)
        var byte: UInt8 = 0
        if withUnsafeMutableBytes(of: &byte, { unit.copyIn(from: address, to: $0) }) { cached.add() }
        machine.restoreInterrupts(0)
        while !done.isSet { machine.waitForInterrupt() }
      })
    }
    while cached.total < 3 { sched_yield() }
    machine.run(cpu: 0) {
      machine.restoreInterrupts(0)
      XCTAssertTrue(unit.install(table, identifier: 3))
      XCTAssertEqual(load(unit, user), 1)
      XCTAssertEqual(table.unmap(user, pageCount: 1), 1)
      XCTAssertEqual(unit.staleTranslationCount, 4)
      XCTAssertFalse(unit.invalidateBroadcast(identifier: 3, address: user, pageCount: 1))
      XCTAssertFalse(unit.invalidateBroadcast(identifier: 3))
      XCTAssertEqual(unit.staleTranslationCount, 4)
      let ran = machine.remoteCallAll(wait: true) { _ in
        unit.invalidateLocal(identifier: 3, address: address, pageCount: 1)
      }
      XCTAssertEqual(ran, 4)
      XCTAssertEqual(unit.staleTranslationCount, 0)
    }
    finish(machine, threads, done: done)
  }

  func testAReusedIdentifierReachesTheOldSpaceUnlessTheCPUFlushes() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1))
    let unit = try XCTUnwrap(HostedTranslationUnit(machine: machine, identifierBits: 2))
    XCTAssertEqual(unit.identifierCount, 4)
    let memory = NumberedPages(2)
    let old = unit.makeTable()
    let new = unit.makeTable()
    XCTAssertTrue(old.map(user, host: memory.page(0), pageCount: 1, access: .read))
    XCTAssertTrue(new.map(user, host: memory.page(1), pageCount: 1, access: .read))
    machine.run(cpu: 0) {
      XCTAssertFalse(unit.install(old, identifier: 4), "the unit has four identifiers")
      XCTAssertTrue(unit.install(old, identifier: 3))
      XCTAssertEqual(load(unit, user), 1)
      XCTAssertTrue(unit.install(new, identifier: 3))
      XCTAssertEqual(load(unit, user), 1, "the old space's page under the reused identifier")
      XCTAssertTrue(unit.install(new, identifier: 3, flushLocal: true))
      XCTAssertEqual(load(unit, user), 2)
      // Dropping one identifier leaves the others' translations.
      XCTAssertTrue(unit.install(old, identifier: 1))
      XCTAssertEqual(load(unit, user), 1)
      XCTAssertTrue(unit.invalidateLocal(identifier: 3))
      old.removeAll()
      XCTAssertEqual(unit.staleTranslationCount(cpu: 0), 1)
      XCTAssertEqual(load(unit, user), 1, "identifier 1 is still cached")
      XCTAssertTrue(unit.invalidateLocalAll())
      XCTAssertNil(load(unit, user))
      XCTAssertEqual(unit.staleTranslationCount(cpu: 0), 0)
    }
  }

  func testRemovedAccessLastsUntilInvalidationAndAddedAccessIsFoundAtOnce() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1))
    let unit = try XCTUnwrap(HostedTranslationUnit(machine: machine))
    let memory = NumberedPages(1)
    let table = unit.makeTable()
    XCTAssertTrue(table.map(user, host: memory.page(0), pageCount: 1, access: [.read, .write]))
    XCTAssertFalse(table.map(user, host: memory.page(0), pageCount: 1, access: .read), "already mapped")
    XCTAssertFalse(table.protect(user, pageCount: 2, access: .read), "the second page is not mapped")
    machine.run(cpu: 0) {
      XCTAssertTrue(unit.install(table, identifier: 0))
      XCTAssertTrue(store(unit, 0x10, user))
      XCTAssertTrue(table.protect(user, pageCount: 1, access: .read))
      XCTAssertEqual(unit.staleTranslationCount(cpu: 0), 1)
      XCTAssertTrue(store(unit, 0x11, user), "the cached translation still allows it")
      XCTAssertTrue(unit.invalidateLocal(identifier: 0, address: user, pageCount: 1))
      XCTAssertFalse(store(unit, 0x12, user))
      XCTAssertEqual(load(unit, user), 0x11)
      // The cache now says read-only; the tables are read again for a store.
      XCTAssertTrue(table.protect(user, pageCount: 1, access: [.read, .write]))
      XCTAssertTrue(store(unit, 0x13, user))
      XCTAssertEqual(memory.byte(0), 0x13)
    }
  }

  func testKcoreIdentifierGenerationsKeepEverySpaceApartOnAUnitWithFewIdentifiers() throws {
    let spaces = 9
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1))
    let unit = try XCTUnwrap(HostedTranslationUnit(machine: machine, identifierBits: 2))
    let memory = NumberedPages(spaces)
    let tables = (0..<spaces).map { index -> HostedTranslationTable in
      let table = unit.makeTable()
      XCTAssertTrue(table.map(user, host: memory.page(index), pageCount: 1, access: .read))
      return table
    }
    let words = ContextIDGenerations.bitmapWords(capacity: unit.identifierCount)
    let bits = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: words)
    let processors = UnsafeMutablePointer<ContextIDProcessorState>.allocate(capacity: 1)
    let contexts = UnsafeMutablePointer<KernelContextID>.allocate(capacity: spaces)
    processors.initialize(to: ContextIDProcessorState())
    for index in 0..<spaces { (contexts + index).initialize(to: KernelContextID()) }
    defer {
      contexts.deinitialize(count: spaces)
      contexts.deallocate()
      processors.deinitialize(count: 1)
      processors.deallocate()
      bits.deallocate()
    }
    guard
      let allocator = ContextIDGenerations(
        bits: bits, processors: processors, processorCount: 1, capacity: unit.identifierCount)
    else { return XCTFail("no allocator") }

    machine.run(cpu: 0) {
      // Honouring the allocator's flush, every space reads its own page.
      var flushes = 0
      for round in 0..<200 {
        let index = (round * 5) % spaces
        let assignment = allocator.assign(contexts[index], cpu: 0, pause: {})
        if assignment.flushLocal { flushes += 1 }
        XCTAssertTrue(
          unit.install(tables[index], identifier: assignment.identifier, flushLocal: assignment.flushLocal))
        XCTAssertEqual(load(unit, user), UInt8(index + 1))
      }
      XCTAssertGreaterThan(flushes, 0, "nine spaces do not fit in four identifiers")

      // Ignoring it, some space reads another's.
      var wrong = 0
      for round in 0..<200 {
        let index = (round * 5) % spaces
        let assignment = allocator.assign(contexts[index], cpu: 0, pause: {})
        XCTAssertTrue(unit.install(tables[index], identifier: assignment.identifier))
        if load(unit, user) != UInt8(index + 1) { wrong += 1 }
      }
      XCTAssertGreaterThan(wrong, 0)
    }
  }

  func testGeometryTheUnitCannotHaveIsRefused() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1))
    XCTAssertNil(HostedTranslationUnit(machine: machine, identifierBits: 0))
    XCTAssertNil(HostedTranslationUnit(machine: machine, identifierBits: 17))
    XCTAssertNil(HostedTranslationUnit(machine: machine, cacheEntries: 100))
    let unit = try XCTUnwrap(HostedTranslationUnit(machine: machine))
    let memory = NumberedPages(1)
    let table = unit.makeTable()
    XCTAssertFalse(table.map(user + 1, host: memory.page(0), pageCount: 1, access: .read))
    XCTAssertFalse(table.map(user, host: memory.page(0) + 1, pageCount: 1, access: .read))
    XCTAssertFalse(table.map(user, host: memory.page(0), pageCount: 1, access: []))
    XCTAssertFalse(table.map(user, host: memory.page(0), pageCount: 1, access: [.write, .shadowStack]))
    XCTAssertFalse(
      table.map(UInt64(HostedAddressSpace.userLimit), host: memory.page(0), pageCount: 1, access: .read))
    XCTAssertEqual(table.mappedPageCount, 0)
    XCTAssertNil(table.unmap(user + 1, pageCount: 1))
    XCTAssertEqual(table.unmap(user, pageCount: 4), 0)
    XCTAssertFalse(unit.install(table, identifier: 0), "no CPU")
    XCTAssertFalse(unit.invalidateLocalAll(), "no CPU")
    XCTAssertNil(unit.staleTranslationCount(cpu: 1))
  }
}
