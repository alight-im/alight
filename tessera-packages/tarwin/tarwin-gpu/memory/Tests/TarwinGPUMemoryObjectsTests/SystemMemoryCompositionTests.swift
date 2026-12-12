import TarwinGPU
import TarwinGPUMemoryObjects
import TarwinKMetal
import TarwinMM
import TarwinObject
import XCTest

final class SystemMemoryCompositionTests: XCTestCase {
  private let device = UInt64(55)
  private let epoch = UInt64(9)
  private let allocationBytes = UInt64(2 * testPageBytes)

  private func objects(
    _ harness: GpuMemoryObjectsHarness
  ) -> (memory: UnsafeMutablePointer<ObjectHeader>, buffer: UnsafeMutablePointer<ObjectHeader>,
    domain: UnsafeMutablePointer<ObjectHeader>)
  {
    (
      harness.header(TarwinKind.memory), harness.header(TarwinKind.dmaBuffer),
      harness.header(TarwinKind.iommuDomain)
    )
  }

  private func facts(
    memory: UnsafeMutablePointer<ObjectHeader>, buffer: UnsafeMutablePointer<ObjectHeader>,
    domain: UnsafeMutablePointer<ObjectHeader>, access: GpuSystemMemoryAccess = .both,
    device: UInt64? = nil, offset: UInt64 = UInt64(testPageBytes),
    bytes: UInt64? = nil, ioAddress: UInt64 = 0x80_0000
  ) -> GpuSystemMemoryMappingFacts? {
    GpuSystemMemoryMappingFacts(
      mapping: 77, buffer: buffer.pointee.koid, memory: memory.pointee.koid,
      domain: domain.pointee.koid, device: device ?? self.device,
      offset: offset, bytes: bytes ?? allocationBytes, ioAddress: ioAddress,
      access: access)
  }

  private func refuse(
    _ result: GpuSystemMemoryCompositionValidation,
    _ expected: GpuSystemMemoryCompositionRefusal,
    file: StaticString = #filePath, line: UInt = #line
  ) {
    guard case .refused(let refusal) = result, refusal == expected else {
      XCTFail("expected \(expected), got \(result)", file: file, line: line)
      return
    }
  }

