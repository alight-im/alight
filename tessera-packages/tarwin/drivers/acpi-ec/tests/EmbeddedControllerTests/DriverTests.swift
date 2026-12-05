import EmbeddedController
import EmbeddedControllerSimulation
import TarwinDeviceKit
import XCTest

/// The driver as DeviceKit runs it: started through a `DriverContext`, with
/// the manager's and the kernel's sides recorded.
final class DriverTests: XCTestCase {
  func testStartingRegistersTheFamilyOnTheControllersNode() async throws {
    let bench = Bench()
    bench.model[0x12] = 0x34
    try await bench.start()
    XCTAssertEqual(bench.manager.properties["power.wakeCapable"], .bool(true))
    XCTAssertEqual(bench.environment.line?.bound?.port, 5)
    XCTAssertEqual(bench.environment.line?.bound?.key, 77)
    let endpoint = try bench.endpoint
    XCTAssertEqual(try endpoint.read(offset: 0x12, count: 1).get(), [0x34])
    try endpoint.write(offset: 0x13, bytes: [5, 6]).get()
    XCTAssertEqual([bench.model[0x13], bench.model[0x14]], [5, 6])
    XCTAssertEqual(try endpoint.takeQueries().get(), [])
    XCTAssertEqual(bench.model.findings, [])
  }

  func testStartingOnMemoryMappedRegistersRegistersTheSameFamily() async throws {
    let bench = Bench()
    let memory = ECModelMemoryRegisters(model: bench.model)
    let data = try XCTUnwrap(ECMemoryRegisterBackend(registers: memory, offset: 0))
    let command = try XCTUnwrap(ECMemoryRegisterBackend(registers: memory, offset: 4))
    bench.environment.registerBlock = ECRegisterBlock(data: data, command: command)
    bench.model[0x12] = 0x43
    try await bench.start()
    let endpoint = try bench.endpoint
    XCTAssertEqual(try endpoint.read(offset: 0x12, count: 1).get(), [0x43])
    try endpoint.write(offset: 0x13, bytes: [7]).get()
    XCTAssertEqual(bench.model[0x13], 7)
    XCTAssertEqual(bench.model.findings, [])
  }

  func testOnlyAnEmbeddedControllerIsDriven() async throws {
    let driver = EmbeddedControllerDriver(
      environment: Environment(model: SimulatedEmbeddedController()), port: 5, key: 1)
    let other = Manager(properties: ["acpi.hid": .string("PNP0303")])
    let declined = await driver.probe(node: other.info)
    guard case .decline = declined else { return XCTFail("probe took a keyboard controller") }
    let started = await driver.start(context: DriverContext(backend: other), restart: nil)
    guard case .failure(.unsupported) = started else { return XCTFail("started on \(started)") }
    let compatible = Manager(properties: [
      "acpi.hid": .string("ACME0001"),
      "acpi.cid": .array([.string("PNP0C09"), .string("ACME0000")]),
    ])
    let accepted = await driver.probe(node: compatible.info)
    XCTAssertEqual(accepted, .accept(0))
    for dictionary in EmbeddedControllerDriver.manifestEntry.matchDictionaries {
      XCTAssertFalse(dictionary.matches(other.info.properties))
    }
    XCTAssertTrue(
      EmbeddedControllerDriver.manifestEntry.matchDictionaries.contains {
        $0.matches(Manager().info.properties)
      })
  }

  func testStartFailsCleanlyWhenTheControllerOrTheManagerRefuses() async throws {
    let absent = Bench()
    absent.model.tamper(.absent)
    let first = await absent.driver.start(
      context: DriverContext(backend: absent.manager), restart: nil)
    XCTAssertEqual(first.failure, .deviceNotResponding)
    XCTAssertNil(absent.manager.endpoint)
    XCTAssertNil(absent.environment.line?.bound)

    let refused = Bench()
    refused.manager.refuseRegistration = true
    refused.model.leave(burst: true, unread: nil)
    let second = await refused.driver.start(
      context: DriverContext(backend: refused.manager), restart: nil)
    guard case .failure(.invalidRequest) = second else { return XCTFail("started on \(second)") }
    XCTAssertNil(refused.environment.line?.bound)
    XCTAssertFalse(refused.model.inBurst)
    // The driver can be started again once the manager takes it.
    refused.manager.refuseRegistration = false
    try await refused.start()

    let slotless = Bench()
    slotless.manager.hasSlot = false
    let third = await slotless.driver.start(
      context: DriverContext(backend: slotless.manager), restart: nil)
    guard case .failure(.invalidRequest) = third else { return XCTFail("started on \(third)") }
  }

