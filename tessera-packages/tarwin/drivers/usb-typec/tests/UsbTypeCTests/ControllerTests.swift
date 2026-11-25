import ACPIPowerDevices
import Synchronization
import TarwinDeviceKit
import UsbTypeC
import UsbTypeCSimulation
import XCTest

final class ControllerTests: XCTestCase {
  func testAChargerPluggedInBeforeStartIsReadWithItsContract() async throws {
    let bench = Bench()
    bench.ppm.attach(0, .charger)
    let controller = try await bench.start()
    XCTAssertEqual(try controller.portCount().get(), 2)
    XCTAssertEqual(bench.node.registered.keys.sorted(), ["UsbTypeC"])

    let port = try bench.port(0)
    let capabilities = try XCTUnwrap(port.capabilities)
    XCTAssertTrue(capabilities.dualRole && capabilities.host && capabilities.device)
    XCTAssertTrue(capabilities.providesPower && capabilities.consumesPower)
    XCTAssertEqual(port.modes.map(\.svid), [UsbTypeCAlternateMode.displayPort, 0x8087])

    let connection = try XCTUnwrap(port.connection)
    XCTAssertTrue(connection.connected)
    XCTAssertEqual(connection.partner, .host)
    XCTAssertEqual(connection.dataRole, .device)
    XCTAssertEqual(connection.powerRole, .sink)
    XCTAssertEqual(connection.powerMode, .powerDelivery)
    XCTAssertEqual(connection.charging, .nominal)
    XCTAssertEqual(connection.sourceCapabilities.count, 4)
    XCTAssertEqual(
      connection.sourceCapabilities[3],
      .programmable(minimumMillivolts: 3300, maximumMillivolts: 21000, milliamperes: 3000))
    XCTAssertEqual(connection.contract, PowerContract(millivolts: 20000, milliamperes: 3250))
    XCTAssertEqual(connection.contract?.milliwatts, 65000)
    let cable = try XCTUnwrap(connection.cable)
    XCTAssertEqual(cable.bitsPerSecond, 480_000_000)
    XCTAssertEqual(cable.milliamperes, 5000)
    XCTAssertEqual(cable.plug, .typeC)
    XCTAssertFalse(cable.active)

    let empty = try XCTUnwrap(try bench.port(1).connection)
    XCTAssertFalse(empty.connected)
    XCTAssertNil(empty.contract)
    refused(controller.reading(port: 2))
    refused(controller.reading(port: -1))
  }

  func testPluggingAndUnpluggingEachArriveAsOneChange() async throws {
    let bench = Bench()
    try await bench.start()
    let before = (bench.environment.changes, try bench.generation(1))
    bench.ppm.attach(1, .dock)
    bench.settle()
    XCTAssertEqual(bench.environment.changes, before.0 + 1)
    XCTAssertEqual(try bench.generation(1), before.1 + 1)
    let connection = try XCTUnwrap(try bench.port(1).connection)
    XCTAssertEqual(connection.partner, .device)
    XCTAssertEqual(connection.dataRole, .host)
    XCTAssertEqual(connection.powerRole, .source)
    // The port is the source: the offers are its own.
    XCTAssertEqual(
      connection.sourceCapabilities,
      [.fixed(millivolts: 5000, milliamperes: 900, flags: [])])
    XCTAssertEqual(connection.contract, PowerContract(millivolts: 5000, milliamperes: 900))
    XCTAssertEqual(connection.partnerModes.map(\.svid), [0xff01, 0x8087, 0x413c])
    XCTAssertNil(connection.activeMode)
    XCTAssertEqual(connection.cable?.active, true)
    XCTAssertEqual(connection.cable?.bitsPerSecond, 10_000_000_000)

    // The other port heard nothing.
    XCTAssertEqual(try bench.port(0).connection?.connected, false)

    bench.ppm.detach(1)
    bench.settle()
    XCTAssertEqual(bench.environment.changes, before.0 + 2)
    XCTAssertEqual(try bench.port(1).connection, UsbTypeCConnection())

    // Nothing new: asking again changes nothing and wakes nobody.
    try XCTUnwrap(bench.driver.controller).refresh(port: 1).get()
    bench.settle()
    XCTAssertEqual(bench.environment.changes, before.0 + 2)
  }