  func testSystemCompositionRereadsMemoryFactsAndValidatesDirectionExactly() {
    gpuMemoryAccounting { client, driver, tree in
      guard case .installed(let name) = driver.install(client.header, rights: 0) else {
        return XCTFail()
      }
      let noRetire: (UnsafePointer<ObjectHeader>) -> Void = { _ in XCTFail() }
      var footprint = GpuFootprint(member: client.member, limit: .max, objectLimit: 2)
      var allocation = GpuAllocation(id: 41, bytes: allocationBytes, backing: .system)!
      XCTAssertTrue(
        footprint.charge(
          &allocation, client: client, name: name, driver: driver.reader, nonGpu: client.member.fixedFootprint,
          tree: tree, retire: noRetire))
      let harness = GpuMemoryObjectsHarness(objects: 8, frames: 32)
      let (memoryObject, memory) = harness.anonymous(pages: 3)
      defer { harness.releaseHeader(memory) }
      let buffer = harness.header(TarwinKind.dmaBuffer)
      let domain = harness.header(TarwinKind.iommuDomain)
      defer {
        harness.releaseHeader(buffer)
        harness.releaseHeader(domain)
      }
      guard let trusted = facts(memory: memory, buffer: buffer, domain: domain),
        let readWrite = GpuTranslationAccess(read: true, write: true, execute: false)
      else { return XCTFail() }

      let validated = GpuSystemMemoryComposition.validate(
        allocation: allocation, memoryObject: memoryObject, memory: memory,
        buffer: buffer, domain: domain, facts: trusted,
        expectedDevice: device, slotEpoch: epoch,
        requiredAccess: readWrite, composition: harness.memory)
      guard case .valid(let proof) = validated else {
        return XCTFail("the exact system memory composition was refused: \(validated)")
      }
      XCTAssertEqual(proof.memoryBytes, UInt64(3 * testPageBytes),
        "the size is the memory object's own geometry, not a driver-supplied size")
      XCTAssertEqual(proof.binding.memory, memory.pointee.koid)
      XCTAssertEqual(proof.device, device)
      XCTAssertEqual(proof.slotEpoch, epoch)

      let wrongObject = harness.anonymous(pages: 3)
      defer { harness.releaseHeader(wrongObject.header) }
      refuse(
        GpuSystemMemoryComposition.validate(
          allocation: allocation, memoryObject: wrongObject.object, memory: memory,
          buffer: buffer, domain: domain, facts: trusted,
          expectedDevice: device, slotEpoch: epoch,
          requiredAccess: readWrite, composition: harness.memory),
        .memoryBinding)

      guard let foreignDevice = facts(
        memory: memory, buffer: buffer, domain: domain, device: device + 1),
        let outOfRange = facts(
          memory: memory, buffer: buffer, domain: domain,
          offset: UInt64(2 * testPageBytes)),
        let unaligned = facts(
          memory: memory, buffer: buffer, domain: domain, offset: UInt64(testPageBytes / 2))
      else { return XCTFail() }
      refuse(
        GpuSystemMemoryComposition.validate(
          allocation: allocation, memoryObject: memoryObject, memory: memory,
          buffer: buffer, domain: domain, facts: foreignDevice,
          expectedDevice: device, slotEpoch: epoch,
          requiredAccess: readWrite, composition: harness.memory),
        .shape)
      refuse(
        GpuSystemMemoryComposition.validate(
          allocation: allocation, memoryObject: memoryObject, memory: memory,
          buffer: buffer, domain: domain, facts: outOfRange,
          expectedDevice: device, slotEpoch: epoch,
          requiredAccess: readWrite, composition: harness.memory),
        .shape)
      refuse(
        GpuSystemMemoryComposition.validate(
          allocation: allocation, memoryObject: memoryObject, memory: memory,
          buffer: buffer, domain: domain, facts: unaligned,
          expectedDevice: device, slotEpoch: epoch,
          requiredAccess: readWrite, composition: harness.memory),
        .shape)
    }
  }

  func testSharedPhysicalMemoryCannotLaunderFirmwareOrDeviceMemoryIntoDma() {
    gpuMemoryAccounting { client, driver, tree in
      guard case .installed(let name) = driver.install(client.header, rights: 0) else {
        return XCTFail()
      }
      let noRetire: (UnsafePointer<ObjectHeader>) -> Void = { _ in XCTFail() }
      var footprint = GpuFootprint(member: client.member, limit: .max, objectLimit: 2)
      var allocation = GpuAllocation(id: 44, bytes: allocationBytes, backing: .system)!
      XCTAssertTrue(
        footprint.charge(
          &allocation, client: client, name: name, driver: driver.reader,
          nonGpu: client.member.fixedFootprint, tree: tree, retire: noRetire))
      let harness = GpuMemoryObjectsHarness(objects: 8, frames: 32, physicalPages: 8...13)
      let buffer = harness.header(TarwinKind.dmaBuffer)
      let domain = harness.header(TarwinKind.iommuDomain)
      defer {
        harness.releaseHeader(buffer)
        harness.releaseHeader(domain)
      }
      guard let readWrite = GpuTranslationAccess(read: true, write: true, execute: false)
      else { return XCTFail() }

      for (use, firstPage) in [
        (PhysicalMemoryUse.mmioRange, 8),
        (PhysicalMemoryUse.firmwareTable, 11),
      ] {
        guard let physical = harness.memory.objects.create(
          kind: .physical, pages: 3,
          physicalBase: UInt64(firstPage * testPageBytes), physicalUse: use)
        else { return XCTFail("no physical object") }
        let directHeader = harness.publish(physical)
        defer { harness.releaseHeader(directHeader) }
        guard let trustedDirect = facts(
          memory: directHeader, buffer: buffer, domain: domain)
        else { return XCTFail() }
        refuse(
          GpuSystemMemoryComposition.validate(
            allocation: allocation, memoryObject: physical, memory: directHeader,
            buffer: buffer, domain: domain, facts: trustedDirect,
            expectedDevice: device, slotEpoch: epoch,
            requiredAccess: readWrite, composition: harness.memory),
          .notSystemMemory)

        // The view itself has `.shared` kind and no `PhysicalMemoryUse`.
        // Validation must follow the backing object instead of accepting
        // that empty metadata as ordinary system RAM.
        guard let view = harness.memory.objects.sliceShared(physical, offset: 0, count: 3)
        else { return XCTFail("no shared physical window") }
        let viewHeader = harness.publish(view)
        defer { harness.releaseHeader(viewHeader) }
        guard let trustedView = facts(memory: viewHeader, buffer: buffer, domain: domain)
        else { return XCTFail() }
        refuse(
          GpuSystemMemoryComposition.validate(
            allocation: allocation, memoryObject: view, memory: viewHeader,
            buffer: buffer, domain: domain, facts: trustedView,
            expectedDevice: device, slotEpoch: epoch,
            requiredAccess: readWrite, composition: harness.memory),
          .notSystemMemory)
      }
    }
  }