  func testAnEventWakesWhoeverTakesItAndTheLineIsCompleted() async throws {
    var bench = Bench(model: SimulatedEmbeddedController(latencyMicroseconds: 15))
    try await bench.start()
    bench.model.raise(0x10)
    bench.model.raise(0x21)
    XCTAssertTrue(bench.deliver())
    XCTAssertEqual(bench.environment.signals, 1)
    XCTAssertEqual(bench.environment.line?.completions, 1)
    XCTAssertEqual(try bench.endpoint.takeQueries().get(), [0x10, 0x21])
    XCTAssertEqual(try bench.endpoint.takeQueries().get(), [])
    // A line that fires for nothing wakes nobody.
    bench.model.raiseAndWithdraw()
    XCTAssertTrue(bench.deliver())
    XCTAssertEqual(bench.environment.signals, 1)
    XCTAssertEqual(bench.environment.line?.completions, 2)
    XCTAssertEqual(bench.model.findings, [])
  }

  func testEventsRaisedBeforeTheDriverStartedAreNotLost() async throws {
    let bench = Bench()
    bench.model.raise(0x44)
    try await bench.start()
    XCTAssertEqual(bench.environment.signals, 1)
    XCTAssertEqual(try bench.endpoint.takeQueries().get(), [0x44])
    // Nothing was delivered, so nothing was completed.
    XCTAssertEqual(bench.environment.line?.completions, 0)
  }

  func testAFloodOfEventsIsPacedByWhoeverTakesThem() async throws {
    var bench = Bench()
    try await bench.start()
    let raised = (0..<200).map { UInt8(1 + $0 % 200) }
    for number in raised { bench.model.raise(number) }
    XCTAssertTrue(bench.deliver())
    // The line stays masked while the controller holds what there is no
    // room for: nothing is dropped and nothing spins.
    XCTAssertEqual(bench.environment.line?.completions, 0)
    XCTAssertEqual(bench.model.pendingEvents.count, raised.count - ECLimits.queuedQueries)
    var taken = [UInt8]()
    var rounds = 0
    while taken.count < raised.count, rounds < 10 {
      rounds += 1
      taken += try bench.endpoint.takeQueries().get()
    }
    XCTAssertEqual(taken, raised)
    XCTAssertEqual(bench.environment.line?.completions, 1)
    XCTAssertEqual(bench.environment.signals, rounds)
    // The line works again.
    bench.model.raise(3)
    XCTAssertTrue(bench.deliver())
    XCTAssertEqual(try bench.endpoint.takeQueries().get(), [3])
    XCTAssertEqual(bench.environment.line?.completions, 2)
  }

  func testAControllerThatClaimsEventsForEverLosesItsLineNotItsAddressSpace() async throws {
    var bench = Bench()
    try await bench.start()
    bench.model[9] = 0x99
    bench.model.tamper(.phantomEvent)
    bench.model.raiseAndWithdraw()
    XCTAssertTrue(bench.deliver())
    // The line is left masked: a level that never drops would fire for ever.
    XCTAssertEqual(bench.environment.line?.completions, 0)
    XCTAssertFalse(bench.deliver())
    XCTAssertEqual(try bench.endpoint.read(offset: 9, count: 1).get(), [0x99])
    XCTAssertEqual(try bench.endpoint.takeQueries().get(), [])
    XCTAssertTrue(bench.driver.diagnostics(topic: "state").contains("given up"))
  }

  func testAControllerThatDoesNotAnswerAQueryIsAskedAgainNextTime() async throws {
    var bench = Bench()
    try await bench.start()
    bench.model.raise(0x50)
    bench.model.tamper(.mute)
    XCTAssertTrue(bench.deliver())
    XCTAssertEqual(bench.environment.signals, 0)
    XCTAssertEqual(bench.environment.line?.completions, 1)
    bench.model.tamper(nil)
    bench.model.raise(0x51)
    XCTAssertTrue(bench.deliver())
    // The muted query took 0x50 with it; what was raised since is named.
    XCTAssertEqual(try bench.endpoint.takeQueries().get().last, 0x51)
  }

