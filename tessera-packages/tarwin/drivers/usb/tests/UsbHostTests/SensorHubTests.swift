import HIDInput
import HIDSensors
import HIDSensorsSimulation
import TarwinDeviceKit
import TarwinIPC
import UsbHost
import UsbHostDriver
import UsbSimulation
import XCTest

/// A HID sensor hub on the simulated bus: one interface of class 3 whose
/// report descriptor is of the Sensors page. It holds feature reports as
/// a hub does and hands out the input reports the test queued.
final class SimulatedSensorHub: SimulatedUsbDevice {
  let descriptor = SensorHubFixture.hub(wake: true)
  var features = SensorHubFixture.featureDefaults
  var reports: [[UInt8]] = []
  /// Feature reports written to the device.
  private(set) var writes = 0

  init() {
    let count = descriptor.count
    let hid: [UInt8] = [9, 0x21, 0x11, 0x01, 0, 1, 0x22, UInt8(count & 0xff), UInt8(count >> 8)]
    super.init(
      speed: .full,
      configurations: [
        SimulatedConfiguration(
          attributes: 0xa0, maxPower: 50,
          interfaces: [
            SimulatedInterface(
              number: 0, classCode: 3, subclass: 0, interfaceProtocol: 0,
              endpoints: [SimulatedEndpoint(address: 0x81, attributes: 3, maxPacket: 16, interval: 4)],
              extra: hid)
          ])
      ], usbVersion: 0x0200)
    product = 0x0020
  }

  /// A sensor has a sample; a suspended hub armed for it wakes the bus.
  func sample(_ report: [UInt8]) {
    reports.append(report)
    signalWake()
  }

  override func reset() {
    super.reset()
    features = SensorHubFixture.featureDefaults
  }

  override func classRequest(_ setup: SimulatedSetup, _ data: [UInt8]) -> SimulatedResponse? {
    let id = UInt8(setup.value & 0xff)
    switch (setup.requestType, setup.request) {
    case (0x81, 6) where setup.value >> 8 == 0x22: return .data(descriptor)
    case (0xa1, 1) where setup.value >> 8 == 3:
      guard let report = features[id] else { return .stall }
      return .data(Array(report.prefix(Int(setup.length))))
    case (0x21, 9) where setup.value >> 8 == 3:
      guard let held = features[id], held.count == data.count else { return .stall }
      features[id] = SensorHubFixture.held(reportID: id, data)
      writes += 1
      return .ack
    default: return nil
    }
  }
  override func input(endpoint: UInt8, length: Int, stream: UInt16) -> SimulatedResponse {
    guard endpoint == 0x81 else { return .silent }
    return reports.isEmpty ? .nak : .data(reports.removeFirst())
  }

  var reporting: UInt8 { features[SensorHubFixture.accelerometerReport]![1] }
  var power: UInt8 { features[SensorHubFixture.accelerometerReport]![2] }
  var intervalMilliseconds: Int {
    let report = features[SensorHubFixture.accelerometerReport]!
    return (0..<4).reduce(0) { $0 | Int(report[3 + $1]) << (8 * $1) }
  }
  var lightReporting: UInt8 { features[SensorHubFixture.lightReport]![1] }
}

/// The xHCI driver, as DeviceKit runs it, with a sensor hub on its bus:
/// the hub's interface goes to the sensor service, not the input service.
final class SensorHubTests: XCTestCase {
  /// The sensor service's end of one hub's ring.
  final class Samples {
    let memory = RingMemory()
    var consumer: RingEndpoint
    /// Records on the ring that were not samples.
    var strays = 0
    init() { consumer = RingEndpoint(fresh: memory.view, completion: false, producer: false)! }
    func writer(hub: UInt16) -> SensorSampleWriter {
      SensorSampleWriter(
        ring: RingEndpoint(fresh: memory.view, completion: false, producer: true)!, hub: hub)
    }
    func take() -> [SensorSample] {
      var found: [SensorSample] = []
      var record = RingRecord()
      while case .transferred = consumer.pop(into: &record) {
        if let sample = SensorSample(record) { found.append(sample) } else { strays += 1 }
      }
      return found
    }
  }

