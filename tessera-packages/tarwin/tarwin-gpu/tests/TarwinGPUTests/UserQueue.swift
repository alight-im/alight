import TarwinGPU
import TarwinObject
import XCTest

func queueContextProof(
  client: borrowing ProcessExecution, tree: borrowing JobTree,
  device: UInt64, epoch: UInt64
) -> GpuContextProof? {
  var storage = [GpuContextSlot](repeating: GpuContextSlot(), count: 1)
  return storage.withUnsafeMutableBufferPointer { slots in
    guard var registry = GpuContextRegistry(slots: slots),
      let adapter = GpuAdapterFacts(
        adapter: 44, device: device, slotEpoch: epoch,
        supportedOperations: GpuOperationClass.render,
        capabilities: 0, replacing: false)
    else { return nil as GpuContextProof? }
    return registry.create(
      client: client, tree: tree, adapter: adapter,
      operations: GpuOperationClass.render)
  }
}

final class UserQueueTests: XCTestCase {
  private let queueBytes = 128 + 64 * 64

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

  func testSystemSubmissionAndCompletionBindingsValidateExactComposition() {
    accounting(
      entitlements: TarwinEntitlement.kmetal(0)! | TarwinEntitlement.schedulingRealtime,
      executableEntitlements: TarwinEntitlement.kmetal(0)! | TarwinEntitlement.schedulingRealtime
    ) { client, driver, tree, child, sibling, _ in
      guard case .installed(let name) = driver.install(client.header, rights: 0x200) else {
        return XCTFail()
      }
      let retire: (UnsafePointer<ObjectHeader>) -> Void = { _ in XCTFail() }
      var footprint = GpuFootprint(member: client.member, limit: .max, objectLimit: 2)
      var allocation = GpuAllocation(id: 31, bytes: 12_288, backing: .system)!
      XCTAssertTrue(
        footprint.charge(
          &allocation, client: client, name: name, driver: driver.reader, nonGpu: client.member.fixedFootprint,
          tree: tree, retire: retire))
      let headers = objects()
      defer { release(headers) }
      guard let geometry = GpuUserQueueGeometry(capacity: 64, slotBytes: 64),
        let facts = GpuSystemMemoryMappingFacts(
          mapping: 77, buffer: headers.buffer.pointee.koid, memory: headers.memory.pointee.koid,
          domain: headers.domain.pointee.koid, device: 55, offset: 0, bytes: 12_288,
          ioAddress: 0x80_0000, access: .both),
        let foreignFacts = GpuSystemMemoryMappingFacts(
          mapping: 79, buffer: headers.buffer.pointee.koid, memory: headers.memory.pointee.koid,
          domain: headers.domain.pointee.koid, device: 56, offset: 0, bytes: 12_288,
          ioAddress: 0x80_0000, access: .both)
      else { return XCTFail() }
      guard let contextProof = queueContextProof(client: client, tree: tree, device: 55, epoch: 9)
      else { return XCTFail("valid render context rejected") }
      let offsets = [UInt64(4096), UInt64(8192)]
      offsets.withUnsafeBufferPointer { pages in
        guard let designated = DoorbellPageSet(
          storage: pages, apertureBytes: 12_288, pageBytes: 4096)
        else { return XCTFail() }
        let doorbell = DoorbellGrant(process: client.member.id, page: 4096, slotEpoch: 9)
        func validate(_ use: GpuUserQueueUse) -> GpuUserQueueBinding? {
          switch use {
          case .submission:
            return GpuUserQueue.validateSystemSubmission(
              geometry: geometry, allocation: allocation, memory: headers.memory,
              memoryBytes: 12_288, buffer: headers.buffer, domain: headers.domain,
              facts: facts, queueOffset: 0, process: client.member, context: contextProof.context,
              device: 55, doorbell: doorbell, designated: designated, liveEpoch: 9)
          case .completion:
            return GpuUserQueue.validateSystemCompletion(
              geometry: geometry, allocation: allocation, memory: headers.memory,
              memoryBytes: 12_288, buffer: headers.buffer, domain: headers.domain,
              facts: facts, queueOffset: 4224, process: client.member, context: contextProof.context,
              device: 55, liveEpoch: 9)
          }
        }
        guard let submission = validate(.submission), let completion = validate(.completion) else {
          return XCTFail("valid queue composition rejected")
        }
        XCTAssertEqual(submission.process, client.member.id)
        XCTAssertEqual(submission.context, contextProof.context)
        XCTAssertEqual(submission.device, 55)
        XCTAssertEqual(submission.slotEpoch, 9)
        XCTAssertEqual(submission.use, .submission)
        XCTAssertEqual(submission.queueOffset, 0)
        XCTAssertEqual(completion.queueOffset, 4224)
        guard let pair = GpuUserQueue.validatePair(
          submission: submission, completion: completion,
          context: contextProof, operations: GpuOperationClass.render,
          client: client, tree: tree)
        else { return XCTFail("disjoint validated rings did not compose as a pair") }
        XCTAssertEqual(pair.priority, .default)
        XCTAssertEqual(
          GpuUserQueue.validatePair(
            submission: submission, completion: completion,
            context: contextProof, operations: GpuOperationClass.render,
            priority: .realtime, client: client, tree: tree)?.priority,
          .realtime,
          "an entitled realtime queue did not carry its exact frozen priority")
        guard let overlappingCompletion = GpuUserQueue.validateSystemCompletion(
          geometry: geometry, allocation: allocation, memory: headers.memory,
          memoryBytes: 12_288, buffer: headers.buffer, domain: headers.domain,
          facts: facts, queueOffset: 4096, process: client.member, context: contextProof.context,
          device: 55, liveEpoch: 9),
          let foreignContextCompletion = GpuUserQueue.validateSystemCompletion(
            geometry: geometry, allocation: allocation, memory: headers.memory,
            memoryBytes: 12_288, buffer: headers.buffer, domain: headers.domain,
            facts: facts, queueOffset: 4224, process: client.member, context: 45,
            device: 55, liveEpoch: 9)
        else { return XCTFail("valid negative-input ring rejected") }
        XCTAssertNil(
          GpuUserQueue.validatePair(
            submission: submission, completion: overlappingCompletion,
            context: contextProof, operations: GpuOperationClass.render,
            client: client, tree: tree),
          "aliasing submission/completion ranges composed as a pair")
        XCTAssertNil(
          GpuUserQueue.validatePair(
            submission: submission, completion: foreignContextCompletion,
            context: contextProof, operations: GpuOperationClass.render,
            client: client, tree: tree),
          "rings from different contexts composed as a pair")
        XCTAssertNil(
          GpuUserQueue.validatePair(
            submission: completion, completion: submission,
            context: contextProof, operations: GpuOperationClass.render,
            client: client, tree: tree),
          "reversed ring directions composed as a pair")
        XCTAssertNil(
          GpuUserQueue.validatePair(
            submission: submission, completion: completion,
            context: contextProof, operations: GpuOperationClass.compute,
            client: client, tree: tree),
          "queue publication bypassed the context's operation authority")
        guard var narrowed = tree.policy(child) else { return XCTFail("job policy missing") }
        narrowed.entitlements = TarwinEntitlement.kmetal(0)!
        XCTAssertTrue(tree.tighten(child, to: narrowed))
        XCTAssertNotNil(
          GpuUserQueue.validatePair(
            submission: submission, completion: completion,
            context: contextProof, operations: GpuOperationClass.render,
            client: client, tree: tree),
          "a non-realtime queue required the realtime entitlement")
        XCTAssertNil(
          GpuUserQueue.validatePair(
            submission: submission, completion: completion,
            context: contextProof, operations: GpuOperationClass.render,
            priority: .realtime, client: client, tree: tree),
          "a realtime queue published after the job ceiling lost realtime authority")
        narrowed.entitlements = 0
        XCTAssertTrue(tree.tighten(child, to: narrowed))
        XCTAssertNil(
          GpuUserQueue.validatePair(
            submission: submission, completion: completion,
            context: contextProof, operations: GpuOperationClass.render,
            client: client, tree: tree),
          "queue publication kept creation-time entitlement authority after tightening")
        XCTAssertEqual(submission.queueBytes, UInt64(queueBytes))
        XCTAssertEqual(submission.capacity, 64)
        XCTAssertEqual(submission.slotBytes, 64)
        XCTAssertEqual(submission.doorbellPage, 4096)
        XCTAssertEqual(completion.use, .completion)
        XCTAssertNil(completion.doorbellPage)
        guard case .system(let proof) = submission.memory else {
          return XCTFail("system memory proof missing")
        }
        XCTAssertEqual(proof.allocation, 31)
        XCTAssertEqual(proof.mapping, 77)
        XCTAssertEqual(proof.device, 55)

        XCTAssertNil(
          GpuUserQueue.validateSystemSubmission(
            geometry: geometry, allocation: allocation, memory: headers.memory,
            memoryBytes: 12_288, buffer: headers.buffer, domain: headers.domain,
            facts: foreignFacts, queueOffset: 0, process: client.member, context: contextProof.context,
            device: 55, doorbell: doorbell, designated: designated, liveEpoch: 9),
          "a DMA domain belonging to another device composed into the queue")
        XCTAssertNil(
          GpuUserQueue.validateSystemSubmission(
            geometry: geometry, allocation: allocation, memory: headers.memory,
            memoryBytes: 12_288, buffer: headers.buffer, domain: headers.domain,
            facts: facts, queueOffset: 32, process: client.member, context: contextProof.context,
            device: 55, doorbell: doorbell, designated: designated, liveEpoch: 9),
          "unaligned queue offset accepted")
        XCTAssertNil(
          GpuUserQueue.validateSystemSubmission(
            geometry: geometry, allocation: allocation, memory: headers.memory,
            memoryBytes: 12_288, buffer: headers.buffer, domain: headers.domain,
            facts: facts, queueOffset: 8128, process: client.member, context: contextProof.context,
            device: 55, doorbell: doorbell, designated: designated, liveEpoch: 9),
          "overrunning queue accepted")
        XCTAssertNil(
          GpuUserQueue.validateSystemSubmission(
            geometry: geometry, allocation: allocation, memory: headers.memory,
            memoryBytes: 12_288, buffer: headers.buffer, domain: headers.domain,
            facts: facts, queueOffset: 128, process: client.member, context: contextProof.context,
            device: 55,
            doorbell: DoorbellGrant(process: sibling.id, page: 4096, slotEpoch: 9),
            designated: designated, liveEpoch: 9),
          "another process's doorbell accepted")
        XCTAssertNil(
          GpuUserQueue.validateSystemSubmission(
            geometry: geometry, allocation: allocation, memory: headers.memory,
            memoryBytes: 12_288, buffer: headers.buffer, domain: headers.domain,
            facts: facts, queueOffset: 128, process: client.member, context: contextProof.context,
            device: 55,
            doorbell: DoorbellGrant(process: client.member.id, page: 12_288, slotEpoch: 9),
            designated: designated, liveEpoch: 9),
          "undesignated doorbell accepted")
        XCTAssertNil(
          GpuUserQueue.validateSystemSubmission(
            geometry: geometry, allocation: allocation, memory: headers.memory,
            memoryBytes: 12_288, buffer: headers.buffer, domain: headers.domain,
            facts: facts, queueOffset: 128, process: client.member, context: contextProof.context,
            device: 55, doorbell: doorbell, designated: designated, liveEpoch: 10),
          "stale doorbell epoch accepted")
        XCTAssertNil(
          GpuUserQueue.validateSystemCompletion(
            geometry: geometry, allocation: allocation, memory: headers.memory,
            memoryBytes: 12_288, buffer: headers.buffer, domain: headers.domain,
            facts: facts, queueOffset: 4224, process: client.member, context: contextProof.context,
            device: 55, liveEpoch: 0),
          "zero completion epoch accepted")

        guard let writeFacts = GpuSystemMemoryMappingFacts(
          mapping: 78, buffer: headers.buffer.pointee.koid, memory: headers.memory.pointee.koid,
          domain: headers.domain.pointee.koid, device: 55, offset: 4096, bytes: 8192,
          ioAddress: 0x80_0000, access: .deviceWrite)
        else { return XCTFail() }
        XCTAssertNil(
          GpuUserQueue.validateSystemSubmission(
            geometry: geometry, allocation: allocation, memory: headers.memory,
            memoryBytes: 12_288, buffer: headers.buffer, domain: headers.domain,
            facts: writeFacts, queueOffset: 128, process: client.member, context: contextProof.context,
            device: 55, doorbell: doorbell, designated: designated, liveEpoch: 9),
          "device-write-only mapping accepted for a submission ring")
        XCTAssertNil(
          GpuUserQueue.validateSystemCompletion(
            geometry: geometry, allocation: allocation, memory: headers.memory,
            memoryBytes: 12_288, buffer: headers.buffer, domain: headers.domain,
            facts: writeFacts, queueOffset: 128, process: client.member, context: contextProof.context,
            device: 55, liveEpoch: 9),
          "device-write-only mapping accepted for a completion ring")
      }
    }
  }

