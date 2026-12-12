import TarwinGPU
import TarwinObject
import XCTest

final class SparseTests: XCTestCase {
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

  private func releaseObjects(
    _ objects: (UnsafeMutablePointer<ObjectHeader>, UnsafeMutablePointer<ObjectHeader>, UnsafeMutablePointer<ObjectHeader>)
  ) {
    for pointer in [objects.0, objects.1, objects.2] {
      XCTAssertEqual(pointer.pointee.release(), .destroy)
      pointer.deinitialize(count: 1)
      pointer.deallocate()
    }
  }

  private func facts(
    _ headers: (UnsafeMutablePointer<ObjectHeader>, UnsafeMutablePointer<ObjectHeader>, UnsafeMutablePointer<ObjectHeader>),
    access: GpuSystemMemoryAccess = .both, device: UInt64 = 55,
    offset: UInt64 = 4096, ioAddress: UInt64 = 0x8000, bytes: UInt64 = 8192
  ) -> GpuSystemMemoryMappingFacts? {
    GpuSystemMemoryMappingFacts(
      mapping: 77, buffer: headers.1.pointee.koid, memory: headers.0.pointee.koid,
      domain: headers.2.pointee.koid, device: device, offset: offset, bytes: bytes,
      ioAddress: ioAddress, access: access)
  }

  private func sparseStorage(
    _ count: Int
  ) -> UnsafeMutableBufferPointer<GpuSparseRegionRecord> {
    let storage = UnsafeMutableBufferPointer<GpuSparseRegionRecord>.allocate(capacity: count)
    storage.initialize(repeating: GpuSparseRegionRecord())
    return storage
  }

  private func releaseSparseStorage(_ storage: UnsafeMutableBufferPointer<GpuSparseRegionRecord>) {
    storage.deinitialize()
    storage.deallocate()
  }

  func testGeometryAndUnbackedAccessFollowNegotiationExactly() {
    accounting { client, _, _, _, _, _ in
      XCTAssertNil(GpuSparseGeometry(regionBytes: 0, regionCount: 1, unbackedRead: .fault))
      XCTAssertNil(GpuSparseGeometry(regionBytes: 4096, regionCount: 0, unbackedRead: .fault))
      guard let zeroGeometry = GpuSparseGeometry(regionBytes: 4096, regionCount: 2, unbackedRead: .zero),
        let faultGeometry = GpuSparseGeometry(regionBytes: 4096, regionCount: 2, unbackedRead: .fault)
      else { return XCTFail() }
      let zeroStorage = sparseStorage(2)
      defer { releaseSparseStorage(zeroStorage) }
      let faultStorage = sparseStorage(2)
      defer { releaseSparseStorage(faultStorage) }
      guard var zeroFill = GpuSparseResidency(
        process: client.member, context: 4, device: 55, slotEpoch: 7,
        geometry: zeroGeometry, storage: zeroStorage),
        var faults = GpuSparseResidency(
          process: client.member, context: 4, device: 55, slotEpoch: 7,
          geometry: faultGeometry, storage: faultStorage)
      else { return XCTFail() }
      XCTAssertEqual(zeroFill.access(region: 0, write: false), GpuSparseAccess.zero)
      XCTAssertEqual(zeroFill.access(region: 0, write: true), GpuSparseAccess.fault)
      XCTAssertEqual(faults.access(region: 0, write: false), GpuSparseAccess.fault)
      XCTAssertNil(zeroFill.access(region: 2, write: false))
      XCTAssertNil(zeroFill.binding(region: 0))
      zeroFill.disconnect()
      faults.disconnect()
    }
  }