  final class Environment: UsbHostEnvironment, @unchecked Sendable {
    let model: SimulatedXHCI
    let line = DriverTests.Line()
    var inputs: [DriverTests.Stream] = []
    /// Every ring the driver asked for for a hub, oldest first.
    var samples: [Samples] = []
    var inputSignals = 0
    var sensorSignals = 0
    var refuseSensorStreams = false

    init(model: SimulatedXHCI) { self.model = model }
    func registers(_ slot: DeviceSlotHandle) -> Result<any MmioRegisterBackend, DriverError> {
      .success(model)
    }
    func memory(_ slot: DeviceSlotHandle) -> Result<any UsbDmaMemory, DriverError> { .success(model) }
    func interrupt(_ slot: DeviceSlotHandle) -> Result<InterruptSource, DriverError> {
      .success(InterruptSource(interrupt: InterruptHandle(rawValue: 5)!, backend: line))
    }
    func delay() -> any UsbDelay { model }
    func monotonicNanoseconds() -> UInt64 {
      // The system clock need not share the controller frame counter's epoch.
      5_000_000_000_000 + model.clock.microseconds * 1000
    }
    func inputStream(device: UsbDeviceInfo, interface: UInt8) throws(DriverError)
      -> InputReportWriter
    {
      let stream = DriverTests.Stream()
      inputs.append(stream)
      return stream.memory.writer(device: UInt16(device.slot))
    }
    func signalInput(slot: UInt8, interface: UInt8) { inputSignals += 1 }
    func sensorStream(device: UsbDeviceInfo, interface: UInt8) throws(DriverError)
      -> SensorSampleWriter
    {
      if refuseSensorStreams { throw .outOfMemory }
      let stream = Samples()
      samples.append(stream)
      return stream.writer(hub: UInt16(device.slot))
    }
    func signalSensors(slot: UInt8, interface: UInt8) { sensorSignals += 1 }
    func signalClient(session: UInt16) {}
  }

  private struct Bench {
    let model = SimulatedXHCI()
    let hub = SimulatedSensorHub()
    let environment: Environment
    let manager = DriverTests.Manager()
    let driver: XHCIHostDriver

    init(plug: (SimulatedXHCI, SimulatedSensorHub) -> Void = { $0.attach($1, port: 1) }) {
      plug(model, hub)
      environment = Environment(model: model)
      driver = XHCIHostDriver(environment: environment, port: 70, key: 71)
    }
    func start() async throws {
      try await driver.start(context: DriverContext(backend: manager), restart: nil).get()
      settle()
    }
    /// Lets time pass, delivering the controller's interrupt as the kernel
    /// would: once per raised line, not again until it is completed.
    func settle(_ milliseconds: Int = 40) {
      for _ in 0..<milliseconds {
        model.advance(microseconds: 1000)
        guard model.interruptAsserted else { continue }
        let before = environment.line.completions
        driver.interruptDelivered()
        if environment.line.completions == before { return }
      }
    }
    var node: NodeHandle? { manager.nodes(family: SensorsFamily.familyName).first }
    func endpoint() throws -> any SensorHubEndpoint {
      try XCTUnwrap(manager.endpoints[try XCTUnwrap(node)] as? any SensorHubEndpoint)
    }
    func samples() throws -> Samples { try XCTUnwrap(environment.samples.last) }
  }

