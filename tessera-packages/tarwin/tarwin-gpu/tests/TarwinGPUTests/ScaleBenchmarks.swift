import TarwinObject
import XCTest

@testable import TarwinGPU

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

/// GPU fences sit in every frame-completion path and device-memory objects
/// bound DMA lifetime. Their fixed storage may make one operation cost a
/// bounded amount, but that cost must not grow with the number of operations
/// already performed.
final class GpuScaleBenchmarkTests: XCTestCase {
  private static func nanoseconds() -> UInt64 {
    var ts = timespec()
    clock_gettime(CLOCK_MONOTONIC, &ts)
    return UInt64(ts.tv_sec) &* 1_000_000_000 &+ UInt64(ts.tv_nsec)
  }

  private static func checkScale(
    _ batchTimes: [UInt64], batch: Int, iterations: Int, _ name: String,
    file: StaticString = #filePath, line: UInt = #line
  ) {
    XCTAssertEqual(batchTimes.count, iterations / batch, file: file, line: line)
    // Drop the first warm-up batch, then compare the least noisy batch in each
    // half. Positive interference from the shared host must not become a
    // false scale failure; a genuine history-dependent scan raises both minima.
    let half = batchTimes.count / 2
    let firstHalf = batchTimes[1..<half].min()
    let secondHalf = batchTimes[half...].min()
    guard let first = firstHalf, let second = secondHalf else { return }
    let perOperation = Double(second) / Double(batch)
    print("\(name): \(perOperation) ns per operation")
    print("\(name) batch times (ns per \(batch)): \(batchTimes)")
    XCTAssertLessThanOrEqual(
      second, first * 3,
      "\(name) minimum batch cost grew from \(first) to \(second) ns over \(iterations) iterations",
      file: file, line: line)
    XCTAssertLessThan(perOperation, 200_000, file: file, line: line)
  }

  func testFenceExactCancelAndInsertCostDoesNotGrowAtScale() {
    var waiterStorage = [FenceWait](repeating: FenceWait(key: 0, target: 0, priority: 0), count: 256)
    var priorityStorage = [UInt64](repeating: 0, count: 256)
    var indexStorage = [FenceWaitIndex](repeating: FenceWaitIndex(), count: 512)
    waiterStorage.withUnsafeMutableBufferPointer { waiters in
      priorityStorage.withUnsafeMutableBufferPointer { priorities in
        indexStorage.withUnsafeMutableBufferPointer { index in
          guard var timeline = GpuTimeline(storage: waiters, priorities: priorities, index: index)
          else {
            XCTFail("valid timeline storage rejected")
            return
          }
          let liveCount = 128
          var liveKeys = [UInt64]()
          liveKeys.reserveCapacity(liveCount)
          let donate: (UInt32) -> Void = { _ in }
          for key in 1...UInt64(liveCount) {
            XCTAssertEqual(
              timeline.waitFor(true, FenceWait(key: key, target: .max, priority: 1), donate),
              .queued)
            liveKeys.append(key)
          }

          let iterations = 4000
          let batch = 500
          var batchTimes: [UInt64] = []
          var failures = 0
          var nextKey = UInt64(liveCount + 1)
          var start = Self.nanoseconds()
          for iteration in 0..<iterations {
            let slot = iteration % liveCount
            if !timeline.cancel(liveKeys[slot], donate) { failures &+= 1 }
            if timeline.waitFor(
              true, FenceWait(key: nextKey, target: .max, priority: 1), donate) != .queued
            { failures &+= 1 }
            liveKeys[slot] = nextKey
            nextKey &+= 1
            if (iteration + 1) % batch == 0 {
              let end = Self.nanoseconds()
              batchTimes.append(end - start)
              start = end
            }
          }
          XCTAssertEqual(failures, 0)
          XCTAssertEqual(timeline.count, liveCount)
          Self.checkScale(
            batchTimes, batch: batch, iterations: iterations, "fence cancel+insert")
        }
      }
    }
  }