  func testSleepKeepsEventsForResumeAndRefusesTheAddressSpace() async throws {
    var bench = Bench()
    try await bench.start()
    try await bench.driver.suspend(target: .standby).get()
    guard case .failure(.invalidRequest) = try bench.endpoint.read(offset: 0, count: 1) else {
      return XCTFail("read while suspended")
    }
    guard case .failure(.invalidRequest) = try bench.endpoint.takeQueries() else {
      return XCTFail("events taken while suspended")
    }
    let before = bench.model.accesses
    // The lid opens: the line wakes the system.
    bench.model.raise(0x10)
    XCTAssertTrue(bench.deliver())
    XCTAssertEqual(bench.model.accesses, before)
    XCTAssertEqual(bench.environment.line?.completions, 0)
    XCTAssertEqual(bench.environment.signals, 0)
    try await bench.driver.resume().get()
    XCTAssertEqual(bench.environment.signals, 1)
    XCTAssertEqual(bench.environment.line?.completions, 1)
    XCTAssertEqual(try bench.endpoint.takeQueries().get(), [0x10])
    // Suspending twice, or resuming what runs, is refused.
    let again = await bench.driver.resume()
    guard case .failure(.invalidRequest) = again else { return XCTFail("resumed twice") }
    let on = await bench.driver.suspend(target: .on)
    guard case .failure(.invalidRequest) = on else { return XCTFail("suspended to on") }
    XCTAssertEqual(bench.model.findings, [])
  }

  func testStoppingLeavesTheControllerQuietAndTheEndpointDead() async throws {
    var bench = Bench()
    try await bench.start()
    let endpoint = try bench.endpoint
    try await bench.driver.stop(reason: .unbind).get()
    XCTAssertEqual(endpoint.read(offset: 0, count: 1).failure, .deviceRemoved)
    XCTAssertEqual(endpoint.write(offset: 0, bytes: [1]).failure, .deviceRemoved)
    XCTAssertEqual(endpoint.takeQueries().failure, .deviceRemoved)
    let before = bench.model.accesses
    bench.model.raise(1)
    bench.deliver()
    XCTAssertEqual(bench.model.accesses, before)
    XCTAssertFalse(bench.model.inBurst)
    XCTAssertEqual(bench.model.findings, [])
    XCTAssertEqual(bench.driver.diagnostics(topic: "state"), "")
  }

  func testARemovedControllerIsNotTouched() async throws {
    let bench = Bench()
    try await bench.start()
    let endpoint = try bench.endpoint
    bench.model.tamper(.removed)
    XCTAssertEqual(endpoint.read(offset: 0, count: 1).failure, .deviceRemoved)
    let before = bench.model.accesses
    // Once found gone it is not asked again.
    XCTAssertEqual(endpoint.read(offset: 0, count: 1).failure, .deviceRemoved)
    try await bench.driver.stop(reason: .removed).get()
    XCTAssertEqual(bench.model.accesses, before)
  }

  func testPreparingForRemovalClosesTheService() async throws {
    let bench = Bench()
    try await bench.start()
    let endpoint = try bench.endpoint
    try await bench.driver.prepareForRemoval().get()
    XCTAssertEqual(endpoint.read(offset: 0, count: 1).failure, .deviceRemoved)
    try await bench.driver.stop(reason: .removed).get()
  }

  func testAControllerSharedWithFirmwareIsOnlyTouchedUnderTheFirmwareLock() async throws {
    var bench = Bench()
    bench.environment.shared = true
    bench.model.leave(burst: true, unread: 1)
    try await bench.start()
    let endpoint = try bench.endpoint
    _ = try endpoint.read(offset: 0, count: 4).get()
    try endpoint.write(offset: 0, bytes: [1]).get()
    bench.model.raise(8)
    bench.deliver()
    XCTAssertEqual(try endpoint.takeQueries().get(), [8])
    XCTAssertEqual(bench.environment.unlocked, 0)
    XCTAssertFalse(bench.environment.held)
    XCTAssertGreaterThanOrEqual(bench.environment.locks, 4)
    // Without the lock the controller is left alone.
    bench.environment.refuseLock = true
    let before = bench.model.accesses
    XCTAssertEqual(endpoint.read(offset: 0, count: 1).failure, .deviceNotResponding)
    XCTAssertEqual(bench.model.accesses, before)
    bench.environment.refuseLock = false
    try await bench.driver.stop(reason: .unbind).get()
    XCTAssertEqual(bench.environment.unlocked, 0)
    XCTAssertFalse(bench.environment.held)
  }

