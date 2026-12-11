import TarwinGPU
import TarwinObject
import XCTest

final class AddressSpaceTests: XCTestCase {
  private let gpuBase = UInt64(0x1_0000_0000)

  private func objects() -> (
    memory: UnsafeMutablePointer<ObjectHeader>, buffer: UnsafeMutablePointer<ObjectHeader>,
    domain: UnsafeMutablePointer<ObjectHeader>
  ) {
    let ids = KoidSource()
    func object(_ kind: UInt32) -> UnsafeMutablePointer<ObjectHeader> {
      let pointer = UnsafeMutablePointer<ObjectHeader>.allocate(capacity: 1)
      pointer.initialize(
        to: ObjectHeader(source: ids, ownerJob: 0, kind: kind, maximumRights: 0x300)!)
      return pointer
    }
    return (object(TarwinKind.memory), object(TarwinKind.dmaBuffer), object(TarwinKind.iommuDomain))
  }

  private func release(_ objects: (UnsafeMutablePointer<ObjectHeader>, UnsafeMutablePointer<ObjectHeader>, UnsafeMutablePointer<ObjectHeader>)) {
    for pointer in [objects.0, objects.1, objects.2] {
      XCTAssertEqual(pointer.pointee.release(), .destroy)
      pointer.deinitialize(count: 1)
      pointer.deallocate()
    }
  }

  private func makeGeometry() -> GpuAddressSpaceGeometry? {
    GpuAddressSpaceGeometry(base: gpuBase, bytes: 0x1_0000, pageBytes: 0x1000)
  }

  private func facts(
    _ headers: (UnsafeMutablePointer<ObjectHeader>, UnsafeMutablePointer<ObjectHeader>, UnsafeMutablePointer<ObjectHeader>),
    access: GpuSystemMemoryAccess = .both, device: UInt64 = 55
  ) -> GpuSystemMemoryMappingFacts? {
    GpuSystemMemoryMappingFacts(
      mapping: 77, buffer: headers.1.pointee.koid, memory: headers.0.pointee.koid,
      domain: headers.2.pointee.koid, device: device, offset: 4096, bytes: 8192,
      ioAddress: 0x80_0000, access: access)
  }

  func testGeometryAccessAndSharedVirtualKindValidation() {
    XCTAssertNotNil(makeGeometry())
    XCTAssertNil(GpuAddressSpaceGeometry(base: gpuBase + 1, bytes: 0x1000, pageBytes: 0x1000))
    XCTAssertNil(GpuAddressSpaceGeometry(base: gpuBase, bytes: 0x1800, pageBytes: 0x1000))
    XCTAssertNil(GpuAddressSpaceGeometry(base: gpuBase, bytes: 0x1000, pageBytes: 0x1800))
    XCTAssertNil(
      GpuAddressSpaceGeometry(base: UInt64.max - 0xfff, bytes: 0x2000, pageBytes: 0x1000))
    guard let geometry = makeGeometry() else { return XCTFail() }
    XCTAssertTrue(geometry.contains(address: gpuBase, bytes: 0x1000))
    XCTAssertTrue(geometry.contains(address: gpuBase + 0xf000, bytes: 0x1000))
    XCTAssertFalse(geometry.contains(address: gpuBase + 0x1_0000, bytes: 0x1000))
    XCTAssertFalse(geometry.contains(address: gpuBase + 0x800, bytes: 0x1000))
    XCTAssertFalse(geometry.contains(address: gpuBase - 0x1000, bytes: 0x1000))
    XCTAssertNil(GpuTranslationAccess(read: false, write: false, execute: false))
    XCTAssertNil(GpuTranslationAccess(read: false, write: true, execute: true))
    XCTAssertNotNil(GpuTranslationAccess(read: true, write: true, execute: false))
    XCTAssertNotNil(GpuTranslationAccess(read: false, write: false, execute: true))
  }