  func testExecutableFetchesNeedDeviceReadDmaAndWritesNeedDeviceWriteDma() {
    gpuMemoryAccounting { client, driver, tree in
      guard case .installed(let name) = driver.install(client.header, rights: 0) else {
        return XCTFail()
      }
      let noRetire: (UnsafePointer<ObjectHeader>) -> Void = { _ in XCTFail() }
      var footprint = GpuFootprint(member: client.member, limit: .max, objectLimit: 2)
      var allocation = GpuAllocation(id: 42, bytes: allocationBytes, backing: .system)!
      XCTAssertTrue(
        footprint.charge(
          &allocation, client: client, name: name, driver: driver.reader, nonGpu: client.member.fixedFootprint,
          tree: tree, retire: noRetire))
      let harness = GpuMemoryObjectsHarness(objects: 8, frames: 32)
      let (memoryObject, memory) = harness.anonymous(pages: 3)
      defer { harness.releaseHeader(memory) }
      let buffer = harness.header(TarwinKind.dmaBuffer)
      let domain = harness.header(TarwinKind.iommuDomain)
      defer {
        harness.releaseHeader(buffer)
        harness.releaseHeader(domain)
      }
      guard let execute = GpuTranslationAccess(read: false, write: false, execute: true),
        let write = GpuTranslationAccess(read: false, write: true, execute: false),
        let readOnlyDma = facts(
          memory: memory, buffer: buffer, domain: domain, access: .deviceRead),
        let writeOnlyDma = facts(
          memory: memory, buffer: buffer, domain: domain, access: .deviceWrite)
      else { return XCTFail() }

      guard case .valid = GpuSystemMemoryComposition.validate(
        allocation: allocation, memoryObject: memoryObject, memory: memory,
        buffer: buffer, domain: domain, facts: readOnlyDma,
        expectedDevice: device, slotEpoch: epoch,
        requiredAccess: execute, composition: harness.memory)
      else { return XCTFail("device-read DMA does cover executable fetch") }
      refuse(
        GpuSystemMemoryComposition.validate(
          allocation: allocation, memoryObject: memoryObject, memory: memory,
          buffer: buffer, domain: domain, facts: writeOnlyDma,
          expectedDevice: device, slotEpoch: epoch,
          requiredAccess: execute, composition: harness.memory),
        .direction)
      refuse(
        GpuSystemMemoryComposition.validate(
          allocation: allocation, memoryObject: memoryObject, memory: memory,
          buffer: buffer, domain: domain, facts: readOnlyDma,
          expectedDevice: device, slotEpoch: epoch,
          requiredAccess: write, composition: harness.memory),
        .direction)
      guard case .valid = GpuSystemMemoryComposition.validate(
        allocation: allocation, memoryObject: memoryObject, memory: memory,
        buffer: buffer, domain: domain, facts: writeOnlyDma,
        expectedDevice: device, slotEpoch: epoch,
        requiredAccess: write, composition: harness.memory)
      else { return XCTFail("device-write DMA does cover a device write") }
    }
  }

