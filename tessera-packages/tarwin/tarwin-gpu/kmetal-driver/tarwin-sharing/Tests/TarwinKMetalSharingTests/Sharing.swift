import TarwinGPU
import TarwinKMetal
import TarwinKMetalSharing
import TarwinObject
import XCTest

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

private func nanoseconds() -> UInt64 {
  var ts = timespec()
  clock_gettime(CLOCK_MONOTONIC, &ts)
  return UInt64(ts.tv_sec) &* 1_000_000_000 &+ UInt64(ts.tv_nsec)
}

private func flat(_ label: String, iterations: Int, batch: Int, _ step: (Int) -> Bool) {
  var times: [UInt64] = []
  var failures = 0
  var start = nanoseconds()
  for iteration in 0..<iterations {
    if !step(iteration) { failures &+= 1 }
    if (iteration + 1) % batch == 0 {
      let end = nanoseconds()
      times.append(end - start)
      start = end
    }
  }
  XCTAssertEqual(failures, 0, label)
  let half = times.count / 2
  guard times.count > 2, let first = times[1..<half].min(), let second = times[half...].min()
  else { return XCTFail(label) }
  print("\(label): \(Double(second) / Double(batch)) ns per operation; batches \(times)")
  XCTAssertLessThanOrEqual(second, first * 3, "\(label) grew from \(first) to \(second)")
}

private func kmetalBit(_ index: UInt32) -> UInt64 {
  guard let bit = TarwinEntitlement.kmetal(index) else { fatalError("bad entitlement") }
  return bit
}

private func twoGpuClients(
  entitlements: UInt64,
  executableEntitlements: UInt64,
  _ body: (
    inout ProcessExecution, inout ProcessExecution, inout HandleTable, inout JobTree
  ) -> Void
) {
  let ids = KoidSource()
  let policy = JobLimits(
    processes: 4, threadsPerProcess: 2, handlesPerProcess: 8,
    footprint: 1 << 30, cpuShare: 50, maxQos: 3, jetsamBand: 3, ioRank: 2,
    entitlements: entitlements, denials: 0, killOnClose: false)
  let root = ObjectHeader(source: ids, ownerJob: 0, kind: TarwinKind.job, maximumRights: 0)!
  let jobs = UnsafeMutableBufferPointer<JobNode>.allocate(capacity: 3)
  let members = UnsafeMutableBufferPointer<JobMember>.allocate(capacity: 2)
  let slotsA = UnsafeMutableBufferPointer<ThreadSlot>.allocate(capacity: 1)
  let slotsB = UnsafeMutableBufferPointer<ThreadSlot>.allocate(capacity: 1)
  let cellsA = UnsafeMutableBufferPointer<HandleCell>.allocate(capacity: 1)
  let cellsB = UnsafeMutableBufferPointer<HandleCell>.allocate(capacity: 1)
  let driverCells = UnsafeMutableBufferPointer<HandleCell>.allocate(capacity: 4)
  jobs.initialize(repeating: JobNode())
  members.initialize(repeating: JobMember())
  slotsA.initialize(repeating: ThreadSlot())
  slotsB.initialize(repeating: ThreadSlot())
  var tree = JobTree(jobs: jobs, members: members, root: root, limits: policy)!
  let jobA = tree.create(
    ObjectHeader(source: ids, ownerJob: tree.root.id, kind: TarwinKind.job, maximumRights: 0)!,
    under: tree.root, policy: policy)!
  let jobB = tree.create(
    ObjectHeader(source: ids, ownerJob: tree.root.id, kind: TarwinKind.job, maximumRights: 0)!,
    under: tree.root, policy: policy)!
  func processObject(_ job: JobKey) -> UnsafeMutablePointer<ObjectHeader> {
    let header = UnsafeMutablePointer<ObjectHeader>.allocate(capacity: 1)
    header.initialize(
      to: ObjectHeader(
        source: ids, ownerJob: job.id, kind: TarwinKind.process,
        maximumRights: 0x300)!)
    return header
  }
  let headerA = processObject(jobA)
  let headerB = processObject(jobB)
  var clientA = ProcessExecution(
    header: UnsafePointer(headerA), job: jobA, tree: tree, slots: slotsA, cells: cellsA,
    salt: 3, executableEntitlements: executableEntitlements)!
  var clientB = ProcessExecution(
    header: UnsafePointer(headerB), job: jobB, tree: tree, slots: slotsB, cells: cellsB,
    salt: 4, executableEntitlements: executableEntitlements)!
  var driver = HandleTable(storage: driverCells, salt: 5)!
  body(&clientA, &clientB, &driver, &tree)
  driver.drain { _ in XCTFail("unexpected final reference") }
  _ = tree.detach(clientA.member)
  _ = tree.detach(clientB.member)
  for header in [headerA, headerB] {
    XCTAssertEqual(header.pointee.release(), .destroy)
    header.deinitialize(count: 1)
    header.deallocate()
  }
  cellsA.deinitialize()
  cellsA.deallocate()
  cellsB.deinitialize()
  cellsB.deallocate()
  driverCells.deinitialize()
  driverCells.deallocate()
  slotsA.deinitialize()
  slotsA.deallocate()
  slotsB.deinitialize()
  slotsB.deallocate()
  jobs.deinitialize()
  jobs.deallocate()
  members.deinitialize()
  members.deallocate()
}

