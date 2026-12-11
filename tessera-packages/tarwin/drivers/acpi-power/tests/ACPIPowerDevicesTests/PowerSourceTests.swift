import ACPIPowerDevices
import TarwinDeviceKit
import XCTest

/// Runtime power-source objects over scripted firmware: `_PCS` evidence and
/// `_PST` threshold programming must remain exact DWORD surfaces.
final class PowerSourceTests: XCTestCase {
  private func start(
    _ controls: [String: Result<ACPIObject, DriverError>]
  ) async throws -> (adapter: ACPIAdapter, firmware: Scripted, driver: ACPIAdapterDriver) {
    var objects: [String: Result<ACPIObject, DriverError>] = ["_PSR": .success(.integer(1))]
    for (method, object) in controls { objects[method] = object }
    let firmware = Scripted(objects)
    let environment = Environment()
    let manager = Manager(id: 600, properties: ["acpi.hid": .string("ACPI0003")])
    environment.methods[manager.slotHandle] = firmware
    let driver = ACPIAdapterDriver(environment: environment)
    try await driver.start(context: DriverContext(backend: manager), restart: nil).get()
    firmware.calls.removeAll()
    return (try XCTUnwrap(driver.unit), firmware, driver)
  }

  private func calls(_ firmware: Scripted, _ method: String) -> [[UInt64]] {
    firmware.calls.filter { $0.method == method }.map(\.arguments)
  }

  func testStaticInformationAndTopologyAreExact() async throws {
    let (adapter, firmware, _) = try await start([
      "_PIF": .success(
        .package([
          .integer(3), .integer(90000), .integer(120000),
          .text(Array("adapter".utf8)), .text(Array("serial".utf8)), .text(Array("oem".utf8)),
        ])),
      "_PCL": .success(.package([.reference("\\_SB.PCI0"), .reference("\\_SB.BAT0")])),
      "_PRL": .success(.package([.reference("\\_SB.AC1"), .reference("\\_SB.AC1")])),
    ])
    let information = try XCTUnwrap(try adapter.powerSourceInformation().get())
    XCTAssertEqual(information.stateBits, 3)
    XCTAssertTrue(information.redundant)
    XCTAssertTrue(information.sharedAcrossMachines)
    XCTAssertEqual(information.maximumOutputMilliwatts, 90000)
    XCTAssertEqual(information.maximumInputMilliwatts, 120000)
    XCTAssertEqual(information.model, Array("adapter".utf8))
    XCTAssertEqual(information.serial, Array("serial".utf8))
    XCTAssertEqual(information.oem, Array("oem".utf8))
    XCTAssertEqual(try adapter.poweredConsumers().get(), ["\\_SB.PCI0", "\\_SB.BAT0"])
    XCTAssertEqual(try adapter.redundantPowerSources().get(), ["\\_SB.AC1", "\\_SB.AC1"])
    XCTAssertEqual(calls(firmware, "_PIF"), [[]])
    XCTAssertEqual(calls(firmware, "_PCL"), [[]])
    XCTAssertEqual(calls(firmware, "_PRL"), [[]])
  }

  func testAbsentOrMalformedStaticEvidenceIsExactOrFailsClosed() async throws {
    let (adapter, firmware, _) = try await start([:])
    XCTAssertNil(try adapter.powerSourceInformation().get())
    XCTAssertEqual(try adapter.poweredConsumers().get(), [])
    XCTAssertEqual(try adapter.redundantPowerSources().get(), [])

    firmware.objects["_PIF"] = .success(
      .package([
        .integer(4), .integer(0), .integer(0), .text([]), .text([]), .text([]),
      ]))
    XCTAssertThrowsError(try adapter.powerSourceInformation().get())
    firmware.objects["_PIF"] = .success(
      .package([
        .integer(1), .integer(0), .integer(0), .text([]), .text([0]), .text([]),
      ]))
    XCTAssertThrowsError(try adapter.powerSourceInformation().get())
    firmware.objects["_PCL"] = .success(.package([.integer(0)]))
    XCTAssertThrowsError(try adapter.poweredConsumers().get())
    firmware.objects["_PRL"] = .success(.package([.reference("")]))
    XCTAssertThrowsError(try adapter.redundantPowerSources().get())
  }

