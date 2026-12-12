import TarwinABI
import TarwinIPCServices
import XCTest

/// The whole-wiring boot driver: validation first, topological order, one
/// exact failure attribution, and no state of one service leaking into the
/// next service's startup.
final class BootChainTests: XCTestCase {

  private struct Fixture {
    let storage = TableStorage(count: 8)
    var table: BootServiceTable
    var names: [UnsafeRawBufferPointer] = []
    var entryStorage: [UnsafeMutableBufferPointer<BootWiringEntry>] = []

    init() {
      table = storage.makeTable()
    }

    /// Three services: a boot-device driver with no dependencies, the
    /// DeviceKit manager wired to nothing, and init wired to both —
    /// deliberately declared in an order that is not a start order, so the
    /// driver proves it reorders rather than trusting the declaration.
    mutating func wiring() -> UnsafeMutableBufferPointer<BootWiringService> {
      let driverName = nameBytes("tessera.bootdrv")
      let managerName = nameBytes("devicekit.manager")
      let initName = nameBytes("tessera.init")
      names = [initName, driverName, managerName]

      let initEntries = UnsafeMutableBufferPointer<BootWiringEntry>.allocate(capacity: 3)
      initEntries[0] = BootWiringEntry(tag: 15, kind: .kernelObject, operand: 0)
      initEntries[1] = BootWiringEntry(tag: 4096, kind: .servicePeer, operand: 1)
      initEntries[2] = BootWiringEntry(tag: 4097, kind: .servicePeer, operand: 2)
      let driverEntries = UnsafeMutableBufferPointer<BootWiringEntry>.allocate(capacity: 1)
      driverEntries[0] = BootWiringEntry(tag: 15, kind: .kernelObject, operand: 1)
      let managerEntries = UnsafeMutableBufferPointer<BootWiringEntry>.allocate(capacity: 1)
      managerEntries[0] = BootWiringEntry(tag: 15, kind: .kernelObject, operand: 2)
      entryStorage = [initEntries, driverEntries, managerEntries]

      let services = UnsafeMutableBufferPointer<BootWiringService>.allocate(capacity: 3)
      services[0] = BootWiringService(
        name: initName, entries: UnsafeBufferPointer(start: initEntries.baseAddress, count: 3))
      services[1] = BootWiringService(
        name: driverName, entries: UnsafeBufferPointer(start: driverEntries.baseAddress, count: 1))
      services[2] = BootWiringService(
        name: managerName, entries: UnsafeBufferPointer(start: managerEntries.baseAddress, count: 1))
      return services
    }

    func buffers() -> (
      UnsafeMutableBufferPointer<Int>, UnsafeMutableRawBufferPointer,
      UnsafeMutableBufferPointer<UInt32>, UnsafeMutableBufferPointer<UInt64>
    ) {
      (
        UnsafeMutableBufferPointer<Int>.allocate(capacity: 3),
        UnsafeMutableRawBufferPointer.allocate(byteCount: 48 + 8 * 64, alignment: 8),
        UnsafeMutableBufferPointer<UInt32>.allocate(capacity: 64),
        UnsafeMutableBufferPointer<UInt64>.allocate(capacity: 64)
      )
    }
  }

  private func objects(_ ordinal: UInt32) -> UInt64? {
    ordinal < 3 ? 500 &+ UInt64(ordinal) : nil
  }

  func testChainBootsEveryServiceInDependencyOrder() {
    var fixture = Fixture()
    defer { fixture.storage.destroy() }
    let services = fixture.wiring()
    defer { services.deallocate() }
    let (order, scratch, tags, handles) = fixture.buffers()
    defer {
      order.deallocate()
      scratch.deallocate()
      tags.deallocate()
      handles.deallocate()
    }

    let harness = BootHarness()
    var machine = harness
    let outcome = BootChain.run(
      wiring: UnsafeBufferPointer(services), registry: &fixture.table, machine: &machine,
      process: { index in UInt64(100 + index) },
      identity: { _ in harness.makeIdentity() },
      objects: objects,
      order: order, scratch: scratch, tags: tags, handles: handles)
    XCTAssertEqual(outcome, .ready(3))

    // All three registered, init (index 0) started last because it
    // references the other two.
    for index in 0..<3 {
      XCTAssertNotNil(fixture.table.lookup(name: fixture.names[index]), "service \(index)")
    }
    // init's startup message carries the peer endpoints of the two
    // services it references, exactly once each.
    XCTAssertEqual(harness.pairs.count, 3)
    // The driver and the manager started before init: their messages were
    // published before init's pair existed.
    let initPair = harness.pairs[2]
    guard let initMessage = harness.published[initPair.peer] else {
      return XCTFail("init has no startup message")
    }
    XCTAssertEqual(initMessage.handles.count, 3)
    XCTAssertEqual(initMessage.handles[0], 500)
    // The two service peer ends are endpoints of the first two pairs.
    let expected1 = harness.koid(of: harness.pairs[0].peer)
    let expected2 = harness.koid(of: harness.pairs[1].peer)
    XCTAssertTrue(
      initMessage.handles[1] == expected1 || initMessage.handles[1] == expected2,
      "init's first peer entry is a registered service's endpoint")
    // Consumed exactly once: the endpoint reverse lookups are retired. The
    // census is maintained as those consumption edges happen: the driver and
    // manager peers moved into init's message, while init's own bootstrap peer
    // is the one end left for terminal cleanup.
    XCTAssertNil(fixture.table.lookupEndpoint(initMessage.handles[1]))
    XCTAssertNil(fixture.table.lookupEndpoint(initMessage.handles[2]))
    XCTAssertEqual(fixture.table.consumedEndpointCount, 2)

    // Init's own peer is the one end no wiring consumed. Completing the
    // chain closes that kernel-held residue exactly once, after every startup
    // write and registration, without closing either endpoint init consumed.
    XCTAssertEqual(fixture.table.closedEndpointCount, 1)
    XCTAssertEqual(harness.closed, [initPair.peer])
    XCTAssertNil(fixture.table.lookupEndpoint(harness.koid(of: initPair.peer)))
    XCTAssertFalse(harness.closed.contains(harness.pairs[0].peer))
    XCTAssertFalse(harness.closed.contains(harness.pairs[1].peer))

    let handoff = fixture.table.endBootWindow()
    XCTAssertEqual(
      handoff,
      BootServiceHandoff(
        newlyEnded: true, registrations: 3, consumedEndpoints: 2, closedEndpoints: 1))
    XCTAssertEqual(handoff.unconsumedEndpoints, 1)
    XCTAssertEqual(handoff.openEndpoints, 0)
    for index in 0..<3 {
      XCTAssertNil(fixture.table.lookup(name: fixture.names[index]), "service \(index)")
    }
  }