/// Run one fixture whose kernel objects, resource registry, sharing registry,
/// per-context KMetal object tables and per-context GPU address allocators all
/// have exactly the lifetime of the callback. That shape mirrors driver
/// composition: neither registry nor table is a global scanner.
private func withSharingFixture(
  capacity: Int = 256, protectedMemory: Bool = false,
  _ body: (
    inout ProcessExecution, inout ProcessExecution, inout JobTree,
    GpuContextProof, GpuContextProof, borrowing KMetalContext, borrowing KMetalContext,
    inout GpuAllocation, inout GpuResourceRegistry, inout GpuShareRegistry,
    inout KMetalMemoryAccountant, KMetalMemoryAllocationTicket,
    inout KMetalBufferTable, inout KMetalBufferTable,
    inout KMetalAddressAllocator, inout KMetalAddressAllocator,
    inout KMetalTextureTable, inout KMetalTextureTable
  ) -> Void
) {
  let render = kmetalBit(0)
  let operationEntitlements = protectedMemory ? render | kmetalBit(4) : render
  let operations = protectedMemory
    ? GpuOperationClass.render | GpuOperationClass.protected : GpuOperationClass.render
  let kmetalOperations = protectedMemory
    ? KMetalOperation.render | KMetalOperation.protected : KMetalOperation.render
  twoGpuClients(
    entitlements: operationEntitlements, executableEntitlements: operationEntitlements
  ) {
    source, recipient, driver, tree in
    guard case .installed(let manage) = driver.install(source.header, rights: 0x200) else {
      return XCTFail("process handle rejected")
    }
    let retire: (UnsafePointer<ObjectHeader>) -> Void = { _ in XCTFail() }
    var footprint = GpuFootprint(member: source.member, limit: .max, objectLimit: 1)
    var allocation = GpuAllocation(id: 90, bytes: 1 << 20, backing: .system)!
    XCTAssertTrue(
      footprint.charge(
        &allocation, client: source, name: manage, driver: driver.reader,
        nonGpu: source.member.fixedFootprint, tree: tree, retire: retire))

    var contextStorage = [GpuContextSlot](repeating: GpuContextSlot(), count: 2)
    var resourceStorage = [GpuResourceSlot](repeating: GpuResourceSlot(), count: capacity)
    var exportStorage = [GpuResourceExportSlot](repeating: GpuResourceExportSlot(), count: capacity)
    var importStorage = [GpuResourceImportSlot](repeating: GpuResourceImportSlot(), count: capacity)
    var sourceBufferStorage = [KMetalBufferSlot](repeating: KMetalBufferSlot(), count: capacity)
    var recipientBufferStorage = [KMetalBufferSlot](repeating: KMetalBufferSlot(), count: capacity)
    var sourceAddressStorage = [KMetalAddressSlot](repeating: KMetalAddressSlot(), count: capacity + 8)
    var recipientAddressStorage = [KMetalAddressSlot](repeating: KMetalAddressSlot(), count: capacity + 8)
    var sourceTextureStorage = [KMetalTextureSlot](repeating: KMetalTextureSlot(), count: capacity)
    var recipientTextureStorage = [KMetalTextureSlot](repeating: KMetalTextureSlot(), count: capacity)

    let memoryAllocationStorage = UnsafeMutableBufferPointer<KMetalMemoryAllocationSlot>
      .allocate(capacity: 4)
    let memoryAliasStorage = UnsafeMutableBufferPointer<KMetalMemoryAliasSlot>
      .allocate(capacity: capacity * 2)
    let memoryUseStorage = UnsafeMutableBufferPointer<KMetalMemoryUseSlot>
      .allocate(capacity: 8)
    let memoryBucketStorage = UnsafeMutableBufferPointer<Int32>.allocate(capacity: 512)
    memoryAllocationStorage.initialize(repeating: KMetalMemoryAllocationSlot())
    memoryAliasStorage.initialize(repeating: KMetalMemoryAliasSlot())
    memoryUseStorage.initialize(repeating: KMetalMemoryUseSlot())
    memoryBucketStorage.initialize(repeating: -1)
    contextStorage.withUnsafeMutableBufferPointer { contextSlots in
      resourceStorage.withUnsafeMutableBufferPointer { resourceSlots in
        exportStorage.withUnsafeMutableBufferPointer { exportSlots in
          importStorage.withUnsafeMutableBufferPointer { importSlots in
            sourceBufferStorage.withUnsafeMutableBufferPointer { sourceBufferSlots in
              recipientBufferStorage.withUnsafeMutableBufferPointer { recipientBufferSlots in
                sourceAddressStorage.withUnsafeMutableBufferPointer { sourceAddressSlots in
                  recipientAddressStorage.withUnsafeMutableBufferPointer { recipientAddressSlots in
                    sourceTextureStorage.withUnsafeMutableBufferPointer { sourceTextureSlots in
                      recipientTextureStorage.withUnsafeMutableBufferPointer { recipientTextureSlots in
                        guard var contexts = GpuContextRegistry(slots: contextSlots),
                          let adapter = GpuAdapterFacts(
                            adapter: 44, device: 55, slotEpoch: 77,
                            supportedOperations: operations,
                            capabilities: 0, replacing: false),
                          let sourceContext = contexts.create(
                            client: source, tree: tree, adapter: adapter,
                            operations: operations),
                          let recipientContext = contexts.create(
                            client: recipient, tree: tree, adapter: adapter,
                            operations: operations),
                          let sourceKMetal = KMetalContext(
                            process: source.member.id, adapter: sourceContext.adapter,
                            id: sourceContext.context, epoch: sourceContext.slotEpoch,
                            operations: kmetalOperations),
                          let recipientKMetal = KMetalContext(
                            process: recipient.member.id, adapter: recipientContext.adapter,
                            id: recipientContext.context, epoch: recipientContext.slotEpoch,
                            operations: kmetalOperations),
                          var resources = GpuResourceRegistry(slots: resourceSlots),
                          var shares = GpuShareRegistry(
                            exportSlots: exportSlots, importSlots: importSlots),
                          var sourceBuffers = KMetalBufferTable(slots: sourceBufferSlots),
                          var recipientBuffers = KMetalBufferTable(slots: recipientBufferSlots),
                          var sourceSpace = KMetalAddressAllocator(
                            base: 0x4000_0000_0000, bytes: 1 << 24,
                            granuleBytes: 0x1000, slots: sourceAddressSlots),
                          var recipientSpace = KMetalAddressAllocator(
                            base: 0x5000_0000_0000, bytes: 1 << 24,
                            granuleBytes: 0x1000, slots: recipientAddressSlots),
                          var sourceTextures = KMetalTextureTable(slots: sourceTextureSlots),
                          var recipientTextures = KMetalTextureTable(slots: recipientTextureSlots),
                          var memory = KMetalMemoryAccountant(
                            allocations: memoryAllocationStorage, aliases: memoryAliasStorage,
                            uses: memoryUseStorage, buckets: memoryBucketStorage,
                            adapter: 44, epoch: 77, capacities: KMetalMemoryCapacities()),
                          let memoryCharge = KMetalMemoryChargeProof(
                            allocation: allocation.id, process: source.member.id, adapter: 44,
                            epoch: 77, charge: 900, bytes: allocation.bytes, backing: .system,
                            protected: protectedMemory),
                          let memoryAllocation = memory.admit(memoryCharge)
                        else { return XCTFail("valid fixture rejected") }
                        body(
                          &source, &recipient, &tree,
                          sourceContext, recipientContext, sourceKMetal, recipientKMetal,
                          &allocation, &resources, &shares, &memory, memoryAllocation,
                          &sourceBuffers, &recipientBuffers,
                          &sourceSpace, &recipientSpace,
                          &sourceTextures, &recipientTextures)
                        XCTAssertEqual(
                          memory.retire(memoryAllocation, chargeReleased: { true }),
                          .released, "sharing composition leaked a memory alias")
                        XCTAssertTrue(
                          footprint.release(
                            &allocation, nonGpu: source.member.fixedFootprint, tree: tree,
                            isRetired: { $0 == 90 }))
                      }
                    }
                  }
                }
              }
            }
          }
        }
      }
    }
    memoryAllocationStorage.deinitialize()
    memoryAllocationStorage.deallocate()
    memoryAliasStorage.deinitialize()
    memoryAliasStorage.deallocate()
    memoryUseStorage.deinitialize()
    memoryUseStorage.deallocate()
    memoryBucketStorage.deinitialize()
    memoryBucketStorage.deallocate()
  }
}