  func testMalformedStaticEvidencePreventsTheAdapterBeingOffered() async throws {
    let firmware = Scripted([
      "_PSR": .success(.integer(1)),
      "_PIF": .success(
        .package([
          .integer(4), .integer(0), .integer(0), .text([]), .text([]), .text([]),
        ])),
    ])
    let environment = Environment()
    let manager = Manager(id: 602, properties: ["acpi.hid": .string("ACPI0003")])
    environment.methods[manager.slotHandle] = firmware
    let driver = ACPIAdapterDriver(environment: environment)
    refused(await driver.start(context: DriverContext(backend: manager), restart: nil))
    XCTAssertNil(driver.unit)
  }

  func testCurrentStatusIsExactRevisionOneEvidence() async throws {
    let (adapter, firmware, _) = try await start([
      "_PCS": .success(.package([.integer(1), .integer(0), .integer(90000)]))
    ])
    let status = try adapter.currentStatus().get()
    XCTAssertEqual(status.currentOutputMilliwatts, 90000)
    XCTAssertFalse(status.outputIsUnavailable)
    XCTAssertEqual(calls(firmware, "_PCS"), [[]])

    firmware.objects["_PCS"] = .success(
      .package([.integer(1), .integer(0), .integer(UInt64(UInt32.max))]))
    let unavailable = try adapter.currentStatus().get()
    XCTAssertEqual(unavailable.currentOutputMilliwatts, UInt32.max)
    XCTAssertTrue(unavailable.outputIsUnavailable)
  }

  func testMalformedCurrentStatusFailsClosed() async throws {
    let (adapter, firmware, _) = try await start([
      "_PCS": .success(.package([.integer(2), .integer(0), .integer(90000)]))
    ])
    XCTAssertThrowsError(try adapter.currentStatus().get())
    firmware.objects["_PCS"] = .success(.package([.integer(1), .integer(1), .integer(90000)]))
    XCTAssertThrowsError(try adapter.currentStatus().get())
    firmware.objects["_PCS"] = .success(.package([.integer(1), .integer(0)]))
    XCTAssertThrowsError(try adapter.currentStatus().get())
    firmware.objects["_PCS"] = .success(
      .package([.integer(1), .integer(0), .integer(0x1_0000_0000)]))
    XCTAssertThrowsError(try adapter.currentStatus().get())
  }

  func testStatusThresholdPassesExactArgumentsAndPreservesStatus() async throws {
    let (adapter, firmware, _) = try await start(["_PST": .success(.integer(5))])
    XCTAssertEqual(
      try adapter.setStatusThreshold(
        .currentOutputPower, value: 45000, maximumOutputMilliwatts: 90000
      ).get(), 5)
    XCTAssertEqual(calls(firmware, "_PST"), [[1, 1, 45000]])

    XCTAssertEqual(
      try adapter.setStatusThreshold(.clearAll, value: 0, maximumOutputMilliwatts: nil).get(), 5)
    XCTAssertEqual(calls(firmware, "_PST"), [[1, 1, 45000], [1, 0, 0]])
  }