  func testAHubOnTheBusIsServedToTheSensorService() async throws {
    let keyboard = SimulatedKeyboard()
    let bench = Bench { model, hub in
      model.attach(hub, port: 1)
      model.attach(keyboard, port: 2)
    }
    try await bench.start()
    // One interface each: the keyboard's goes to the input service, the
    // hub's to the sensor service, and neither device is offered whole.
    XCTAssertEqual(bench.manager.nodes(family: InputFamily.familyName).count, 1)
    XCTAssertEqual(bench.manager.nodes(family: SensorsFamily.familyName).count, 1)
    XCTAssertTrue(bench.manager.nodes(family: "UsbDevice").isEmpty)
    XCTAssertEqual(bench.environment.inputs.count, 1)
    XCTAssertEqual(bench.environment.samples.count, 1)
    let node = try XCTUnwrap(bench.node)
    XCTAssertEqual(bench.manager.children[node]?.properties["hid.usagePage"], .u64(0x20))
    XCTAssertTrue(XHCIHostDriver.manifestEntry.familiesOffered.contains(SensorsFamily.familyName))

    let endpoint = try bench.endpoint()
    XCTAssertEqual(endpoint.sensors.map(\.kind), [.accelerometer, .ambientLight, .rotationVector])
    // What the firmware left reporting is off until the service asks.
    XCTAssertEqual(bench.hub.reporting, 0)
    XCTAssertEqual(bench.hub.lightReporting, 0)
    let stream = try bench.samples()
    bench.hub.sample(SensorHubFixture.acceleration(100, 0, 0))
    bench.settle()
    XCTAssertEqual(stream.take().count, 0)
    XCTAssertTrue(bench.hub.reports.isEmpty)  // it was read all the same

    let setting = try endpoint.configure(sensor: 0, SensorRequest(rateHz: 50)).get()
    XCTAssertTrue(setting.enabled)
    XCTAssertEqual(setting.intervalMicroseconds, 20_000)
    XCTAssertEqual(try endpoint.setting(sensor: 0).get(), setting)
    XCTAssertEqual(bench.hub.intervalMilliseconds, 20)
    XCTAssertThrowsError(try endpoint.configure(sensor: 9, SensorRequest(rateHz: 1)).get())

    bench.hub.sample(SensorHubFixture.acceleration(100, 0, -250, milliseconds: 20))
    bench.hub.sample(SensorHubFixture.illuminance(3000))  // not asked for
    XCTAssertEqual(bench.environment.inputs.first?.events().count, 0)  // the input service sleeps
    keyboard.press(4)
    bench.settle()
    let samples = stream.take()
    XCTAssertEqual(samples.map(\.kind), [.accelerometer])
    XCTAssertGreaterThanOrEqual(samples.first?.timestampNanoseconds ?? 0, 5_000_000_000_000)
    let values = samples.first?.values ?? []
    XCTAssertEqual(values.count, 3)
    if values.count == 3 {
      XCTAssertEqual(values[0], 9.80665, accuracy: 1e-4)
      XCTAssertEqual(values[2], -2.5 * 9.80665, accuracy: 1e-4)
    }
    XCTAssertEqual(stream.strays, 0)
    XCTAssertEqual(bench.environment.sensorSignals, 1)
    // The key went to the other service, on the other ring, stamped on the
    // same monotonic clock rather than the controller's frame clock.
    let keyEvents = bench.environment.inputs.first?.events() ?? []
    XCTAssertEqual(keyEvents.count, 2)
    XCTAssertTrue(keyEvents.allSatisfy { $0.timestampNanoseconds >= 5_000_000_000_000 })
    XCTAssertGreaterThan(bench.environment.inputSignals, 0)
    XCTAssertFalse(bench.model.interruptAsserted)
    XCTAssertEqual(bench.model.findings, [])
    XCTAssertEqual(bench.hub.protocolErrors, [])
  }

  func testAHubWithoutARingIsLeftForAnotherDriver() async throws {
    let bench = Bench()
    bench.environment.refuseSensorStreams = true
    try await bench.start()
    XCTAssertNil(bench.node)
    XCTAssertTrue(bench.environment.inputs.isEmpty)
    // The interface is published and offered as any unbound one is.
    XCTAssertEqual(bench.manager.nodes(family: "UsbDevice").count, 2)
    XCTAssertEqual(bench.model.findings, [])
  }

  func testAnUnpluggedHubAnswersSoAndAReturningOneStartsOff() async throws {
    let bench = Bench()
    try await bench.start()
    let endpoint = try bench.endpoint()
    let first = try XCTUnwrap(bench.node)
    _ = try endpoint.configure(sensor: 0, SensorRequest(rateHz: 50)).get()

    bench.model.detach(port: 1)
    bench.settle()
    XCTAssertNil(bench.manager.children[first])
    XCTAssertThrowsError(try endpoint.configure(sensor: 0, SensorRequest(rateHz: 10)).get()) {
      XCTAssertEqual($0 as? DriverError, .deviceRemoved)
    }
    XCTAssertThrowsError(try endpoint.setting(sensor: 0).get())

    bench.model.attach(bench.hub, port: 1)
    bench.settle(400)
    let again = try bench.endpoint()
    XCTAssertEqual(bench.environment.samples.count, 2)
    XCTAssertFalse(try again.setting(sensor: 0).get().enabled)
    XCTAssertEqual(bench.hub.reporting, 0)
    // The old endpoint is the old device's: it stays refused.
    XCTAssertThrowsError(try endpoint.setting(sensor: 0).get())
    XCTAssertEqual(bench.model.findings, [])
  }