  func testSystemBindingValidationAtomicInstallAndInvalidationOrdering() {
    accounting(
      entitlements: TarwinEntitlement.kmetal(0)!,
      executableEntitlements: TarwinEntitlement.kmetal(0)!) { client, driver, tree, _, _, _ in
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
      defer { releaseObjects(headers) }
      guard let trusted = facts(headers), let readWrite = GpuTranslationAccess(
        read: true, write: true, execute: false),
        let writeOnly = GpuTranslationAccess(read: false, write: true, execute: false),
        let geometry = GpuSparseGeometry(regionBytes: 4096, regionCount: 4, unbackedRead: .zero),
        let proof = queueContextProof(client: client, tree: tree, device: 55, epoch: 9)
      else { return XCTFail() }
      let storage = sparseStorage(4)
      defer { releaseSparseStorage(storage) }
      guard var sparse = GpuSparseResidency(
        process: client.member, context: proof.context, device: 55, slotEpoch: 9,
        geometry: geometry, storage: storage)
      else { return XCTFail() }

      var installs = 0
      XCTAssertNil(
        sparse.bindSystem(
          region: 0,
          context: proof, operations: GpuOperationClass.render, client: client, tree: tree,
          allocation: allocation, memory: headers.memory, memoryBytes: 12_288,
          buffer: headers.buffer, domain: headers.domain, facts: trusted,
          allocationOffset: 4096, access: readWrite,
          installAtomically: { _ in
            installs += 1
            return false
          }),
        "a failed atomic installation must not publish backing")
      XCTAssertEqual(installs, 1)
      XCTAssertNil(sparse.binding(region: 0))
      XCTAssertEqual(sparse.count, 0)
      XCTAssertEqual(sparse.access(region: 0, write: false), GpuSparseAccess.zero)
      XCTAssertNil(
        sparse.bindSystem(
          region: 0,
          context: proof, operations: GpuOperationClass.compute, client: client, tree: tree,
          allocation: allocation, memory: headers.memory, memoryBytes: 12_288,
          buffer: headers.buffer, domain: headers.domain, facts: trusted,
          allocationOffset: 4096, access: readWrite,
          installAtomically: { _ in
            installs += 1
            return true
          }),
        "a sparse bind outside the context operation mask or current entitlement intersection composed")
      XCTAssertEqual(installs, 1)

      guard let binding = sparse.bindSystem(
        region: 0,
        context: proof, operations: GpuOperationClass.render, client: client, tree: tree,
        allocation: allocation, memory: headers.memory, memoryBytes: 12_288,
        buffer: headers.buffer, domain: headers.domain, facts: trusted,
        allocationOffset: 4096, access: readWrite,
        installAtomically: { _ in
          installs += 1
          return true
        })
      else { return XCTFail("valid sparse system binding rejected") }
      XCTAssertEqual(installs, 2)
      XCTAssertEqual(binding.region, 0)
      XCTAssertEqual(binding.process, client.member)
      XCTAssertEqual(binding.context, proof.context)
      XCTAssertEqual(binding.device, 55)
      XCTAssertEqual(binding.slotEpoch, 9)
      XCTAssertEqual(binding.regionBytes, 4096)
      XCTAssertEqual(binding.allocation, 31)
      XCTAssertEqual(binding.allocationOffset, 4096)
      XCTAssertEqual(sparse.count, 1)
      XCTAssertEqual(sparse.binding(region: 0), binding)
      XCTAssertEqual(sparse.access(region: 0, write: true), GpuSparseAccess.backed(binding))
      XCTAssertNil(
        sparse.bindSystem(
          region: 0,
          context: proof, operations: GpuOperationClass.render, client: client, tree: tree,
          allocation: allocation, memory: headers.memory, memoryBytes: 12_288,
          buffer: headers.buffer, domain: headers.domain, facts: trusted,
          allocationOffset: 0, access: readWrite,
          installAtomically: { _ in
            installs += 1
            return true
          }),
        "rebinding without an explicit successful unbind is not atomic ownership transfer")
      XCTAssertEqual(installs, 2)

      guard let foreign = facts(headers, device: 56),
        let readOnly = facts(headers, access: .deviceRead),
        let badIo = facts(headers, ioAddress: 0x8800),
        let overflowingIo = facts(headers, ioAddress: UInt64.max - 4095)
      else { return XCTFail() }
      for candidate in [foreign, badIo, overflowingIo] {
        XCTAssertNil(
          sparse.bindSystem(
            region: 1,
            context: proof, operations: GpuOperationClass.render, client: client, tree: tree,
            allocation: allocation, memory: headers.memory, memoryBytes: 12_288,
            buffer: headers.buffer, domain: headers.domain, facts: candidate,
            allocationOffset: 4096, access: readWrite,
            installAtomically: { _ in
              installs += 1
              return true
            }))
      }
      XCTAssertNil(
        sparse.bindSystem(
          region: 1,
          context: proof, operations: GpuOperationClass.render, client: client, tree: tree,
          allocation: allocation, memory: headers.memory, memoryBytes: 12_288,
          buffer: headers.buffer, domain: headers.domain, facts: readOnly,
          allocationOffset: 4096, access: writeOnly,
          installAtomically: { _ in
            installs += 1
            return true
          }),
        "device-write sparse backing cannot come from a read-only DMA mapping")
      XCTAssertNil(
        sparse.bindSystem(
          region: 1,
          context: proof, operations: GpuOperationClass.render, client: client, tree: tree,
          allocation: allocation, memory: headers.memory, memoryBytes: 12_288,
          buffer: headers.buffer, domain: headers.domain, facts: trusted,
          allocationOffset: 2048, access: readWrite,
          installAtomically: { _ in
            installs += 1
            return true
          }),
        "backing not aligned to the fixed sparse region granularity composed")
      XCTAssertNil(
        sparse.bindSystem(
          region: 1,
          context: proof, operations: GpuOperationClass.render, client: client, tree: tree,
          allocation: allocation, memory: headers.memory, memoryBytes: 12_288,
          buffer: headers.buffer, domain: headers.domain, facts: trusted,
          allocationOffset: 8192, access: readWrite,
          installAtomically: { _ in
            installs += 1
            return true
          }),
        "a zero-byte tail cannot back a fixed sparse region")
      XCTAssertEqual(installs, 2)
      XCTAssertEqual(sparse.count, 1)

      var invalidations: [GpuSparseBinding] = []
      XCTAssertFalse(
        sparse.unbind(region: 0, invalidateAtomically: { old in
          invalidations.append(old)
          return false
        }),
        "failed invalidation reported success")
      XCTAssertEqual(invalidations, [binding])
      XCTAssertEqual(sparse.binding(region: 0), binding,
        "failed invalidation must retain backing so physical pages cannot be reused")
      XCTAssertTrue(
        sparse.unbind(region: 0, invalidateAtomically: { old in
          invalidations.append(old)
          return true
        }))
      XCTAssertEqual(invalidations, [binding, binding])
      XCTAssertNil(sparse.binding(region: 0))
      XCTAssertEqual(sparse.count, 0)
      XCTAssertEqual(sparse.access(region: 0, write: false), GpuSparseAccess.zero)
      XCTAssertEqual(sparse.access(region: 0, write: true), GpuSparseAccess.fault)

      sparse.disconnect()
      XCTAssertNil(
        sparse.bindSystem(
          region: 2,
          context: proof, operations: GpuOperationClass.render, client: client, tree: tree,
          allocation: allocation, memory: headers.memory, memoryBytes: 12_288,
          buffer: headers.buffer, domain: headers.domain, facts: trusted,
          allocationOffset: 4096, access: readWrite,
          installAtomically: { _ in true }),
        "disconnected sparse residency accepted a new binding")
    }
  }