  func testACapabilityListLongerThanOneAnswerIsReadWhole() async throws {
    let bench = Bench()
    try await bench.start()
    var charger = SimulatedPartner.charger
    charger.sourceCapabilities = (1...7).map { Offer.fixed(5000 * $0, 3000) }
    charger.request = Offer.request(6, 2000)
    bench.ppm.attach(0, charger)
    bench.settle()
    let connection = try XCTUnwrap(try bench.port(0).connection)
    XCTAssertEqual(connection.sourceCapabilities.count, 7)
    XCTAssertEqual(connection.contract, PowerContract(millivolts: 30000, milliamperes: 2000))
  }

  func testAChargerWithoutPowerDeliveryGivesWhatItsPullUpSays() async throws {
    let bench = Bench()
    try await bench.start()
    var charger = SimulatedPartner()
    charger.powerMode = 5
    bench.ppm.attach(0, charger)
    bench.settle()
    let connection = try XCTUnwrap(try bench.port(0).connection)
    XCTAssertEqual(connection.powerMode, .typeC3000)
    XCTAssertEqual(connection.contract, PowerContract(millivolts: 5000, milliamperes: 3000))
    XCTAssertEqual(bench.ppm.count(.getPowerObjects), 0)
  }

  func testAControllerWithoutDetailsIsNotAskedForThem() async throws {
    let bench = Bench(features: 0)
    bench.ppm.attach(0, .charger)
    try await bench.start()
    let port = try bench.port(0)
    XCTAssertEqual(port.connection?.connected, true)
    XCTAssertEqual(port.connection?.sourceCapabilities, [])
    XCTAssertNil(port.connection?.contract)
    XCTAssertNil(port.connection?.cable)
    XCTAssertEqual(port.modes, [])
    XCTAssertEqual(
      bench.ppm.count(.getPowerObjects) + bench.ppm.count(.getCableProperty)
        + bench.ppm.count(.getAlternateModes), 0)
    refused(bench.driver.controller!.request(.enterMode(index: 0, configuration: 0), port: 0))
  }

  func testRoleSwapsAreAskedOfThePartnerAndTheirEndReported() async throws {
    let bench = Bench()
    bench.ppm.attach(0, .charger)
    let controller = try await bench.start()
    let id = try controller.request(.dataRole(.host), port: 0).get()
    bench.settle()
    var port = try bench.port(0)
    XCTAssertEqual(
      port.lastRequest,
      UsbTypeCRequestRecord(id: id, request: .dataRole(.host), outcome: .completed))
    XCTAssertEqual(port.connection?.dataRole, .host)
    XCTAssertEqual(port.connection?.partner, .device)

    let next = try controller.request(.powerRole(.source), port: 0).get()
    XCTAssertNotEqual(next, id)
    bench.settle()
    port = try bench.port(0)
    XCTAssertEqual(port.lastRequest?.outcome, .completed)
    XCTAssertEqual(port.connection?.powerRole, .source)

    // A partner that will not swap.
    bench.ppm.change(0, 0) { $0.partner?.rejectsSwaps = true }
    _ = try controller.request(.powerRole(.sink), port: 0).get()
    bench.settle()
    port = try bench.port(0)
    XCTAssertEqual(port.lastRequest?.outcome, .refused(.partnerRejectedSwap))
    XCTAssertEqual(port.connection?.powerRole, .source)
    XCTAssertEqual(bench.ppm.count(.getErrorStatus), 1)

    // What the port cannot do or has nobody to do with is refused unasked.
    let asked = bench.ppm.commands
    refused(controller.request(.dataRole(.host), port: 1))
    refused(controller.request(.dataRole(.host), port: 9))
    refused(controller.request(.enterMode(index: 5, configuration: 0), port: 0))
    XCTAssertEqual(bench.ppm.commands, asked)
  }

  func testAPortWithOneRoleIsNotAskedToSwap() async throws {
    let bench = Bench()
    // A device-only port that only takes power.
    bench.ppm.change(0, 0) { $0.capability = [0x22, 0x02] }
    bench.ppm.attach(0, .charger)
    let controller = try await bench.start()
    refused(controller.request(.dataRole(.host), port: 0))
    refused(controller.request(.powerRole(.source), port: 0))
    XCTAssertEqual(bench.ppm.count(.setDataRole) + bench.ppm.count(.setPowerRole), 0)
  }

