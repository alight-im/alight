import Foundation
import TarwinArchHostedMachine
import TarwinSecurity
import TarwinSecurityKernel
import XCTest

@testable import TarwinArchHostedSecurity

/// A tiny thread-safe recorder for cross-CPU observations in this test
/// target, whose production ports deliberately share no test harness.
private final class AliasRecorder<Element: Sendable>: @unchecked Sendable {
  private let lock = NSLock()
  private var stored: [Element] = []
  var values: [Element] { lock.withLock { stored } }
  func append(_ value: Element) {
    lock.withLock { stored.append(value) }
  }
}

/// Section 25.2.1's read-only-pages plus per-CPU-alias form, with
/// tarwin-security's production protected-data object making every store.
/// These tests deliberately use the real host mappings rather than a
/// scripted page array: an unmasked open, a cross-page store and a second
/// alias are refused by the same memory the kernel composition uses.
final class AliasProtectedDataTests: XCTestCase {
  private func identity(_ n: UInt64) -> CodeSigningIdentity { CodeSigningIdentity(n, 2, 3, 4) }

  private func machine(cpuCount: Int = 2) throws -> HostedMachine {
    try XCTUnwrap(HostedMachine(cpuCount: cpuCount))
  }

  private func data(
    _ machine: HostedMachine, images: Int = 8, processes: Int = 8, pageTablePages: Int = 0
  ) throws -> HostedAliasProtectedData {
    let layout = try XCTUnwrap(
      ResourceRightsDirectoryLayout(slotCount: 8, kindCount: 4, maximumRights: 0xff))
    return try XCTUnwrap(
      HostedAliasProtectedData(
        machine: machine, imageCapacity: images, processCapacity: processes,
        resources: layout, pageTablePageCount: pageTablePages))
  }

  private func words(_ data: HostedAliasProtectedData) -> [UInt64] {
    stride(from: 0, to: data.memory.byteCount, by: 8).map { data.memory.loadWord(at: $0) ?? 0 }
  }

  func testThePortOpensOnlyMaskedAndStoresOnlyInsideTheAliasedPage() throws {
    let machine = try machine()
    let memory = try XCTUnwrap(HostedProtectedMemory(machine: machine, pageCount: 2))
    let open = UnsafeMutableBufferPointer<Int>.allocate(capacity: machine.cpuCount)
    defer { open.deallocate() }
    let port = try XCTUnwrap(HostedAliasProtectedPort(memory: memory, open: open))
    let short = UnsafeMutableBufferPointer<Int>.allocate(capacity: 1)
    defer { short.deallocate() }
    XCTAssertNil(HostedAliasProtectedPort(memory: memory, open: short))

    XCTAssertFalse(port.openAlias(forWord: 0), "no CPU")
    XCTAssertTrue(port.settleOpenFailure(forWord: 0), "a refusal off every CPU changed nothing")
    machine.run(cpu: 0) {
      machine.restoreInterrupts(0)
      XCTAssertFalse(port.store(0, 1), "closed")
      XCTAssertFalse(port.openAlias(forWord: 0), "ordinary interrupts are not masked")
      XCTAssertTrue(port.settleOpenFailure(forWord: 0), "the unmasked refusal changed nothing")
      let prior = port.maskInterrupts()
      XCTAssertTrue(port.openAlias(forWord: 1))
      XCTAssertFalse(port.openAlias(forWord: port.pageWordCount), "one alias per CPU")
      XCTAssertTrue(port.settleOpenFailure(forWord: port.pageWordCount), "the outer open is untouched")
      XCTAssertTrue(port.store(0, 0x1122_3344_5566_7788))
      XCTAssertFalse(port.store(port.pageWordCount, 2), "the next page is outside the alias")
      XCTAssertFalse(port.store(port.wordCount, 3))
      XCTAssertTrue(port.closeAlias())
      XCTAssertFalse(port.store(0, 4), "closed again")
      port.restoreInterrupts(prior)
      XCTAssertEqual(port.load(0), 0x1122_3344_5566_7788)
      XCTAssertEqual(port.load(port.pageWordCount), 0)
      XCTAssertEqual(port.load(port.wordCount), 0)
    }
    XCTAssertFalse(machine.protectedAliasOpen)
  }