  func testSleepSwitchesSensorsOffAndResumePutsThemBack() async throws {
    let bench = Bench()
    try await bench.start()
    let endpoint = try bench.endpoint()
    _ = try endpoint.configure(sensor: 0, SensorRequest(rateHz: 50)).get()
    _ = try endpoint.configure(sensor: 1, SensorRequest(rateHz: 1)).get()
    let stream = try bench.samples()

    try await bench.driver.suspend(target: .standby).get()
    XCTAssertTrue(bench.hub.suspended)
    XCTAssertEqual(bench.hub.reporting, 0)
    XCTAssertEqual(bench.hub.lightReporting, 0)
    let writes = bench.hub.writes
    XCTAssertThrowsError(try endpoint.configure(sensor: 0, SensorRequest(rateHz: 10)).get())
    XCTAssertEqual(bench.hub.writes, writes)

    try await bench.driver.resume().get()
    bench.settle()
    XCTAssertFalse(bench.hub.suspended)
    XCTAssertNotEqual(bench.hub.reporting, 0)
    XCTAssertEqual(bench.hub.intervalMilliseconds, 20)
    XCTAssertNotEqual(bench.hub.lightReporting, 0)
    bench.hub.sample(SensorHubFixture.illuminance(1234))
    bench.settle()
    let samples = stream.take()
    XCTAssertEqual(samples.map(\.kind), [.ambientLight])
    XCTAssertEqual(samples.first?.values.first ?? 0, 123.4, accuracy: 1e-3)
    XCTAssertEqual(bench.model.findings, [])
    XCTAssertEqual(bench.hub.protocolErrors, [])
  }

  func testAWakeSensorWakesTheSystemAndItsSampleIsServedOnResume() async throws {
    let bench = Bench()
    try await bench.start()
    let endpoint = try bench.endpoint()
    _ = try endpoint.configure(sensor: 0, SensorRequest(rateHz: 10, wake: true)).get()
    _ = try endpoint.configure(sensor: 1, SensorRequest(rateHz: 1)).get()
    let awake = (reporting: bench.hub.reporting, power: bench.hub.power)
    let stream = try bench.samples()

    try await bench.driver.suspend(target: .standby).get()
    // The accelerometer still reports, in the power state that lets it
    // wake the system; the light sensor is off; the device is armed.
    XCTAssertTrue(bench.hub.suspended)
    XCTAssertTrue(bench.hub.remoteWakeArmed)
    XCTAssertNotEqual(bench.hub.reporting, 0)
    XCTAssertNotEqual(bench.hub.power, awake.power)
    XCTAssertEqual(bench.hub.lightReporting, 0)
    XCTAssertFalse(bench.model.wakeAsserted)

    bench.hub.sample(SensorHubFixture.acceleration(0, 0, 100))
    XCTAssertTrue(bench.model.wakeAsserted)
    XCTAssertEqual(stream.take().count, 0)

    try await bench.driver.resume().get()
    bench.settle()
    XCTAssertEqual(stream.take().map(\.kind), [.accelerometer])
    XCTAssertEqual(bench.hub.reporting, awake.reporting)
    XCTAssertEqual(bench.hub.power, awake.power)
    XCTAssertNotEqual(bench.hub.lightReporting, 0)
    XCTAssertEqual(bench.model.findings, [])
    XCTAssertEqual(bench.hub.protocolErrors, [])
  }