  func testAlternateModesAreEnteredAndLeft() async throws {
    let bench = Bench()
    bench.ppm.attach(0, .dock)
    let controller = try await bench.start()
    XCTAssertNil(try bench.port(0).connection?.activeMode)
    _ = try controller.request(.enterMode(index: 0, configuration: 0x0c05), port: 0).get()
    bench.settle()
    var port = try bench.port(0)
    XCTAssertEqual(port.lastRequest?.outcome, .completed)
    XCTAssertEqual(
      port.connection?.activeMode,
      UsbTypeCAlternateMode(svid: UsbTypeCAlternateMode.displayPort, description: 0x1c46))
    _ = try controller.request(.exitMode(index: 0), port: 0).get()
    bench.settle()
    port = try bench.port(0)
    XCTAssertEqual(port.lastRequest?.outcome, .completed)
    XCTAssertNil(port.connection?.activeMode)

    _ = try controller.request(.reset(hard: true), port: 0).get()
    bench.settle()
    XCTAssertEqual(try bench.port(0).lastRequest?.outcome, .completed)
    XCTAssertEqual(bench.ppm.count(.connectorReset), 1)
  }

  func testACommandTheControllerLacksEndsAsUnsupported() async throws {
    let bench = Bench()
    bench.ppm.attach(0, .charger)
    let controller = try await bench.start()
    bench.ppm.behaviour.unsupported = [UCSI.Command.setPowerRole.rawValue]
    _ = try controller.request(.powerRole(.source), port: 0).get()
    bench.settle()
    XCTAssertEqual(try bench.port(0).lastRequest?.outcome, .unsupported)
    XCTAssertEqual(try bench.port(0).connection?.powerRole, .sink)
  }

  /// A controller that answers later, through notifications alone, and
  /// says it is busy first.
  func testAControllerThatAnswersLaterIsFollowedByItsNotifications() async throws {
    let bench = Bench()
    bench.ppm.attach(0, .charger)
    bench.ppm.behaviour.deferred = true
    bench.ppm.behaviour.busySteps = 2
    let controller = try await bench.start(settling: false)
    func run() {
      for _ in 0..<2000 {
        if let deadline = bench.environment.deadline, bench.ppm.count(.setNotificationEnable) == 0 {
          // Only the reset is waited for by the clock.
          bench.environment.deadline = nil
          bench.environment.clock = deadline
          bench.driver.deadlinePassed()
        }
        bench.ppm.step()
        bench.deliver()
      }
    }
    run()
    XCTAssertEqual(try bench.port(0).connection?.contract?.milliwatts, 65000)
    XCTAssertEqual(bench.ppm.count(.cancel), 0)
    XCTAssertEqual(bench.node.journal.errors, 0)

    // One request per port at a time.
    _ = try controller.request(.dataRole(.host), port: 0).get()
    XCTAssertEqual(try bench.port(0).lastRequest?.outcome, .pending)
    refused(controller.request(.powerRole(.source), port: 0))
    run()
    XCTAssertEqual(try bench.port(0).lastRequest?.outcome, .completed)
    XCTAssertEqual(try bench.port(0).connection?.dataRole, .host)
    XCTAssertEqual(bench.ppm.count(.setPowerRole), 0)

    // A change on the other port while the first is being read.
    bench.ppm.attach(1, .dock)
    bench.ppm.detach(0)
    run()
    XCTAssertEqual(try bench.port(0).connection?.connected, false)
    XCTAssertEqual(try bench.port(1).connection?.partner, .device)
  }

  func testACommandThatStaysBusyIsCancelledAndEndsAsTimedOut() async throws {
    let bench = Bench()
    bench.ppm.attach(0, .charger)
    let controller = try await bench.start()
    bench.ppm.behaviour.deferred = true
    bench.ppm.behaviour.busySteps = .max
    _ = try controller.request(.powerRole(.source), port: 0).get()
    bench.ppm.step()
    bench.deliver()
    XCTAssertEqual(try bench.port(0).lastRequest?.outcome, .pending)
    bench.ppm.behaviour.deferred = false
    bench.settle()
    XCTAssertEqual(bench.ppm.count(.cancel), 1)
    XCTAssertEqual(try bench.port(0).lastRequest?.outcome, .timedOut)
    // The controller is still in use.
    XCTAssertEqual(try bench.port(0).connection?.connected, true)
    _ = try controller.request(.powerRole(.source), port: 0).get()
    bench.settle()
    XCTAssertEqual(try bench.port(0).lastRequest?.outcome, .completed)
  }

