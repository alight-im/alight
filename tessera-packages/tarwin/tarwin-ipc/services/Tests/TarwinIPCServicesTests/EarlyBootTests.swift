import TarwinABI
import TarwinIPCServices
import XCTest

/// The early-service boot sequence: channel pair, initial handle, wiring
/// resolution, startup write, registration — in the spec's order, with each
/// failure named exactly.
final class EarlyBootTests: XCTestCase {

  private struct Fixture {
    let storage = TableStorage(count: 8)
    var table: BootServiceTable
    let harness = BootHarness()
    var names: [UnsafeRawBufferPointer] = []
    var entryStorage: [UnsafeMutableBufferPointer<BootWiringEntry>] = []

    init() {
      table = storage.makeTable()
    }

    mutating func wiring() -> UnsafeMutableBufferPointer<BootWiringService> {
      // devicekit.manager first, with no entries; tessera.init second,
      // discovering the manager through the wiring.
      let managerName = nameBytes("devicekit.manager")
      let initName = nameBytes("tessera.init")
      names = [managerName, initName]

      let managerEntries = UnsafeMutableBufferPointer<BootWiringEntry>.allocate(capacity: 1)
      managerEntries[0] = BootWiringEntry(tag: 15, kind: .kernelObject, operand: 1)
      let initEntries = UnsafeMutableBufferPointer<BootWiringEntry>.allocate(capacity: 2)
      initEntries[0] = BootWiringEntry(tag: 15, kind: .kernelObject, operand: 0)
      initEntries[1] = BootWiringEntry(tag: 4096, kind: .servicePeer, operand: 0)
      entryStorage = [managerEntries, initEntries]

      let services = UnsafeMutableBufferPointer<BootWiringService>.allocate(capacity: 2)
      services[0] = BootWiringService(
        name: managerName, entries: UnsafeBufferPointer(start: managerEntries.baseAddress, count: 1))
      services[1] = BootWiringService(
        name: initName, entries: UnsafeBufferPointer(start: initEntries.baseAddress, count: 2))
      return services
    }

    func scratchBuffers() -> (
      UnsafeMutableRawBufferPointer, UnsafeMutableBufferPointer<UInt32>,
      UnsafeMutableBufferPointer<UInt64>
    ) {
      (
        UnsafeMutableRawBufferPointer.allocate(byteCount: 48 + 8 * 64, alignment: 8),
        UnsafeMutableBufferPointer<UInt32>.allocate(capacity: 64),
        UnsafeMutableBufferPointer<UInt64>.allocate(capacity: 64)
      )
    }
  }

  func testEarlyServiceStartsInSpecOrder() {
    var fixture = Fixture()
    defer { fixture.storage.destroy() }
    let services = fixture.wiring()
    defer { services.deallocate() }
    let (scratch, tags, handles) = fixture.scratchBuffers()
    defer {
      scratch.deallocate()
      tags.deallocate()
      handles.deallocate()
    }

    // The manager starts first: pair, install, write, register.
    var machine: BootHarness = fixture.harness
    let identity = fixture.harness.makeIdentity()
    let manager = EarlyServiceBoot.start(
      service: 0, wiring: UnsafeBufferPointer(services), registry: &fixture.table,
      machine: &machine, process: 100, identity: identity,
      objects: { ordinal in ordinal == 1 ? 501 : nil },
      scratch: scratch, tags: tags, handles: handles)
    XCTAssertEqual(manager, .ready)

    // The ordering the spec fixes: the child end is the process's initial
    // handle before anything is written, and the startup write lands before
    // the service is discoverable.
    guard let pair = machine.pairs.first else { return XCTFail("no pair made") }
    XCTAssertEqual(machine.installed[pair.child], 100)
    guard let published = machine.published[pair.peer] else {
      return XCTFail("no startup message published")
    }
    XCTAssertEqual(published.handles, [501])
    guard let registration = fixture.table.lookup(name: fixture.names[0]) else {
      return XCTFail("manager not registered")
    }
    XCTAssertEqual(registration.process, 100)
    XCTAssertEqual(registration.endpoint, machine.koid(of: pair.peer))

    // init starts second and discovers the manager's peer end: its second
    // startup entry carries exactly the endpoint the registry held.
    let initial = EarlyServiceBoot.start(
      service: 1, wiring: UnsafeBufferPointer(services), registry: &fixture.table,
      machine: &machine, process: 200, identity: identity,
      objects: { ordinal in ordinal == 0 ? 500 : nil },
      scratch: scratch, tags: tags, handles: handles)
    XCTAssertEqual(initial, .ready)
    guard machine.pairs.count == 2, let initPublished = machine.published[machine.pairs[1].peer]
    else { return XCTFail("init's startup missing") }
    XCTAssertEqual(initPublished.handles, [500, registration.endpoint])
    // The manager's peer end is now init's: exactly-once consumption. The
    // boot reference is released only after publication, because a failed
    // write would have needed that reference for rollback.
    XCTAssertEqual(machine.releasedConsumed, [registration.endpoint])
    guard let publishIndex = machine.events.firstIndex(where: {
      if case .publish(let end, _, _) = $0 { return end == machine.pairs[1].peer }
      return false
    }), let releaseIndex = machine.events.firstIndex(of: .releaseConsumed(endpoint: registration.endpoint))
    else { return XCTFail("publication or consumption release missing") }
    XCTAssertLessThan(publishIndex, releaseIndex)
    XCTAssertNil(fixture.table.lookupEndpoint(registration.endpoint))
  }