  private func measureDoorbellLookups(_ count: Int, iterations: Int) -> UInt64? {
    let offsets = (0..<count).map { UInt64($0) * 4096 }
    let apertureBytes = UInt64(count) * 4096
    return offsets.withUnsafeBufferPointer { storage in
      guard let set = DoorbellPageSet(
        storage: storage, apertureBytes: apertureBytes, pageBytes: 4096)
      else { return nil as UInt64? }
      var accepted = 0
      let start = Self.nanoseconds()
      for iteration in 0..<iterations {
        let index = (iteration &* 131) % count
        if set.contains(offsets[index]) { accepted &+= 1 }
      }
      let end = Self.nanoseconds()
      XCTAssertEqual(accepted, iterations)
      return end - start
    }
  }

  /// The whole grant decision: enforcement, slot checks, designation lookup
  /// and the mapping hook, alternating a granted and a refused platform.
  private func measureDoorbellGrants(_ count: Int, iterations: Int) -> UInt64? {
    let offsets = (0..<count).map { UInt64($0) * 4096 }
    let apertureBytes = UInt64(count) * 4096
    return offsets.withUnsafeBufferPointer { storage in
      guard let set = DoorbellPageSet(
        storage: storage, apertureBytes: apertureBytes, pageBytes: 4096)
      else { return nil as UInt64? }
      let backings = [
        DoorbellBacking.trapped(loadsFault: true, fetchesFault: true), .memoryMapped,
      ]
      var mapped = 0
      var granted = 0
      let start = Self.nanoseconds()
      for iteration in 0..<iterations {
        let page = offsets[(iteration &* 131) % count]
        let enforcement = DoorbellEnforcement.decide(
          translation: .nativeStageOne, backing: backings[iteration & 1])
        if grantDoorbell(
          set, DoorbellGrant(process: 5, page: page, slotEpoch: 2), 2,
          enforcement: enforcement, { _, _, _, _ in mapped &+= 1; return true })
        { granted &+= 1 }
      }
      let end = Self.nanoseconds()
      XCTAssertEqual(granted, (iterations + 1) / 2)
      XCTAssertEqual(mapped, granted)
      return end - start
    }
  }

  func testDoorbellGrantCostDoesNotGrowWithDesignatedPages() {
    let iterations = 200_000
    guard let small = measureDoorbellGrants(64, iterations: iterations),
      let large = measureDoorbellGrants(4096, iterations: iterations)
    else {
      XCTFail("valid doorbell sets rejected")
      return
    }
    print("doorbell grant 64 pages: \(Double(small) / Double(iterations)) ns per operation")
    print("doorbell grant 4096 pages: \(Double(large) / Double(iterations)) ns per operation")
    XCTAssertLessThanOrEqual(large, small * 12)
  }

  func testDoorbellLookupCostDoesNotScanEveryPage() {
    let iterations = 200_000
    guard let small = measureDoorbellLookups(64, iterations: iterations),
      let large = measureDoorbellLookups(4096, iterations: iterations)
    else {
      XCTFail("valid doorbell sets rejected")
      return
    }
    print("doorbell lookup 64 entries: \(Double(small) / Double(iterations)) ns per operation")
    print("doorbell lookup 4096 entries: \(Double(large) / Double(iterations)) ns per operation")
    // Binary search grows by only a few probes across this 64× size increase;
    // the linear scan this type replaces would grow roughly 64×.
    XCTAssertLessThanOrEqual(large, small * 12)
  }

  private func measureDeviceMemoryChurn(
    capacity: Int, liveCount: Int, iterations: Int
  ) -> UInt64? {
    guard let aperture = GpuMemoryAperture(
      deviceBase: 0, deviceBytes: UInt64(capacity * 2) * 4096,
      cpuBase: 0, cpuBytes: 0, pageBytes: 4096)
    else { return nil }
    var recordStorage = [DeviceMemoryRecord](repeating: DeviceMemoryRecord(), count: capacity)
    return recordStorage.withUnsafeMutableBufferPointer { records in
      guard var table = DeviceMemoryTable(storage: records, aperture: aperture, device: 55)
      else { return nil as UInt64? }
      var liveBases = [UInt64]()
      liveBases.reserveCapacity(liveCount)
      for index in 0..<liveCount {
        let base = UInt64(index * 4096)
        guard table.register(base: base, bytes: 4096, cpuVisible: false)
        else { return nil as UInt64? }
        liveBases.append(base)
      }
      var failures = 0
      let start = Self.nanoseconds()
      for iteration in 0..<iterations {
        let base = liveBases[(iteration &* 131) % liveCount]
        if !table.unregister(base: base, bytes: 4096) { failures &+= 1 }
        if !table.register(base: base, bytes: 4096, cpuVisible: false) { failures &+= 1 }
      }
      let end = Self.nanoseconds()
      XCTAssertEqual(failures, 0)
      return end - start
    }
  }