  func testAControllerThatStopsAnsweringIsResetThenGivenUpOn() async throws {
    let bench = Bench()
    bench.ppm.attach(0, .charger)
    let controller = try await bench.start()
    let resets = bench.ppm.count(.reset)
    bench.ppm.behaviour.silent = true
    _ = try controller.request(.powerRole(.source), port: 0).get()
    bench.settle()
    XCTAssertGreaterThan(bench.ppm.count(.reset), resets)
    XCTAssertNil(bench.environment.deadline)
    // Unknown, never as it last was.
    let port = try bench.port(0)
    XCTAssertNil(port.connection)
    XCTAssertEqual(port.lastRequest?.outcome, .cancelled)
    refused(controller.request(.powerRole(.source), port: 0))
    XCTAssertGreaterThan(bench.node.journal.errors, 0)
    let silentCommands = bench.ppm.commands
    bench.settle()
    XCTAssertEqual(bench.ppm.commands, silentCommands)

    // Asking is how it is tried again.
    bench.ppm.behaviour.silent = false
    try controller.refresh(port: 0).get()
    bench.settle()
    XCTAssertEqual(try bench.port(0).connection?.contract?.milliwatts, 65000)
  }

  /// A deadline that is called before its time is set again, so the wait
  /// it stood for still ends.
  func testADeadlineCalledEarlyIsSetAgain() async throws {
    let bench = Bench()
    bench.ppm.attach(0, .charger)
    let controller = try await bench.start()
    bench.ppm.behaviour.silent = true
    _ = try controller.request(.powerRole(.source), port: 0).get()
    XCTAssertNotNil(bench.environment.deadline)
    bench.environment.deadline = nil
    bench.driver.deadlinePassed()
    XCTAssertNotNil(bench.environment.deadline)
    XCTAssertEqual(try bench.port(0).lastRequest?.outcome, .pending)
    bench.ppm.behaviour.silent = false
    bench.settle()
    XCTAssertEqual(try bench.port(0).lastRequest?.outcome, .timedOut)
  }

  func testAResetThatNeverCompletesLeavesTheControllerUnknown() async throws {
    let bench = Bench()
    bench.ppm.behaviour.resetHangs = true
    let controller = try await bench.start()
    XCTAssertEqual(try controller.portCount().get(), 0)
    XCTAssertEqual(bench.ppm.count(.setNotificationEnable), 0)
    XCTAssertNil(bench.environment.deadline)
    refused(controller.request(.reset(hard: false), port: 0))
    XCTAssertTrue(bench.driver.diagnostics(topic: "state").contains("failed"))
  }

  func testAMachineWithoutUCSIFails() async throws {
    let bench = Bench()
    XCTAssertTrue(bench.ppm.write(offset: 0, [0, 0]))
    let controller = try await bench.start()
    XCTAssertEqual(try controller.portCount().get(), 0)
    XCTAssertEqual(bench.ppm.commands, 0)
  }

  func testSleepForgetsAndResumeReadsAgain() async throws {
    let bench = Bench()
    bench.ppm.attach(0, .charger)
    let controller = try await bench.start()
    refused(await bench.driver.suspend(target: .on))
    try await bench.driver.suspend(target: .off).get()
    XCTAssertNil(try bench.port(0).connection)
    refused(controller.request(.powerRole(.source), port: 0))
    refused(controller.refresh(port: 0))
    // Things change while the machine sleeps, and firmware says so.
    bench.ppm.detach(0)
    bench.ppm.attach(1, .dock)
    let asleep = bench.ppm.commands
    bench.settle()
    XCTAssertEqual(bench.ppm.commands, asleep)

    try await bench.driver.resume().get()
    bench.settle()
    XCTAssertEqual(try bench.port(0).connection?.connected, false)
    XCTAssertEqual(try bench.port(1).connection?.partner, .device)
    refused(await bench.driver.resume())
  }

  func testAStoppedDriverAnswersNothing() async throws {
    let bench = Bench()
    let controller = try await bench.start()
    refused(await bench.driver.start(context: DriverContext(backend: bench.node), restart: nil))
    try await bench.driver.stop(reason: .removed).get()
    XCTAssertEqual(controller.reading(port: 0), .failure(.deviceRemoved))
    XCTAssertEqual(controller.portCount(), .failure(.deviceRemoved))
    refused(controller.refresh(port: 0))
    refused(controller.request(.reset(hard: false), port: 0))
    bench.ppm.attach(0, .charger)
    let stopped = bench.ppm.commands
    bench.settle()
    XCTAssertEqual(bench.ppm.commands, stopped)
    XCTAssertNil(bench.environment.deadline)
  }

