import TarwinGPU
import TarwinGPUMemoryObjects
import TarwinKMetal
import TarwinMM
import TarwinObject
import XCTest

final class DeviceMemoryObjectTests: XCTestCase {
  private let apertureBase = UInt64(8 * testPageBytes)
  private let objectBytes = UInt64(2 * testPageBytes)
  private let device = UInt64(55)
  private let epoch = UInt64(9)

  private func aperture() -> GpuMemoryAperture? {
    GpuMemoryAperture(
      deviceBase: apertureBase, deviceBytes: UInt64(8 * testPageBytes),
      cpuBase: apertureBase, cpuBytes: UInt64(8 * testPageBytes),
      pageBytes: UInt64(testPageBytes))
  }

  private func tableStorage() -> UnsafeMutableBufferPointer<DeviceMemoryRecord> {
    let storage = UnsafeMutableBufferPointer<DeviceMemoryRecord>.allocate(capacity: 8)
    storage.initialize(repeating: DeviceMemoryRecord())
    return storage
  }

  func testDeviceLocalMemoryIsARegisteredExactPhysicalMemoryObject() {
    gpuMemoryAccounting { client, driver, tree in
      guard case .installed(let name) = driver.install(client.header, rights: 0) else {
        return XCTFail()
      }
      let noRetire: (UnsafePointer<ObjectHeader>) -> Void = { _ in XCTFail() }
      var footprint = GpuFootprint(member: client.member, limit: .max, objectLimit: 2)
      var allocation = GpuAllocation(id: 31, bytes: objectBytes, backing: .deviceLocal)!
      XCTAssertTrue(
        footprint.charge(
          &allocation, client: client, name: name, driver: driver.reader, nonGpu: client.member.fixedFootprint,
          tree: tree, retire: noRetire))
      let harness = GpuMemoryObjectsHarness(objects: 8, frames: 32, physicalPages: 8...15)
      let storage = tableStorage()
      defer {
        storage.deinitialize()
        storage.deallocate()
      }
      guard var table = DeviceMemoryTable(storage: storage, aperture: aperture()!, device: device)
      else { return XCTFail() }

      guard let object = GpuDeviceMemoryObjects.createRegistered(
        objects: harness.memory.objects, table: &table,
        base: apertureBase, bytes: objectBytes, cpuVisible: true)
      else { return XCTFail("registered physical object was not created") }
      let header = harness.publish(object)
      defer { harness.releaseHeader(header) }
      XCTAssertTrue(
        GpuDeviceMemoryObjects.exactPhysicalObject(
          object, memory: header, composition: harness.memory,
          base: apertureBase, bytes: objectBytes))
      XCTAssertFalse(
        GpuDeviceMemoryObjects.exactPhysicalObject(
          object, memory: header, composition: harness.memory,
          base: apertureBase + UInt64(testPageBytes), bytes: objectBytes))
      XCTAssertNil(
        GpuDeviceMemoryObjects.createRegistered(
          objects: harness.memory.objects, table: &table,
          base: apertureBase, bytes: objectBytes, cpuVisible: false),
        "overlapping device memory registrations are refused")

      guard let proof = GpuDeviceMemoryObjects.bind(
        allocation: &allocation, memoryObject: object, memory: header,
        composition: harness.memory, table: &table,
        base: apertureBase, slotEpoch: epoch)
      else { return XCTFail("the exact object did not bind") }
      XCTAssertEqual(proof.allocation, allocation.id)
      XCTAssertEqual(proof.memory, header.pointee.koid)
      XCTAssertEqual(proof.device, device)
      XCTAssertTrue(proof.cpuVisible)
      XCTAssertTrue(
        GpuDeviceMemoryObjects.validate(
          proof, allocation: allocation, memory: header,
          composition: harness.memory, table: table, device: device, slotEpoch: epoch))
      XCTAssertFalse(
        GpuDeviceMemoryObjects.validate(
          proof, allocation: allocation, memory: header,
          composition: harness.memory, table: table, device: device + 1, slotEpoch: epoch),
        "a proof does not transfer to another device")
      XCTAssertFalse(
        GpuDeviceMemoryObjects.validate(
          proof, allocation: allocation, memory: header,
          composition: harness.memory, table: table, device: device, slotEpoch: epoch + 1),
        "a proof does not survive a replacement slot epoch")

      var cpuAlias: GpuDeviceCpuMapping? = nil
      guard let access = GpuDeviceCpuAccess(read: true, write: true),
        let mapped = GpuDeviceMemoryObjects.mapCpu(
          proof, allocation: allocation, memory: header,
          composition: harness.memory, table: &table,
          process: client.member, context: 44,
          device: device, slotEpoch: epoch, access: access,
          installNeverExecutableDeviceMemory: { candidate in
            cpuAlias = candidate
            return candidate.process == client.member.id && candidate.context == 44
          })
      else { return XCTFail("CPU-visible registered memory did not map") }
      XCTAssertEqual(mapped.alias, cpuAlias?.alias)
      XCTAssertFalse(
        GpuDeviceMemoryObjects.unbind(
          proof, allocation: &allocation, memory: header,
          composition: harness.memory, table: &table,
          deviceReferencesDrained: { _ in true }),
        "a live CPU alias blocks retirement of the object binding")
      XCTAssertTrue(
        table.unmapCpu(mapped, unmapAndSynchronize: { $0.alias == mapped.alias }))
      let allocationID = allocation.id
      XCTAssertTrue(
        GpuDeviceMemoryObjects.unbind(
          proof, allocation: &allocation, memory: header,
          composition: harness.memory, table: &table,
          deviceReferencesDrained: { $0 == allocationID }))
    }
  }