  func testOneCPUsOpenAliasGivesAnotherCPUNoStore() throws {
    let machine = try machine()
    let memory = try XCTUnwrap(HostedProtectedMemory(machine: machine, pageCount: 1))
    let opened = DispatchSemaphore(value: 0)
    let tried = DispatchSemaphore(value: 0)
    let cpuOneResult = AliasRecorder<Bool>()
    let holder = Thread {
      machine.run(cpu: 0) {
        let prior = machine.maskInterrupts()
        XCTAssertNotNil(memory.openAlias(containing: 0))
        opened.signal()
        tried.wait()
        XCTAssertTrue(memory.closeAlias())
        machine.restoreInterrupts(prior)
      }
    }
    holder.start()
    opened.wait()
    machine.run(cpu: 1) {
      machine.restoreInterrupts(0)
      cpuOneResult.append(memory.storeWord(~0, at: 0))
      cpuOneResult.append(memory.openAlias(containing: 0) == nil)
      let prior = machine.maskInterrupts()
      // CPU 1's own window is independent: it may open one, but nothing it
      // does reaches through CPU 0's alias. It writes nothing here.
      if memory.openAlias(containing: 0) != nil {
        cpuOneResult.append(true)
        XCTAssertNil(memory.openAlias(containing: 0), "an already open alias is not replaced")
        XCTAssertTrue(memory.closeAlias())
      } else {
        cpuOneResult.append(false)
      }
      machine.restoreInterrupts(prior)
    }
    tried.signal()
    while !holder.isFinished { usleep(200) }
    XCTAssertEqual(cpuOneResult.values, [false, true, true], "CPU 1 cannot use CPU 0's alias, while its own masked window is independent")
    XCTAssertEqual(memory.loadWord(at: 0), 0)
  }

  func testTheKernelsStoresUseRealAliasesAndLeaveThemClosed() throws {
    let machine = try machine()
    let data = try data(machine)
    machine.run(cpu: 0) {
      guard
        case .named(let image) = data.kernel.nameImage(
          source: .verifiedImage, identity: identity(1), canonicalByteCount: 0x4000, train: 26)
      else { return XCTFail("not named") }
      XCTAssertFalse(data.kernel.permitsExecution(image, identity: identity(1)), "still loading")
      XCTAssertEqual(data.kernel.markExecutable(image), .written)
      XCTAssertTrue(data.kernel.permitsExecution(image, identity: identity(1)))
      XCTAssertFalse(data.kernel.permitsExecution(image, identity: identity(2)))
      guard
        case .installed(let slot) = data.kernel.installEntitlements(
          owner: 7, signed: KernelEntitlements(mask: 0xff), jobCeiling: ~0)
      else { return XCTFail("not installed") }
      XCTAssertTrue(data.kernel.granted(.hypervisor, slot: slot, owner: 7))
      XCTAssertFalse(data.kernel.granted(.hypervisor, slot: slot, owner: 8))
      XCTAssertEqual(data.kernel.createResource(kind: 1, object: 44, rights: 0x0f), .written)
      XCTAssertEqual(data.kernel.resourceRights(kind: 1, object: 44), 0x0f)
      XCTAssertEqual(data.kernel.unload(image), .written)
      XCTAssertFalse(data.kernel.permitsExecution(image, identity: identity(1)))
      XCTAssertFalse(machine.protectedAliasOpen, "no store leaves an alias open")
      XCTAssertFalse(data.kernel.aliasLeftOpen)
    }
    XCTAssertEqual(data.kernel.liveProcessCount, 1)
  }

  func testAStoreOutsideTheGatedWriterChangesNothing() throws {
    let machine = try machine()
    let data = try data(machine)
    machine.run(cpu: 0) {
      guard
        case .named(let image) = data.kernel.nameImage(
          source: .verifiedImage, identity: identity(1), canonicalByteCount: 0x4000, train: 26)
      else { return XCTFail("not named") }
      let before = words(data)
      // A corrupted kernel pointer trying to forge the image executable:
      // the read-only mapping and the closed alias both refuse before a write.
      for offset in stride(from: 0, to: data.memory.byteCount, by: 8) {
        XCTAssertFalse(data.memory.storeWord(~0, at: offset))
      }
      XCTAssertEqual(words(data), before)
      XCTAssertFalse(data.kernel.permitsExecution(image, identity: identity(1)))
      XCTAssertEqual(data.kernel.markExecutable(image), .written)
      XCTAssertTrue(data.kernel.permitsExecution(image, identity: identity(1)))
    }
  }