  func testDeviceLocalBindingCompositionAndDrainOrder() {
    accounting(
      entitlements: TarwinEntitlement.kmetal(0)!,
      executableEntitlements: TarwinEntitlement.kmetal(0)!) { client, driver, tree, _, _, _ in
      guard case .installed(let name) = driver.install(client.header, rights: 0x200) else {
        return XCTFail()
      }
      let retire: (UnsafePointer<ObjectHeader>) -> Void = { _ in XCTFail() }
      var footprint = GpuFootprint(member: client.member, limit: .max, objectLimit: 2)
      var allocation = GpuAllocation(id: 41, bytes: 8192, backing: .deviceLocal)!
      XCTAssertTrue(
        footprint.charge(
          &allocation, client: client, name: name, driver: driver.reader, nonGpu: client.member.fixedFootprint,
          tree: tree, retire: retire))
      guard let aperture = GpuMemoryAperture(
        deviceBase: 0x10_0000, deviceBytes: 0x10_000, cpuBase: 0, cpuBytes: 0,
        pageBytes: 4096)
      else { return XCTFail() }
      let deviceStorage = UnsafeMutableBufferPointer<DeviceMemoryRecord>.allocate(capacity: 1)
      deviceStorage.initialize(repeating: DeviceMemoryRecord())
      defer {
        deviceStorage.deinitialize()
        deviceStorage.deallocate()
      }
      guard var table = DeviceMemoryTable(storage: deviceStorage, aperture: aperture, device: 55),
        table.register(base: 0x10_0000, bytes: 8192, cpuVisible: false)
      else { return XCTFail() }
      let ids = KoidSource()
      let memory = gpuTestMemoryObject(ids)
      defer { releaseGpuTestObject(memory) }
      XCTAssertTrue(table.bindAllocation(&allocation, base: 0x10_0000, memoryObject: memory))

      guard let geometry = GpuSparseGeometry(regionBytes: 4096, regionCount: 2, unbackedRead: .fault),
        let access = GpuTranslationAccess(read: true, write: true, execute: false),
        let proof = queueContextProof(client: client, tree: tree, device: 55, epoch: 9)
      else { return XCTFail() }
      let storage = sparseStorage(2)
      defer { releaseSparseStorage(storage) }
      guard var sparse = GpuSparseResidency(
        process: client.member, context: proof.context, device: 55, slotEpoch: 9,
        geometry: geometry, storage: storage)
      else { return XCTFail() }

      XCTAssertNotNil(
        sparse.bindDeviceLocal(
          region: 0,
          context: proof, operations: GpuOperationClass.render, client: client, tree: tree,
          allocation: allocation, memoryBase: 0x10_0000, memoryBytes: 8192,
          table: table, allocationOffset: 0, access: access,
          installAtomically: { _ in true }))
      XCTAssertNotNil(
        sparse.bindDeviceLocal(
          region: 1,
          context: proof, operations: GpuOperationClass.render, client: client, tree: tree,
          allocation: allocation, memoryBase: 0x10_0000, memoryBytes: 8192,
          table: table, allocationOffset: 4096, access: access,
          installAtomically: { _ in true }))
      XCTAssertEqual(sparse.count, 2)
      XCTAssertEqual(sparse.access(region: 0, write: false), GpuSparseAccess.backed(sparse.binding(region: 0)!))

      var drained: [UInt64] = []
      XCTAssertTrue(
        sparse.drain(invalidateAtomically: { binding in
          drained.append(binding.allocationOffset)
          return true
        }))
      XCTAssertEqual(drained, [4096, 0], "drain must visit live reverse-publication order without scanning empty regions")
      XCTAssertEqual(sparse.count, 0)
      XCTAssertTrue(sparse.disconnected)
      XCTAssertEqual(sparse.access(region: 0, write: false), GpuSparseAccess.fault)
    }
  }