  func testRegisteredPhysicalObjectPublishesAsOneKernelComposition() {
    let harness = GpuMemoryObjectsHarness(objects: 1, frames: 32, physicalPages: 8...15)
    let storage = tableStorage()
    defer {
      storage.deinitialize()
      storage.deallocate()
    }
    guard var table = DeviceMemoryTable(storage: storage, aperture: aperture()!, device: device)
    else { return XCTFail() }
    let allocator = TestDeviceMemoryObjectAllocator(harness: harness)

    guard let published = GpuDeviceMemoryObjects.createRegisteredPublished(
      composition: &harness.memory, table: &table,
      base: apertureBase, bytes: objectBytes, cpuVisible: true,
      maximumRights: 0x1234, allocator: allocator)
    else { return XCTFail("registered physical object did not publish") }
    defer { harness.releaseHeader(UnsafeMutablePointer(mutating: published.memory)!) }

    XCTAssertEqual(published.koid, published.memory.pointee.koid)
    XCTAssertEqual(published.memory.pointee.maximumRights, 0x1234)
    XCTAssertEqual(harness.memory.object(forKoid: published.koid), published.object)
    XCTAssertEqual(harness.memory.koid(forObject: published.object), published.koid)
    XCTAssertNotNil(table.lookup(base: apertureBase, bytes: objectBytes))
    XCTAssertTrue(
      GpuDeviceMemoryObjects.exactPhysicalObject(
        published.object, memory: published.memory, composition: harness.memory,
        base: apertureBase, bytes: objectBytes))
    XCTAssertEqual(allocator.discarded, 0)
  }

  func testPublicationMintFailureRollsBackEveryPiece() {
    let harness = GpuMemoryObjectsHarness(objects: 1, frames: 32, physicalPages: 8...15)
    let storage = tableStorage()
    defer {
      storage.deinitialize()
      storage.deallocate()
    }
    guard var table = DeviceMemoryTable(storage: storage, aperture: aperture()!, device: device)
    else { return XCTFail() }
    let allocator = TestDeviceMemoryObjectAllocator(harness: harness)
    allocator.failNextMint = true

    XCTAssertNil(
      GpuDeviceMemoryObjects.createRegisteredPublished(
        composition: &harness.memory, table: &table,
        base: apertureBase, bytes: objectBytes, cpuVisible: true,
        maximumRights: 0x300, allocator: allocator))
    XCTAssertNil(table.lookup(base: apertureBase, bytes: objectBytes))
    XCTAssertEqual(allocator.discarded, 0)

    guard let retry = GpuDeviceMemoryObjects.createRegisteredPublished(
      composition: &harness.memory, table: &table,
      base: apertureBase, bytes: objectBytes, cpuVisible: true,
      maximumRights: 0x300, allocator: allocator)
    else { return XCTFail("mint failure leaked the object or binding reservation") }
    harness.releaseHeader(UnsafeMutablePointer(mutating: retry.memory)!)
  }