  func testSystemTranslationsValidateCompositionDirectionOverlapAndInvalidation() {
    accounting { client, driver, tree, _, _, _ in
      guard case .installed(let name) = driver.install(client.header, rights: 0x200) else {
        return XCTFail()
      }
      let retire: (UnsafePointer<ObjectHeader>) -> Void = { _ in XCTFail() }
      var footprint = GpuFootprint(member: client.member, limit: .max, objectLimit: 2)
      var allocation = GpuAllocation(id: 31, bytes: 8192, backing: .system)!
      XCTAssertTrue(
        footprint.charge(
          &allocation, client: client, name: name, driver: driver.reader, nonGpu: client.member.fixedFootprint,
          tree: tree, retire: retire))
      let headers = objects()
      defer { release(headers) }
      guard let geometry = makeGeometry(),
        let trusted = facts(headers),
        let foreignDevice = facts(headers, device: 56),
        let readWrite = GpuTranslationAccess(read: true, write: true, execute: false),
        let writeOnly = GpuTranslationAccess(read: false, write: true, execute: false),
        let execute = GpuTranslationAccess(read: false, write: false, execute: true)
      else { return XCTFail() }
      let storage = UnsafeMutableBufferPointer<GpuTranslationRecord>.allocate(capacity: 4)
      storage.initialize(repeating: GpuTranslationRecord())
      defer {
        storage.deinitialize()
        storage.deallocate()
      }
      guard var space = GpuAddressSpace(
        process: client.member, context: 44, device: 55, slotEpoch: 9,
        kind: .driverManaged, geometry: geometry, storage: storage)
      else { return XCTFail() }

      guard let first = space.mapSystem(
        allocation: allocation, memory: headers.memory, memoryBytes: 12_288,
        buffer: headers.buffer, domain: headers.domain, facts: trusted,
        allocationOffset: 0, bytes: 4096, gpuAddress: gpuBase, access: readWrite)
      else { return XCTFail("valid system translation rejected") }
      XCTAssertEqual(first.allocation, 31)
      XCTAssertEqual(first.allocationOffset, 0)
      XCTAssertEqual(space.count, 1)
      XCTAssertEqual(space.lookup(gpuAddress: gpuBase, bytes: 4096), first)
      XCTAssertNil(space.lookup(gpuAddress: gpuBase, bytes: 8192))
      XCTAssertNil(
        space.mapSystem(
          allocation: allocation, memory: headers.memory, memoryBytes: 12_288,
          buffer: headers.buffer, domain: headers.domain, facts: foreignDevice,
          allocationOffset: 4096, bytes: 4096, gpuAddress: gpuBase + 4096,
          access: readWrite),
        "a DMA domain belonging to another device composed into this address space")
      XCTAssertNil(
        space.mapSystem(
          allocation: allocation, memory: headers.memory, memoryBytes: 12_288,
          buffer: headers.buffer, domain: headers.domain, facts: trusted,
          allocationOffset: 2048, bytes: 4096, gpuAddress: gpuBase + 4096,
          access: readWrite),
        "a backing allocation subrange misaligned to the device page composed")
      guard let unalignedIo = GpuSystemMemoryMappingFacts(
        mapping: 77, buffer: headers.buffer.pointee.koid, memory: headers.memory.pointee.koid,
        domain: headers.domain.pointee.koid, device: 55, offset: 4096, bytes: 8192,
        ioAddress: 0x80_0800, access: .both)
      else { return XCTFail() }
      XCTAssertNil(
        space.mapSystem(
          allocation: allocation, memory: headers.memory, memoryBytes: 12_288,
          buffer: headers.buffer, domain: headers.domain, facts: unalignedIo,
          allocationOffset: 0, bytes: 4096, gpuAddress: gpuBase + 4096,
          access: readWrite),
        "a DMA I/O address misaligned to the device page composed")

      // A second range of the same charged allocation is valid only when the
      // exact GPU intervals are disjoint.
      XCTAssertNil(
        space.mapSystem(
          allocation: allocation, memory: headers.memory, memoryBytes: 12_288,
          buffer: headers.buffer, domain: headers.domain, facts: trusted,
          allocationOffset: 4096, bytes: 4096, gpuAddress: gpuBase + 2048,
          access: readWrite))
      XCTAssertNotNil(
        space.mapSystem(
          allocation: allocation, memory: headers.memory, memoryBytes: 12_288,
          buffer: headers.buffer, domain: headers.domain, facts: trusted,
          allocationOffset: 4096, bytes: 4096, gpuAddress: gpuBase + 4096,
          access: readWrite))
      XCTAssertEqual(space.count, 2)
      // Fixed storage is a hard capacity, never an allocator in the kernel path.
      XCTAssertNotNil(
        space.mapSystem(
          allocation: allocation, memory: headers.memory, memoryBytes: 12_288,
          buffer: headers.buffer, domain: headers.domain, facts: trusted,
          allocationOffset: 0, bytes: 4096, gpuAddress: gpuBase + 8192,
          access: readWrite))
      XCTAssertNotNil(
        space.mapSystem(
          allocation: allocation, memory: headers.memory, memoryBytes: 12_288,
          buffer: headers.buffer, domain: headers.domain, facts: trusted,
          allocationOffset: 0, bytes: 4096, gpuAddress: gpuBase + 12_288,
          access: readWrite))
      XCTAssertNil(
        space.mapSystem(
          allocation: allocation, memory: headers.memory, memoryBytes: 12_288,
          buffer: headers.buffer, domain: headers.domain, facts: trusted,
          allocationOffset: 0, bytes: 4096, gpuAddress: gpuBase + 16_384,
          access: readWrite))
      XCTAssertEqual(space.count, 4)
      // Four GPU translations aliasing subranges of one allocation remain one
      // memory charge and one allocation object; translation count is not a
      // memory-accounting multiplier.
      XCTAssertEqual(footprint.used, 8192)
      XCTAssertEqual(footprint.count, 1)

      guard let readFacts = facts(headers, access: .deviceRead),
        let writeFacts = facts(headers, access: .deviceWrite)
      else { return XCTFail() }
      // The direction is from the device's perspective: GPU reads/executed
      // code need device-read DMA; GPU stores need device-write DMA.
      let readSpaceStorage = UnsafeMutableBufferPointer<GpuTranslationRecord>.allocate(capacity: 1)
      readSpaceStorage.initialize(repeating: GpuTranslationRecord())
      defer {
        readSpaceStorage.deinitialize()
        readSpaceStorage.deallocate()
      }
      guard var direction = GpuAddressSpace(
        process: client.member, context: 44, device: 55, slotEpoch: 9,
        kind: .driverManaged, geometry: geometry, storage: readSpaceStorage)
      else { return XCTFail() }
      XCTAssertNil(
        direction.mapSystem(
          allocation: allocation, memory: headers.memory, memoryBytes: 12_288,
          buffer: headers.buffer, domain: headers.domain, facts: readFacts,
          allocationOffset: 0, bytes: 4096, gpuAddress: gpuBase, access: writeOnly))
      XCTAssertNil(
        direction.mapSystem(
          allocation: allocation, memory: headers.memory, memoryBytes: 12_288,
          buffer: headers.buffer, domain: headers.domain, facts: writeFacts,
          allocationOffset: 0, bytes: 4096, gpuAddress: gpuBase, access: execute))

      var invalidated: [UInt64] = []
      XCTAssertFalse(
        space.unmap(gpuAddress: gpuBase, bytes: 4096) { translation in
          invalidated.append(translation.gpuAddress)
          return false
        })
      XCTAssertEqual(invalidated, [gpuBase])
      XCTAssertNotNil(space.lookup(gpuAddress: gpuBase, bytes: 4096))
      XCTAssertTrue(
        space.unmap(gpuAddress: gpuBase, bytes: 4096) { translation in
          invalidated.append(translation.gpuAddress)
          return true
        })
      XCTAssertEqual(invalidated, [gpuBase, gpuBase])
      XCTAssertNil(space.lookup(gpuAddress: gpuBase, bytes: 4096))
      XCTAssertEqual(space.count, 3)

      space.disconnect()
      XCTAssertNil(
        space.mapSystem(
          allocation: allocation, memory: headers.memory, memoryBytes: 12_288,
          buffer: headers.buffer, domain: headers.domain, facts: trusted,
          allocationOffset: 0, bytes: 4096, gpuAddress: gpuBase, access: readWrite))
      var drained: [UInt64] = []
      XCTAssertTrue(
        space.drain { translation in
          drained.append(translation.gpuAddress)
          return true
        })
      XCTAssertEqual(drained, [gpuBase + 4096, gpuBase + 8192, gpuBase + 12_288])
      XCTAssertEqual(space.count, 0)
    }
  }