/// Explicit-rights sharing across KMetal object tables (Tarwin.md section
/// 22.6). Allocation charging, shape, operation ceilings and lifetime are
/// separate evidence; none is inferred from a numerical object ID.
final class TarwinKMetalSharingTests: XCTestCase {
  private func makeSourceBuffer(
    source: borrowing ProcessExecution, tree: borrowing JobTree,
    context: GpuContextProof, kmetal: borrowing KMetalContext,
    allocation: borrowing GpuAllocation, resources: inout GpuResourceRegistry,
    buffers: inout KMetalBufferTable, space: inout KMetalAddressAllocator,
    bytes: UInt64 = 0x4000,
    usage: UInt64 = GpuResourceUsage.rendering | GpuResourceUsage.sharing,
    operations: UInt64 = GpuOperationClass.render
  ) -> (proof: GpuResourceProof, object: KMetalBuffer)? {
    guard let proof = resources.createBuffer(
      context: context, allocation: allocation, offset: 0, bytes: bytes,
      usage: usage, operations: operations, client: source, tree: tree),
      let object = buffers.create(
        context: kmetal, space: &space, binding: proof.resource,
        bytes: bytes, access: KMetalBufferAccess.deviceRead)
    else { return nil }
    return (proof, object)
  }

  func testABufferImportPublishesOnlyAfterItsExactTranslation() {
    withSharingFixture {
      source, recipient, tree, sourceContext, recipientContext,
      sourceKMetal, recipientKMetal, allocation, resources, shares, memory, memoryAllocation,
      sourceBuffers, recipientBuffers, sourceSpace, recipientSpace, _, _ in
      guard let made = makeSourceBuffer(
        source: source, tree: tree, context: sourceContext, kmetal: sourceKMetal,
        allocation: allocation, resources: &resources, buffers: &sourceBuffers,
        space: &sourceSpace),
        let export = KMetalObjectSharing.exportBuffer(
          made.object, proof: made.proof, allocation: allocation,
          kernelContext: sourceContext, context: sourceKMetal,
          buffers: sourceBuffers, shares: &shares,
          memoryAllocation: memoryAllocation, memory: &memory,
          usage: GpuResourceUsage.rendering)
      else { return XCTFail() }
      XCTAssertEqual(memory.snapshot().totalBytes, allocation.bytes)
      XCTAssertEqual(memory.snapshot().sharedBytes, allocation.bytes)
      XCTAssertEqual(memory.snapshot().aliasCount, 1)

      guard let otherProof = resources.createBuffer(
        context: sourceContext, allocation: allocation, offset: 0x4000, bytes: 0x4000,
        usage: GpuResourceUsage.rendering | GpuResourceUsage.sharing,
        operations: GpuOperationClass.render, client: source, tree: tree),
        let otherObject = sourceBuffers.create(
          context: sourceKMetal, space: &sourceSpace, binding: otherProof.resource,
          bytes: 0x4000, access: KMetalBufferAccess.deviceRead)
      else { return XCTFail() }
      XCTAssertNil(
        KMetalObjectSharing.exportBuffer(
          otherObject, proof: made.proof, allocation: allocation,
          kernelContext: sourceContext, context: sourceKMetal,
          buffers: sourceBuffers, shares: &shares,
          memoryAllocation: memoryAllocation, memory: &memory,
          usage: GpuResourceUsage.rendering),
        "a same-shape proof for another binding exported this object")

      var installed: (translation: KMetalBufferTranslation, proof: GpuResourceProof)?
      guard let imported = KMetalObjectSharing.importBuffer(
        export, kernelContext: recipientContext, context: recipientKMetal,
        allocation: allocation,
        usage: GpuResourceUsage.rendering, operations: GpuOperationClass.render,
        access: KMetalBufferAccess.deviceRead,
        client: recipient, tree: tree,
        shares: &shares, memoryAllocation: memoryAllocation, memory: &memory,
          buffers: &recipientBuffers, space: &recipientSpace,
        installTranslation: { translation, proof in
          installed = (translation, proof)
          return translation.bytes == proof.bytes && translation.binding == proof.resource
        })
      else { return XCTFail() }

      XCTAssertEqual(installed?.translation.binding, imported.alias)
      XCTAssertEqual(installed?.proof.allocation, allocation.id)
      XCTAssertEqual(imported.alias & 0xf000_0000_0000_0000, 0xb000_0000_0000_0000)
      XCTAssertEqual(recipientBuffers.count, 1)
      XCTAssertEqual(recipientSpace.count, 1)
      XCTAssertEqual(shares.importCount, 1)
      XCTAssertEqual(memory.snapshot().totalBytes, allocation.bytes)
      XCTAssertEqual(memory.snapshot().sharedBytes, allocation.bytes)
      XCTAssertEqual(memory.snapshot().aliasCount, 2)
      XCTAssertNotNil(
        KMetalObjectSharing.proof(
          forBuffer: imported.object, context: recipientKMetal,
          kernelContext: recipientContext,
          usage: GpuResourceUsage.rendering, operations: GpuOperationClass.render,
          client: recipient, tree: tree,
          buffers: recipientBuffers, shares: shares))
      XCTAssertNil(
        KMetalObjectSharing.proof(
          forBuffer: imported.object, context: sourceKMetal,
          kernelContext: sourceContext,
          usage: GpuResourceUsage.rendering, operations: GpuOperationClass.render,
          client: source, tree: tree,
          buffers: recipientBuffers, shares: shares))

      XCTAssertFalse(
        KMetalObjectSharing.retireImportedBuffer(
          imported, buffers: recipientBuffers, shares: &shares, memory: &memory,
          referencesDrained: { true }))
      XCTAssertEqual(
        recipientBuffers.close(
          imported.object, space: &recipientSpace,
          drained: { true }, invalidated: { true }), .released)
      XCTAssertTrue(
        KMetalObjectSharing.retireImportedBuffer(
          imported, buffers: recipientBuffers, shares: &shares, memory: &memory,
          referencesDrained: { true }))
      XCTAssertTrue(
        KMetalObjectSharing.retireExportedBuffer(export, shares: &shares, memory: &memory))
      XCTAssertFalse(
        KMetalObjectSharing.retireExportedBuffer(export, shares: &shares, memory: &memory))
      XCTAssertEqual(shares.importCount, 0)
      XCTAssertEqual(memory.snapshot().aliasCount, 0)
      XCTAssertEqual(memory.snapshot().sharedBytes, 0)
      XCTAssertEqual(memory.snapshot().totalBytes, allocation.bytes)
    }
  }

