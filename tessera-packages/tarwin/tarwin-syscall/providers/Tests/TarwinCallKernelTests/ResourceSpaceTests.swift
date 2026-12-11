import XCTest
@testable import TarwinCallKernel
import TarwinObject
import TarwinObjectCalls
import TarwinSyscall

final class ResourceSpaceTests: XCTestCase {
  private final class Fixture {
    let koids = UnsafeMutablePointer<KoidSource>.allocate(capacity: 1)
    let slots = UnsafeMutableBufferPointer<ResourceSlot>.allocate(capacity: TarwinResourceKind.kindCount)
    let headers = UnsafeMutableBufferPointer<ObjectHeader>.allocate(capacity: TarwinResourceKind.kindCount)
    let directory = UnsafeMutablePointer<ResourceDirectory>.allocate(capacity: 1)
    let space = UnsafeMutablePointer<KernelResourceSpace>.allocate(capacity: 1)
    let cells = UnsafeMutableBufferPointer<HandleCell>.allocate(capacity: 4)

    init(tasks: UnsafeMutablePointer<KernelTaskSpace>? = nil) {
      koids.initialize(to: KoidSource())
      slots.initialize(repeating: ResourceSlot())
      directory.initialize(to: ResourceDirectory(slots: slots)!)
      space.initialize(to: KernelResourceSpace(koids: koids, headers: headers, directory: directory)!)
      if let tasks { space.pointee.bind(tasks: tasks) }
    }

    deinit {
      space.deinitialize(count: 1)
      space.deallocate()
      directory.deinitialize(count: 1)
      directory.deallocate()
      // Object headers are fixed kernel storage. Tests either destroy the
      // ones they publish or leave the never-reused boot singleton storage in
      // place until this point; ObjectHeader has no owning destructor.
      headers.deallocate()
      slots.deinitialize()
      slots.deallocate()
      cells.deallocate()
      koids.deinitialize(count: 1)
      koids.deallocate()
    }
  }

  func testBootResourcesAreSingletonObjectsAndTheirDestructionUnregistersThem() {
    let fixture = Fixture()
    var made: [UnsafePointer<ObjectHeader>] = []
    for raw in 0..<UInt32(TarwinResourceKind.kindCount) {
      let kind = TarwinResourceKind(rawValue: raw)!
      guard case .created(let header) = fixture.space.pointee.create(kind: kind, ownerJob: 77) else {
        return XCTFail("resource creation failed")
      }
      XCTAssertEqual(header.pointee.kind, TarwinKind.resource)
      XCTAssertEqual(header.pointee.ownerJob, 77)
      XCTAssertEqual(header.pointee.maximumRights, TarwinRights.transfer | TarwinRights.inspect)
      XCTAssertTrue(fixture.directory.pointee.authorizes(header.pointee, kind: kind))
      XCTAssertTrue(fixture.directory.pointee.registers(koid: header.pointee.koid, kind: kind))
      made.append(header)
    }
    XCTAssertEqual(Set(made.map { $0.pointee.koid }).count, TarwinResourceKind.kindCount)

    if case .duplicate = fixture.space.pointee.create(kind: .launch, ownerJob: 77) {} else {
      XCTFail("a second launch resource was allowed")
    }

    // Publication in a handle table is a separate reference. Dropping the
    // creator reference must not destroy the object while that capability exists.
    var table = HandleTable(storage: fixture.cells, salt: 9)!
    let launch = made[0]
    guard case .installed(let name) = table.install(
      launch, rights: TarwinRights.transfer | TarwinRights.inspect)
    else { return XCTFail("resource handle was not installed") }
    XCTAssertEqual(launch.pointee.release(), .stillLive)

    let launchKoid = launch.pointee.koid
    var retired = false
    XCTAssertTrue(table.close(name) { header in
      retired = fixture.space.pointee.retire(header)
    })
    XCTAssertTrue(retired)
    XCTAssertFalse(fixture.directory.pointee.registers(koid: launchKoid, kind: .launch))

    // The other creator references are dropped too; every boot resource can
    // then finish its ordinary object lifetime inside the fixed storage.
    for (raw, header) in made.enumerated() where raw != 0 {
      XCTAssertEqual(header.pointee.release(), .destroy)
      XCTAssertTrue(fixture.space.pointee.retire(header))
    }
  }

