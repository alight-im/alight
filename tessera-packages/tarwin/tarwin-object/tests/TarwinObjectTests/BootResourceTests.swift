import Dispatch
import XCTest

@testable import TarwinObject

private func bootObjectStorage(
  _ count: Int = TarwinResourceKind.kindCount
) -> UnsafeMutableBufferPointer<ObjectHeader> {
  UnsafeMutableBufferPointer<ObjectHeader>.allocate(capacity: count)
}

private func resourceDirectoryStorage(
  _ count: Int = TarwinResourceKind.kindCount
) -> UnsafeMutableBufferPointer<ResourceSlot> {
  let storage = UnsafeMutableBufferPointer<ResourceSlot>.allocate(capacity: count)
  storage.initialize(repeating: ResourceSlot())
  return storage
}

private func destroyDirectoryStorage(_ storage: UnsafeMutableBufferPointer<ResourceSlot>) {
  storage.deinitialize()
  storage.deallocate()
}

private func bootJobLimits(footprint: UInt64 = .max) -> JobLimits {
  JobLimits(
    processes: 4, threadsPerProcess: 4, handlesPerProcess: 32,
    footprint: footprint, cpuShare: 80, maxQos: 4, jetsamBand: 4, ioRank: 3,
    entitlements: 0, denials: 0, killOnClose: false)
}

private final class BootJobTreeFixture {
  let ids = KoidSource()
  let jobs = UnsafeMutableBufferPointer<JobNode>.allocate(capacity: 2)
  let members = UnsafeMutableBufferPointer<JobMember>.allocate(capacity: 1)
  let tree = UnsafeMutablePointer<JobTree>.allocate(capacity: 1)

  init(limits: JobLimits) {
    jobs.initialize(repeating: JobNode())
    members.initialize(repeating: JobMember())
    let root = ObjectHeader(source: ids, ownerJob: 0, kind: TarwinKind.job, maximumRights: 0)!
    tree.initialize(to: JobTree(jobs: jobs, members: members, root: root, limits: limits)!)
  }

  var rootKoid: UInt64 { tree.pointee.root.id }

  deinit {
    tree.deinitialize(count: 1)
    tree.deallocate()
    jobs.deinitialize()
    jobs.deallocate()
    members.deinitialize()
    members.deallocate()
  }
}

final class BootResourceTests: XCTestCase {
  func testBootCreationPublishesEverySingletonAndSealsAtomically() {
    let ids = KoidSource()
    let objects = bootObjectStorage()
    let directoryStorage = resourceDirectoryStorage()
    defer { destroyDirectoryStorage(directoryStorage) }
    guard var directory = ResourceDirectory(slots: directoryStorage) else { return XCTFail() }

    XCTAssertEqual(
      BootResources.create(into: objects, source: ids, ownerJob: 77, directory: &directory),
      .created)
    XCTAssertTrue(directory.isSealed)

    var koids = Set<UInt64>()
    for index in 0..<TarwinResourceKind.kindCount {
      let kind = TarwinResourceKind(rawValue: UInt32(index))!
      let object = objects.baseAddress!.advanced(by: index)
      XCTAssertEqual(object.pointee.kind, TarwinKind.resource)
      XCTAssertEqual(object.pointee.ownerJob, 77)
      XCTAssertEqual(object.pointee.maximumRights, ResourceDirectory.maximumRights)
      XCTAssertTrue(directory.authorizes(object.pointee, kind: kind))
      XCTAssertTrue(koids.insert(object.pointee.koid).inserted)
      for other in 0..<TarwinResourceKind.kindCount where other != index {
        XCTAssertFalse(
          directory.authorizes(
            object.pointee, kind: TarwinResourceKind(rawValue: UInt32(other))!))
      }
    }
    XCTAssertEqual(koids.count, TarwinResourceKind.kindCount)

    for index in 0..<TarwinResourceKind.kindCount {
      let object = objects.baseAddress!.advanced(by: index)
      XCTAssertEqual(object.pointee.release(), .destroy)
      object.deinitialize(count: 1)
    }
    objects.deallocate()
  }