  func testARefusedBufferTranslationRollsBackAliasAndAddressAtomically() {
    withSharingFixture {
      source, recipient, tree, sourceContext, recipientContext,
      sourceKMetal, recipientKMetal, allocation, resources, shares, memory, memoryAllocation,
      sourceBuffers, recipientBuffers, sourceSpace, recipientSpace, _, _ in
      guard let made = makeSourceBuffer(
        source: source, tree: tree, context: sourceContext, kmetal: sourceKMetal,
        allocation: allocation, resources: &resources, buffers: &sourceBuffers,
        space: &sourceSpace),
        let export = KMetalObjectSharing.exportBuffer(
          made.object, proof: made.proof, allocation: allocation,
          kernelContext: sourceContext, context: sourceKMetal,
          buffers: sourceBuffers, shares: &shares,
          memoryAllocation: memoryAllocation, memory: &memory,
          usage: GpuResourceUsage.rendering)
      else { return XCTFail() }

      XCTAssertNil(
        KMetalObjectSharing.importBuffer(
          export, kernelContext: recipientContext, context: recipientKMetal,
          allocation: allocation,
          usage: GpuResourceUsage.rendering, operations: GpuOperationClass.render,
          access: KMetalBufferAccess.deviceRead,
          client: recipient, tree: tree,
          shares: &shares, memoryAllocation: memoryAllocation, memory: &memory,
          buffers: &recipientBuffers, space: &recipientSpace,
          installTranslation: { _, _ in false }))
      XCTAssertEqual(shares.importCount, 0)
      XCTAssertEqual(recipientBuffers.count, 0)
      XCTAssertTrue(recipientSpace.isEmpty)
      XCTAssertEqual(memory.snapshot().aliasCount, 1, "refused import leaked a memory alias")
      XCTAssertTrue(
        KMetalObjectSharing.retireExportedBuffer(export, shares: &shares, memory: &memory))
      XCTAssertEqual(memory.snapshot().aliasCount, 0)
    }
  }