  func testDeviceLocalQueueRequiresChargedCpuVisibleApertureObject() {
    accounting(
      entitlements: TarwinEntitlement.kmetal(0)!,
      executableEntitlements: TarwinEntitlement.kmetal(0)!) { client, driver, tree, _, _, _ in
      guard case .installed(let name) = driver.install(client.header, rights: 0x200) else {
        return XCTFail()
      }
      let retire: (UnsafePointer<ObjectHeader>) -> Void = { _ in XCTFail() }
      var footprint = GpuFootprint(member: client.member, limit: .max, objectLimit: 1)
      var allocation = GpuAllocation(id: 39, bytes: 8192, backing: .deviceLocal)!
      XCTAssertTrue(
        footprint.charge(
          &allocation, client: client, name: name, driver: driver.reader, nonGpu: client.member.fixedFootprint,
          tree: tree, retire: retire))
      guard let aperture = GpuMemoryAperture(
        deviceBase: 0x10_0000, deviceBytes: 0x1_0000, cpuBase: 0x10_0000,
        cpuBytes: 0x1_0000, pageBytes: 4096),
        let geometry = GpuUserQueueGeometry(capacity: 64, slotBytes: 64)
      else { return XCTFail() }
      guard let contextProof = queueContextProof(client: client, tree: tree, device: 5, epoch: 3)
      else { return XCTFail("valid render context rejected") }
      var records = [DeviceMemoryRecord](repeating: DeviceMemoryRecord(), count: 4)
      records.withUnsafeMutableBufferPointer { storage in
        guard var table = DeviceMemoryTable(storage: storage, aperture: aperture, device: 5) else {
          return XCTFail()
        }
        XCTAssertTrue(table.register(base: 0x10_0000, bytes: 8192, cpuVisible: true))
        let ids = KoidSource()
        let physical = gpuTestMemoryObject(ids)
        defer { releaseGpuTestObject(physical) }
        XCTAssertTrue(table.bindAllocation(&allocation, base: 0x10_0000, memoryObject: physical))
        let offsets = [UInt64(4096)]
        offsets.withUnsafeBufferPointer { pages in
          guard let designated = DoorbellPageSet(
            storage: pages, apertureBytes: 8192, pageBytes: 4096)
          else { return XCTFail() }
          let doorbell = DoorbellGrant(process: client.member.id, page: 4096, slotEpoch: 3)
          guard let binding = GpuUserQueue.validateDeviceLocalSubmission(
            geometry: geometry, allocation: allocation, memoryBase: 0x10_0000,
            memoryBytes: 8192, table: table, queueOffset: 128, process: client.member,
            context: contextProof.context, device: 5, doorbell: doorbell, designated: designated, liveEpoch: 3)
          else { return XCTFail("valid device-local queue rejected") }
          guard case .deviceLocal(let base, let bytes) = binding.memory else {
            return XCTFail("device-local proof missing")
          }
          XCTAssertEqual(base, 0x10_0000)
          XCTAssertEqual(bytes, 8192)
          XCTAssertNotNil(
            GpuUserQueue.validateDeviceLocalCompletion(
              geometry: geometry, allocation: allocation, memoryBase: 0x10_0000,
              memoryBytes: 8192, table: table, queueOffset: 128, process: client.member,
              context: contextProof.context, device: 5, liveEpoch: 3))
          XCTAssertNil(
            GpuUserQueue.validateDeviceLocalSubmission(
              geometry: geometry, allocation: allocation, memoryBase: 0x10_8000,
              memoryBytes: 8192, table: table, queueOffset: 128, process: client.member,
              context: contextProof.context, device: 5, doorbell: doorbell, designated: designated, liveEpoch: 3),
            "unregistered aperture memory accepted")
          XCTAssertNil(
            GpuUserQueue.validateDeviceLocalSubmission(
              geometry: geometry, allocation: allocation, memoryBase: 0x10_0000,
              memoryBytes: 8192, table: table, queueOffset: 128, process: client.member,
              context: contextProof.context, device: 6, doorbell: doorbell, designated: designated, liveEpoch: 3),
            "another device's aperture memory accepted")
          XCTAssertNil(
            GpuUserQueue.validateDeviceLocalCompletion(
              geometry: geometry, allocation: allocation, memoryBase: 0x10_0000,
              memoryBytes: 8192, table: table, queueOffset: 128, process: client.member,
              context: contextProof.context, device: 6, liveEpoch: 3),
            "another device's aperture completion memory accepted")
          XCTAssertNil(
            GpuUserQueue.validateDeviceLocalCompletion(
              geometry: geometry, allocation: allocation, memoryBase: 0x10_0000,
              memoryBytes: 8192, table: table, queueOffset: 128, process: client.member,
              context: contextProof.context, device: 5, liveEpoch: 0),
            "zero device-local completion epoch accepted")
        }
        XCTAssertTrue(table.unbindAllocation(&allocation) { $0 == 39 })
        XCTAssertTrue(table.unregister(base: 0x10_0000, bytes: 8192))
        XCTAssertTrue(table.register(base: 0x10_0000, bytes: 8192, cpuVisible: false))
        XCTAssertTrue(table.bindAllocation(&allocation, base: 0x10_0000, memoryObject: physical))
        let cpuVisibleOffsets = [UInt64(4096)]
        cpuVisibleOffsets.withUnsafeBufferPointer { pages in
          if let designated = DoorbellPageSet(
            storage: pages, apertureBytes: 8192, pageBytes: 4096)
          {
            XCTAssertNil(
              GpuUserQueue.validateDeviceLocalSubmission(
                geometry: geometry, allocation: allocation, memoryBase: 0x10_0000,
                memoryBytes: 8192, table: table, queueOffset: 128, process: client.member,
                context: contextProof.context, device: 5,
                doorbell: DoorbellGrant(process: client.member.id, page: 4096, slotEpoch: 3),
                designated: designated, liveEpoch: 3),
              "non-CPU-visible aperture memory accepted")
          } else {
            XCTFail("valid doorbell page set rejected")
          }
        }
      }
    }
  }