  func testRegistryTooSmallStartsNothing() {
    let storage = TableStorage(count: 2)
    defer { storage.destroy() }
    var table = storage.makeTable()
    var fixture = Fixture()
    defer { fixture.storage.destroy() }
    let services = fixture.wiring()
    defer { services.deallocate() }
    let (order, scratch, tags, handles) = fixture.buffers()
    defer {
      order.deallocate()
      scratch.deallocate()
      tags.deallocate()
      handles.deallocate()
    }

    let harness = BootHarness()
    var machine = harness
    let outcome = BootChain.run(
      wiring: UnsafeBufferPointer(services), registry: &table, machine: &machine,
      process: { index in UInt64(100 + index) },
      identity: { _ in harness.makeIdentity() },
      objects: objects,
      order: order, scratch: scratch, tags: tags, handles: handles)
    XCTAssertEqual(outcome, .failed(.insufficientRegistry(required: 3, available: 2)))
    XCTAssertEqual(table.count, 0)
    XCTAssertTrue(harness.pairs.isEmpty, "a service started before the capacity proof")
  }

  func testInvalidWiringStartsNothing() {
    var fixture = Fixture()
    defer { fixture.storage.destroy() }
    let services = fixture.wiring()
    defer { services.deallocate() }
    // Corrupt one name: sharing one name between two services is invalid.
    fixture.names[2] = fixture.names[1]
    let entries2 = UnsafeMutableBufferPointer<BootWiringService>.allocate(capacity: 3)
    for index in 0..<3 {
      let entries = fixture.entryStorage[index]
      entries2[index] = BootWiringService(
        name: fixture.names[index],
        entries: UnsafeBufferPointer(start: entries.baseAddress, count: entries.count))
    }
    defer { entries2.deallocate() }
    let (order, scratch, tags, handles) = fixture.buffers()
    defer {
      order.deallocate()
      scratch.deallocate()
      tags.deallocate()
      handles.deallocate()
    }

    let harness = BootHarness()
    var machine = harness
    let outcome = BootChain.run(
      wiring: UnsafeBufferPointer(entries2), registry: &fixture.table, machine: &machine,
      process: { index in UInt64(100 + index) },
      identity: { _ in harness.makeIdentity() },
      objects: objects,
      order: order, scratch: scratch, tags: tags, handles: handles)
    XCTAssertEqual(outcome, .failed(.invalidWiring(.invalidName)))
    XCTAssertEqual(fixture.table.count, 0)
    XCTAssertTrue(harness.pairs.isEmpty, "an invalid wiring starts nothing")
  }

  func testFailingServiceStopsTheChainExactlyThere() {
    var fixture = Fixture()
    defer { fixture.storage.destroy() }
    let services = fixture.wiring()
    defer { services.deallocate() }
    let (order, scratch, tags, handles) = fixture.buffers()
    defer {
      order.deallocate()
      scratch.deallocate()
      tags.deallocate()
      handles.deallocate()
    }

    let harness = BootHarness()
    // Every install fails, so the first service the chain attempts fails
    // and nothing of the boot becomes visible.
    harness.failInstall = true
    var machine = harness
    let outcome = BootChain.run(
      wiring: UnsafeBufferPointer(services), registry: &fixture.table, machine: &machine,
      process: { index in UInt64(100 + index) },
      identity: { _ in harness.makeIdentity() },
      objects: objects,
      order: order, scratch: scratch, tags: tags, handles: handles)
    guard case .failed(.service(let index, let bootOutcome)) = outcome else {
      return XCTFail("expected an exact service failure, got \(outcome)")
    }
    XCTAssertEqual(bootOutcome, .installFailed)
    // installFailed from the very first service: the wiring's references
    // are upward-closed so any of them may be first; what matters is that
    // exactly one service was attempted and nothing registered.
    XCTAssertEqual(fixture.table.count, 0)
    XCTAssertTrue(index >= 0 && index < 3)
  }
}