  func testATextureImportKeepsTheExactExportedShape() {
    withSharingFixture {
      source, recipient, tree, sourceContext, recipientContext,
      sourceKMetal, recipientKMetal, allocation, resources, shares, memory, memoryAllocation,
      _, recipientBuffers, _, recipientSpace, sourceTextures, recipientTextures in
      guard let descriptor = GpuTextureDescriptor(
        width: 16, height: 8, depth: 1, layers: 2, mipLevels: 3,
        sampleCount: 1, format: 44, layout: 2, compression: 1,
        memoryBytes: 0x6000),
        let proof = resources.createTexture(
          context: sourceContext, allocation: allocation,
          descriptor: descriptor, offset: 0,
          usage: GpuResourceUsage.rendering | GpuResourceUsage.sharing,
          operations: GpuOperationClass.render, client: source, tree: tree),
        let sourceTexture = sourceTextures.create(
          context: sourceKMetal, binding: proof.resource,
          width: 16, height: 8, depth: 1, layers: 2, mipLevels: 3,
          sampleCount: 1, format: 44, layout: 2, compression: 1,
          usage: KMetalTextureUsage.rendering | KMetalTextureUsage.sharing),
        let export = KMetalObjectSharing.exportTexture(
          sourceTexture, proof: proof, allocation: allocation,
          kernelContext: sourceContext, context: sourceKMetal,
          textures: sourceTextures, shares: &shares,
          memoryAllocation: memoryAllocation, memory: &memory,
          usage: GpuResourceUsage.rendering)
      else { return XCTFail() }

      var admitted: KMetalTextureAdmission?
      guard let imported = KMetalObjectSharing.importTexture(
        export, kernelContext: recipientContext, context: recipientKMetal,
        allocation: allocation,
        usage: GpuResourceUsage.rendering, operations: GpuOperationClass.render,
        client: recipient, tree: tree,
        shares: &shares, memoryAllocation: memoryAllocation, memory: &memory,
          textures: &recipientTextures,
        installTexture: { admission, proof in
          admitted = admission
          return admission.width == proof.width && admission.compression == proof.compression
        })
      else { return XCTFail() }

      XCTAssertEqual(admitted?.width, 16)
      XCTAssertEqual(admitted?.layers, 2)
      XCTAssertEqual(admitted?.format, 44)
      XCTAssertEqual(admitted?.usage, GpuResourceUsage.rendering)
      XCTAssertNotNil(
        KMetalObjectSharing.proof(
          forTexture: imported.object, context: recipientKMetal,
          kernelContext: recipientContext,
          usage: GpuResourceUsage.rendering, operations: GpuOperationClass.render,
          client: recipient, tree: tree,
          textures: recipientTextures, shares: shares))

      XCTAssertFalse(
        KMetalObjectSharing.retireImportedTexture(
          imported, textures: recipientTextures, shares: &shares, memory: &memory,
          referencesDrained: { true }))
      XCTAssertTrue(recipientTextures.destroy(imported.object, drained: { true }))
      XCTAssertTrue(
        KMetalObjectSharing.retireImportedTexture(
          imported, textures: recipientTextures, shares: &shares, memory: &memory,
          referencesDrained: { true }))
      XCTAssertTrue(
        KMetalObjectSharing.retireExportedTexture(export, shares: &shares, memory: &memory))
      XCTAssertEqual(shares.importCount, 0)
    }
  }

