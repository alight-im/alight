import TarwinGPU
import TarwinObject
import XCTest

private let base = UInt64(0x1_0000_0000)

/// A charged 8 KiB allocation of the client, its Memory object header and
/// record storage for one address space.
private func sharedFixture(
  records: Int = 4,
  _ body: (
    inout ProcessExecution, ProcessKey, inout GpuAllocation, UnsafePointer<ObjectHeader>,
    UnsafePointer<ObjectHeader>, GpuAddressSpaceGeometry,
    UnsafeMutableBufferPointer<GpuTranslationRecord>
  ) -> Void
) {
  accounting { client, driver, tree, _, sibling, _ in
    guard case .installed(let name) = driver.install(client.header, rights: 0x200),
      let geometry = GpuAddressSpaceGeometry(base: base, bytes: 0x10_0000, pageBytes: 0x1000)
    else { return XCTFail("setup rejected") }
    let retire: (UnsafePointer<ObjectHeader>) -> Void = { _ in XCTFail() }
    var footprint = GpuFootprint(member: client.member, limit: .max, objectLimit: 1)
    var allocation = GpuAllocation(id: 31, bytes: 8192, backing: .system)!
    XCTAssertTrue(
      footprint.charge(
        &allocation, client: client, name: name, driver: driver.reader,
        nonGpu: client.member.fixedFootprint, tree: tree, retire: retire))
    let ids = KoidSource()
    func object(_ kind: UInt32) -> UnsafeMutablePointer<ObjectHeader> {
      let pointer = UnsafeMutablePointer<ObjectHeader>.allocate(capacity: 1)
      pointer.initialize(
        to: ObjectHeader(source: ids, ownerJob: 0, kind: kind, maximumRights: 0x300)!)
      return pointer
    }
    let memory = object(TarwinKind.memory), other = object(TarwinKind.dmaBuffer)
    let storage = UnsafeMutableBufferPointer<GpuTranslationRecord>.allocate(capacity: records)
    storage.initialize(repeating: GpuTranslationRecord())
    defer {
      storage.deinitialize()
      storage.deallocate()
      for pointer in [memory, other] {
        _ = pointer.pointee.release()
        pointer.deinitialize(count: 1)
        pointer.deallocate()
      }
    }
    body(
      &client, sibling, &allocation, UnsafePointer(memory), UnsafePointer(other), geometry,
      storage)
  }
}

private func access(read: Bool = false, write: Bool = false, execute: Bool = false)
  -> GpuTranslationAccess
{
  GpuTranslationAccess(read: read, write: write, execute: execute)!
}