  func testPublicationRegistrationFailureDiscardsMintedHeaderAndRetriesCleanly() {
    let harness = GpuMemoryObjectsHarness(objects: 1, frames: 32, physicalPages: 8...15)
    let storage = tableStorage()
    defer {
      storage.deinitialize()
      storage.deallocate()
    }
    guard var table = DeviceMemoryTable(storage: storage, aperture: aperture()!, device: device)
    else { return XCTFail() }
    XCTAssertTrue(table.register(base: apertureBase, bytes: objectBytes, cpuVisible: false))
    let allocator = TestDeviceMemoryObjectAllocator(harness: harness)

    XCTAssertNil(
      GpuDeviceMemoryObjects.createRegisteredPublished(
        composition: &harness.memory, table: &table,
        base: apertureBase, bytes: objectBytes, cpuVisible: true,
        maximumRights: 0x300, allocator: allocator))
    XCTAssertEqual(allocator.discarded, 1)
    XCTAssertTrue(table.unregister(base: apertureBase, bytes: objectBytes))

    guard let retry = GpuDeviceMemoryObjects.createRegisteredPublished(
      composition: &harness.memory, table: &table,
      base: apertureBase, bytes: objectBytes, cpuVisible: true,
      maximumRights: 0x300, allocator: allocator)
    else { return XCTFail("registration failure leaked the object or binding reservation") }
    harness.releaseHeader(UnsafeMutablePointer(mutating: retry.memory)!)
  }

  func testWrongMemoryObjectCannotBindAsTheApertureObject() {
    gpuMemoryAccounting { client, driver, tree in
      guard case .installed(let name) = driver.install(client.header, rights: 0) else {
        return XCTFail()
      }
      let noRetire: (UnsafePointer<ObjectHeader>) -> Void = { _ in XCTFail() }
      var footprint = GpuFootprint(member: client.member, limit: .max, objectLimit: 2)
      var allocation = GpuAllocation(id: 32, bytes: objectBytes, backing: .deviceLocal)!
      XCTAssertTrue(
        footprint.charge(
          &allocation, client: client, name: name, driver: driver.reader, nonGpu: client.member.fixedFootprint,
          tree: tree, retire: noRetire))
      let harness = GpuMemoryObjectsHarness(objects: 8, frames: 32, physicalPages: 8...15)
      let storage = tableStorage()
      defer {
        storage.deinitialize()
        storage.deallocate()
      }
      guard var table = DeviceMemoryTable(storage: storage, aperture: aperture()!, device: device)
      else { return XCTFail() }
      guard let object = GpuDeviceMemoryObjects.createRegistered(
        objects: harness.memory.objects, table: &table,
        base: apertureBase, bytes: objectBytes, cpuVisible: true)
      else { return XCTFail() }
      let physicalHeader = harness.publish(object)
      defer { harness.releaseHeader(physicalHeader) }
      let (anonymous, anonymousHeader) = harness.anonymous(pages: 2)
      defer { harness.releaseHeader(anonymousHeader) }
      _ = anonymous

      XCTAssertNil(
        GpuDeviceMemoryObjects.bind(
          allocation: &allocation, memoryObject: object, memory: anonymousHeader,
          composition: harness.memory, table: &table,
          base: apertureBase, slotEpoch: epoch),
        "the registered range cannot be bound through a different Memory object")
      XCTAssertNil(
        GpuDeviceMemoryObjects.bind(
          allocation: &allocation, memoryObject: object, memory: physicalHeader,
          composition: harness.memory, table: &table,
          base: apertureBase + UInt64(testPageBytes), slotEpoch: epoch),
        "a different aperture address is not the registered object")
    }
  }