  func testProtectedSharingCannotStripProtectedMemoryInTransit() {
    withSharingFixture(protectedMemory: true) {
      source, recipient, tree, sourceContext, recipientContext,
      sourceKMetal, recipientKMetal, allocation, resources, shares, memory, memoryAllocation,
      sourceBuffers, recipientBuffers, sourceSpace, recipientSpace, _, _ in
      let protectedUsage = GpuResourceUsage.rendering | GpuResourceUsage.sharing
        | GpuResourceUsage.protected
      let protectedOperations = GpuOperationClass.render | GpuOperationClass.protected
      guard let made = makeSourceBuffer(
        source: source, tree: tree, context: sourceContext, kmetal: sourceKMetal,
        allocation: allocation, resources: &resources, buffers: &sourceBuffers,
        space: &sourceSpace, usage: protectedUsage, operations: protectedOperations)
      else { return XCTFail() }

      XCTAssertNil(
        KMetalObjectSharing.exportBuffer(
          made.object, proof: made.proof, allocation: allocation,
          kernelContext: sourceContext, context: sourceKMetal,
          buffers: sourceBuffers, shares: &shares,
          memoryAllocation: memoryAllocation, memory: &memory,
          usage: GpuResourceUsage.rendering),
        "protected memory became unprotected by export narrowing")
      XCTAssertEqual(memory.snapshot().aliasCount, 0)

      guard let export = KMetalObjectSharing.exportBuffer(
        made.object, proof: made.proof, allocation: allocation,
        kernelContext: sourceContext, context: sourceKMetal,
        buffers: sourceBuffers, shares: &shares,
        memoryAllocation: memoryAllocation, memory: &memory,
        usage: GpuResourceUsage.rendering | GpuResourceUsage.protected),
        let imported = KMetalObjectSharing.importBuffer(
          export, kernelContext: recipientContext, context: recipientKMetal,
          allocation: allocation,
          usage: GpuResourceUsage.rendering | GpuResourceUsage.protected,
          operations: protectedOperations,
          access: KMetalBufferAccess.deviceRead,
          client: recipient, tree: tree,
          shares: &shares, memoryAllocation: memoryAllocation, memory: &memory,
          buffers: &recipientBuffers, space: &recipientSpace,
          installTranslation: { _, _ in true })
      else { return XCTFail("protected exact export/import refused") }
      XCTAssertEqual(memory.snapshot().sharedBytes, allocation.bytes)
      XCTAssertEqual(memory.snapshot().aliasCount, 2)

      XCTAssertEqual(
        recipientBuffers.close(
          imported.object, space: &recipientSpace,
          drained: { true }, invalidated: { true }), .released)
      XCTAssertTrue(
        KMetalObjectSharing.retireImportedBuffer(
          imported, buffers: recipientBuffers, shares: &shares, memory: &memory,
          referencesDrained: { true }))
      XCTAssertTrue(
        KMetalObjectSharing.retireExportedBuffer(export, shares: &shares, memory: &memory))
      XCTAssertEqual(memory.snapshot().aliasCount, 0)
    }
  }