  func testDeviceMemoryChurnCostDoesNotScanLiveRecords() {
    let iterations = 20_000
    guard let small = measureDeviceMemoryChurn(capacity: 128, liveCount: 64, iterations: iterations),
      let large = measureDeviceMemoryChurn(capacity: 2048, liveCount: 1024, iterations: iterations)
    else {
      XCTFail("valid device-memory tables rejected")
      return
    }
    print("device-memory churn 64 live: \(Double(small) / Double(iterations)) ns per operation pair")
    print("device-memory churn 1024 live: \(Double(large) / Double(iterations)) ns per operation pair")
    // Sixteen times as many live objects add only a few AVL levels; the sorted
    // array this replaces paid sixteen times as many payload moves.
    XCTAssertLessThanOrEqual(large, small * 8)
  }

  func testDeviceMemoryExactUnregisterRegisterCostDoesNotGrowAtScale() {
    guard let aperture = GpuMemoryAperture(
      deviceBase: 0, deviceBytes: 1 << 20, cpuBase: 0, cpuBytes: 1 << 20, pageBytes: 4096)
    else {
      XCTFail("valid aperture rejected")
      return
    }
    var recordStorage = [DeviceMemoryRecord](repeating: DeviceMemoryRecord(), count: 256)
    recordStorage.withUnsafeMutableBufferPointer { records in
      guard var table = DeviceMemoryTable(storage: records, aperture: aperture, device: 55) else {
        XCTFail("valid device-memory storage rejected")
        return
      }
      let liveCount = 128
      var liveBases = [UInt64]()
      liveBases.reserveCapacity(liveCount)
      for index in 0..<liveCount {
        let base = UInt64(index * 4096)
        XCTAssertTrue(table.register(base: base, bytes: 4096, cpuVisible: false))
        liveBases.append(base)
      }

      let iterations = 4000
      let batch = 500
      var batchTimes: [UInt64] = []
      var failures = 0
      var start = Self.nanoseconds()
      for iteration in 0..<iterations {
        let slot = iteration % liveCount
        let base = liveBases[slot]
        if !table.unregister(base: base, bytes: 4096) { failures &+= 1 }
        if !table.register(base: base, bytes: 4096, cpuVisible: false) { failures &+= 1 }
        if (iteration + 1) % batch == 0 {
          let end = Self.nanoseconds()
          batchTimes.append(end - start)
          start = end
        }
      }
      XCTAssertEqual(failures, 0)
      XCTAssertEqual(table.count, liveCount)
      Self.checkScale(
        batchTimes, batch: batch, iterations: iterations, "device-memory unregister+register")
    }
  }