  func testInvalidServiceAndProcessAreRefusedBeforeChannelCreation() {
    var fixture = Fixture()
    defer { fixture.storage.destroy() }
    let services = fixture.wiring()
    defer { services.deallocate() }
    let (scratch, tags, handles) = fixture.scratchBuffers()
    defer {
      scratch.deallocate()
      tags.deallocate()
      handles.deallocate()
    }
    var machine = fixture.harness

    let negative = EarlyServiceBoot.start(
      service: -1, wiring: UnsafeBufferPointer(services), registry: &fixture.table,
      machine: &machine, process: 100, identity: machine.makeIdentity(),
      objects: { _ in 501 }, scratch: scratch, tags: tags, handles: handles)
    XCTAssertEqual(negative, .unwired)
    let zeroProcess = EarlyServiceBoot.start(
      service: 0, wiring: UnsafeBufferPointer(services), registry: &fixture.table,
      machine: &machine, process: 0, identity: machine.makeIdentity(),
      objects: { _ in 501 }, scratch: scratch, tags: tags, handles: handles)
    XCTAssertEqual(zeroProcess, .unwired)
    XCTAssertTrue(machine.pairs.isEmpty, "an unwired boot still made a channel pair")
  }

  func testInstallFailureClosesTheKernelEndAndRegistersNothing() {
    var fixture = Fixture()
    defer { fixture.storage.destroy() }
    let services = fixture.wiring()
    defer { services.deallocate() }
    let (scratch, tags, handles) = fixture.scratchBuffers()
    defer {
      scratch.deallocate()
      tags.deallocate()
      handles.deallocate()
    }
    var machine = fixture.harness
    machine.failInstall = true
    let outcome = EarlyServiceBoot.start(
      service: 0, wiring: UnsafeBufferPointer(services), registry: &fixture.table,
      machine: &machine, process: 100, identity: machine.makeIdentity(),
      objects: { _ in 501 }, scratch: scratch, tags: tags, handles: handles)
    XCTAssertEqual(outcome, .installFailed)
    XCTAssertNil(fixture.table.lookup(name: fixture.names[0]))
    XCTAssertTrue(machine.published.isEmpty)
    guard let pair = machine.pairs.first else { return XCTFail("no pair made") }
    XCTAssertEqual(machine.closed.count, 2, "an end was leaked")
    XCTAssertEqual(Set(machine.closed), Set([pair.child, pair.peer]))
  }

  func testUnresolvableWiringWritesNothingAndConsumesNothing() {
    var fixture = Fixture()
    defer { fixture.storage.destroy() }
    let services = fixture.wiring()
    defer { services.deallocate() }
    let (scratch, tags, handles) = fixture.scratchBuffers()
    defer {
      scratch.deallocate()
      tags.deallocate()
      handles.deallocate()
    }
    var machine = fixture.harness
    // The manager's object ordinal does not exist: the write never happens,
    // the peer end is closed, and nothing is registered.
    let outcome = EarlyServiceBoot.start(
      service: 0, wiring: UnsafeBufferPointer(services), registry: &fixture.table,
      machine: &machine, process: 100, identity: machine.makeIdentity(),
      objects: { _ in nil }, scratch: scratch, tags: tags, handles: handles)
    XCTAssertEqual(outcome, .resolutionFailed(.missingObject, 0))
    XCTAssertNil(fixture.table.lookup(name: fixture.names[0]))
    XCTAssertTrue(machine.published.isEmpty)
    XCTAssertTrue(machine.releasedConsumed.isEmpty)
    XCTAssertEqual(machine.closed.count, 1)
  }

