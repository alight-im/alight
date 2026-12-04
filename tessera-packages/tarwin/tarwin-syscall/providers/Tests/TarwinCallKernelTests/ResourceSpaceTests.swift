import XCTest
@testable import TarwinCallKernel
import TarwinObject
import TarwinSyscall

final class ResourceSpaceTests: XCTestCase {
  private final class Fixture {
    let koids = UnsafeMutablePointer<KoidSource>.allocate(capacity: 1)
    let slots = UnsafeMutableBufferPointer<ResourceSlot>.allocate(capacity: TarwinResourceKind.kindCount)
    let headers = UnsafeMutableBufferPointer<ObjectHeader>.allocate(capacity: TarwinResourceKind.kindCount)
    let directory = UnsafeMutablePointer<ResourceDirectory>.allocate(capacity: 1)
    let space = UnsafeMutablePointer<KernelResourceSpace>.allocate(capacity: 1)
    let cells = UnsafeMutableBufferPointer<HandleCell>.allocate(capacity: 4)

    init() {
      koids.initialize(to: KoidSource())
      slots.initialize(repeating: ResourceSlot())
      directory.initialize(to: ResourceDirectory(slots: slots)!)
      space.initialize(to: KernelResourceSpace(koids: koids, headers: headers, directory: directory)!)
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
}