  private func measureAddressSpaceChurn(
    capacity: Int, liveCount: Int, iterations: Int
  ) -> UInt64? {
    var result: UInt64?
    accounting { client, driver, tree, _, _, _ in
      guard case .installed(let name) = driver.install(client.header, rights: 0x200) else {
        return XCTFail()
      }
      let retire: (UnsafePointer<ObjectHeader>) -> Void = { _ in XCTFail() }
      var footprint = GpuFootprint(member: client.member, limit: .max, objectLimit: 1)
      var allocation = GpuAllocation(id: 90, bytes: 8192, backing: .system)!
      XCTAssertTrue(
        footprint.charge(
          &allocation, client: client, name: name, driver: driver.reader, nonGpu: client.member.fixedFootprint,
          tree: tree, retire: retire))
      let ids = KoidSource()
      func object(_ kind: UInt32) -> UnsafeMutablePointer<ObjectHeader> {
        let pointer = UnsafeMutablePointer<ObjectHeader>.allocate(capacity: 1)
        pointer.initialize(
          to: ObjectHeader(source: ids, ownerJob: 0, kind: kind, maximumRights: 0x300)!)
        return pointer
      }
      let memory = object(TarwinKind.memory)
      let buffer = object(TarwinKind.dmaBuffer)
      let domain = object(TarwinKind.iommuDomain)
      defer {
        for pointer in [memory, buffer, domain] {
          XCTAssertEqual(pointer.pointee.release(), .destroy)
          pointer.deinitialize(count: 1)
          pointer.deallocate()
        }
      }
      let gpuBase = UInt64(0x2_0000_0000)
      guard let geometry = GpuAddressSpaceGeometry(
        base: gpuBase, bytes: UInt64(capacity * 2) * 4096, pageBytes: 4096),
        let facts = GpuSystemMemoryMappingFacts(
          mapping: 92, buffer: buffer.pointee.koid, memory: memory.pointee.koid,
          domain: domain.pointee.koid, device: 55, offset: 4096, bytes: 8192,
          ioAddress: 0x40_0000, access: .both),
        let access = GpuTranslationAccess(read: true, write: true, execute: false)
      else { return XCTFail() }
      var recordStorage = [GpuTranslationRecord](repeating: GpuTranslationRecord(), count: capacity)
      recordStorage.withUnsafeMutableBufferPointer { records in
        guard var space = GpuAddressSpace(
          process: client.member, context: 44, device: 55, slotEpoch: 9,
          kind: .driverManaged, geometry: geometry, storage: records)
        else {
          XCTFail("valid address-space storage rejected")
          return
        }
        var liveAddresses = [UInt64]()
        liveAddresses.reserveCapacity(liveCount)
        for index in 0..<liveCount {
          let gpuAddress = gpuBase + UInt64(index) * 4096
          guard space.mapSystem(
            allocation: allocation, memory: memory, memoryBytes: 12_288,
            buffer: buffer, domain: domain, facts: facts,
            allocationOffset: 0, bytes: 4096, gpuAddress: gpuAddress, access: access) != nil
          else {
            XCTFail("initial translation rejected")
            return
          }
          liveAddresses.append(gpuAddress)
        }
        var failures = 0
        let start = Self.nanoseconds()
        for iteration in 0..<iterations {
          let gpuAddress = liveAddresses[(iteration &* 131) % liveCount]
          if !space.unmap(gpuAddress: gpuAddress, bytes: 4096, invalidate: { _ in true }) {
            failures &+= 1
          }
          if space.mapSystem(
            allocation: allocation, memory: memory, memoryBytes: 12_288,
            buffer: buffer, domain: domain, facts: facts,
            allocationOffset: 0, bytes: 4096, gpuAddress: gpuAddress, access: access) == nil
          { failures &+= 1 }
        }
        let end = Self.nanoseconds()
        XCTAssertEqual(failures, 0)
        result = end - start
      }
    }
    return result
  }

  func testAddressSpaceChurnCostDoesNotScanLiveTranslations() {
    let iterations = 20_000
    guard let small = measureAddressSpaceChurn(capacity: 128, liveCount: 64, iterations: iterations),
      let large = measureAddressSpaceChurn(capacity: 2048, liveCount: 1024, iterations: iterations)
    else {
      XCTFail("valid GPU address spaces rejected")
      return
    }
    print("address-space churn 64 live: \(Double(small) / Double(iterations)) ns per operation pair")
    print("address-space churn 1024 live: \(Double(large) / Double(iterations)) ns per operation pair")
    // Sixteen times as many live translations add only a few AVL levels; a
    // sorted array or scan would pay roughly sixteen times as much work.
    XCTAssertLessThanOrEqual(large, small * 8)
  }