  func testBootCreationRollbackRemovesOnlyResourcesItMade() {
    let ids = KoidSource()
    let blockingObject = UnsafeMutablePointer<ObjectHeader>.allocate(capacity: 1)
    blockingObject.initialize(
      to: ObjectHeader(
        source: ids, ownerJob: 1, kind: TarwinKind.resource,
        maximumRights: ResourceDirectory.maximumRights)!)
    defer {
      XCTAssertEqual(blockingObject.pointee.release(), .destroy)
      blockingObject.deinitialize(count: 1)
      blockingObject.deallocate()
    }

    let objects = bootObjectStorage()
    defer { objects.deallocate() }
    let directoryStorage = resourceDirectoryStorage()
    defer { destroyDirectoryStorage(directoryStorage) }
    guard var directory = ResourceDirectory(slots: directoryStorage) else { return XCTFail() }
    XCTAssertEqual(directory.register(blockingObject.pointee, kind: .debug), .created)

    XCTAssertEqual(
      BootResources.create(into: objects, source: ids, ownerJob: 1, directory: &directory),
      .registrationRejected(.debug, .duplicate))
    XCTAssertFalse(directory.isSealed)
    XCTAssertTrue(directory.authorizes(blockingObject.pointee, kind: .debug))

    // Removing the pre-existing registration must expose a clean directory:
    // any partial registration left by the failed edge would make this second
    // creation fail as a duplicate before completion.
    XCTAssertTrue(directory.remove(blockingObject.pointee, kind: .debug))
    XCTAssertEqual(
      BootResources.create(into: objects, source: ids, ownerJob: 1, directory: &directory),
      .created)
    for index in 0..<TarwinResourceKind.kindCount {
      let object = objects.baseAddress!.advanced(by: index)
      XCTAssertEqual(object.pointee.release(), .destroy)
      object.deinitialize(count: 1)
    }
  }

  func testBootIdentityExhaustionRollsBackThePartialPopulation() {
    let ids = KoidSource(after: UInt64.max - 2)
    let objects = bootObjectStorage()
    defer { objects.deallocate() }
    let directoryStorage = resourceDirectoryStorage()
    defer { destroyDirectoryStorage(directoryStorage) }
    guard var directory = ResourceDirectory(slots: directoryStorage) else { return XCTFail() }

    XCTAssertEqual(
      BootResources.create(into: objects, source: ids, ownerJob: 1, directory: &directory),
      .identityExhausted(.namespace))
    XCTAssertFalse(directory.isSealed)
    XCTAssertFalse(directory.registers(koid: UInt64.max - 1, kind: .launch))
    XCTAssertFalse(directory.registers(koid: UInt64.max, kind: .deviceRoot))

    // A fresh identity source can use the same storage only when rollback
    // destroyed and unregistered the partial population completely.
    let freshIds = KoidSource()
    XCTAssertEqual(
      BootResources.create(into: objects, source: freshIds, ownerJob: 1, directory: &directory),
      .created)
    for index in 0..<TarwinResourceKind.kindCount {
      let object = objects.baseAddress!.advanced(by: index)
      XCTAssertEqual(object.pointee.release(), .destroy)
      object.deinitialize(count: 1)
    }
  }

  /// Accounted boot creation charges every Resource header together with the
  /// singleton registry slot it occupies, and terminal reclamation reverses
  /// exactly that per-object charge once (Tarwin §§9.1, 9.4, 13.13).
  func testAccountedBootCreationChargesAndReclaimsEveryResourceExactly() {
    let fixture = BootJobTreeFixture(limits: bootJobLimits())
    let objects = bootObjectStorage()
    let directoryStorage = resourceDirectoryStorage()
    defer { destroyDirectoryStorage(directoryStorage) }
    guard var directory = ResourceDirectory(slots: directoryStorage) else { return XCTFail() }
    let resourceBytes = ObjectLifetime.accountedObjectBytes(
      additionalBytes: UInt64(MemoryLayout<ResourceSlot>.stride))!
    let baseline = fixture.tree.pointee.usage(fixture.tree.pointee.root)!.kernelMemory

    XCTAssertEqual(
      BootResources.create(
        into: objects, source: fixture.ids, ownerJob: fixture.rootKoid,
        directory: &directory, memoryTree: fixture.tree.pointee),
      .created)
    XCTAssertEqual(
      fixture.tree.pointee.usage(fixture.tree.pointee.root)?.kernelMemory,
      baseline + UInt64(TarwinResourceKind.kindCount) * resourceBytes)

    for index in 0..<TarwinResourceKind.kindCount {
      let object = objects.baseAddress!.advanced(by: index)
      XCTAssertEqual(object.pointee.chargedKernelMemory, resourceBytes)
      XCTAssertEqual(object.pointee.release(), .destroy)
      XCTAssertEqual(
        ObjectLifetime.reclaimMemory(of: object.pointee, in: fixture.tree.pointee),
        .released(resourceBytes))
      object.deinitialize(count: 1)
    }
    XCTAssertEqual(
      fixture.tree.pointee.usage(fixture.tree.pointee.root)?.kernelMemory, baseline)
    objects.deallocate()
  }

