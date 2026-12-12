import TarwinIPCServices
import XCTest

/// The registry's behavior: once-per-name registration, exact discovery by
/// name, endpoint and process, generation-checked withdrawal and exactly-once
/// endpoint consumption.
final class BootServiceTableTests: XCTestCase {

  func testRegisterAndDiscoverByNameEndpointAndProcess() {
    let storage = TableStorage(count: 8)
    defer { storage.destroy() }
    var table = storage.makeTable()

    let initName = nameBytes("tessera.init")
    let outcome = table.register(name: initName, process: 101, endpoint: 202)
    guard case .registered(let registration) = outcome else {
      return XCTFail("registration failed: \(outcome)")
    }
    XCTAssertEqual(registration.process, 101)
    XCTAssertEqual(registration.endpoint, 202)
    XCTAssertEqual(table.count, 1)

    XCTAssertEqual(table.lookup(name: initName)?.process, 101)
    XCTAssertEqual(table.lookupEndpoint(202)?.process, 101)
    XCTAssertEqual(table.lookupProcess(101)?.endpoint, 202)
    XCTAssertNil(table.lookupEndpoint(203))
    XCTAssertNil(table.lookupProcess(100))
  }

  func testDuplicateNamesAreRefused() {
    let storage = TableStorage(count: 8)
    defer { storage.destroy() }
    var table = storage.makeTable()
    let name = nameBytes("devicekit.manager")
    _ = table.register(name: name, process: 1, endpoint: 2)
    XCTAssertEqual(table.register(name: name, process: 3, endpoint: 4), .duplicate)
    // A different service at the same hash bucket is unaffected: register a
    // second service and find both.
    let other = nameBytes("tessera.init")
    guard case .registered = table.register(name: other, process: 3, endpoint: 4) else {
      return XCTFail("second service refused")
    }
    XCTAssertEqual(table.lookup(name: name)?.process, 1)
    XCTAssertEqual(table.lookup(name: other)?.process, 3)
  }

  func testMalformedNamesNeverRegister() {
    let storage = TableStorage(count: 4)
    defer { storage.destroy() }
    var table = storage.makeTable()
    for bad in ["", ".init", "init.", "tes..init", "Tessera.init", "tes sera", "tessera_init"] {
      let name = nameBytes(bad)
      XCTAssertEqual(
        table.register(name: name, process: 1, endpoint: 2), .invalidName, "name \(bad)")
      XCTAssertNil(table.lookup(name: name))
    }
    // Zero object identifiers are not a service.
    let good = nameBytes("tessera.init")
    XCTAssertEqual(table.register(name: good, process: 0, endpoint: 2), .invalidName)
    XCTAssertEqual(table.register(name: good, process: 1, endpoint: 0), .invalidName)
    XCTAssertEqual(table.count, 0)
  }

  func testCapacityIsExactAndSlotsReuse() {
    let storage = TableStorage(count: 2)
    defer { storage.destroy() }
    var table = storage.makeTable()
    let a = nameBytes("a.service")
    let b = nameBytes("b.service")
    let c = nameBytes("c.service")
    guard case .registered(let first) = table.register(name: a, process: 1, endpoint: 11) else {
      return XCTFail()
    }
    guard case .registered = table.register(name: b, process: 2, endpoint: 22) else {
      return XCTFail()
    }
    XCTAssertEqual(table.register(name: c, process: 3, endpoint: 33), .noSpace)

    // Withdrawal frees exactly one slot; the freed slot's generation moves,
    // so the stale token can never withdraw the registration that reuses it.
    XCTAssertTrue(table.withdraw(token: first.token))
    XCTAssertFalse(table.withdraw(token: first.token))
    XCTAssertNil(table.lookup(name: a))
    XCTAssertNil(table.lookupEndpoint(11))
    XCTAssertNil(table.lookupProcess(1))
    guard case .registered(let third) = table.register(name: c, process: 3, endpoint: 33) else {
      return XCTFail("freed slot did not register")
    }
    XCTAssertFalse(table.withdraw(token: first.token), "stale token withdrew a live service")
    XCTAssertEqual(table.lookup(name: c)?.endpoint, 33)
    XCTAssertTrue(table.withdraw(token: third.token))
  }