  func testUserQueueValidationCostDoesNotGrowAtScale() {
    accounting(
      entitlements: TarwinEntitlement.kmetal(0)! | TarwinEntitlement.schedulingRealtime,
      executableEntitlements: TarwinEntitlement.kmetal(0)! | TarwinEntitlement.schedulingRealtime
    ) { client, driver, tree, _, _, _ in
      guard case .installed(let name) = driver.install(client.header, rights: 0x200) else {
        return XCTFail()
      }
      let retire: (UnsafePointer<ObjectHeader>) -> Void = { _ in XCTFail() }
      var footprint = GpuFootprint(member: client.member, limit: .max, objectLimit: 1)
      var allocation = GpuAllocation(id: 71, bytes: 12_288, backing: .system)!
      XCTAssertTrue(
        footprint.charge(
          &allocation, client: client, name: name, driver: driver.reader, nonGpu: client.member.fixedFootprint,
          tree: tree, retire: retire))
      let ids = KoidSource()
      func object(_ kind: UInt32) -> UnsafeMutablePointer<ObjectHeader> {
        let pointer = UnsafeMutablePointer<ObjectHeader>.allocate(capacity: 1)
        pointer.initialize(
          to: ObjectHeader(source: ids, ownerJob: 0, kind: kind, maximumRights: 0x300)!)
        return pointer
      }
      let memory = object(TarwinKind.memory)
      let buffer = object(TarwinKind.dmaBuffer)
      let domain = object(TarwinKind.iommuDomain)
      defer {
        for pointer in [memory, buffer, domain] {
          XCTAssertEqual(pointer.pointee.release(), .destroy)
          pointer.deinitialize(count: 1)
          pointer.deallocate()
        }
      }
      guard let geometry = GpuUserQueueGeometry(capacity: 64, slotBytes: 64),
        let facts = GpuSystemMemoryMappingFacts(
          mapping: 91, buffer: buffer.pointee.koid, memory: memory.pointee.koid,
          domain: domain.pointee.koid, device: 55, offset: 0, bytes: 12_288,
          ioAddress: 0x40_0000, access: .both),
        let spaceGeometry = GpuAddressSpaceGeometry(
          base: 0x1_0000_0000, bytes: 0x1_0000, pageBytes: 4096),
        let processMapping = GpuProcessMappingFacts(
          process: client.member, memory: memory.pointee.koid,
          address: spaceGeometry.base, offset: 0, bytes: 12_288, read: true, write: true),
        let translationAccess = GpuTranslationAccess(read: true, write: true, execute: false)
      else { return XCTFail() }
      guard let proof = queueContextProof(client: client, tree: tree, device: 55, epoch: 4)
      else { return XCTFail("valid render context rejected") }
      var translationStorage = [GpuTranslationRecord](repeating: GpuTranslationRecord(), count: 2)
      translationStorage.withUnsafeMutableBufferPointer { records in
        guard var space = GpuAddressSpace(
          process: client.member, context: proof.context, device: 55, slotEpoch: 4,
          kind: .sharedVirtual(pasid: 17), geometry: spaceGeometry, storage: records),
          space.mapShared(
            allocation: allocation, memory: memory, memoryBytes: 12_288,
            mapping: processMapping, allocationOffset: 0, bytes: 12_288,
            access: translationAccess) != nil
        else { return XCTFail("valid shared-virtual space rejected") }
        let offsets = [UInt64(4096)]
        offsets.withUnsafeBufferPointer { pages in
          guard let designated = DoorbellPageSet(
            storage: pages, apertureBytes: 8192, pageBytes: 4096)
          else { return XCTFail() }
          let doorbell = DoorbellGrant(process: client.member.id, page: 4096, slotEpoch: 4)
          let iterations = 4000
          let batch = 500
          var batchTimes: [UInt64] = []
          var accepted = 0
          var start = Self.nanoseconds()
          for iteration in 0..<iterations {
            if let submission = GpuUserQueue.validateSystemSubmission(
              geometry: geometry, allocation: allocation, memory: memory,
              memoryBytes: 12_288, buffer: buffer, domain: domain, facts: facts,
              queueOffset: 0, process: client.member, context: proof.context, device: 55,
              doorbell: doorbell, designated: designated, liveEpoch: 4),
              let completion = GpuUserQueue.validateSystemCompletion(
                geometry: geometry, allocation: allocation, memory: memory,
                memoryBytes: 12_288, buffer: buffer, domain: domain, facts: facts,
                queueOffset: 4224, process: client.member, context: proof.context, device: 55,
                liveEpoch: 4),
              GpuUserQueue.validatePair(
                submission: submission, completion: completion,
                context: proof, operations: GpuOperationClass.render,
                priority: .realtime, client: client, tree: tree) != nil,
              let sharedSubmission = GpuUserQueue.validateSharedVirtualSubmission(
                geometry: geometry, allocation: allocation, memory: memory,
                memoryBytes: 12_288, mapping: processMapping, queueOffset: 0,
                space: space, process: client.member, context: proof.context, device: 55,
                doorbell: doorbell, designated: designated, liveEpoch: 4),
              let sharedCompletion = GpuUserQueue.validateSharedVirtualCompletion(
                geometry: geometry, allocation: allocation, memory: memory,
                memoryBytes: 12_288, mapping: processMapping, queueOffset: 4224,
                space: space, process: client.member, context: proof.context, device: 55,
                liveEpoch: 4),
              GpuUserQueue.validatePair(
                submission: sharedSubmission, completion: sharedCompletion,
                context: proof, operations: GpuOperationClass.render,
                priority: .realtime, client: client, tree: tree) != nil
            { accepted &+= 1 }
            if (iteration + 1) % batch == 0 {
              let end = Self.nanoseconds()
              batchTimes.append(end - start)
              start = end
            }
          }
          XCTAssertEqual(accepted, iterations)
          Self.checkScale(
            batchTimes, batch: batch, iterations: iterations, "user-queue validation")
        }
      }
    }
  }
  func testDeviceCpuMappingLifecycleCostDoesNotGrowAtScale() {
    accounting { client, driver, tree, _, _, _ in
      guard case .installed(let name) = driver.install(client.header, rights: 0x200) else {
        return XCTFail()
      }
      let retire: (UnsafePointer<ObjectHeader>) -> Void = { _ in XCTFail() }
      var footprint = GpuFootprint(member: client.member, limit: .max, objectLimit: 1)
      var allocation = GpuAllocation(id: 92, bytes: 4096, backing: .deviceLocal)!
      XCTAssertTrue(
        footprint.charge(
          &allocation, client: client, name: name, driver: driver.reader, nonGpu: client.member.fixedFootprint,
          tree: tree, retire: retire))
      guard let aperture = GpuMemoryAperture(
        deviceBase: 0x10_0000, deviceBytes: 0x10_0000,
        cpuBase: 0x10_0000, cpuBytes: 0x10_0000, pageBytes: 4096),
        let access = GpuDeviceCpuAccess(read: true, write: false)
      else { return XCTFail() }
      var recordStorage = [DeviceMemoryRecord](repeating: DeviceMemoryRecord(), count: 8)
      recordStorage.withUnsafeMutableBufferPointer { records in
        let ids = KoidSource()
        let physical = gpuTestMemoryObject(ids)
        defer { releaseGpuTestObject(physical) }
        guard var table = DeviceMemoryTable(storage: records, aperture: aperture, device: 55),
          table.register(base: 0x10_0000, bytes: 4096, cpuVisible: true),
          table.bindAllocation(&allocation, base: 0x10_0000, memoryObject: physical)
        else {
          XCTFail("valid device-memory binding rejected")
          return
        }
        let iterations = 4000
        let batch = 500
        var batchTimes: [UInt64] = []
        var failures = 0
        var start = Self.nanoseconds()
        for iteration in 0..<iterations {
          guard let mapping = table.mapCpu(
            allocation: allocation, memoryBase: 0x10_0000, memoryBytes: 4096,
            process: client.member, context: 44, slotEpoch: 9, access: access,
            installNeverExecutableDeviceMemory: { _ in true })
          else {
            failures &+= 1
            continue
          }
          if !table.unmapCpu(mapping, unmapAndSynchronize: { $0 == mapping }) { failures &+= 1 }
          if !table.unbindAllocation(&allocation, deviceReferencesDrained: { $0 == 92 }) { failures &+= 1 }
          if !table.bindAllocation(&allocation, base: 0x10_0000, memoryObject: physical) { failures &+= 1 }
          if (iteration + 1) % batch == 0 {
            let end = Self.nanoseconds()
            batchTimes.append(end - start)
            start = end
          }
        }
        XCTAssertEqual(failures, 0)
        Self.checkScale(
          batchTimes, batch: batch, iterations: iterations,
          "device CPU-map+unmap+bind cycle")
      }
    }
  }