  func testDeviceLocalTranslationsAcceptCpuInvisibleObjectsAndRejectForeignApertures() {
    accounting { client, driver, tree, _, _, _ in
      guard case .installed(let name) = driver.install(client.header, rights: 0x200) else {
        return XCTFail()
      }
      let retire: (UnsafePointer<ObjectHeader>) -> Void = { _ in XCTFail() }
      var footprint = GpuFootprint(member: client.member, limit: .max, objectLimit: 2)
      var allocation = GpuAllocation(id: 32, bytes: 8192, backing: .deviceLocal)!
      XCTAssertTrue(
        footprint.charge(
          &allocation, client: client, name: name, driver: driver.reader, nonGpu: client.member.fixedFootprint,
          tree: tree, retire: retire))
      guard let aperture = GpuMemoryAperture(
        deviceBase: 0x10_0000, deviceBytes: 0x10_0000,
        cpuBase: 0x14_0000, cpuBytes: 0x4000, pageBytes: 0x1000),
        let geometry = makeGeometry(),
        let read = GpuTranslationAccess(read: true, write: false, execute: false)
      else { return XCTFail() }
      let records = UnsafeMutableBufferPointer<DeviceMemoryRecord>.allocate(capacity: 2)
      records.initialize(repeating: DeviceMemoryRecord())
      defer {
        records.deinitialize()
        records.deallocate()
      }
      guard var memory = DeviceMemoryTable(storage: records, aperture: aperture, device: 55) else {
        return XCTFail()
      }
      // CPU-invisible device-local memory is valid for a GPU translation; CPU
      // visibility is a property of a separate CPU mapping operation.
      let ids = KoidSource()
      let physical = gpuTestMemoryObject(ids)
      defer { releaseGpuTestObject(physical) }
      XCTAssertTrue(memory.register(base: 0x10_0000, bytes: 8192, cpuVisible: false))
      XCTAssertTrue(memory.register(base: 0x12_0000, bytes: 8192, cpuVisible: false))
      XCTAssertTrue(memory.bindAllocation(&allocation, base: 0x10_0000, memoryObject: physical))
      let storage = UnsafeMutableBufferPointer<GpuTranslationRecord>.allocate(capacity: 2)
      storage.initialize(repeating: GpuTranslationRecord())
      defer {
        storage.deinitialize()
        storage.deallocate()
      }
      guard var space = GpuAddressSpace(
        process: client.member, context: 44, device: 55, slotEpoch: 9,
        kind: .driverManaged, geometry: geometry, storage: storage)
      else { return XCTFail() }
      guard let translation = space.mapDeviceLocal(
        allocation: allocation, memoryBase: 0x10_0000, memoryBytes: 8192, table: memory,
        allocationOffset: 0, bytes: 4096, gpuAddress: gpuBase, access: read)
      else { return XCTFail("valid device-local translation rejected") }
      XCTAssertEqual(
        translation.backing, .deviceLocal(base: 0x10_0000, bytes: 8192))
      XCTAssertNil(
        space.mapDeviceLocal(
          allocation: allocation, memoryBase: 0x10_1000, memoryBytes: 8192, table: memory,
          allocationOffset: 0, bytes: 4096, gpuAddress: gpuBase + 4096, access: read))
      XCTAssertNil(
        space.mapDeviceLocal(
          allocation: allocation, memoryBase: 0x12_0000, memoryBytes: 8192, table: memory,
          allocationOffset: 0, bytes: 4096, gpuAddress: gpuBase + 4096, access: read),
        "a same-size registered object substituted for the allocation's bound object")
      XCTAssertNil(
        space.mapDeviceLocal(
          allocation: allocation, memoryBase: 0x10_0000, memoryBytes: 4096, table: memory,
          allocationOffset: 0, bytes: 4096, gpuAddress: gpuBase + 4096, access: read))
      XCTAssertNil(
        space.mapDeviceLocal(
          allocation: allocation, memoryBase: 0x10_0000, memoryBytes: 8192, table: memory,
          allocationOffset: 2048, bytes: 4096, gpuAddress: gpuBase + 4096, access: read),
        "a device-local backing subrange misaligned to the device page composed")
      let foreignRecords = UnsafeMutableBufferPointer<DeviceMemoryRecord>.allocate(capacity: 1)
      foreignRecords.initialize(repeating: DeviceMemoryRecord())
      defer {
        foreignRecords.deinitialize()
        foreignRecords.deallocate()
      }
      guard var foreignMemory = DeviceMemoryTable(
        storage: foreignRecords, aperture: aperture, device: 56),
        foreignMemory.register(base: 0x10_0000, bytes: 8192, cpuVisible: false)
      else { return XCTFail() }
      XCTAssertNil(
        space.mapDeviceLocal(
          allocation: allocation, memoryBase: 0x10_0000, memoryBytes: 8192, table: foreignMemory,
          allocationOffset: 0, bytes: 4096, gpuAddress: gpuBase + 4096, access: read),
        "another device's aperture object accepted")
      XCTAssertTrue(space.drain { _ in true })
    }
  }