  func testDeviceLocalAddressSpacePublicationUsesProofAndKMetalRights() {
    gpuMemoryAccounting { client, driver, tree in
      guard case .installed(let name) = driver.install(client.header, rights: 0) else {
        return XCTFail()
      }
      let noRetire: (UnsafePointer<ObjectHeader>) -> Void = { _ in XCTFail() }
      var footprint = GpuFootprint(member: client.member, limit: .max, objectLimit: 2)
      var allocation = GpuAllocation(id: 33, bytes: objectBytes, backing: .deviceLocal)!
      XCTAssertTrue(
        footprint.charge(
          &allocation, client: client, name: name, driver: driver.reader, nonGpu: client.member.fixedFootprint,
          tree: tree, retire: noRetire))
      let harness = GpuMemoryObjectsHarness(objects: 8, frames: 32, physicalPages: 8...15)
      let storage = tableStorage()
      defer {
        storage.deinitialize()
        storage.deallocate()
      }
      guard var table = DeviceMemoryTable(storage: storage, aperture: aperture()!, device: device)
      else { return XCTFail() }
      guard let object = GpuDeviceMemoryObjects.createRegistered(
        objects: harness.memory.objects, table: &table,
        base: apertureBase, bytes: objectBytes, cpuVisible: true)
      else { return XCTFail() }
      let header = harness.publish(object)
      defer { harness.releaseHeader(header) }
      guard let proof = GpuDeviceMemoryObjects.bind(
        allocation: &allocation, memoryObject: object, memory: header,
        composition: harness.memory, table: &table,
        base: apertureBase, slotEpoch: epoch)
      else { return XCTFail() }

      let translationStorage = UnsafeMutableBufferPointer<GpuTranslationRecord>.allocate(capacity: 4)
      translationStorage.initialize(repeating: GpuTranslationRecord())
      defer {
        translationStorage.deinitialize()
        translationStorage.deallocate()
      }
      let gpuBase = UInt64(0x1_0000_0000)
      guard let geometry = GpuAddressSpaceGeometry(
        base: gpuBase, bytes: 0x1_0000, pageBytes: UInt64(testPageBytes)),
        var space = GpuAddressSpace(
          process: client.member, context: 44, device: device, slotEpoch: epoch,
          kind: .driverManaged, geometry: geometry, storage: translationStorage)
      else { return XCTFail() }
      let readWrite = KMetalBufferAccess.deviceRead | KMetalBufferAccess.deviceWrite
      guard let translation = space.mapDeviceLocalMemory(
        allocation: allocation, proof: proof, memory: header,
        composition: harness.memory, table: table,
        allocationOffset: 0, bytes: UInt64(testPageBytes),
        gpuAddress: gpuBase, objectAccess: readWrite)
      else { return XCTFail("the exact device-local object did not publish") }
      XCTAssertEqual(translation.allocation, allocation.id)
      XCTAssertEqual(space.count, 1)
      XCTAssertNil(
        space.mapDeviceLocalMemory(
          allocation: allocation, proof: proof, memory: header,
          composition: harness.memory, table: table,
          allocationOffset: UInt64(testPageBytes), bytes: UInt64(testPageBytes),
          gpuAddress: gpuBase + UInt64(testPageBytes),
          objectAccess: KMetalBufferAccess.deviceWrite | KMetalBufferAccess.deviceExecute),
        "writable executable memory never publishes")
      XCTAssertNil(
        space.mapDeviceLocalMemory(
          allocation: allocation, proof: proof, memory: header,
          composition: harness.memory, table: table,
          allocationOffset: UInt64(testPageBytes), bytes: UInt64(testPageBytes),
          gpuAddress: gpuBase, objectAccess: readWrite),
        "overlapping GPU translations never publish")
    }
  }
}