  /// A memory refusal in the middle of fixed-population creation rolls back
  /// every charge and registration already made by the same atomic edge.
  func testAccountedBootCreationMemoryRefusalRollsBackThePartialPopulation() {
    let resourceBytes = ObjectLifetime.accountedObjectBytes(
      additionalBytes: UInt64(MemoryLayout<ResourceSlot>.stride))!
    let fixture = BootJobTreeFixture(limits: bootJobLimits(footprint: 2 * resourceBytes))
    let objects = bootObjectStorage()
    defer { objects.deallocate() }
    let directoryStorage = resourceDirectoryStorage()
    defer { destroyDirectoryStorage(directoryStorage) }
    guard var directory = ResourceDirectory(slots: directoryStorage) else { return XCTFail() }

    XCTAssertEqual(
      BootResources.create(
        into: objects, source: fixture.ids, ownerJob: fixture.rootKoid,
        directory: &directory, memoryTree: fixture.tree.pointee),
      .memoryRefused(.namespace))
    XCTAssertFalse(directory.isSealed)
    XCTAssertEqual(fixture.tree.pointee.usage(fixture.tree.pointee.root)?.kernelMemory, 0)

    // rollback deinitialized and unregistered the partial population: the
    // same caller storage can admit the complete unaccounted host/test form.
    XCTAssertEqual(
      BootResources.create(into: objects, source: fixture.ids, ownerJob: 1, directory: &directory),
      .created)
    for index in 0..<TarwinResourceKind.kindCount {
      let object = objects.baseAddress!.advanced(by: index)
      XCTAssertEqual(object.pointee.release(), .destroy)
      object.deinitialize(count: 1)
    }
  }

  func testBootCreationRefusesShortStorageBeforeTouchingTheDirectory() {
    let ids = KoidSource()
    let objects = bootObjectStorage(TarwinResourceKind.kindCount - 1)
    defer { objects.deallocate() }
    let directoryStorage = resourceDirectoryStorage()
    defer { destroyDirectoryStorage(directoryStorage) }
    guard var directory = ResourceDirectory(slots: directoryStorage) else { return XCTFail() }

    XCTAssertEqual(
      BootResources.create(into: objects, source: ids, ownerJob: 1, directory: &directory),
      .insufficientStorage)
    XCTAssertFalse(directory.isSealed)
    XCTAssertFalse(directory.registers(koid: 1, kind: .launch))
  }

  func testBootHandoffGivesInitEveryTransferableSingletonCapability() {
    let ids = KoidSource()
    let objects = bootObjectStorage()
    let directoryStorage = resourceDirectoryStorage()
    let cells = UnsafeMutableBufferPointer<HandleCell>.allocate(capacity: 16)
    defer {
      cells.deinitialize()
      cells.deallocate()
      destroyDirectoryStorage(directoryStorage)
    }
    guard var directory = ResourceDirectory(slots: directoryStorage),
      var table = HandleTable(storage: cells, salt: 0x42)
    else { return XCTFail() }
    XCTAssertEqual(
      BootResources.create(into: objects, source: ids, ownerJob: 77, directory: &directory),
      .created)

    var handles = BootResourceHandles()
    switch BootResources.installInInit(
      from: UnsafeBufferPointer(objects), directory: directory, into: &table, retire: { _ in
        XCTFail("boot object retired while its kernel reference exists")
      })
    {
    case .installed(let installed): handles = installed
    default:
      XCTFail("boot handoff refused a valid population")
      objects.deallocate()
      return
    }

    XCTAssertEqual(table.count, TarwinResourceKind.kindCount)
    var names = Set<UInt64>()
    for index in 0..<TarwinResourceKind.kindCount {
      let kind = TarwinResourceKind(rawValue: UInt32(index))!
      let object = objects.baseAddress!.advanced(by: index)
      let name = handles.name(for: kind)
      XCTAssertNotEqual(name, 0)
      XCTAssertTrue(names.insert(name).inserted)
      XCTAssertEqual(object.pointee.handleReferenceCount, 1)
      guard case .found(let pin) = table.reader.pinWithinEpoch(
        name, kind: TarwinKind.resource,
        need: TarwinRights.transfer | TarwinRights.inspect)
      else {
        XCTFail("init resource capability did not resolve")
        continue
      }
      XCTAssertEqual(pin.header, UnsafePointer(object))
      XCTAssertEqual(pin.rights, ResourceDirectory.maximumRights)
      pin.drop { _ in XCTFail("pinned resource retired") }
    }
    XCTAssertEqual(names.count, TarwinResourceKind.kindCount)

    for index in 0..<TarwinResourceKind.kindCount {
      let kind = TarwinResourceKind(rawValue: UInt32(index))!
      XCTAssertTrue(table.close(handles.name(for: kind)) { _ in XCTFail("resource retired early") })
      let object = objects.baseAddress!.advanced(by: index)
      XCTAssertEqual(object.pointee.handleReferenceCount, 0)
      XCTAssertEqual(object.pointee.release(), .destroy)
      object.deinitialize(count: 1)
    }
    objects.deallocate()
  }