  func testProtectedPageTablesUseTheSameAliasGate() throws {
    let machine = try machine(cpuCount: 1)
    let data = try data(machine, pageTablePages: 2)
    machine.run(cpu: 0) {
      let layout = data.kernel.layout
      let frame: UInt64 = 0x4000_0000
      var entry = frame | 1 | 2 | 4
      entry |= UInt64(1) << 63
      XCTAssertEqual(
        data.kernel.writeProtectedPageTableEntry(
          3, value: entry, architecture: .x64, depthFromLeaf: 0, space: .user,
          targetRole: { _, _ in .anonymous }),
        .written)
      XCTAssertEqual(data.kernel.readPageTableEntry(3), entry)
      XCTAssertFalse(machine.protectedAliasOpen)
      let secondPage = layout.pageWordCount + 7
      XCTAssertEqual(
        data.kernel.writeProtectedPageTableEntry(
          secondPage, value: entry, architecture: .x64, depthFromLeaf: 0, space: .user,
          targetRole: { _, _ in .anonymous }),
        .written)
      XCTAssertEqual(data.kernel.clearProtectedPageTablePage(0), .written)
      XCTAssertEqual(data.kernel.readPageTableEntry(3), 0)
      XCTAssertEqual(data.kernel.readPageTableEntry(secondPage), entry)
      XCTAssertFalse(machine.protectedAliasOpen)
    }
  }

  private func best(_ repetitions: Int, _ body: () -> Void) -> UInt64 {
    var best = UInt64.max
    for _ in 0..<repetitions {
      let start = DispatchTime.now().uptimeNanoseconds
      body()
      best = min(best, DispatchTime.now().uptimeNanoseconds - start)
    }
    return best
  }

  /// Nanoseconds for `operations` image lifetimes, and for reads, in
  /// tables that already hold `live` images and processes.
  private func cost(live: Int, operations: Int) throws -> (stores: UInt64, reads: UInt64) {
    let machine = try machine(cpuCount: 1)
    let data = try data(machine, images: live + 1, processes: live + 1)
    var result: (stores: UInt64, reads: UInt64) = (0, 0)
    machine.run(cpu: 0) {
      var last: (image: CodeSigningReference, slot: UInt32, owner: UInt64)?
      for n in 1...UInt64(live) {
        guard
          case .named(let image) = data.kernel.nameImage(
            source: .verifiedImage, identity: identity(n), canonicalByteCount: 0x4000, train: 26),
          data.kernel.markExecutable(image) == .written,
          case .installed(let slot) = data.kernel.installEntitlements(
            owner: n, signed: KernelEntitlements(mask: 0xff), jobCeiling: ~0)
        else { return XCTFail("fill stopped at \(n)") }
        last = (image, slot, n)
      }
      guard let last else { return }
      let fresh = identity(UInt64(live) + 1)
      result.stores = best(5) {
        for _ in 0..<operations {
          guard
            case .named(let image) = data.kernel.nameImage(
              source: .verifiedImage, identity: fresh, canonicalByteCount: 0x4000, train: 26)
          else { return XCTFail("table full") }
          _ = data.kernel.markExecutable(image)
          _ = data.kernel.unload(image)
        }
      }
      result.reads = best(5) {
        var granted = 0
        for _ in 0..<(operations * 64) {
          if data.kernel.permitsExecution(last.image, identity: identity(last.owner)) { granted += 1 }
          if data.kernel.granted(.hypervisor, slot: last.slot, owner: last.owner) { granted += 1 }
        }
        XCTAssertEqual(granted, operations * 128)
      }
    }
    return result
  }

  /// Alias operations address the CPU's one open page directly: their cost
  /// does not scan the protected tables as they fill.
  func testBenchmarkAliasStoreCostDoesNotGrowWithTheTables() throws {
    let operations = 200
    // The first run pays for the host's first mappings; it is not measured.
    _ = try cost(live: 16, operations: operations)
    let small = try cost(live: 16, operations: operations)
    let large = try cost(live: 4096, operations: operations)
    print(
      "alias protected data, \(operations) image lifetimes: \(small.stores) ns beside 16 records,",
      "\(large.stores) ns beside 4096;",
      "\(operations * 128) reads: \(small.reads) ns and \(large.reads) ns")
    XCTAssertLessThan(large.stores, small.stores * 4 + 1_000_000)
    XCTAssertLessThan(large.reads, small.reads * 4 + 1_000_000)
  }
}