  func testAControllerWithoutALineStillServesItsAddressSpace() async throws {
    let bench = Bench()
    bench.environment.line = nil
    bench.model[3] = 7
    try await bench.start()
    XCTAssertEqual(try bench.endpoint.read(offset: 3, count: 1).get(), [7])
    XCTAssertNil(bench.manager.properties["power.wakeCapable"])
    bench.driver.interruptDelivered()
    XCTAssertEqual(try bench.endpoint.takeQueries().get(), [])
  }

  func testAControllerWithoutALineIsPolledForItsEvents() async throws {
    let bench = Bench()
    bench.environment.line = nil
    bench.model.raise(0x30)
    try await bench.start()
    // What was raised before the start is already there; the first poll is
    // armed for what comes after.
    XCTAssertEqual(try bench.endpoint.takeQueries().get(), [0x30])
    XCTAssertEqual(bench.environment.polls, [20])
    bench.model.raise(0x10)
    bench.model.raise(0x21)
    bench.driver.poll()
    XCTAssertEqual(bench.environment.signals, 2)
    XCTAssertEqual(try bench.endpoint.takeQueries().get(), [0x10, 0x21])
    XCTAssertEqual(bench.environment.polls, [20, 20])
    // A poll with nothing to say wakes nobody but is asked again.
    let signals = bench.environment.signals
    bench.driver.poll()
    XCTAssertEqual(bench.environment.signals, signals)
    XCTAssertEqual(bench.environment.polls, [20, 20, 20])
    XCTAssertEqual(bench.model.findings, [])
  }

  func testAPacedControllerWithoutALineIsDrainedByPollingAndTaking() async throws {
    let bench = Bench()
    bench.environment.line = nil
    try await bench.start()
    let raised = (0..<200).map { UInt8(1 + $0 % 200) }
    for number in raised { bench.model.raise(number) }
    bench.driver.poll()
    var taken = try bench.endpoint.takeQueries().get()
    var rounds = 0
    while taken.count < raised.count, rounds < 10 {
      rounds += 1
      bench.driver.poll()
      taken += try bench.endpoint.takeQueries().get()
    }
    XCTAssertEqual(taken, raised)
    XCTAssertEqual(bench.model.findings, [])
  }

  func testPollingPausesAcrossSleepAndEndsWithTheDriver() async throws {
    let bench = Bench()
    bench.environment.line = nil
    try await bench.start()
    XCTAssertEqual(bench.environment.polls, [20])
    try await bench.driver.suspend(target: .standby).get()
    XCTAssertEqual(bench.environment.polls, [20, nil])
    // A timer already armed when the system slept fires to no effect.
    bench.model.raise(0x10)
    let before = bench.model.accesses
    bench.driver.poll()
    XCTAssertEqual(bench.model.accesses, before)
    XCTAssertEqual(bench.environment.polls, [20, nil])
    try await bench.driver.resume().get()
    XCTAssertEqual(bench.environment.polls, [20, nil, 20])
    XCTAssertEqual(try bench.endpoint.takeQueries().get(), [0x10])
    try await bench.driver.stop(reason: .unbind).get()
    XCTAssertEqual(bench.environment.polls.last!, nil)
    let stopped = bench.model.accesses
    bench.driver.poll()
    XCTAssertEqual(bench.model.accesses, stopped)
  }

  func testAControllerWithALineIsNeverPolled() async throws {
    var bench = Bench()
    try await bench.start()
    bench.model.raise(0x10)
    XCTAssertTrue(bench.deliver())
    bench.driver.poll()
    try await bench.driver.suspend(target: .standby).get()
    try await bench.driver.resume().get()
    try await bench.driver.stop(reason: .unbind).get()
    XCTAssertEqual(bench.environment.polls, [])
  }

  /// Benchmark: an interrupt costs the same port accesses after any number
  /// of them.
  func testInterruptCostStaysFlat() async throws {
    var bench = Bench()
    try await bench.start()
    let endpoint = try bench.endpoint
    func cost(_ bench: inout Bench) throws -> Int {
      let before = bench.model.accesses
      bench.model.raise(0x10)
      XCTAssertTrue(bench.deliver())
      XCTAssertEqual(try endpoint.takeQueries().get(), [0x10])
      return bench.model.accesses - before
    }
    let first = try cost(&bench)
    for _ in 0..<30_000 { _ = try cost(&bench) }
    XCTAssertEqual(try cost(&bench), first)
    XCTAssertEqual(bench.environment.line?.completions, 30_002)
  }
}

extension Result {
  var failure: Failure? {
    if case .failure(let error) = self { return error }
    return nil
  }
}