  func testLastCloseDestroysThroughTheBoundObjectSpaceWithoutMachineStorage() {
    let fixture = Fixture()
    let host = Host(events: 1)
    host.space.pointee.bind(resources: UnsafePointer(fixture.space))
    guard case .created(let power) = fixture.space.pointee.create(kind: .power, ownerJob: 1) else {
      return XCTFail("resource creation failed")
    }
    let process = host.process(handles: 4)
    let name = host.install(
      power, rights: TarwinRights.transfer | TarwinRights.inspect, in: process)
    XCTAssertNotEqual(name, 0)
    let koid = power.pointee.koid
    XCTAssertEqual(power.pointee.release(), .stillLive)

    var kernel = calls(host, process)
    XCTAssertEqual(kernel.call(TarwinCall.handleClose, [name]).status, 0)
    XCTAssertFalse(host.counts().destroyed.contains(koid))
    XCTAssertFalse(fixture.directory.pointee.registers(koid: koid, kind: .power))
  }

  func testBootSetCreationInstallsTransferableHandlesAndSealsTheDirectory() {
    let fixture = Fixture()
    let storage = UnsafeMutableBufferPointer<HandleCell>.allocate(capacity: 12)
    let output = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: TarwinResourceKind.kindCount)
    output.initialize(repeating: 0)
    defer {
      output.deinitialize()
      output.deallocate()
      storage.deinitialize()
      storage.deallocate()
    }
    var table = HandleTable(storage: storage, salt: 0x5a)!

    XCTAssertEqual(
      fixture.space.pointee.createAndInstallBootSet(
        ownerJob: 31, into: &table, handles: output),
      .installed)
    XCTAssertTrue(fixture.directory.pointee.isSealed)
    XCTAssertEqual(table.count, TarwinResourceKind.kindCount)
    XCTAssertEqual(Set(UnsafeBufferPointer(output).map { $0 }).count, TarwinResourceKind.kindCount)

    var koids: [UInt64] = []
    for raw in 0..<UInt32(TarwinResourceKind.kindCount) {
      let kind = TarwinResourceKind(rawValue: raw)!
      let name = output[Int(raw)]
      XCTAssertNotEqual(name, 0)
      guard case .found(let pin) = table.reader.pinWithinEpoch(
        name, kind: TarwinKind.resource,
        need: TarwinRights.transfer | TarwinRights.inspect)
      else { return XCTFail("boot resource handle did not pin") }
      XCTAssertTrue(fixture.directory.pointee.authorizes(pin.header.pointee, kind: kind))
      XCTAssertEqual(pin.header.pointee.ownerJob, 31)
      koids.append(pin.header.pointee.koid)
      pin.drop { _ in XCTFail("the table still holds the boot resource") }
    }
    XCTAssertEqual(Set(koids).count, TarwinResourceKind.kindCount)