  func testSharedVirtualQueueUsesOnlyAnAdmittedReadWriteProcessRange() {
    accounting(
      entitlements: TarwinEntitlement.kmetal(0)!,
      executableEntitlements: TarwinEntitlement.kmetal(0)!) { client, driver, tree, _, _, _ in
      guard case .installed(let name) = driver.install(client.header, rights: 0x200) else {
        return XCTFail()
      }
      let retire: (UnsafePointer<ObjectHeader>) -> Void = { _ in XCTFail() }
      var footprint = GpuFootprint(member: client.member, limit: .max, objectLimit: 1)
      var allocation = GpuAllocation(id: 43, bytes: 12_288, backing: .system)!
      XCTAssertTrue(
        footprint.charge(
          &allocation, client: client, name: name, driver: driver.reader, nonGpu: client.member.fixedFootprint,
          tree: tree, retire: retire))
      let headers = objects()
      defer { release(headers) }
      guard let geometry = GpuUserQueueGeometry(capacity: 64, slotBytes: 64),
        let spaceGeometry = GpuAddressSpaceGeometry(
          base: 0x1_0000_0000, bytes: 0x1_0000, pageBytes: 4096),
        let mapping = GpuProcessMappingFacts(
          process: client.member, memory: headers.memory.pointee.koid,
          address: spaceGeometry.base, offset: 0, bytes: 12_288, read: true, write: true),
        let readWrite = GpuTranslationAccess(read: true, write: true, execute: false),
        let readOnly = GpuTranslationAccess(read: true, write: false, execute: false),
        let contextProof = queueContextProof(client: client, tree: tree, device: 55, epoch: 9)
      else { return XCTFail() }
      var translationStorage = [GpuTranslationRecord](repeating: GpuTranslationRecord(), count: 4)
      translationStorage.withUnsafeMutableBufferPointer { records in
        guard var space = GpuAddressSpace(
          process: client.member, context: contextProof.context, device: 55, slotEpoch: 9,
          kind: .sharedVirtual(pasid: 17), geometry: spaceGeometry, storage: records)
        else { return XCTFail("valid shared-virtual address space rejected") }
        guard space.mapShared(
          allocation: allocation, memory: headers.memory, memoryBytes: 12_288,
          mapping: mapping, allocationOffset: 0, bytes: 12_288, access: readWrite) != nil
        else { return XCTFail("valid shared allocation admission rejected") }
        let offsets = [UInt64(4096)]
        offsets.withUnsafeBufferPointer { pages in
          guard let designated = DoorbellPageSet(
            storage: pages, apertureBytes: 8192, pageBytes: 4096)
          else { return XCTFail() }
          let doorbell = DoorbellGrant(process: client.member.id, page: 4096, slotEpoch: 9)
          guard let submission = GpuUserQueue.validateSharedVirtualSubmission(
            geometry: geometry, allocation: allocation, memory: headers.memory,
            memoryBytes: 12_288, mapping: mapping, queueOffset: 0, space: space,
            process: client.member, context: contextProof.context, device: 55,
            doorbell: doorbell, designated: designated, liveEpoch: 9),
            let completion = GpuUserQueue.validateSharedVirtualCompletion(
              geometry: geometry, allocation: allocation, memory: headers.memory,
              memoryBytes: 12_288, mapping: mapping, queueOffset: 4224, space: space,
              process: client.member, context: contextProof.context, device: 55,
              liveEpoch: 9)
          else { return XCTFail("valid shared-virtual queue composition rejected") }
          XCTAssertNotNil(
            GpuUserQueue.validatePair(
              submission: submission, completion: completion,
              context: contextProof, operations: GpuOperationClass.render,
              client: client, tree: tree),
            "disjoint shared-virtual rings did not compose as a pair")
          guard case .processMapping(let memory, let address, let bytes) = submission.memory
          else { return XCTFail("process-memory backing proof missing") }
          XCTAssertEqual(submission.allocation, allocation.id)
          XCTAssertEqual(submission.backingOffset, 0)
          XCTAssertEqual(memory, headers.memory.pointee.koid)
          XCTAssertEqual(address, spaceGeometry.base)
          XCTAssertEqual(bytes, 12_288)
          XCTAssertEqual(submission.doorbellPage, 4096)
          XCTAssertNil(completion.doorbellPage)

          guard let overlapping = GpuUserQueue.validateSharedVirtualCompletion(
            geometry: geometry, allocation: allocation, memory: headers.memory,
            memoryBytes: 12_288, mapping: mapping, queueOffset: 4096, space: space,
            process: client.member, context: contextProof.context, device: 55,
            liveEpoch: 9)
          else { return XCTFail("valid overlapping input ring rejected") }
          XCTAssertNil(
            GpuUserQueue.validatePair(
              submission: submission, completion: overlapping,
              context: contextProof, operations: GpuOperationClass.render,
              client: client, tree: tree),
            "aliasing shared-virtual rings composed as a pair")
          XCTAssertNil(
            GpuUserQueue.validateSharedVirtualCompletion(
              geometry: geometry, allocation: allocation, memory: headers.memory,
              memoryBytes: 12_288, mapping: mapping, queueOffset: 4224, space: space,
              process: client.member, context: contextProof.context, device: 56,
              liveEpoch: 9),
            "another device's shared-virtual space composed into the queue")
          XCTAssertNil(
            GpuUserQueue.validateSharedVirtualCompletion(
              geometry: geometry, allocation: allocation, memory: headers.memory,
              memoryBytes: 12_288, mapping: mapping, queueOffset: 4224, space: space,
              process: client.member, context: contextProof.context, device: 55,
              liveEpoch: 10),
            "a stale shared-virtual epoch composed into the queue")
          XCTAssertNil(
            GpuUserQueue.validateSharedVirtualSubmission(
              geometry: geometry, allocation: allocation, memory: headers.memory,
              memoryBytes: 12_288, mapping: mapping, queueOffset: 8192, space: space,
              process: client.member, context: contextProof.context, device: 55,
              doorbell: doorbell, designated: designated, liveEpoch: 9),
            "a queue range outside the admitted allocation composed")
        }

        // After the admitted range becomes read-only, neither ring direction
        // can validate: both endpoints update the fixed control positions.
        XCTAssertTrue(space.unmap(gpuAddress: spaceGeometry.base, bytes: 12_288) { _ in true })
        XCTAssertNotNil(
          space.mapShared(
            allocation: allocation, memory: headers.memory, memoryBytes: 12_288,
            mapping: mapping, allocationOffset: 0, bytes: 12_288, access: readOnly))
        XCTAssertNil(
          GpuUserQueue.validateSharedVirtualCompletion(
            geometry: geometry, allocation: allocation, memory: headers.memory,
            memoryBytes: 12_288, mapping: mapping, queueOffset: 4224, space: space,
            process: client.member, context: contextProof.context, device: 55,
            liveEpoch: 9),
          "a read-only process translation composed into a completion ring")
        space.disconnect()
        XCTAssertNil(
          GpuUserQueue.validateSharedVirtualCompletion(
            geometry: geometry, allocation: allocation, memory: headers.memory,
            memoryBytes: 12_288, mapping: mapping, queueOffset: 4224, space: space,
            process: client.member, context: contextProof.context, device: 55,
            liveEpoch: 9),
          "a retiring shared-virtual space composed into a completion ring")
      }
    }
  }