  func testSparseBindingLifecycleCostDoesNotGrowAtScale() {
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
      var allocation = GpuAllocation(id: 93, bytes: allocationBytes, backing: .system)!
      XCTAssertTrue(
        footprint.charge(
          &allocation, client: client, name: name, driver: driver.reader, nonGpu: client.member.fixedFootprint,
          tree: tree, retire: retire))
      let ids = KoidSource()
      func object(_ kind: UInt32) -> UnsafeMutablePointer<ObjectHeader> {
        let pointer = UnsafeMutablePointer<ObjectHeader>.allocate(capacity: 1)
        pointer.initialize(
          to: ObjectHeader(source: ids, ownerJob: 0, kind: kind, maximumRights: 0x300)!)
        return pointer
      }
      let memory = object(TarwinKind.memory)
      let buffer = object(TarwinKind.dmaBuffer)
      let domain = object(TarwinKind.iommuDomain)
      defer {
        for pointer in [memory, buffer, domain] {
          XCTAssertEqual(pointer.pointee.release(), .destroy)
          pointer.deinitialize(count: 1)
          pointer.deallocate()
        }
      }
      guard let geometry = GpuSparseGeometry(
        regionBytes: 512, regionCount: 32, unbackedRead: .zero),
        let facts = GpuSystemMemoryMappingFacts(
          mapping: 93, buffer: buffer.pointee.koid, memory: memory.pointee.koid,
          domain: domain.pointee.koid, device: 55, offset: 0, bytes: allocationBytes,
          ioAddress: 0x40_0000, access: .both),
        let access = GpuTranslationAccess(read: true, write: true, execute: false),
        let proof = queueContextProof(client: client, tree: tree, device: 55, epoch: 9)
      else { return XCTFail() }
      var recordStorage = [GpuSparseRegionRecord](repeating: GpuSparseRegionRecord(), count: 32)
      recordStorage.withUnsafeMutableBufferPointer { records in
        guard var sparse = GpuSparseResidency(
          process: client.member, context: proof.context, device: 55, slotEpoch: 9,
          geometry: geometry, storage: records)
        else {
          XCTFail("valid sparse residency rejected")
          return
        }
        var liveRegions = [UInt32]()
        liveRegions.reserveCapacity(16)
        for index in stride(from: 0, to: 32, by: 2) {
          guard sparse.bindSystem(
            region: UInt32(index),
            context: proof, operations: GpuOperationClass.render, client: client, tree: tree,
            allocation: allocation, memory: memory,
            memoryBytes: allocationBytes, buffer: buffer, domain: domain,
            facts: facts, allocationOffset: UInt64(index) * 512, access: access,
            installAtomically: { _ in true }) != nil
          else {
            XCTFail("initial sparse binding rejected")
            return
          }
          liveRegions.append(UInt32(index))
        }

        let iterations = 4000
        let batch = 500
        var batchTimes: [UInt64] = []
        var failures = 0
        var start = Self.nanoseconds()
        for iteration in 0..<iterations {
          let region = liveRegions[(iteration &* 131) % liveRegions.count]
          if !sparse.unbind(region: region, invalidateAtomically: { _ in true }) { failures &+= 1 }
          if sparse.bindSystem(
            region: region,
            context: proof, operations: GpuOperationClass.render, client: client, tree: tree,
            allocation: allocation, memory: memory,
            memoryBytes: allocationBytes, buffer: buffer, domain: domain,
            facts: facts, allocationOffset: UInt64(region) * 512, access: access,
            installAtomically: { _ in true }) == nil
          { failures &+= 1 }
          if (iteration + 1) % batch == 0 {
            let end = Self.nanoseconds()
            batchTimes.append(end - start)
            start = end
          }
        }
        XCTAssertEqual(failures, 0)
        XCTAssertEqual(sparse.count, 16)
        Self.checkScale(
          batchTimes, batch: batch, iterations: iterations, "sparse bind+unbind")
      }
    }
  }

  func testCompletionOrderLifecycleCostDoesNotGrowAtScale() {
    var recordStorage = [GpuCompletionRecord](repeating: GpuCompletionRecord(), count: 64)
    recordStorage.withUnsafeMutableBufferPointer { records in
      guard var order = GpuCompletionOrder(storage: records)
      else {
        XCTFail("valid completion-order storage rejected")
        return
      }
      let liveCount = 32
      var liveSequences = [UInt64]()
      liveSequences.reserveCapacity(liveCount)
      var nextTimeline: UInt64 = 1
      for _ in 0..<liveCount {
        let admission = order.submit(signalValue: nextTimeline)
        XCTAssertEqual(admission.status, .admitted)
        liveSequences.append(admission.sequence)
        nextTimeline += 1
      }

      let iterations = 4000
      let batch = 500
      var batchTimes: [UInt64] = []
      var failures = 0
      var publishedEvidence: UInt64 = 0
      var start = Self.nanoseconds()
      for iteration in 0..<iterations {
        let slot = iteration % liveCount
        let update = order.complete(sequence: liveSequences[slot], terminal: .finished) { event in
          publishedEvidence &+= event.sequence
        }
        if update.status != .published || update.publishedCount != 1 { failures &+= 1 }
        let admission = order.submit(signalValue: nextTimeline)
        if admission.status != .admitted { failures &+= 1 }
        liveSequences[slot] = admission.sequence
        nextTimeline += 1
        if (iteration + 1) % batch == 0 {
          let end = Self.nanoseconds()
          batchTimes.append(end - start)
          start = end
        }
      }
      XCTAssertEqual(failures, 0)
      XCTAssertGreaterThan(publishedEvidence, 0)
      XCTAssertEqual(order.outstandingCount, liveCount)
      Self.checkScale(
        batchTimes, batch: batch, iterations: iterations,
        "completion-order publish+submit")
    }
  }

  func testPresentationAdmissionCompletionCostDoesNotGrowWithHistory() {
    guard let render = TarwinEntitlement.kmetal(0) else {
      XCTFail("render entitlement missing")
      return
    }
    accounting(entitlements: render, executableEntitlements: render) { client, _, tree, _, _, _ in
      let contextStorage = UnsafeMutableBufferPointer<GpuContextSlot>.allocate(capacity: 1)
      contextStorage.initialize(repeating: GpuContextSlot())
      defer {
        contextStorage.deinitialize()
        contextStorage.deallocate()
      }
      guard var registry = GpuContextRegistry(slots: contextStorage),
        let adapter = GpuAdapterFacts(
          adapter: 44, device: 55, slotEpoch: 8,
          supportedOperations: GpuOperationClass.render, capabilities: 0, replacing: false),
        let proof = registry.create(
          client: client, tree: tree, adapter: adapter, operations: GpuOperationClass.render)
      else {
        XCTFail("presentation benchmark context rejected")
        return
      }
      var memberStorage = [UInt64](repeating: 0, count: 1)
      memberStorage.withUnsafeMutableBufferPointer { members in
        guard var queue = PresentationQueue(
          queue: 9, presenter: client.member.id, driver: 2, slotEpoch: 8,
          context: proof.context, device: proof.device,
          operations: GpuOperationClass.render,
          registry: registry, client: client, tree: tree,
          referenceCapacity: 100, members: members)
        else {
          XCTFail("presentation benchmark queue rejected")
          return
        }
        XCTAssertTrue(queue.addWorker(10, owner: 2, epoch: 8))
        let iterations = 4000
        let batch = 500
        var batchTimes: [UInt64] = []
        var failures = 0
        var start = Self.nanoseconds()
        for iteration in 0..<iterations {
          let now = UInt64(iteration) * 4 + 1
          guard let frame = queue.present(
            by: client.member.id, epoch: 8, now: now, deadline: now + 3,
            registry: registry, client: client, tree: tree)
          else {
            failures &+= 1
            continue
          }
          if !queue.charge(frame, worker: 10, from: now, to: now + 1, capacity: 100)
            || !queue.complete(frame, by: 2, now: now + 2)
          { failures &+= 1 }
          if (iteration + 1) % batch == 0 {
            let end = Self.nanoseconds()
            batchTimes.append(end - start)
            start = end
          }
        }
        XCTAssertEqual(failures, 0)
        Self.checkScale(
          batchTimes, batch: batch, iterations: iterations,
          "presentation admit+charge+complete")
      }
    }
  }

}