  /// The service currently booting is not registered while its entries are
  /// resolved, so registry admission alone cannot protect its own peer end.
  /// A kernel-object ordinal naming that same end is still a conflicting
  /// representation and fails before consumption or publication.
  func testKernelObjectCannotNameTheCurrentBootstrapPeer() {
    var fixture = Fixture()
    defer { fixture.storage.destroy() }
    let services = fixture.wiring()
    defer { services.deallocate() }
    let (scratch, tags, handles) = fixture.scratchBuffers()
    defer {
      scratch.deallocate()
      tags.deallocate()
      handles.deallocate()
    }
    var machine = fixture.harness
    // The harness's first pair is child 1, peer 2; its koid spelling is the
    // exact one `EarlyServiceBoot` passes as the local endpoint.
    let firstPeerKoid = UInt64(2) &* 1_000_003 &+ 17
    let outcome = EarlyServiceBoot.start(
      service: 0, wiring: UnsafeBufferPointer(services), registry: &fixture.table,
      machine: &machine, process: 100, identity: machine.makeIdentity(),
      objects: { ordinal in ordinal == 1 ? firstPeerKoid : nil },
      scratch: scratch, tags: tags, handles: handles)
    XCTAssertEqual(outcome, .resolutionFailed(.conflictingObject, 0))
    XCTAssertNil(fixture.table.lookup(name: fixture.names[0]))
    XCTAssertTrue(machine.published.isEmpty)
    XCTAssertTrue(machine.releasedConsumed.isEmpty)
    XCTAssertEqual(machine.closed.count, 1)
  }

  func testWriteFailureRestoresConsumedPeerEndpoints() {
    var fixture = Fixture()
    defer { fixture.storage.destroy() }
    let services = fixture.wiring()
    defer { services.deallocate() }
    let (scratch, tags, handles) = fixture.scratchBuffers()
    defer {
      scratch.deallocate()
      tags.deallocate()
      handles.deallocate()
    }

    var machine = fixture.harness
    let identity = machine.makeIdentity()
    let manager = EarlyServiceBoot.start(
      service: 0, wiring: UnsafeBufferPointer(services), registry: &fixture.table,
      machine: &machine, process: 100, identity: identity,
      objects: { ordinal in ordinal == 1 ? 501 : nil },
      scratch: scratch, tags: tags, handles: handles)
    XCTAssertEqual(manager, .ready)
    guard let managerRegistration = fixture.table.lookup(name: fixture.names[0]) else {
      return XCTFail("manager not registered")
    }

    // The reservation fails after init's resolution consumed the manager's
    // peer end but before anything published. That end never left the
    // kernel, so rollback must make it discoverable again exactly as it was.
    machine.failReserve = true
    let initial = EarlyServiceBoot.start(
      service: 1, wiring: UnsafeBufferPointer(services), registry: &fixture.table,
      machine: &machine, process: 200, identity: identity,
      objects: { ordinal in ordinal == 0 ? 500 : nil },
      scratch: scratch, tags: tags, handles: handles)
    XCTAssertEqual(initial, .writeFailed(.noSpace))
    XCTAssertEqual(
      fixture.table.lookupEndpoint(managerRegistration.endpoint)?.process,
      managerRegistration.process)
    XCTAssertEqual(fixture.table.lookup(name: fixture.names[0])?.endpoint, managerRegistration.endpoint)
    XCTAssertNil(fixture.table.lookup(name: fixture.names[1]))
    XCTAssertNil(machine.published[machine.pairs[1].peer], "the failed write published")
    XCTAssertTrue(machine.releasedConsumed.isEmpty, "rollback released the reference it restored")
  }

  func testChannelExhaustionIsExact() {
    var fixture = Fixture()
    defer { fixture.storage.destroy() }
    let services = fixture.wiring()
    defer { services.deallocate() }
    let (scratch, tags, handles) = fixture.scratchBuffers()
    defer {
      scratch.deallocate()
      tags.deallocate()
      handles.deallocate()
    }
    var machine = fixture.harness
    machine.failPairs = true
    let outcome = EarlyServiceBoot.start(
      service: 0, wiring: UnsafeBufferPointer(services), registry: &fixture.table,
      machine: &machine, process: 100, identity: machine.makeIdentity(),
      objects: { _ in 501 }, scratch: scratch, tags: tags, handles: handles)
    XCTAssertEqual(outcome, .noSpace)
    XCTAssertTrue(machine.installed.isEmpty)
    XCTAssertNil(fixture.table.lookup(name: fixture.names[0]))
  }
}