  func testInitialMemoryImageIsCanonicalAndExactlySized() {
    guard let geometry = GpuUserQueueGeometry(capacity: 64, slotBytes: 64) else {
      return XCTFail()
    }
    let count = Int(geometry.byteCount)
    let raw = UnsafeMutableRawPointer.allocate(byteCount: count + 1, alignment: 64)
    defer { raw.deallocate() }
    raw.initializeMemory(as: UInt8.self, repeating: 0xff, count: count + 1)
    let exact = UnsafeMutableRawBufferPointer(start: raw, count: count)
    XCTAssertTrue(GpuUserQueue.initializeMemoryImage(exact, geometry: geometry))
    for index in 0..<count { XCTAssertEqual(exact[index], 0) }
    let misaligned = UnsafeMutableRawBufferPointer(start: raw + 1, count: count)
    XCTAssertFalse(GpuUserQueue.initializeMemoryImage(misaligned, geometry: geometry))
    let short = UnsafeMutableRawBufferPointer(start: raw, count: count - 1)
    XCTAssertFalse(GpuUserQueue.initializeMemoryImage(short, geometry: geometry))
    XCTAssertNil(GpuUserQueueGeometry(capacity: 2, slotBytes: 64))
    XCTAssertNil(GpuUserQueueGeometry(capacity: 96, slotBytes: 64))
    XCTAssertNil(GpuUserQueueGeometry(capacity: 64, slotBytes: 32))
  }
}