  func testSharingCompositionCostDoesNotGrowWithHistory() {
    withSharingFixture(capacity: 1024) {
      source, recipient, tree, sourceContext, recipientContext,
      sourceKMetal, recipientKMetal, allocation, resources, shares, memory, memoryAllocation,
      sourceBuffers, recipientBuffers, sourceSpace, recipientSpace, _, _ in
      guard let made = makeSourceBuffer(
        source: source, tree: tree, context: sourceContext, kmetal: sourceKMetal,
        allocation: allocation, resources: &resources, buffers: &sourceBuffers,
        space: &sourceSpace),
        let export = KMetalObjectSharing.exportBuffer(
          made.object, proof: made.proof, allocation: allocation,
          kernelContext: sourceContext, context: sourceKMetal,
          buffers: sourceBuffers, shares: &shares,
          memoryAllocation: memoryAllocation, memory: &memory,
          usage: GpuResourceUsage.rendering)
      else { return XCTFail() }

      flat(
        "kmetal sharing buffer import+resolve+retire", iterations: 8_000, batch: 1000
      ) { _ in
        guard let imported = KMetalObjectSharing.importBuffer(
          export, kernelContext: recipientContext, context: recipientKMetal,
          allocation: allocation,
          usage: GpuResourceUsage.rendering, operations: GpuOperationClass.render,
          access: KMetalBufferAccess.deviceRead,
          client: recipient, tree: tree,
          shares: &shares, memoryAllocation: memoryAllocation, memory: &memory,
          buffers: &recipientBuffers, space: &recipientSpace,
          installTranslation: { _, _ in true }),
          KMetalObjectSharing.proof(
            forBuffer: imported.object, context: recipientKMetal,
            kernelContext: recipientContext,
            usage: GpuResourceUsage.rendering, operations: GpuOperationClass.render,
            client: recipient, tree: tree,
            buffers: recipientBuffers, shares: shares) != nil,
          recipientBuffers.close(
            imported.object, space: &recipientSpace,
            drained: { true }, invalidated: { true }) == .released,
          KMetalObjectSharing.retireImportedBuffer(
            imported, buffers: recipientBuffers, shares: &shares, memory: &memory,
            referencesDrained: { true })
        else { return false }
        return true
      }
      XCTAssertEqual(memory.snapshot().aliasCount, 1)
      XCTAssertEqual(memory.snapshot().sharedBytes, allocation.bytes)
      XCTAssertTrue(
        KMetalObjectSharing.retireExportedBuffer(export, shares: &shares, memory: &memory))
      XCTAssertEqual(memory.snapshot().aliasCount, 0)
    }
  }
}
