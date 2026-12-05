import Foundation
import TarwinArchHostedMachine
import TarwinSecurity
import TarwinSecurityKernel
import XCTest

@testable import TarwinArchHostedSecurity

/// Section 25.2 with tarwin-security's own protected data over hosted
/// pages under a protection key: every change goes through the gated
/// writer's open and close, and a store from anywhere else is a fault.
final class KeyedProtectedDataTests: XCTestCase {
  private let key = 3

  private func identity(_ n: UInt64) -> CodeSigningIdentity { CodeSigningIdentity(n, 2, 3, 4) }

  private func machine(cpuCount: Int = 2, keys: Int = 8) throws -> HostedMachine {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: cpuCount))
    XCTAssertTrue(machine.installProtectionKeys(count: keys))
    return machine
  }

  private func data(
    _ machine: HostedMachine, images: Int = 8, processes: Int = 8, pageTablePages: Int = 0
  ) throws -> HostedKeyedProtectedData {
    let layout = try XCTUnwrap(
      ResourceRightsDirectoryLayout(slotCount: 8, kindCount: 4, maximumRights: 0xff))
    return try XCTUnwrap(
      HostedKeyedProtectedData(
        machine: machine, key: key, imageCapacity: images, processCapacity: processes,
        resources: layout, pageTablePageCount: pageTablePages))
  }

  /// Every word of the protected pages, read off any CPU.
  private func words(_ data: HostedKeyedProtectedData) -> [UInt64] {
    stride(from: 0, to: data.memory.byteCount, by: 8).map { data.memory.loadWord(at: $0) ?? 0 }
  }

  private func x64Entry(
    address: UInt64, writable: Bool = false, user: Bool = false, executable: Bool = false
  ) -> UInt64 {
    var word = address | 1
    if writable { word |= 2 }
    if user { word |= 4 }
    if !executable { word |= UInt64(1) << 63 }
    return word
  }

  func testTheKernelsStoresGoThroughAndLeaveTheKeyClosed() throws {
    let machine = try machine()
    let data = try data(machine)
    machine.run(cpu: 0) {
      XCTAssertTrue(data.closeKeyOnThisCPU())
      guard
        case .named(let image) = data.kernel.nameImage(
          source: .verifiedImage, identity: identity(1), canonicalByteCount: 0x4000, train: 26)
      else { return XCTFail("not named") }
      XCTAssertFalse(data.key.writesOpen)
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
      XCTAssertFalse(data.key.writesOpen, "no store leaves the key open")
      XCTAssertFalse(data.kernel.aliasLeftOpen)
    }
    XCTAssertEqual(machine.protectionKeyFaultCount, 0, "the kernel's own stores never fault")
    XCTAssertEqual(data.kernel.liveProcessCount, 1)
  }

  func testAStoreOutsideTheGatedWriterIsAFaultAndChangesNothing() throws {
    let machine = try machine()
    let data = try data(machine)
    machine.run(cpu: 0) {
      XCTAssertTrue(data.closeKeyOnThisCPU())
      guard
        case .named(let image) = data.kernel.nameImage(
          source: .verifiedImage, identity: identity(1), canonicalByteCount: 0x4000, train: 26)
      else { return XCTFail("not named") }
      let before = words(data)
      // A corrupted kernel pointer: the image's state forged to executable
      // by writing every word of the table.
      for offset in stride(from: 0, to: data.memory.byteCount, by: 8) {
        XCTAssertFalse(data.memory.storeWord(~0, at: offset))
      }
      XCTAssertEqual(words(data), before)
      XCTAssertFalse(data.kernel.permitsExecution(image, identity: identity(1)))
      XCTAssertEqual(machine.protectionKeyFaultCount, UInt64(before.count))
      let fault = machine.takeProtectionKeyFault()
      XCTAssertEqual(fault?.key, key)
      XCTAssertEqual(fault?.write, true)
      // The kernel's own path is unaffected.
      XCTAssertEqual(data.kernel.markExecutable(image), .written)
      XCTAssertTrue(data.kernel.permitsExecution(image, identity: identity(1)))
    }
  }

  func testOneCPUsOpenKeyOpensNothingForAnother() throws {
    let machine = try machine()
    let data = try data(machine)
    var image: CodeSigningReference?
    machine.run(cpu: 0) {
      data.closeKeyOnThisCPU()
      if case .named(let named) = data.kernel.nameImage(
        source: .verifiedImage, identity: identity(1), canonicalByteCount: 0x4000, train: 26)
      {
        image = named
      }
    }
    let named = try XCTUnwrap(image)
    let before = words(data)
    // CPU 0 holds the key open, as inside a store, while CPU 1 tries.
    let opened = DispatchSemaphore(value: 0)
    let tried = DispatchSemaphore(value: 0)
    let holder = Thread {
      machine.run(cpu: 0) {
        XCTAssertTrue(data.key.openWrites())
        opened.signal()
        tried.wait()
        XCTAssertTrue(data.key.closeWrites())
      }
    }
    holder.start()
    opened.wait()
    machine.run(cpu: 1) {
      data.closeKeyOnThisCPU()
      XCTAssertFalse(data.memory.storeWord(~0, at: 0))
      XCTAssertEqual(machine.takeProtectionKeyFault()?.write, true)
      // CPU 1 reads what CPU 0 recorded, and changes it through its own gate.
      XCTAssertEqual(data.kernel.record(of: named)?.identity, identity(1))
    }
    tried.signal()
    while !holder.isFinished { usleep(200) }
    XCTAssertEqual(words(data), before)
    machine.run(cpu: 1) {
      XCTAssertEqual(data.kernel.markExecutable(named), .written)
      XCTAssertFalse(data.key.writesOpen)
    }
    machine.run(cpu: 0) {
      XCTAssertTrue(data.kernel.permitsExecution(named, identity: identity(1)))
    }
  }

  func testACPUThatLostItsRegisterIsClosedAgainByItsFirstStore() throws {
    let machine = try machine()
    let data = try data(machine)
    machine.run(cpu: 1) {
      // Fresh from reset: every key open.
      XCTAssertTrue(data.key.writesOpen)
      XCTAssertEqual(data.kernel.createResource(kind: 2, object: 9, rights: 0x3), .written)
      XCTAssertFalse(data.key.writesOpen)
      XCTAssertFalse(data.memory.storeWord(~0, at: 0))
    }
  }

  func testNothingIsStoredOffACPUOrOnAMachineWithoutTheKey() throws {
    let machine = try machine()
    let data = try data(machine)
    let before = words(data)
    XCTAssertFalse(data.closeKeyOnThisCPU())
    XCTAssertNotEqual(data.kernel.createResource(kind: 1, object: 44, rights: 0x0f), .written)
    XCTAssertEqual(words(data), before)
    XCTAssertEqual(data.kernel.resourceRights(kind: 1, object: 44), 0)

    let layout = try XCTUnwrap(
      ResourceRightsDirectoryLayout(slotCount: 8, kindCount: 4, maximumRights: 0xff))
    // Key zero guards ordinary kernel memory; a key the machine lacks; a
    // machine with no keys at all.
    for (machine, key) in [(machine, 0), (machine, 8), (try XCTUnwrap(HostedMachine(cpuCount: 1)), 3)] {
      XCTAssertNil(
        HostedKeyedProtectedData(
          machine: machine, key: key, imageCapacity: 4, processCapacity: 4, resources: layout))
    }
    XCTAssertNil(
      HostedKeyedProtectedData(
        machine: machine, key: key, imageCapacity: 0, processCapacity: 4, resources: layout))
  }

  func testThePortStoresOnlyToThePageItOpenedFor() throws {
    let machine = try machine()
    let memory = try XCTUnwrap(HostedKeyedMemory(machine: machine, pageCount: 2, key: key))
    let open = UnsafeMutableBufferPointer<Int>.allocate(capacity: machine.cpuCount)
    defer { open.deallocate() }
    let port = try XCTUnwrap(HostedKeyedProtectedPort(memory: memory, open: open))
    let short = UnsafeMutableBufferPointer<Int>.allocate(capacity: 1)
    defer { short.deallocate() }
    XCTAssertNil(HostedKeyedProtectedPort(memory: memory, open: short))
    machine.run(cpu: 0) {
      XCTAssertTrue(port.hardware.closeWrites())
      let other = port.pageWordCount
      XCTAssertFalse(port.store(0, 5), "closed")
      XCTAssertFalse(port.closeAlias(), "nothing to close")
      XCTAssertTrue(port.openAlias(forWord: 1))
      XCTAssertFalse(port.openAlias(forWord: other), "one page at a time")
      XCTAssertTrue(port.settleOpenFailure(forWord: other), "the outer open is untouched")
      XCTAssertTrue(port.store(0, 5))
      XCTAssertFalse(port.store(other, 6), "another page")
      XCTAssertFalse(port.store(port.wordCount, 7))
      XCTAssertTrue(port.closeAlias())
      XCTAssertFalse(port.store(0, 8))
      XCTAssertEqual(port.load(0), 5)
      XCTAssertEqual(port.load(other), 0)
      XCTAssertEqual(port.load(port.wordCount), 0)
    }
    XCTAssertEqual(machine.protectionKeyFaultCount, 0, "the port refused before the hardware had to")
  }


  func testProtectedPageTablesUseTheSameKeyedGate() throws {
    let machine = try machine()
    let data = try data(machine, pageTablePages: 2)
    machine.run(cpu: 0) {
      XCTAssertTrue(data.closeKeyOnThisCPU())
      let layout = data.kernel.layout
      XCTAssertEqual(layout.pageTableWordCount, 2 * layout.pageWordCount)
      XCTAssertEqual(layout.wordCount, layout.pageTableFirstWord + layout.pageTableWordCount)

      let frame: UInt64 = 0x4000_0000
      let entry = x64Entry(address: frame, writable: true, user: true)
      XCTAssertEqual(
        data.kernel.writeProtectedPageTableEntry(
          3, value: entry, architecture: .x64, depthFromLeaf: 0, space: .user,
          targetRole: { _, _ in .anonymous }),
        .written)
      XCTAssertEqual(data.kernel.readPageTableEntry(3), entry)
      XCTAssertEqual(data.memory.loadWord(at: (layout.pageTableFirstWord + 3) * 8), entry)
      XCTAssertFalse(data.key.writesOpen)

      let writableExecutable = x64Entry(address: frame, writable: true, user: true, executable: true)
      XCTAssertEqual(
        data.kernel.writeProtectedPageTableEntry(
          3, value: writableExecutable, architecture: .x64, depthFromLeaf: 0, space: .user,
          targetRole: { _, _ in .anonymous }),
        .invalid)
      XCTAssertEqual(data.kernel.readPageTableEntry(3), entry)
      XCTAssertEqual(
        data.kernel.writeProtectedPageTableEntry(
          layout.pageTableWordCount, value: entry, architecture: .x64, depthFromLeaf: 0,
          space: .user, targetRole: { _, _ in .anonymous }),
        .invalid)

      let secondPage = layout.pageWordCount + 7
      XCTAssertEqual(
        data.kernel.writeProtectedPageTableEntry(
          secondPage, value: entry, architecture: .x64, depthFromLeaf: 0, space: .user,
          targetRole: { _, _ in .anonymous }),
        .written)
      XCTAssertEqual(data.kernel.clearProtectedPageTablePage(0), .written)
      XCTAssertEqual(data.kernel.readPageTableEntry(3), 0)
      XCTAssertEqual(data.kernel.readPageTableEntry(secondPage), entry)

      let offset = (layout.pageTableFirstWord + secondPage) * 8
      XCTAssertFalse(data.memory.storeWord(~0, at: offset), "a direct store is closed")
      XCTAssertEqual(machine.takeProtectionKeyFault()?.write, true)
      XCTAssertEqual(data.kernel.readPageTableEntry(secondPage), entry)
      XCTAssertFalse(data.key.writesOpen)
      XCTAssertFalse(data.kernel.aliasLeftOpen)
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
      data.closeKeyOnThisCPU()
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

  /// A store under a key costs the same beside 16 records as beside
  /// 20,000: it opens the key, never a page among many.
  func testBenchmarkKeyedStoreCostDoesNotGrowWithTheTables() throws {
    let operations = 300
    // The first run pays for the host's first mappings; it is not measured.
    _ = try cost(live: 16, operations: operations)
    let small = try cost(live: 16, operations: operations)
    let large = try cost(live: 20_000, operations: operations)
    print(
      "keyed protected data, \(operations) image lifetimes: \(small.stores) ns beside 16 records,",
      "\(large.stores) ns beside 20000;",
      "\(operations * 128) reads: \(small.reads) ns and \(large.reads) ns")
    XCTAssertLessThan(large.stores, small.stores * 4 + 1_000_000)
    XCTAssertLessThan(large.reads, small.reads * 4 + 1_000_000)
  }
}