    var retired = 0
    for raw in 0..<TarwinResourceKind.kindCount {
      XCTAssertTrue(table.close(output[raw]) { header in
        if fixture.space.pointee.retire(header) { retired += 1 }
      })
    }
    XCTAssertEqual(retired, TarwinResourceKind.kindCount)
    XCTAssertEqual(table.count, 0)
  }

  func testBootSetCapacityIsPreflightedBeforeAnySingletonIsSpent() {
    let fixture = Fixture()
    let storage = UnsafeMutableBufferPointer<HandleCell>.allocate(capacity: 9)
    let output = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: TarwinResourceKind.kindCount)
    output.initialize(repeating: 0)
    defer {
      output.deinitialize()
      output.deallocate()
      storage.deinitialize()
      storage.deallocate()
    }
    var table = HandleTable(storage: storage, salt: 0x33)!

    XCTAssertEqual(
      fixture.space.pointee.createAndInstallBootSet(
        ownerJob: 1, into: &table, handles: output),
      .limit)
    XCTAssertFalse(fixture.directory.pointee.isSealed)
    XCTAssertEqual(table.count, 0)
    XCTAssertTrue(UnsafeBufferPointer(output).allSatisfy { $0 == 0 })

    // Because capacity was rejected before creation, no resource-kind slot was
    // spent. Normal creation remains possible for the boot code that reports
    // and remakes its process-table sizing mistake before continuing.
    guard case .created(let launch) = fixture.space.pointee.create(kind: .launch, ownerJob: 1)
    else { return XCTFail("preflight failure spent the launch resource") }
    XCTAssertTrue(fixture.directory.pointee.authorizes(launch.pointee, kind: .launch))
    XCTAssertEqual(launch.pointee.release(), .destroy)
    XCTAssertTrue(fixture.space.pointee.retire(launch))
    XCTAssertFalse(fixture.space.pointee.retire(launch))
  }

  func testBootSetDuplicateCreationDestroysThePartialSetWithoutSpendingHandles() {
    let fixture = Fixture()
    guard case .created(let clock) = fixture.space.pointee.create(kind: .clock, ownerJob: 1)
    else { return XCTFail("precreated clock resource missing") }

    let storage = UnsafeMutableBufferPointer<HandleCell>.allocate(capacity: 12)
    let output = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: TarwinResourceKind.kindCount)
    output.initialize(repeating: 0)
    defer {
      output.deinitialize()
      output.deallocate()
      storage.deinitialize()
      storage.deallocate()
    }
    var table = HandleTable(storage: storage, salt: 0x44)!

    XCTAssertEqual(
      fixture.space.pointee.createAndInstallBootSet(
        ownerJob: 1, into: &table, handles: output),
      .duplicate)
    XCTAssertEqual(table.count, 0)
    XCTAssertTrue(UnsafeBufferPointer(output).allSatisfy { $0 == 0 })
    XCTAssertTrue(fixture.directory.pointee.authorizes(clock.pointee, kind: .clock))
    for kind in [TarwinResourceKind.launch, .deviceRoot, .namespace, .power] {
      XCTAssertFalse(fixture.directory.pointee.registers(koid: clock.pointee.koid, kind: kind))
    }

    XCTAssertEqual(clock.pointee.release(), .destroy)
    XCTAssertTrue(fixture.space.pointee.retire(clock))
  }

  func testSealingStopsFurtherCreationAndForeignHeadersAreNotRetired() {
    let fixture = Fixture()
    guard case .created = fixture.space.pointee.create(kind: .debug, ownerJob: 1) else {
      return XCTFail("resource creation failed")
    }
    fixture.space.pointee.seal()
    if case .sealed = fixture.space.pointee.create(kind: .clock, ownerJob: 1) {} else {
      XCTFail("creation after sealing was allowed")
    }

    let foreignStorage = UnsafeMutableBufferPointer<ObjectHeader>.allocate(capacity: 1)
    defer { foreignStorage.deallocate() }
    guard let foreign = ObjectHeader(
      source: fixture.koids.pointee, ownerJob: 1, kind: TarwinKind.event,
      maximumRights: TarwinRights.transfer)
    else { return XCTFail("foreign object creation failed") }
    foreignStorage.baseAddress!.initialize(to: foreign)
    let foreignPointer = UnsafePointer(foreignStorage.baseAddress!)
    XCTAssertFalse(fixture.space.pointee.retire(foreignPointer))
    XCTAssertEqual(foreignPointer.pointee.release(), .destroy)
    foreignStorage.baseAddress!.deinitialize(count: 1)
  }

  private let out = Host.userBase + 1024

  private func word(_ host: Host, _ offset: Int) -> UInt64 {
    UnsafeRawPointer(host.words).loadUnaligned(
      fromByteOffset: Int(out - Host.userBase) + offset, as: UInt64.self)
  }

  private func rootResidentBytes(
    _ host: Host, _ process: UnsafeMutablePointer<ProcessCallState>, root: UInt64
  ) -> UInt64 {
    var kernel = ObjectPropertyCalls(context: host.context(process, thread: 0))
    XCTAssertEqual(
      kernel.call(TarwinCall.objectInfo, [root, UInt64(TarwinKind.job), 1, out, 256]).status, 0)
    return word(host, 32)
  }

  /// A boot Resource's fixed registration memory is job-owned object memory:
  /// its header and occupied singleton-directory slot appear in the owner's
  /// resident bytes while the object lives and disappear at the exact final-
  /// reference retirement edge (Tarwin §§9.1, 9.4, 13.13).
  func testResourceObjectMemoryIsChargedAndReclaimedExactly() {
    let host = Host(events: 1)
    let process = host.process(handles: 16)
    let root = host.install(host.tasks.pointee.rootJob, in: process)
    let fixture = Fixture(tasks: host.tasks)
    let resourceBytes = UInt64(MemoryLayout<ObjectHeader>.stride + MemoryLayout<ResourceSlot>.stride)
    let baseline = rootResidentBytes(host, process, root: root)

    guard
      case .created(let power) = fixture.space.pointee.create(
        kind: .power, ownerJob: host.tasks.pointee.rootJob.pointee.koid)
    else { return XCTFail("resource creation failed") }
    XCTAssertEqual(power.pointee.chargedKernelMemory, resourceBytes)
    XCTAssertEqual(rootResidentBytes(host, process, root: root), baseline + resourceBytes)

    XCTAssertEqual(power.pointee.release(), .destroy)
    XCTAssertTrue(fixture.space.pointee.retire(power))
    XCTAssertEqual(rootResidentBytes(host, process, root: root), baseline)
  }

  /// Resource registration consumes the same recursive job memory ceiling as
  /// process footprint. One missing byte refuses construction before the
  /// fixed singleton slot is initialized, while the exact byte admits the
  /// object with its complete header and registry-slot charge.
  func testResourceObjectMemoryConsumesTheJobMemoryCeilingExactly() {
    let registrationBytes = UInt64(
      MemoryLayout<ObjectHeader>.stride + MemoryLayout<ProcessSlot>.stride
        + MemoryLayout<ProcessCallState>.stride + MemoryLayout<Int>.stride)
    let processFootprint = registrationBytes + UInt64(
      4 * MemoryLayout<ThreadSlot>.stride + 16 * MemoryLayout<HandleCell>.stride)
    let memberBytes = UInt64(MemoryLayout<JobMember>.stride)
    let resourceBytes = UInt64(MemoryLayout<ObjectHeader>.stride + MemoryLayout<ResourceSlot>.stride)
    let residentWithoutResource = processFootprint + memberBytes

    var narrow = Host.wide
    narrow.footprint = residentWithoutResource + resourceBytes - 1
    let refusedHost = Host(events: 1, rootLimits: narrow)
    _ = refusedHost.process(handles: 16)
    let refusedFixture = Fixture(tasks: refusedHost.tasks)
    if case .exhausted = refusedFixture.space.pointee.create(
      kind: .clock, ownerJob: refusedHost.tasks.pointee.rootJob.pointee.koid)
    {} else { XCTFail("a resource one byte over the job ceiling was admitted") }

    var exact = Host.wide
    exact.footprint = residentWithoutResource + resourceBytes
    let exactHost = Host(events: 1, rootLimits: exact)
    _ = exactHost.process(handles: 16)
    let exactFixture = Fixture(tasks: exactHost.tasks)
    guard
      case .created(let clock) = exactFixture.space.pointee.create(
        kind: .clock, ownerJob: exactHost.tasks.pointee.rootJob.pointee.koid)
    else { return XCTFail("an exactly accounted resource was refused") }
    XCTAssertEqual(clock.pointee.chargedKernelMemory, resourceBytes)
  }

  /// A duplicate inside boot-set publication rolls back the exact partial
  /// memory charges of the singletons that edge made, while a pre-existing
  /// Resource keeps its own charge untouched.
  func testBootSetRollbackReclaimsPartialResourceMemoryExactly() {
    let host = Host(events: 1)
    let process = host.process(handles: 16)
    let root = host.install(host.tasks.pointee.rootJob, in: process)
    let fixture = Fixture(tasks: host.tasks)
    let resourceBytes = UInt64(MemoryLayout<ObjectHeader>.stride + MemoryLayout<ResourceSlot>.stride)
    let baseline = rootResidentBytes(host, process, root: root)
    let owner = host.tasks.pointee.rootJob.pointee.koid
    guard case .created(let clock) = fixture.space.pointee.create(kind: .clock, ownerJob: owner)
    else { return XCTFail("precreated clock resource missing") }
    XCTAssertEqual(rootResidentBytes(host, process, root: root), baseline + resourceBytes)

    let storage = UnsafeMutableBufferPointer<HandleCell>.allocate(capacity: 12)
    let output = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: TarwinResourceKind.kindCount)
    output.initialize(repeating: 0)
    defer {
      output.deinitialize()
      output.deallocate()
      storage.deinitialize()
      storage.deallocate()
    }
    var table = HandleTable(storage: storage, salt: 0x44)!
    XCTAssertEqual(
      fixture.space.pointee.createAndInstallBootSet(ownerJob: owner, into: &table, handles: output),
      .duplicate)
    XCTAssertEqual(rootResidentBytes(host, process, root: root), baseline + resourceBytes)

    XCTAssertEqual(clock.pointee.release(), .destroy)
    XCTAssertTrue(fixture.space.pointee.retire(clock))
    XCTAssertEqual(rootResidentBytes(host, process, root: root), baseline)
  }

  /// The complete fixed boot population is charged while installed and each
  /// final close reverses exactly one object header plus registry slot.
  func testBootSetMemoryIsChargedForTheWholePopulationAndReclaimedExactly() {
    let host = Host(events: 1)
    let process = host.process(handles: 4)
    let root = host.install(host.tasks.pointee.rootJob, in: process)
    let fixture = Fixture(tasks: host.tasks)
    let resourceBytes = UInt64(MemoryLayout<ObjectHeader>.stride + MemoryLayout<ResourceSlot>.stride)
    let populationBytes = UInt64(TarwinResourceKind.kindCount) * resourceBytes
    let baseline = rootResidentBytes(host, process, root: root)
    let owner = host.tasks.pointee.rootJob.pointee.koid

    let storage = UnsafeMutableBufferPointer<HandleCell>.allocate(capacity: 12)
    let output = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: TarwinResourceKind.kindCount)
    output.initialize(repeating: 0)
    defer {
      output.deinitialize()
      output.deallocate()
      storage.deinitialize()
      storage.deallocate()
    }
    var table = HandleTable(storage: storage, salt: 0x5a)!
    XCTAssertEqual(
      fixture.space.pointee.createAndInstallBootSet(ownerJob: owner, into: &table, handles: output),
      .installed)
    XCTAssertEqual(rootResidentBytes(host, process, root: root), baseline + populationBytes)

    for index in 0..<TarwinResourceKind.kindCount {
      XCTAssertTrue(table.close(output[index]) { header in
        _ = fixture.space.pointee.retire(header)
      })
    }
    XCTAssertEqual(rootResidentBytes(host, process, root: root), baseline)
  }

  /// The production last-close path, not a direct test call into the
  /// Resource space, performs the same exact memory-reclamation edge.
  func testResourceObjectMemoryIsReclaimedThroughTheObjectSpaceRetirementPath() {
    let host = Host(events: 1)
    let process = host.process(handles: 4)
    let root = host.install(host.tasks.pointee.rootJob, in: process)
    let fixture = Fixture(tasks: host.tasks)
    host.space.pointee.bind(resources: UnsafePointer(fixture.space))
    let resourceBytes = UInt64(MemoryLayout<ObjectHeader>.stride + MemoryLayout<ResourceSlot>.stride)
    let baseline = rootResidentBytes(host, process, root: root)

    guard
      case .created(let power) = fixture.space.pointee.create(
        kind: .power, ownerJob: host.tasks.pointee.rootJob.pointee.koid)
    else { return XCTFail("resource creation failed") }
    let name = host.install(
      power, rights: TarwinRights.transfer | TarwinRights.inspect, in: process)
    XCTAssertNotEqual(name, 0)
    XCTAssertEqual(power.pointee.release(), .stillLive)
    XCTAssertEqual(rootResidentBytes(host, process, root: root), baseline + resourceBytes)

    var kernel = calls(host, process)
    XCTAssertEqual(kernel.call(TarwinCall.handleClose, [name]).status, 0)
    XCTAssertFalse(fixture.directory.pointee.registers(koid: power.pointee.koid, kind: .power))
    XCTAssertEqual(rootResidentBytes(host, process, root: root), baseline)
  }
}
