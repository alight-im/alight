import AppKit
import HostedDeviceWire
import IOKit.ps
import IOKit.pwr_mgt
import MacPowerWire
@testable import MacPowerHost
import MacPowerDriver
import TarwinPower
import TarwinArchHosted
import XCTest

final class PowerTests: XCTestCase {
  func testThermalMappingAndTimeConversion() {
    let values: [ProcessInfo.ThermalState] = [.nominal,.fair,.serious,.critical]
    let expected: [ThermalBand] = [.nominal,.fair,.serious,.critical]
    for (index,value) in values.enumerated() {
      XCTAssertEqual(MacPowerHost.thermalRawValue(value), UInt32(index))
      XCTAssertEqual(MacPowerDriver.thermalBand(rawValue: UInt32(index)), expected[index])
    }
    XCTAssertNil(MacPowerDriver.thermalBand(rawValue: 4))
    XCTAssertEqual(MacPowerHost.nanoseconds(minutes: 2), 120_000_000_000)
    XCTAssertEqual(MacPowerHost.nanoseconds(minutes: -1), 0)
    XCTAssertEqual(MacPowerHost.nanoseconds(minutes: Int.max), 0)
  }
  func testIOPSSourceChargeStateAndEstimateValidity() throws {
    var description: [String: Any] = [
      kIOPSTypeKey: kIOPSInternalBatteryType,
      kIOPSIsPresentKey: true,
      kIOPSPowerSourceStateKey: kIOPSACPowerValue,
      kIOPSIsChargingKey: false,
      kIOPSIsChargedKey: true,
      kIOPSCurrentCapacityKey: 96,
      kIOPSMaxCapacityKey: 100,
      kIOPSTimeToEmptyKey: 73,
      kIOPSTimeToFullChargeKey: 42,
    ]
    let charged = try XCTUnwrap(MacPowerHost.sourceSample(id: 2, description: description))
    XCTAssertEqual(charged.kind, .battery)
    XCTAssertEqual(charged.percent, 96)
    XCTAssertTrue(charged.full)
    XCTAssertEqual(charged.timeToEmpty, 0)
    XCTAssertEqual(charged.timeToFull, 0)

    description[kIOPSPowerSourceStateKey] = kIOPSBatteryPowerValue
    description[kIOPSIsChargedKey] = false
    let discharging = try XCTUnwrap(MacPowerHost.sourceSample(id: 2, description: description))
    XCTAssertFalse(discharging.full)
    XCTAssertEqual(discharging.timeToEmpty, 4_380_000_000_000)
    XCTAssertEqual(discharging.timeToFull, 0)

    description[kIOPSPowerSourceStateKey] = kIOPSACPowerValue
    description[kIOPSIsChargingKey] = true
    let charging = try XCTUnwrap(MacPowerHost.sourceSample(id: 2, description: description))
    XCTAssertEqual(charging.timeToEmpty, 0)
    XCTAssertEqual(charging.timeToFull, 2_520_000_000_000)

    description[kIOPSTypeKey] = "Battery"
    XCTAssertNil(MacPowerHost.sourceSample(id: 2, description: description))
  }
  func testElectricalPowerDrawMeasurement() throws {
    XCTAssertEqual(MacPowerHost.milliwatts(currentMilliamps: -2500, voltageMillivolts: 12000), 30_000)
    XCTAssertEqual(MacPowerHost.milliwatts(currentMilliamps: 2500, voltageMillivolts: 12000), 30_000)
    XCTAssertEqual(MacPowerHost.milliwatts(currentMilliamps: 0, voltageMillivolts: 12000), 0)
    XCTAssertEqual(MacPowerHost.milliwatts(currentMilliamps: -2500, voltageMillivolts: 0), 0)
    XCTAssertEqual(MacPowerHost.milliwatts(currentMilliamps: nil, voltageMillivolts: 12000), 0)
    XCTAssertEqual(MacPowerHost.milliwatts(currentMilliamps: Int64.max - 1, voltageMillivolts: Int64.max - 1), .max)
    var description: [String: Any] = [
      kIOPSTypeKey: kIOPSInternalBatteryType,
      kIOPSIsPresentKey: true,
      kIOPSPowerSourceStateKey: kIOPSBatteryPowerValue,
      kIOPSIsChargingKey: false,
      kIOPSCurrentCapacityKey: 50,
      kIOPSMaxCapacityKey: 100,
      "Current": -1500,
      "Voltage": 11800,
    ]
    let discharging = try XCTUnwrap(MacPowerHost.sourceSample(id: 1, description: description))
    XCTAssertEqual(discharging.drawMilliwatts, 17_700)
    description["Current"] = nil
    description["Amperage"] = -1500
    XCTAssertEqual(MacPowerHost.sourceSample(id: 1, description: description)?.drawMilliwatts, 17_700)
    description["Amperage"] = nil
    XCTAssertEqual(MacPowerHost.sourceSample(id: 1, description: description)?.drawMilliwatts, 0)
  }
  func testSourceCodecDrawRoundTripAndReservedRejection() throws {
    let sample = PowerSourceSample(id: 3, kind: .ups, percent: 88, online: false, charging: false,
      timeToEmpty: 900_000_000_000, drawMilliwatts: 42_000)!
    var storage = [UInt8](repeating: 0, count: PowerSourceSample.recordSize)
    storage.withUnsafeMutableBytes { sample.encode(into: $0) }
    let decoded = try storage.withUnsafeBytes { try XCTUnwrap(PowerSourceSample($0)) }
    XCTAssertEqual(decoded, sample)
    storage[36] = 1
    storage.withUnsafeBytes { XCTAssertNil(PowerSourceSample($0)) }
    storage[36] = 0
  }
  @MainActor func testPublicationAndNotificationFrames() {
    let page = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 4096)
    defer { page.deallocate() }
    let (a,b) = LoopbackChannel.pair()
    let driver = MacPowerDriver(channel: b, initializing: page)!
    let battery = PowerSourceSample(id: 1, kind: .battery, percent: 72, online: true,
      charging: true, timeToFull: 600_000_000_000, drawMilliwatts: 27_500)!
    let center = NotificationCenter(), workspace = NotificationCenter()
    var environment: (UInt32,Bool) = (2,true)
    let host = MacPowerHost(channel: a, center: center, workspaceCenter: workspace, sources: { [battery] },
      environment: { environment }, systemPower: { nil })
    defer { host.stop() }
    var publications = 0
    driver.onPublished = {
      publications += 1
      XCTAssertNotNil(readPowerPage(UnsafeRawBufferPointer(page)))
    }
    host.refresh()
    let sample = readPowerPage(UnsafeRawBufferPointer(page))!
    XCTAssertEqual(sample.percent, 72); XCTAssertEqual(sample.state, 2); XCTAssertEqual(sample.external, 4)
    XCTAssertEqual(sample.thermal, .serious); XCTAssertTrue(sample.lowPower)
    XCTAssertEqual(sample.timeToFull, 600_000_000_000)
    XCTAssertEqual(sample.drawMilliwatts, 27_500)
    XCTAssertEqual(driver.source(at: 0), battery); XCTAssertNil(driver.source(at: 1))
    environment = (1,false)
    center.post(name: ProcessInfo.thermalStateDidChangeNotification, object: nil)
    XCTAssertEqual(readPowerPage(UnsafeRawBufferPointer(page))?.thermal, .fair)
    center.post(name: .NSProcessInfoPowerStateDidChange, object: nil)
    XCTAssertFalse(readPowerPage(UnsafeRawBufferPointer(page))!.lowPower)
    var events: [PowerSystemEvent] = []
    driver.onSystemEvent = { event, time in events.append(event); XCTAssertGreaterThan(time, 0) }
    workspace.post(name: NSWorkspace.willSleepNotification, object: nil)
    workspace.post(name: NSWorkspace.didWakeNotification, object: nil)
    XCTAssertEqual(events, [.sleep,.wake]); XCTAssertGreaterThan(publications, 2)
  }
  @MainActor func testNoBatteryMainsAndRealHostSample() {
    XCTAssertEqual(MacPowerHost.normalizedSources([]), [.mains])
    let absent = PowerSourceSample(id: 1, kind: .battery, isPresent: false, online: false)!
    XCTAssertEqual(MacPowerHost.normalizedSources([absent]), [.mains])
    let page = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 4096)
    defer { page.deallocate() }
    let (a,b) = LoopbackChannel.pair()
    let driver = MacPowerDriver(channel: b, initializing: page)!
    let host = MacPowerHost(channel: a, sources: { [] }, observe: false)
    host.refresh()
    let sample = readPowerPage(UnsafeRawBufferPointer(page))!
    XCTAssertEqual(sample.percent, .max); XCTAssertEqual(sample.state, 0); XCTAssertEqual(sample.external, 4)
    let actual = MacPowerHost.readSources()
    XCTAssertFalse(actual.isEmpty)
    if actual.allSatisfy({ $0.kind == .mains }) { XCTAssertTrue(actual[0].online) }
    print("Power host sample: \(actual.count) source(s), kinds \(actual.map { $0.kind.rawValue })")
    withExtendedLifetime(driver) {}
  }
  func testMalformedAndStaleFrames() {
    let page = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 4096)
    defer { page.deallocate() }
    let (a,b) = LoopbackChannel.pair()
    let driver = MacPowerDriver(channel: b, initializing: page)!
    func environment(_ thermal: UInt32, time: UInt64, size: Int = 8) {
      var bytes = [UInt8](repeating: 0, count: size)
      bytes.withUnsafeMutableBytes { p in
        if size >= 4 { Wire.write(UInt64(thermal), to: p, at: 0, width: 4) }
        PowerWire.send(a, kind: PowerKind.environment, timestampNs: time, payload: UnsafeRawBufferPointer(p))
      }
    }
    environment(5,time: 10); environment(1,time: 11,size: 4)
    XCTAssertNil(readPowerPage(UnsafeRawBufferPointer(page)))
    environment(2,time: 100)
    XCTAssertEqual(readPowerPage(UnsafeRawBufferPointer(page))?.thermal, .serious)
    environment(0,time: 99)
    XCTAssertEqual(readPowerPage(UnsafeRawBufferPointer(page))?.updated, 100)
    let bad = [UInt8](repeating: 0xff, count: 4)
    bad.withUnsafeBytes { PowerWire.send(a, kind: PowerKind.sources, timestampNs: 101, payload: $0) }
    XCTAssertEqual(driver.sourceCount, 0)
    XCTAssertEqual(readPowerPage(UnsafeRawBufferPointer(page))?.updated, 100)
    var pong = false
    a.onReceive = { pong = FrameView($0)?.kind == Wire.pong }
    PowerWire.send(a, kind: Wire.ping, timestampNs: 102, payload: .init(start: nil,count: 0))
    XCTAssertTrue(pong)
  }
  func testHostedDeviceRegistryAndEndpoint() throws {
    let page = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 4096)
    defer { page.deallocate() }
    let (host, channel) = LoopbackChannel.pair()
    let driver = MacPowerDriver(channel: channel, initializing: page)!
    let registry = HostDeviceRegistry()
    let provider = try MacPowerDeviceProvider(driver: driver)
    registry.register(provider)
    let registered = try XCTUnwrap(registry.lookup(kind: "power"))
    let port = try registered.open(slot: 0)
    XCTAssertEqual(port.kind, .send)
    XCTAssertThrowsError(try { let bad = try registered.open(slot: 1); _ = bad.rawName }())
    let received = expectation(description: "Mach endpoint ping reaches power driver")
    host.onReceive = { if FrameView($0)?.kind == Wire.pong { received.fulfill() } }
    var bytes = [UInt8](repeating: 0, count: 32)
    try bytes.withUnsafeMutableBytes { out in
      _ = FrameView.encode(family: 3, kind: Wire.ping, sequence: 1, timestampNs: 2,
        payload: .init(start: nil,count: 0), into: out)
      try HostedDriverEndpoint.send(frame: UnsafeRawBufferPointer(out), to: port)
    }
    wait(for: [received], timeout: 2)
    withExtendedLifetime((registry,provider,host)) {}
  }

  @MainActor func testRootPowerRegistrationAndMessageHandling() throws {
    let live = try XCTUnwrap(MacSystemPowerController())
    live.stop()

    var acknowledgements: [(String, Int)] = []
    let controller = MacSystemPowerController(
      registering: false,
      allowPowerChange: { _, id in acknowledgements.append(("allow", id)); return 0 },
      cancelPowerChange: { _, id in acknowledgements.append(("cancel", id)); return 0 })
    var events: [PowerSystemEvent] = []
    controller.onEvent = { events.append($0) }

    controller.receiveRootPowerMessage(
      messageType: MacSystemPowerMessage.willSleep, notificationID: 10)
    controller.receiveRootPowerMessage(
      messageType: MacSystemPowerMessage.willPowerOn, notificationID: 11)
    controller.receiveRootPowerMessage(
      messageType: MacSystemPowerMessage.hasPoweredOn, notificationID: 12)
    controller.receiveRootPowerMessage(
      messageType: MacSystemPowerMessage.willNotSleep, notificationID: 13)
    XCTAssertEqual(events, [.sleep, .willPowerOn, .wake, .sleepCancelled])
    XCTAssertEqual(acknowledgements.map { $0.0 }, ["allow"])
    XCTAssertEqual(acknowledgements.map { $0.1 }, [10])

    acknowledgements.removeAll()
    controller.permitsIdleSleep = { false }
    controller.receiveRootPowerMessage(
      messageType: MacSystemPowerMessage.canSleep, notificationID: 20)
    controller.permitsIdleSleep = { true }
    controller.receiveRootPowerMessage(
      messageType: MacSystemPowerMessage.canSleep, notificationID: 21)
    controller.permitsIdleSleep = nil
    controller.receiveRootPowerMessage(
      messageType: MacSystemPowerMessage.canSleep, notificationID: 22)
    XCTAssertEqual(acknowledgements.map { $0.0 }, ["cancel", "allow", "allow"])
    XCTAssertEqual(acknowledgements.map { $0.1 }, [20, 21, 22])
  }

  func testPowerAssertionsAcquireAndReleaseExactlyOnce() throws {
    var creates: [(type: String, level: UInt32)] = []
    var releases: [IOPMAssertionID] = []
    var nextID = IOPMAssertionID(1)
    let controller = MacPowerAssertionController(create: { type, level, _, output in
      creates.append((type as String, UInt32(level)))
      output.pointee = nextID
      nextID += 1
      return kIOReturnSuccess
    }, release: { id in
      releases.append(id)
      return kIOReturnSuccess
    })

    try controller.setActive(true, kind: .userIdleSystemSleep)
    try controller.setActive(true, kind: .userIdleSystemSleep)
    try controller.setActive(true, kind: .userIdleDisplaySleep)
    XCTAssertTrue(controller.isActive(.userIdleSystemSleep))
    XCTAssertTrue(controller.isActive(.userIdleDisplaySleep))
    XCTAssertEqual(creates.count, 2)
    XCTAssertEqual(creates.map(\.type), ["PreventUserIdleSystemSleep", "PreventUserIdleDisplaySleep"])
    XCTAssertEqual(creates.map(\.level), [UInt32(kIOPMAssertionLevelOn), UInt32(kIOPMAssertionLevelOn)])

    try controller.setActive(false, kind: .userIdleSystemSleep)
    try controller.setActive(false, kind: .userIdleSystemSleep)
    XCTAssertFalse(controller.isActive(.userIdleSystemSleep))
    XCTAssertEqual(releases, [1])
    XCTAssertTrue(controller.stop())
    XCTAssertEqual(releases, [1, 2])
    XCTAssertEqual(controller.unreleasedCount, 0)
  }

  func testPowerAssertionFailuresPreserveExactState() throws {
    var createStatus = IOReturn(17)
    var releaseStatuses: [IOReturn] = []
    var releases: [IOPMAssertionID] = []
    let failedCreate = MacPowerAssertionController(create: { _, _, _, output in
      output.pointee = 9
      return createStatus
    }, release: { id in
      releases.append(id)
      return releaseStatuses.isEmpty ? kIOReturnSuccess : releaseStatuses.removeFirst()
    })
    XCTAssertThrowsError(try failedCreate.setActive(true, kind: .userIdleSystemSleep)) {
      XCTAssertEqual($0 as? MacPowerAssertionFailure, .createFailed(17))
    }
    XCTAssertFalse(failedCreate.isActive(.userIdleSystemSleep))
    XCTAssertEqual(failedCreate.unreleasedCount, 0)
    XCTAssertTrue(releases.isEmpty)

    createStatus = kIOReturnSuccess
    try failedCreate.setActive(true, kind: .userIdleSystemSleep)
    releaseStatuses = [23]
    XCTAssertThrowsError(try failedCreate.setActive(false, kind: .userIdleSystemSleep)) {
      XCTAssertEqual($0 as? MacPowerAssertionFailure, .releaseFailed(23))
    }
    XCTAssertTrue(failedCreate.isActive(.userIdleSystemSleep))
    XCTAssertEqual(failedCreate.unreleasedCount, 1)
    XCTAssertEqual(releases, [9])

    try failedCreate.setActive(false, kind: .userIdleSystemSleep)
    XCTAssertEqual(releases, [9, 9])
    XCTAssertFalse(failedCreate.isActive(.userIdleSystemSleep))
    XCTAssertEqual(failedCreate.unreleasedCount, 0)
  }

  @MainActor func testHostStopReleasesOwnedPowerAssertions() throws {
    var releases: [IOPMAssertionID] = []
    let assertions = MacPowerAssertionController(create: { _, _, _, output in
      output.pointee = 44
      return kIOReturnSuccess
    }, release: { id in
      releases.append(id)
      return kIOReturnSuccess
    })
    try assertions.setActive(true, kind: .userIdleSystemSleep)
    let (hostChannel, _) = LoopbackChannel.pair()
    let host = MacPowerHost(
      channel: hostChannel, sources: { [] }, environment: { (0, false) },
      systemPower: { nil }, observe: false)
    host.assertions = assertions
    host.stop()
    XCTAssertEqual(releases, [44])
    XCTAssertEqual(assertions.unreleasedCount, 0)
  }

  func testExtendedSystemEventFramesReachDriver() {
    let page = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 4096)
    defer { page.deallocate() }
    let (host, channel) = LoopbackChannel.pair()
    let driver = MacPowerDriver(channel: channel, initializing: page)!
    var events: [PowerSystemEvent] = []
    driver.onSystemEvent = { event, _ in events.append(event) }
    PowerWire.send(host, kind: PowerKind.willPowerOn, timestampNs: 20,
      payload: .init(start: nil, count: 0))
    PowerWire.send(host, kind: PowerKind.sleepCancelled, timestampNs: 21,
      payload: .init(start: nil, count: 0))
    XCTAssertEqual(events, [.willPowerOn, .sleepCancelled])
    withExtendedLifetime(driver) {}
  }

  @MainActor func testHostForwardsRootPowerEventsAndVetoPolicy() {
    let page = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 4096)
    defer { page.deallocate() }
    let (hostChannel, driverChannel) = LoopbackChannel.pair()
    let driver = MacPowerDriver(channel: driverChannel, initializing: page)!
    var acknowledgements: [String] = []
    let controller = MacSystemPowerController(
      registering: false,
      allowPowerChange: { _, _ in acknowledgements.append("allow"); return 0 },
      cancelPowerChange: { _, _ in acknowledgements.append("cancel"); return 0 })
    let host = MacPowerHost(
      channel: hostChannel, sources: { [] }, environment: { (0, false) },
      systemPower: { controller })
    defer { host.stop() }
    var events: [PowerSystemEvent] = []
    driver.onSystemEvent = { event, _ in events.append(event) }

    controller.receiveRootPowerMessage(
      messageType: MacSystemPowerMessage.willPowerOn, notificationID: 1)
    host.permitsIdleSleep = { false }
    controller.receiveRootPowerMessage(
      messageType: MacSystemPowerMessage.canSleep, notificationID: 2)
    controller.receiveRootPowerMessage(
      messageType: MacSystemPowerMessage.willNotSleep, notificationID: 3)

    XCTAssertEqual(events, [.willPowerOn, .sleepCancelled])
    XCTAssertEqual(acknowledgements, ["cancel"])
    withExtendedLifetime(driver) {}
  }
}