  func testConsumeEndpointIsExactlyOnceAndKeepsTheProcess() {
    let storage = TableStorage(count: 4)
    defer { storage.destroy() }
    var table = storage.makeTable()
    let name = nameBytes("tessera.init")
    guard case .registered(let registration) = table.register(name: name, process: 5, endpoint: 50)
    else { return XCTFail() }

    XCTAssertTrue(table.consumeEndpoint(token: registration.token))
    XCTAssertFalse(table.consumeEndpoint(token: registration.token), "consumed twice")
    // The end is gone from discovery; the service's process stays registered.
    XCTAssertNil(table.lookupEndpoint(50))
    XCTAssertEqual(table.lookup(name: name)?.endpoint, 0)
    XCTAssertEqual(table.lookupProcess(5)?.process, 5)
    // Withdrawal still works and never writes the consumed endpoint's chain.
    XCTAssertTrue(table.withdraw(token: registration.token))
    XCTAssertNil(table.lookupProcess(5))
  }

  func testConsumedEndpointRestoresForAnUnpublishedWriteOnly() {
    let storage = TableStorage(count: 4)
    defer { storage.destroy() }
    var table = storage.makeTable()
    let name = nameBytes("devicekit.manager")
    guard case .registered(let registration) = table.register(name: name, process: 5, endpoint: 50)
    else { return XCTFail() }

    // Before publication the end never left the kernel, so the atomic
    // startup batch can put discovery back exactly as it was.
    XCTAssertTrue(table.consumeEndpoint(token: registration.token))
    XCTAssertNil(table.lookupEndpoint(50))
    XCTAssertFalse(
      table.restoreConsumedEndpoint(token: registration.token, endpoint: 51),
      "rollback invented a different endpoint")
    XCTAssertTrue(table.restoreConsumedEndpoint(token: registration.token, endpoint: 50))
    XCTAssertEqual(table.lookupEndpoint(50)?.process, 5)
    XCTAssertEqual(table.lookup(name: name)?.endpoint, 50)

    // Restoration is stateful, not a second consumption primitive: a live
    // endpoint cannot be restored over itself, and a stale token cannot
    // restore after the registration was withdrawn.
    XCTAssertFalse(table.restoreConsumedEndpoint(token: registration.token, endpoint: 50))
    XCTAssertTrue(table.consumeEndpoint(token: registration.token))
    XCTAssertTrue(table.withdraw(token: registration.token))
    XCTAssertFalse(table.restoreConsumedEndpoint(token: registration.token, endpoint: 50))
    XCTAssertNil(table.lookupEndpoint(50))
  }

  /// Terminal cleanup of an unconsumed bootstrap endpoint is not consumption
  /// and not service death. It retires endpoint discovery exactly once while
  /// keeping the process registration live for the supervision handoff.
  func testCloseUnconsumedEndpointRetiresDiscoveryButKeepsTheService() {
    let storage = TableStorage(count: 4)
    defer { storage.destroy() }
    var table = storage.makeTable()
    let name = nameBytes("tessera.init")
    let other = nameBytes("tessera.bootdrv")
    guard case .registered(let registration) = table.register(name: name, process: 5, endpoint: 50)
    else { return XCTFail() }

    XCTAssertFalse(
      table.closeUnconsumedEndpoint(token: registration.token, endpoint: 51),
      "terminal cleanup may not invent a different endpoint")
    XCTAssertTrue(table.closeUnconsumedEndpoint(token: registration.token, endpoint: 50))
    XCTAssertFalse(
      table.closeUnconsumedEndpoint(token: registration.token, endpoint: 50),
      "terminal cleanup ran twice")
    XCTAssertEqual(table.closedEndpointCount, 1)
    XCTAssertEqual(table.consumedEndpointCount, 0)
    XCTAssertNil(table.lookupEndpoint(50))
    XCTAssertEqual(table.lookup(name: name)?.endpoint, 0)
    XCTAssertEqual(table.lookupProcess(5)?.process, 5)

    // A closed end was never moved into a startup message: neither the
    // consume nor unpublished-write rollback transition may rewrite it, and
    // its unique object identity still cannot become another registration.
    XCTAssertFalse(table.consumeEndpoint(token: registration.token))
    XCTAssertFalse(table.restoreConsumedEndpoint(token: registration.token, endpoint: 50))
    XCTAssertEqual(
      table.register(name: other, process: 6, endpoint: 50), .conflictingObject)

    let handoff = table.endBootWindow()
    XCTAssertEqual(
      handoff,
      BootServiceHandoff(
        newlyEnded: true, registrations: 1, consumedEndpoints: 0, closedEndpoints: 1))
    XCTAssertEqual(handoff.unconsumedEndpoints, 1)
    XCTAssertEqual(handoff.openEndpoints, 0)
  }