  func testBootHandoffPreflightFailuresInstallNoPartialCapability() {
    let ids = KoidSource()
    let objects = bootObjectStorage()
    let directoryStorage = resourceDirectoryStorage()
    let cells = UnsafeMutableBufferPointer<HandleCell>.allocate(capacity: TarwinResourceKind.kindCount - 1)
    defer {
      cells.deinitialize()
      cells.deallocate()
      destroyDirectoryStorage(directoryStorage)
    }
    guard var directory = ResourceDirectory(slots: directoryStorage),
      var table = HandleTable(storage: cells, salt: 0x42)
    else { return XCTFail() }
    XCTAssertEqual(
      BootResources.create(into: objects, source: ids, ownerJob: 1, directory: &directory),
      .created)

    XCTAssertEqual(
      BootResources.installInInit(
        from: UnsafeBufferPointer(objects), directory: directory, into: &table,
        retire: { _ in XCTFail("retired") }),
      .tableLimit)
    XCTAssertEqual(table.count, 0)
    for index in 0..<TarwinResourceKind.kindCount {
      XCTAssertEqual(objects.baseAddress!.advanced(by: index).pointee.handleReferenceCount, 0)
    }

    let power = objects.baseAddress!.advanced(by: Int(TarwinResourceKind.power.rawValue))
    XCTAssertTrue(directory.remove(power.pointee, kind: .power))
    XCTAssertEqual(
      BootResources.installInInit(
        from: UnsafeBufferPointer(objects), directory: directory, into: &table,
        retire: { _ in XCTFail("retired") }),
      .invalidPopulation(.power))
    XCTAssertEqual(table.count, 0)

    for index in 0..<TarwinResourceKind.kindCount {
      let object = objects.baseAddress!.advanced(by: index)
      XCTAssertEqual(object.pointee.release(), .destroy)
      object.deinitialize(count: 1)
    }
    objects.deallocate()
  }

  func testBootHandoffRejectsShortStorageBeforeTouchingTheTable() {
    let cells = UnsafeMutableBufferPointer<HandleCell>.allocate(capacity: TarwinResourceKind.kindCount)
    let objects = bootObjectStorage(TarwinResourceKind.kindCount - 1)
    let directoryStorage = resourceDirectoryStorage()
    defer {
      cells.deinitialize()
      cells.deallocate()
      objects.deallocate()
      destroyDirectoryStorage(directoryStorage)
    }
    guard let directory = ResourceDirectory(slots: directoryStorage),
      var table = HandleTable(storage: cells, salt: 0x42)
    else { return XCTFail() }
    XCTAssertEqual(
      BootResources.installInInit(
        from: UnsafeBufferPointer(objects), directory: directory, into: &table,
        retire: { _ in XCTFail("retired") }),
      .insufficientStorage)
    XCTAssertEqual(table.count, 0)
  }