  func testAControllerThatLostPowerBringsTheHubBackOff() async throws {
    let bench = Bench()
    try await bench.start()
    _ = try bench.endpoint().configure(sensor: 0, SensorRequest(rateHz: 50)).get()
    let old = try bench.endpoint()
    try await bench.driver.suspend(target: .off).get()
    bench.model.losePower()
    try await bench.driver.resume().get()
    bench.settle(400)
    // The bus was enumerated again: the hub is a new device with nothing
    // asked of it, and the sensor service is told so by the old one going.
    XCTAssertThrowsError(try old.setting(sensor: 0).get())
    XCTAssertFalse(try bench.endpoint().setting(sensor: 0).get().enabled)
    XCTAssertEqual(bench.hub.reporting, 0)
    XCTAssertEqual(bench.environment.samples.count, 2)
  }

  func testStoppingSwitchesTheSensorsOff() async throws {
    let bench = Bench()
    try await bench.start()
    let endpoint = try bench.endpoint()
    _ = try endpoint.configure(sensor: 0, SensorRequest(rateHz: 50)).get()
    XCTAssertNotEqual(bench.hub.reporting, 0)
    try await bench.driver.stop(reason: .unbind).get()
    XCTAssertEqual(bench.hub.reporting, 0)
    XCTAssertNil(bench.node)
    XCTAssertThrowsError(try endpoint.configure(sensor: 0, SensorRequest(rateHz: 50)).get())
    XCTAssertEqual(bench.model.findings, [])
  }

  /// A hub whose answers are damaged: the driver neither traps nor puts
  /// anything on the sensor service's ring that is not a sample.
  func testAHubThatLiesNeverPutsANonSampleOnTheRing() async throws {
    for seed in 0..<24 {
      let bench = Bench()
      var state = UInt64(seed) &* 0x9e37_79b9_7f4a_7c15 | 1
      func next() -> UInt64 {
        state ^= state << 13
        state ^= state >> 7
        state ^= state << 17
        return state
      }
      var live = false
      bench.hub.tamper = { response in
        guard live, case .data(var bytes) = response else { return response }
        for index in bytes.indices where next() % 6 == 0 {
          bytes[index] = UInt8(truncatingIfNeeded: next())
        }
        return .data(bytes)
      }
      // Enumeration is the bus's affair and has its own fuzzing; here the
      // device starts lying once it has an address.
      live = seed % 2 == 0
      try? await bench.start()
      live = true
      let endpoint = bench.node.flatMap { bench.manager.endpoints[$0] as? any SensorHubEndpoint }
      for index in endpoint?.sensors.indices ?? 0..<0 {
        _ = endpoint?.configure(sensor: index, SensorRequest(rateHz: 50))
      }
      for round in 0..<40 {
        bench.hub.sample(SensorHubFixture.acceleration(round, -round, 7, milliseconds: round))
        bench.hub.sample(SensorHubFixture.illuminance(round))
        bench.settle(8)
        for stream in bench.environment.samples {
          _ = stream.take()
          XCTAssertEqual(stream.strays, 0, "seed \(seed)")
        }
      }
      _ = await bench.driver.stop(reason: .unbind)
    }
  }

  // MARK: Cost

  /// A sample costs the same after many thousands of others.
  func testSampleCostStaysFlat() async throws {
    let bench = Bench()
    try await bench.start()
    _ = try bench.endpoint().configure(sensor: 0, SensorRequest(rateHz: 250)).get()
    let stream = try bench.samples()
    let clock = ContinuousClock()
    func batch(_ count: Int) -> (samples: Int, accesses: Int, time: Duration) {
      var delivered = 0
      let before = bench.model.eventCount
      var spent = Duration.zero
      for index in 0..<count {
        bench.hub.sample(SensorHubFixture.acceleration(index % 1000, 7, -3, milliseconds: index * 4))
        bench.model.advance(microseconds: 4000)
        spent += clock.measure { bench.driver.interruptDelivered() }
        delivered += stream.take().count
      }
      return (delivered, bench.model.eventCount - before, spent)
    }
    let early = batch(1000)
    let middle = batch(20_000)
    let late = batch(1000)
    XCTAssertEqual(early.samples, 1000)
    XCTAssertEqual(middle.samples, 20_000)
    XCTAssertEqual(late.samples, 1000)
    // The controller reported one event per sample, late as early.
    XCTAssertEqual(late.accesses, early.accesses)
    XCTAssertEqual(bench.model.findings, [])
    print(
      "a sensor sample through the xHCI driver: \(late.time / 1000) each",
      "(\(early.time / 1000) early) over 22000 samples")
  }
}