  func testRandomizedBindUnbindChurnMatchesReferenceState() {
    accounting(
      entitlements: TarwinEntitlement.kmetal(0)!,
      executableEntitlements: TarwinEntitlement.kmetal(0)!, footprint: 32768) {
      client, driver, tree, _, _, _ in
      guard case .installed(let name) = driver.install(client.header, rights: 0x200) else {
        return XCTFail()
      }
      let retire: (UnsafePointer<ObjectHeader>) -> Void = { _ in XCTFail() }
      var footprint = GpuFootprint(member: client.member, limit: .max, objectLimit: 1)
      let allocationBytes = UInt64(32 * 512)
      var allocation = GpuAllocation(id: 51, bytes: allocationBytes, backing: .system)!
      XCTAssertTrue(
        footprint.charge(
          &allocation, client: client, name: name, driver: driver.reader, nonGpu: client.member.fixedFootprint,
          tree: tree, retire: retire))
      let headers = objects()
      defer { releaseObjects(headers) }
      guard let trusted = facts(headers, offset: 0, ioAddress: 0x1_0000, bytes: allocationBytes),
        let access = GpuTranslationAccess(read: true, write: true, execute: false),
        let geometry = GpuSparseGeometry(regionBytes: 512, regionCount: 32, unbackedRead: .zero),
        let proof = queueContextProof(client: client, tree: tree, device: 55, epoch: 9)
      else { return XCTFail() }
      let storage = sparseStorage(32)
      defer { releaseSparseStorage(storage) }
      guard var sparse = GpuSparseResidency(
        process: client.member, context: proof.context, device: 55, slotEpoch: 9,
        geometry: geometry, storage: storage)
      else { return XCTFail() }

      var model = [Int: UInt64]()
      var random: UInt64 = 0x9e37_79b9_7f4a_7c15
      func draw() -> UInt64 {
        random = random &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return random >> 11
      }
      for step in 0..<800 {
        let region = Int(draw() % 32)
        let offset = (draw() % 32) * 512
        if model[region] == nil {
          let result = sparse.bindSystem(
            region: UInt32(region),
            context: proof, operations: GpuOperationClass.render, client: client, tree: tree,
            allocation: allocation, memory: headers.memory,
            memoryBytes: allocationBytes, buffer: headers.buffer, domain: headers.domain,
            facts: trusted, allocationOffset: offset, access: access,
            installAtomically: { _ in true })
          XCTAssertNotNil(result, "bind step \(step)")
          if result != nil { model[region] = offset }
        } else {
          XCTAssertTrue(
            sparse.unbind(region: UInt32(region), invalidateAtomically: { _ in true }),
            "unbind step \(step)")
          model.removeValue(forKey: region)
        }
        XCTAssertEqual(sparse.count, model.count, "count step \(step)")
        for region in 0..<32 {
          XCTAssertEqual(
            sparse.binding(region: UInt32(region))?.allocationOffset, model[region],
            "region \(region) step \(step)")
        }
      }
    }
  }
}