  /// Handoff is a fixed ten-installation boot edge. Repeating it in one table
  /// measures publication itself while the closes that restore the table are
  /// deliberately outside the measured interval.
  func testBootHandoffBenchmarkUsesTheFixedPopulationOnly() {
    let repetitions = 1_000
    let ids = KoidSource()
    let objects = bootObjectStorage()
    let directoryStorage = resourceDirectoryStorage()
    let cells = UnsafeMutableBufferPointer<HandleCell>.allocate(capacity: TarwinResourceKind.kindCount)
    defer {
      cells.deinitialize()
      cells.deallocate()
      destroyDirectoryStorage(directoryStorage)
    }
    guard var directory = ResourceDirectory(slots: directoryStorage),
      var table = HandleTable(storage: cells, salt: 0x42)
    else { return XCTFail() }
    XCTAssertEqual(
      BootResources.create(into: objects, source: ids, ownerJob: 1, directory: &directory),
      .created)

    var elapsed: UInt64 = 0
    var completed = 0
    for _ in 0..<repetitions {
      let started = DispatchTime.now()
      let outcome = BootResources.installInInit(
        from: UnsafeBufferPointer(objects), directory: directory, into: &table,
        retire: { _ in XCTFail("retired") })
      elapsed += DispatchTime.now().uptimeNanoseconds - started.uptimeNanoseconds
      guard case .installed(let handles) = outcome else {
        XCTFail("handoff failed")
        break
      }
      completed += 1
      for index in 0..<TarwinResourceKind.kindCount {
        let kind = TarwinResourceKind(rawValue: UInt32(index))!
        XCTAssertTrue(table.close(handles.name(for: kind)) { _ in XCTFail("retired") })
      }
    }
    print(
      "BootResources.installInInit: \(Double(elapsed) / Double(max(1, completed))) ns per complete handoff"
    )
    XCTAssertEqual(completed, repetitions)

    for index in 0..<TarwinResourceKind.kindCount {
      let object = objects.baseAddress!.advanced(by: index)
      XCTAssertEqual(object.pointee.handleReferenceCount, 0)
      XCTAssertEqual(object.pointee.release(), .destroy)
      object.deinitialize(count: 1)
    }
    objects.deallocate()
  }

  /// Boot creation is a fixed ten-object operation. Repeating complete fresh
  /// populations beside thousands of already created resource objects proves
  /// the edge does not scan or grow with unrelated object population; cleanup
  /// is outside the measured operation because boot resources are not
  /// destroyed in production.
  func testBootCreationBenchmarkUsesTheFixedPopulationOnly() {
    let repetitions = 10
    let batchesPerRound = 64
    let batchCount = repetitions * batchesPerRound
    let objectCount = batchCount * TarwinResourceKind.kindCount
    let ids = KoidSource()
    let objects = bootObjectStorage(objectCount)
    let directoryStorage = resourceDirectoryStorage(objectCount)
    var batch = 0
    var createdKinds = 0
    defer {
      if createdKinds == objectCount {
        for index in 0..<objectCount {
          let object = objects.baseAddress!.advanced(by: index)
          XCTAssertEqual(object.pointee.release(), .destroy)
          object.deinitialize(count: 1)
        }
      }
      objects.deallocate()
      destroyDirectoryStorage(directoryStorage)
    }

    let started = DispatchTime.now()
    for _ in 0..<repetitions {
      for _ in 0..<batchesPerRound {
        let start = batch * TarwinResourceKind.kindCount
        batch += 1
        let objectSlice = UnsafeMutableBufferPointer<ObjectHeader>(
          start: objects.baseAddress!.advanced(by: start),
          count: TarwinResourceKind.kindCount)
        let slotSlice = UnsafeMutableBufferPointer<ResourceSlot>(
          start: directoryStorage.baseAddress!.advanced(by: start),
          count: TarwinResourceKind.kindCount)
        guard var directory = ResourceDirectory(slots: slotSlice) else {
          XCTFail("directory construction failed")
          return
        }
        if BootResources.create(
          into: objectSlice, source: ids, ownerJob: 1, directory: &directory) == .created
        {
          createdKinds += TarwinResourceKind.kindCount
        }
      }
    }
    let elapsed = DispatchTime.now().uptimeNanoseconds - started.uptimeNanoseconds
    print("BootResources.create: \(Double(elapsed) / Double(objectCount)) ns per resource object")
    XCTAssertEqual(batch, batchCount)
    XCTAssertEqual(createdKinds, objectCount)
  }
}