  func testStatusThresholdInputIsValidatedBeforeFirmwareIsInvoked() async throws {
    let (adapter, firmware, _) = try await start(["_PST": .success(.integer(0))])
    XCTAssertThrowsError(
      try adapter.setStatusThreshold(
        .currentOutputPower, value: 90001, maximumOutputMilliwatts: 90000
      ).get())
    XCTAssertThrowsError(
      try adapter.setStatusThreshold(.clearAll, value: 1, maximumOutputMilliwatts: nil).get())
    XCTAssertTrue(firmware.calls.isEmpty)

    // Without static `_PIF` evidence there is no local maximum to apply,
    // but the exact firmware status still comes back.
    XCTAssertEqual(
      try adapter.setStatusThreshold(
        .currentOutputPower, value: 90001, maximumOutputMilliwatts: nil
      ).get(), 0)
    XCTAssertEqual(calls(firmware, "_PST"), [[1, 1, 90001]])
  }

  func testStatusThresholdReadsPIFMaximumInsideTheControl() async throws {
    let (adapter, firmware, _) = try await start([
      "_PIF": .success(
        .package([
          .integer(0), .integer(90000), .integer(120000),
          .text([]), .text([]), .text([]),
        ])),
      "_PST": .success(.integer(0)),
    ])

    XCTAssertThrowsError(
      try adapter.setStatusThreshold(
        .currentOutputPower, value: 90001, maximumOutputMilliwatts: nil
      ).get())
    XCTAssertTrue(calls(firmware, "_PST").isEmpty)
    XCTAssertEqual(
      try adapter.setStatusThreshold(
        .currentOutputPower, value: 90000, maximumOutputMilliwatts: nil
      ).get(), 0)
    XCTAssertEqual(calls(firmware, "_PST"), [[1, 1, 90000]])
  }

  func testPowerSourceOnlineStateIsExactZeroOrOne() async throws {
    let (adapter, firmware, _) = try await start([:])
    firmware.objects["_PSR"] = .success(.integer(2))
    XCTAssertThrowsError(try adapter.refresh().get())
    XCTAssertNil(try adapter.reading().get().reading.online)
    firmware.objects["_PSR"] = .success(.integer(0))
    XCTAssertEqual(try adapter.refresh().get().reading.online, false)
  }

  func testMissingAndStoppedPowerSourceControlsAnswerNothing() async throws {
    let (adapter, firmware, driver) = try await start([:])
    XCTAssertThrowsError(try adapter.currentStatus().get())
    XCTAssertThrowsError(
      try adapter.setStatusThreshold(.currentOutputPower, value: 0, maximumOutputMilliwatts: nil).get())
    XCTAssertTrue(firmware.calls.isEmpty)

    try await driver.stop(reason: .removed).get()
    XCTAssertThrowsError(try adapter.currentStatus().get()) {
      XCTAssertEqual($0 as? DriverError, .deviceRemoved)
    }
  }

  func testPowerSourceNotificationsWakeClientsEvenWhenOnlineStateIsUnchanged() async throws {
    let firmware = Scripted(["_PSR": .success(.integer(1))])
    let environment = Environment()
    let manager = Manager(id: 601, properties: ["acpi.hid": .string("ACPI0003")])
    environment.methods[manager.slotHandle] = firmware
    let driver = ACPIAdapterDriver(environment: environment)
    try await driver.start(context: DriverContext(backend: manager), restart: nil).get()
    let adapter = try XCTUnwrap(driver.unit)
    var signalled = environment.changes[manager.slotHandle] ?? 0

    for value in [UInt64(0), 1, 0x80] {
      adapter.notified(value)
      signalled += 1
      XCTAssertEqual(environment.changes[manager.slotHandle] ?? 0, signalled)
    }
    adapter.notified(0x81)
    XCTAssertEqual(environment.changes[manager.slotHandle] ?? 0, signalled)

    // A power-source event suspended in firmware's notification path is
    // delivered on resume even when `_PSR` still answers the same way.
    try await driver.suspend(target: .standby).get()
    adapter.notified(0x80)
    XCTAssertEqual(environment.changes[manager.slotHandle] ?? 0, signalled)
    try await driver.resume().get()
    signalled += 1
    XCTAssertEqual(environment.changes[manager.slotHandle] ?? 0, signalled)
  }
}