  func testAddressSpacePublicationComposesExactMemoryObjectAndKMetalRights() {
    gpuMemoryAccounting { client, driver, tree in
      guard case .installed(let name) = driver.install(client.header, rights: 0) else {
        return XCTFail()
      }
      let noRetire: (UnsafePointer<ObjectHeader>) -> Void = { _ in XCTFail() }
      var footprint = GpuFootprint(member: client.member, limit: .max, objectLimit: 2)
      var allocation = GpuAllocation(id: 43, bytes: allocationBytes, backing: .system)!
      XCTAssertTrue(
        footprint.charge(
          &allocation, client: client, name: name, driver: driver.reader, nonGpu: client.member.fixedFootprint,
          tree: tree, retire: noRetire))
      let harness = GpuMemoryObjectsHarness(objects: 8, frames: 32)
      let (memoryObject, memory) = harness.anonymous(pages: 3)
      defer { harness.releaseHeader(memory) }
      let buffer = harness.header(TarwinKind.dmaBuffer)
      let domain = harness.header(TarwinKind.iommuDomain)
      defer {
        harness.releaseHeader(buffer)
        harness.releaseHeader(domain)
      }
      guard let trusted = facts(memory: memory, buffer: buffer, domain: domain) else {
        return XCTFail()
      }
      let storage = UnsafeMutableBufferPointer<GpuTranslationRecord>.allocate(capacity: 4)
      storage.initialize(repeating: GpuTranslationRecord())
      defer {
        storage.deinitialize()
        storage.deallocate()
      }
      let gpuBase = UInt64(0x1_0000_0000)
      guard let geometry = GpuAddressSpaceGeometry(
        base: gpuBase, bytes: 0x1_0000, pageBytes: UInt64(testPageBytes)),
        var space = GpuAddressSpace(
          process: client.member, context: 44, device: device, slotEpoch: epoch,
          kind: .driverManaged, geometry: geometry, storage: storage)
      else { return XCTFail() }
      let readWrite = KMetalBufferAccess.deviceRead | KMetalBufferAccess.deviceWrite
      guard let translation = space.mapSystemMemory(
        allocation: allocation, memoryObject: memoryObject, memory: memory,
        buffer: buffer, domain: domain, facts: trusted, composition: harness.memory,
        allocationOffset: 0, bytes: UInt64(testPageBytes),
        gpuAddress: gpuBase, objectAccess: readWrite)
      else { return XCTFail("the exact composition did not publish") }
      XCTAssertEqual(translation.allocation, allocation.id)
      XCTAssertEqual(translation.bytes, UInt64(testPageBytes))
      XCTAssertEqual(space.count, 1)
      XCTAssertNil(
        space.mapSystemMemory(
          allocation: allocation, memoryObject: memoryObject, memory: memory,
          buffer: buffer, domain: domain, facts: trusted, composition: harness.memory,
          allocationOffset: UInt64(testPageBytes), bytes: UInt64(testPageBytes),
          gpuAddress: gpuBase + UInt64(testPageBytes),
          objectAccess: KMetalBufferAccess.deviceWrite | KMetalBufferAccess.deviceExecute),
        "writable executable memory never publishes")
      XCTAssertNil(
        space.mapSystemMemory(
          allocation: allocation, memoryObject: memoryObject, memory: memory,
          buffer: buffer, domain: domain, facts: trusted, composition: harness.memory,
          allocationOffset: UInt64(testPageBytes), bytes: UInt64(testPageBytes),
          gpuAddress: gpuBase, objectAccess: readWrite),
        "overlapping GPU memory never publishes")
    }
  }
}