  func testRandomizedTranslationChurnMatchesReferenceIntervals() {
    accounting(footprint: 32768) { client, driver, tree, _, _, _ in
      guard case .installed(let name) = driver.install(client.header, rights: 0x200) else {
        return XCTFail()
      }
      let retire: (UnsafePointer<ObjectHeader>) -> Void = { _ in XCTFail() }
      var footprint = GpuFootprint(member: client.member, limit: .max, objectLimit: 1)
      var allocation = GpuAllocation(id: 40, bytes: 16_384, backing: .deviceLocal)!
      XCTAssertTrue(
        footprint.charge(
          &allocation, client: client, name: name, driver: driver.reader, nonGpu: client.member.fixedFootprint,
          tree: tree, retire: retire))
      guard let aperture = GpuMemoryAperture(
        deviceBase: 0x20_0000, deviceBytes: 0x4000, pageBytes: 0x1000),
        let geometry = GpuAddressSpaceGeometry(
          base: gpuBase, bytes: 512 * 4096, pageBytes: 4096),
        let access = GpuTranslationAccess(read: true, write: true, execute: false)
      else { return XCTFail() }
      let memoryRecords = UnsafeMutableBufferPointer<DeviceMemoryRecord>.allocate(capacity: 1)
      memoryRecords.initialize(repeating: DeviceMemoryRecord())
      defer {
        memoryRecords.deinitialize()
        memoryRecords.deallocate()
      }
      guard var memory = DeviceMemoryTable(storage: memoryRecords, aperture: aperture, device: 55),
        memory.register(base: 0x20_0000, bytes: 16_384, cpuVisible: false)
      else { return XCTFail() }
      let ids = KoidSource()
      let physical = gpuTestMemoryObject(ids)
      defer { releaseGpuTestObject(physical) }
      XCTAssertTrue(memory.bindAllocation(&allocation, base: 0x20_0000, memoryObject: physical))
      let storage = UnsafeMutableBufferPointer<GpuTranslationRecord>.allocate(capacity: 96)
      storage.initialize(repeating: GpuTranslationRecord())
      defer {
        storage.deinitialize()
        storage.deallocate()
      }
      guard var space = GpuAddressSpace(
        process: client.member, context: 44, device: 55, slotEpoch: 9,
        kind: .driverManaged, geometry: geometry, storage: storage)
      else { return XCTFail() }
      var model: [UInt64: UInt64] = [:]
      var random: UInt64 = 0x9e37_79b9_7f4a_7c15
      func draw() -> UInt64 {
        random = random &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return random >> 11
      }
      func overlaps(_ firstBase: UInt64, _ firstBytes: UInt64, _ secondBase: UInt64,
        _ secondBytes: UInt64
      ) -> Bool {
        if firstBase <= secondBase { return secondBase - firstBase < firstBytes }
        return firstBase - secondBase < secondBytes
      }

      for step in 0..<600 {
        if draw() % 2 == 0 || model.isEmpty {
          let page = draw() % 512
          let gpuAddress = gpuBase + page * 4096
          let bytes = (1 + draw() % 4) * 4096
          let expected = model.count < 96 && page + bytes / 4096 <= 512
            && !model.contains { overlaps($0.key, $0.value, gpuAddress, bytes) }
          let actual = space.mapDeviceLocal(
            allocation: allocation, memoryBase: 0x20_0000, memoryBytes: 16_384, table: memory,
            allocationOffset: 0, bytes: bytes, gpuAddress: gpuAddress, access: access) != nil
          XCTAssertEqual(actual, expected, "insert step \(step)")
          if expected { model[gpuAddress] = bytes }
        } else {
          let keys = model.keys.sorted()
          let gpuAddress = keys[Int(draw() % UInt64(keys.count))]
          let exact = draw() % 4 != 0
          let bytes = exact ? model[gpuAddress]! : model[gpuAddress]! + 4096
          XCTAssertEqual(
            space.unmap(gpuAddress: gpuAddress, bytes: bytes) { _ in true }, exact,
            "remove step \(step)")
          if exact { model.removeValue(forKey: gpuAddress) }
        }
        XCTAssertEqual(space.count, model.count, "count step \(step)")
        if step % 25 == 0 {
          for (gpuAddress, bytes) in model {
            XCTAssertEqual(
              space.lookup(gpuAddress: gpuAddress, bytes: bytes)?.gpuAddress, gpuAddress,
              "lookup step \(step)")
          }
        }
      }
      XCTAssertTrue(space.drain { _ in true })
      XCTAssertEqual(space.count, 0)
    }
  }