  /// Consumption owns one endpoint state and terminal closure the other;
  /// neither may follow the other, because the first means a startup message
  /// owns the capability while the second means the kernel still does.
  func testConsumedAndClosedEndpointStatesAreMutuallyExclusive() {
    let storage = TableStorage(count: 4)
    defer { storage.destroy() }
    var table = storage.makeTable()
    let name = nameBytes("devicekit.manager")
    guard case .registered(let registration) = table.register(name: name, process: 5, endpoint: 50)
    else { return XCTFail() }

    XCTAssertTrue(table.consumeEndpoint(token: registration.token))
    XCTAssertFalse(table.closeUnconsumedEndpoint(token: registration.token, endpoint: 50))
    XCTAssertEqual(table.closedEndpointCount, 0)
    XCTAssertTrue(table.restoreConsumedEndpoint(token: registration.token, endpoint: 50))
    XCTAssertTrue(table.closeUnconsumedEndpoint(token: registration.token, endpoint: 50))
    XCTAssertEqual(table.closedEndpointCount, 1)
    XCTAssertTrue(table.withdraw(token: registration.token))
    XCTAssertEqual(table.closedEndpointCount, 0)
    XCTAssertEqual(table.count, 0)
  }

  func testObjectIdentitiesCannotRegisterTwice() {
    let storage = TableStorage(count: 4)
    defer { storage.destroy() }
    var table = storage.makeTable()
    let first = nameBytes("devicekit.manager")
    let second = nameBytes("tessera.bootdrv")
    guard case .registered(let firstRegistration) = table.register(
      name: first, process: 5, endpoint: 50)
    else { return XCTFail() }

    // Kernel object identifiers are unique. Reusing either one would make
    // death attribution a coin flip between two live services, however valid
    // the second service's distinct name is.
    XCTAssertEqual(
      table.register(name: second, process: 5, endpoint: 51), .conflictingObject)
    XCTAssertEqual(
      table.register(name: second, process: 6, endpoint: 50), .conflictingObject)

    // Consumption moves the end into a startup message; it does not destroy
    // the endpoint object. The same identity still cannot become another
    // service's end even though reverse discovery has retired it.
    XCTAssertTrue(table.consumeEndpoint(token: firstRegistration.token))
    XCTAssertNil(table.lookupEndpoint(50))
    XCTAssertEqual(
      table.register(name: second, process: 6, endpoint: 50), .conflictingObject)
    XCTAssertEqual(table.count, 1)
    XCTAssertNil(table.lookup(name: second))
  }

  func testManyCollidingNamesStayExact() {
    let storage = TableStorage(count: 32)
    defer { storage.destroy() }
    var table = storage.makeTable()
    // Twenty names sharing length and prefix: their chains are long, their
    // discovery exact, and withdrawal of the middle one breaks nothing.
    var tokens: [UInt64] = []
    var names: [UnsafeRawBufferPointer] = []
    for index in 0..<20 {
      let name = nameBytes("boot.service.number.\(index)")
      names.append(name)
      guard case .registered(let registration) = table.register(
        name: name, process: UInt64(100 + index), endpoint: UInt64(200 + index))
      else { return XCTFail("registration \(index) refused") }
      tokens.append(registration.token)
    }
    for index in 0..<20 {
      XCTAssertEqual(table.lookup(name: names[index])?.process, UInt64(100 + index))
      XCTAssertEqual(table.lookupEndpoint(UInt64(200 + index))?.process, UInt64(100 + index))
    }
    XCTAssertTrue(table.withdraw(token: tokens[10]))
    XCTAssertNil(table.lookup(name: names[10]))
    for index in [0, 5, 9, 11, 19] {
      XCTAssertEqual(table.lookup(name: names[index])?.process, UInt64(100 + index))
    }
  }