final class GpuSharedVirtualTests: XCTestCase {
  func testSharedSpaceAdmitsOnlyTheProcessOwnMappingWithItsPermissions() {
    sharedFixture { client, sibling, allocation, memory, notMemory, geometry, storage in
      guard
        var space = GpuAddressSpace(
          process: client.member, context: 44, device: 55, slotEpoch: 9,
          kind: .sharedVirtual(pasid: 7), geometry: geometry, storage: storage)
      else { return XCTFail("space rejected") }
      func facts(
        process: ProcessKey? = nil, memory id: UInt64? = nil, address: UInt64 = base + 0x4000,
        bytes: UInt64 = 8192, read: Bool = true, write: Bool = false,
        execute: Bool = false
      ) -> GpuProcessMappingFacts {
        GpuProcessMappingFacts(
          process: process ?? client.member, memory: id ?? memory.pointee.koid, address: address,
          offset: 4096, bytes: bytes, read: read, write: write, execute: execute)!
      }
      func map(
        _ mapping: GpuProcessMappingFacts, offset: UInt64 = 0, bytes: UInt64 = 4096,
        _ wanted: GpuTranslationAccess = access(read: true),
        object: UnsafePointer<ObjectHeader>? = nil, objectBytes: UInt64 = 12_288
      ) -> GpuTranslation? {
        space.mapShared(
          allocation: allocation, memory: object ?? memory, memoryBytes: objectBytes,
          mapping: mapping, allocationOffset: offset, bytes: bytes, access: wanted)
      }
      XCTAssertNil(
        GpuProcessMappingFacts(
          process: client.member, memory: 0, address: base, offset: 0, bytes: 4096, read: true,
          write: false))
      XCTAssertNil(
        GpuProcessMappingFacts(
          process: client.member, memory: 1, address: .max - 100, offset: 0, bytes: 4096,
          read: true, write: false))
      XCTAssertNil(map(facts(process: sibling)), "another process's mapping was admitted")
      XCTAssertNil(map(facts(memory: 999_999)), "a mapping of another object was admitted")
      XCTAssertNil(map(facts(), object: notMemory), "a non-Memory object backed a mapping")
      XCTAssertNil(map(facts(bytes: 4096)), "a mapping smaller than the allocation was admitted")
      XCTAssertNil(map(facts(), objectBytes: 8192), "a mapping ran past its Memory object")
      XCTAssertNil(map(facts(address: base + 0x4800)), "an unaligned CPU address was admitted")
      XCTAssertNil(map(facts(address: base - 0x4000)), "an address outside the space was admitted")
      XCTAssertNil(
        map(facts(), access(read: true, write: true)),
        "the device could write through a read-only CPU mapping")
      XCTAssertNil(
        map(facts(read: false, write: true), access(execute: true)),
        "the device could fetch through an unreadable CPU mapping")
      XCTAssertNil(
        map(facts(), access(execute: true)),
        "the device could fetch through a CPU mapping with no execute permission")
      XCTAssertNotNil(
        GpuProcessMappingFacts(
          process: client.member, memory: memory.pointee.koid, address: base, offset: 0,
          bytes: 4096, read: false, write: true, execute: true),
        "the generic fact records the permissions a trusted memory system reported")
      XCTAssertEqual(
        GpuProcessMappingFacts(
          process: client.member, memory: memory.pointee.koid, address: base, offset: 0,
          bytes: 4096, read: true, write: false)?.execute,
        true, "the two-permission form kept its execute-means-read meaning")
      XCTAssertNotNil(
        GpuProcessMappingFacts(
          process: client.member, memory: memory.pointee.koid, address: base, offset: 0,
          bytes: 4096, read: true, write: true),
        "the two-permission form still represents a readable-writable mapping")
      XCTAssertNil(map(facts(), offset: 4096, bytes: 8192), "a range left its allocation")
      XCTAssertEqual(space.count, 0)

      guard let executable = map(facts(execute: true), access(execute: true)) else {
        return XCTFail("the process's executable mapping was refused")
      }
      XCTAssertEqual(executable.access, access(execute: true))
      guard let admitted = map(facts(), offset: 4096) else {
        return XCTFail("the process's own mapping was refused")
      }
      XCTAssertEqual(
        admitted.gpuAddress, base + 0x5000, "the GPU address was not the CPU address")
      XCTAssertEqual(
        admitted.backing,
        .processMapping(memory: memory.pointee.koid, address: base + 0x4000, bytes: 8192))
      XCTAssertNil(map(facts(), offset: 4096), "one range was admitted twice")

      // Commands still name admitted ranges.
      XCTAssertEqual(
        space.resolve(gpuAddress: base + 0x5000, bytes: 4096, access: access(read: true)),
        admitted)
      XCTAssertEqual(
        space.resolve(gpuAddress: base + 0x5800, bytes: 1024, access: access(read: true)),
        admitted)
      XCTAssertNil(
        space.resolve(gpuAddress: base + 0x4000, bytes: 4096, access: access(read: true)),
        "a mapped but unadmitted CPU range was usable by a command")
      XCTAssertNil(
        space.resolve(gpuAddress: base + 0x5800, bytes: 4096, access: access(read: true)),
        "a command range ran past its admitted object")
      XCTAssertNil(
        space.resolve(gpuAddress: base + 0x5000, bytes: 4096, access: access(write: true)),
        "a command wrote through a read-only admission")
      XCTAssertNil(space.resolve(gpuAddress: base + 0x5000, bytes: 0, access: access(read: true)))
    }
  }

  func testAddressingModesNeverSubstituteForEachOther() {
    sharedFixture { client, _, allocation, memory, buffer, geometry, storage in
      guard
        let mapping = GpuProcessMappingFacts(
          process: client.member, memory: memory.pointee.koid, address: base, offset: 0,
          bytes: 8192, read: true, write: true),
        let dma = GpuSystemMemoryMappingFacts(
          mapping: 77, buffer: buffer.pointee.koid, memory: memory.pointee.koid, domain: 5,
          device: 55, offset: 0, bytes: 8192, ioAddress: 0x80_0000, access: .both)
      else { return XCTFail("facts rejected") }
      do {
        guard
          var managed = GpuAddressSpace(
            process: client.member, context: 44, device: 55, slotEpoch: 9, kind: .driverManaged,
            geometry: geometry, storage: storage)
        else { return XCTFail("space rejected") }
        XCTAssertNil(
          managed.mapShared(
            allocation: allocation, memory: memory, memoryBytes: 8192, mapping: mapping,
            allocationOffset: 0, bytes: 4096, access: access(read: true)),
          "a driver-managed space took a process mapping without a DMA translation")
        var retirement = GpuSvaRetirement()
        XCTAssertFalse(retirement.begin(&managed), "a driver-managed space retired a PASID")
        XCTAssertFalse(managed.disconnected)
      }
      storage.update(repeating: GpuTranslationRecord())
      guard
        var shared = GpuAddressSpace(
          process: client.member, context: 44, device: 55, slotEpoch: 9,
          kind: .sharedVirtual(pasid: 7), geometry: geometry, storage: storage)
      else { return XCTFail("space rejected") }
      // Whatever else is wrong with this composition, the mode alone refuses.
      XCTAssertNil(
        shared.mapSystem(
          allocation: allocation, memory: memory, memoryBytes: 8192, buffer: buffer,
          domain: buffer, facts: dma, allocationOffset: 0, bytes: 4096, gpuAddress: base,
          access: access(read: true)),
        "a shared-virtual space silently took a driver-managed translation")
      XCTAssertEqual(shared.count, 0)
    }
  }