  func testOnlyAUCSINodeWithASlotIsDriven() async throws {
    let other = Manager(properties: ["acpi.hid": .string("PNP0C0A")])
    let environment = Environment()
    let driver = UCSIDriver(environment: environment)
    guard case .decline = await driver.probe(node: other.info) else { return XCTFail() }
    refused(await driver.start(context: DriverContext(backend: other), restart: nil))

    let bench = Bench()
    guard case .accept = await bench.driver.probe(node: bench.node.info) else { return XCTFail() }
    let byCompatible = Manager(properties: [
      "acpi.hid": .string("VEND0001"), "acpi.cid": .string("PNP0CA0"),
    ])
    guard case .accept = await bench.driver.probe(node: byCompatible.info) else {
      return XCTFail()
    }
    bench.node.hasSlot = false
    refused(await bench.driver.start(context: DriverContext(backend: bench.node), restart: nil))
    bench.node.hasSlot = true
    bench.node.refuseRegistration = true
    refused(await bench.driver.start(context: DriverContext(backend: bench.node), restart: nil))
    XCTAssertNil(bench.driver.controller)
    XCTAssertEqual(bench.ppm.commands, 0)
  }

  /// A mailbox that says anything at all: the driver neither traps nor
  /// reports a port it was not told of.
  func testAMailboxOfNoiseIsSurvived() async throws {
    final class Noise: UCSIMailbox {
      let inner: SimulatedPolicyManager
      let seed: Mutex<UInt64>
      init(inner: SimulatedPolicyManager, seed: UInt64) {
        self.inner = inner
        self.seed = Mutex(seed)
      }
      func next() -> UInt64 {
        seed.withLock { seed in
          seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
          return seed >> 24
        }
      }
      func refresh() -> Result<Void, DriverError> { .success(()) }
      func load(offset: Int, count: Int) -> Result<[UInt8], DriverError> {
        inner.load(offset: offset, count: count).map { bytes in
          var bytes = bytes
          // The version is left alone so that the driver gets going; a
          // third of the reads are what the manager really said.
          guard next() % 3 != 0 else { return bytes }
          for index in 4..<bytes.count { bytes[index] = UInt8(truncatingIfNeeded: next()) }
          return bytes
        }
      }
      func store(offset: Int, _ bytes: [UInt8]) -> Result<Void, DriverError> {
        inner.store(offset: offset, bytes)
      }
      func commit() -> Result<Void, DriverError> { inner.commit() }
    }
    for seed in 1...40 as ClosedRange<UInt64> {
      let bench = Bench(ports: 3)
      bench.ppm.attach(0, .charger)
      bench.ppm.attach(2, .dock)
      bench.environment.mailboxes[bench.node.slotHandle] = Noise(
        inner: bench.ppm, seed: seed)
      let controller = try await bench.start(settling: false)
      for round in 0..<300 {
        if round % 3 == 0 { bench.driver.notified(UCSI.notification) }
        if let deadline = bench.environment.deadline {
          bench.environment.deadline = nil
          bench.environment.clock = max(bench.environment.clock, deadline)
          bench.driver.deadlinePassed()
        }
        if round % 50 == 7 { _ = controller.request(.dataRole(.host), port: round % 3) }
        if round % 70 == 9 { _ = controller.refresh(port: round % 4) }
      }
      let count = try controller.portCount().get()
      XCTAssertLessThanOrEqual(count, 127)
      for port in 0..<count { _ = try controller.reading(port: port).get() }
    }
  }

  func testAChangeOnAConnectorTheControllerDoesNotHaveIsIgnored() async throws {
    let bench = Bench()
    try await bench.start()
    let asked = bench.ppm.commands
    // CCI names connector 100.
    XCTAssertTrue(bench.ppm.write(offset: 4, [200, 0, 0, 0]))
    bench.driver.notified(UCSI.notification)
    bench.driver.notified(0x81)
    bench.settle()
    XCTAssertEqual(bench.ppm.commands, asked)
  }
}