  /// The supervision handoff is a terminal constant-time edge: it freezes the
  /// exact census init took over, repeated edges are idempotent rather than a
  /// second transition, and no lookup or registration mutation can recreate
  /// boot-window attribution afterward. The frozen registrations remain only
  /// as census evidence; they are not withdrawn slots and cannot be reused.
  func testBootWindowHandoffIsTerminalAndCarriesTheExactCensus() {
    let storage = TableStorage(count: 4)
    defer { storage.destroy() }
    var table = storage.makeTable()
    let initName = nameBytes("tessera.init")
    let driverName = nameBytes("tessera.bootdrv")
    guard case .registered(let initRegistration) = table.register(
      name: initName, process: 11, endpoint: 101)
    else { return XCTFail("init registration failed") }
    guard case .registered(let driverRegistration) = table.register(
      name: driverName, process: 12, endpoint: 102)
    else { return XCTFail("driver registration failed") }
    XCTAssertTrue(table.bootWindowIsOpen)
    XCTAssertTrue(table.consumeEndpoint(token: driverRegistration.token))
    XCTAssertEqual(table.consumedEndpointCount, 1)

    let handoff = table.endBootWindow()
    XCTAssertEqual(
      handoff, BootServiceHandoff(newlyEnded: true, registrations: 2, consumedEndpoints: 1))
    XCTAssertEqual(handoff.unconsumedEndpoints, 1)
    XCTAssertFalse(table.bootWindowIsOpen)
    XCTAssertEqual(table.count, 2)
    XCTAssertEqual(table.consumedEndpointCount, 1)

    XCTAssertEqual(
      table.endBootWindow(),
      BootServiceHandoff(newlyEnded: false, registrations: 2, consumedEndpoints: 1))
    XCTAssertNil(table.lookup(name: initName))
    XCTAssertNil(table.lookupEndpoint(101))
    XCTAssertNil(table.lookupProcess(11))
    XCTAssertNil(table.lookupProcess(12))

    let output = UnsafeMutableBufferPointer<UInt8>.allocate(capacity: 1)
    output.initialize(repeating: 0)
    defer {
      output.deinitialize()
      output.deallocate()
    }
    XCTAssertNil(table.copyName(of: initRegistration.token, into: output))
    XCTAssertFalse(table.consumeEndpoint(token: initRegistration.token))
    XCTAssertFalse(table.restoreConsumedEndpoint(token: driverRegistration.token, endpoint: 102))
    XCTAssertFalse(table.closeUnconsumedEndpoint(token: initRegistration.token, endpoint: 101))
    XCTAssertFalse(table.withdraw(token: initRegistration.token))

    let lateName = nameBytes("late.service")
    XCTAssertEqual(
      table.register(name: lateName, process: 99, endpoint: 909), .bootWindowClosed)
    XCTAssertEqual(table.count, 2)
    XCTAssertEqual(table.consumedEndpointCount, 1)
    XCTAssertNil(table.lookup(name: lateName))
  }

  /// Endpoint-consumption accounting follows the inverse unpublished-write
  /// rollback and withdrawal exactly, so the eventual handoff census is a
  /// fact maintained at each transition rather than the result of a scan.
  func testConsumedEndpointAccountingTracksConsumeRollbackAndWithdrawal() {
    let storage = TableStorage(count: 4)
    defer { storage.destroy() }
    var table = storage.makeTable()
    let firstName = nameBytes("tessera.init")
    let secondName = nameBytes("devicekit.manager")
    guard case .registered(let first) = table.register(name: firstName, process: 1, endpoint: 10),
      case .registered(let second) = table.register(name: secondName, process: 2, endpoint: 20)
    else { return XCTFail("registration failed") }

    XCTAssertTrue(table.consumeEndpoint(token: first.token))
    XCTAssertTrue(table.consumeEndpoint(token: second.token))
    XCTAssertEqual(table.consumedEndpointCount, 2)
    XCTAssertTrue(table.restoreConsumedEndpoint(token: first.token, endpoint: 10))
    XCTAssertEqual(table.consumedEndpointCount, 1)
    XCTAssertTrue(table.consumeEndpoint(token: first.token))
    XCTAssertEqual(table.consumedEndpointCount, 2)
    XCTAssertTrue(table.withdraw(token: first.token))
    XCTAssertEqual(table.consumedEndpointCount, 1)

    XCTAssertEqual(
      table.endBootWindow(),
      BootServiceHandoff(newlyEnded: true, registrations: 1, consumedEndpoints: 1))
  }
}