  func testRetirementRunsInOrderAndHoldsBackingUntilWritesDrained() {
    sharedFixture { client, _, allocation, memory, _, geometry, storage in
      guard
        var space = GpuAddressSpace(
          process: client.member, context: 44, device: 55, slotEpoch: 9,
          kind: .sharedVirtual(pasid: 7), geometry: geometry, storage: storage),
        let mapping = GpuProcessMappingFacts(
          process: client.member, memory: memory.pointee.koid, address: base, offset: 0,
          bytes: 8192, read: true, write: true),
        space.mapShared(
          allocation: allocation, memory: memory, memoryBytes: 8192, mapping: mapping,
          allocationOffset: 0, bytes: 8192, access: access(read: true, write: true)) != nil
      else { return XCTFail("setup rejected") }
      var retirement = GpuSvaRetirement()
      var asked: [GpuSvaRetireStep] = []
      XCTAssertFalse(
        retirement.advance(&space) { step, _ in
          asked.append(step)
          return true
        }, "retirement advanced before new requests stopped")
      XCTAssertEqual(asked, [])
      XCTAssertTrue(retirement.begin(&space))
      XCTAssertFalse(retirement.begin(&space))
      XCTAssertNil(
        space.resolve(gpuAddress: base, bytes: 4096, access: access(read: true)),
        "a command resolved after shared virtual addressing was revoked")
      XCTAssertNil(
        space.mapShared(
          allocation: allocation, memory: memory, memoryBytes: 8192, mapping: mapping,
          allocationOffset: 0, bytes: 4096, access: access(read: true)))

      // Each step is asked for only after the one before it finished, and a
      // finished step is not asked for again.
      var ready: Set<UInt8> = []
      var pasids: Set<UInt32> = []
      func poll() -> Bool {
        retirement.advance(&space) { step, pasid in
          asked.append(step)
          pasids.insert(pasid)
          return ready.contains(step.rawValue)
        }
      }
      XCTAssertFalse(poll())
      ready = [GpuSvaRetireStep.releasePageTables.rawValue, GpuSvaRetireStep.drainWrites.rawValue]
      XCTAssertFalse(poll(), "later evidence let retirement skip the PASID detach")
      XCTAssertEqual(asked, [.detachPasid, .detachPasid])
      XCTAssertEqual(retirement.pending, .detachPasid)
      ready.insert(GpuSvaRetireStep.detachPasid.rawValue)
      XCTAssertFalse(poll())
      XCTAssertEqual(asked, [.detachPasid, .detachPasid, .detachPasid, .invalidateTranslations])
      XCTAssertEqual(space.count, 1, "backing was released while the device could still reach it")
      ready.remove(GpuSvaRetireStep.drainWrites.rawValue)
      ready.insert(GpuSvaRetireStep.invalidateTranslations.rawValue)
      XCTAssertFalse(poll())
      XCTAssertEqual(space.count, 1, "backing was released before device writes drained")
      XCTAssertEqual(retirement.pending, .drainWrites)
      ready = [GpuSvaRetireStep.drainWrites.rawValue]
      XCTAssertFalse(poll())
      XCTAssertEqual(space.count, 0)
      XCTAssertFalse(retirement.complete)
      ready = [GpuSvaRetireStep.releasePageTables.rawValue]
      XCTAssertTrue(poll())
      XCTAssertTrue(retirement.complete)
      XCTAssertNil(retirement.pending)
      XCTAssertEqual(
        asked.suffix(5),
        [.invalidateTranslations, .drainWrites, .drainWrites, .releasePageTables,
          .releasePageTables].suffix(5))
      XCTAssertEqual(pasids, [7])
      let before = asked.count
      XCTAssertTrue(poll())
      XCTAssertEqual(asked.count, before, "a finished retirement repeated a step")
    }
  }
}