  func testSharedVirtualRequiresNonzeroPasidAndDirtyStorageIsRejected() {
    accounting { client, _, _, _, _, _ in
      guard let geometry = makeGeometry() else { return XCTFail() }
      let storage = UnsafeMutableBufferPointer<GpuTranslationRecord>.allocate(capacity: 1)
      storage.initialize(repeating: GpuTranslationRecord())
      defer {
        storage.deinitialize()
        storage.deallocate()
      }
      XCTAssertTrue(
        GpuAddressSpace(
          process: client.member, context: 44, device: 55, slotEpoch: 9,
          kind: .sharedVirtual(pasid: 0), geometry: geometry, storage: storage) == nil)
      guard let pasidSpace = GpuAddressSpace(
        process: client.member, context: 44, device: 55, slotEpoch: 9,
        kind: .sharedVirtual(pasid: 7), geometry: geometry, storage: storage)
      else { return XCTFail("nonzero PASID shared-virtual space rejected") }
      XCTAssertEqual(pasidSpace.kind, .sharedVirtual(pasid: 7))
      let dirty = UnsafeMutableBufferPointer<GpuTranslationRecord>.allocate(capacity: 1)
      dirty.initialize(repeating: GpuTranslationRecord())
      defer {
        dirty.deinitialize()
        dirty.deallocate()
      }
      guard let access = GpuTranslationAccess(read: true, write: false, execute: false)
      else { return XCTFail() }
      dirty[0].payload = GpuTranslation(
        gpuAddress: gpuBase, bytes: 4096, allocation: 1, allocationOffset: 0,
        backing: .deviceLocal(base: 0x1000, bytes: 4096), access: access)
      XCTAssertTrue(
        GpuAddressSpace(
          process: client.member, context: 44, device: 55, slotEpoch: 9,
          kind: .driverManaged, geometry: geometry, storage: dirty) == nil)
    }
  }
}
