import TarwinFirmware
import TarwinPowerACPI
import XCTest

private func stateMethod(_ name: String, record value: UInt32) -> [UInt8] {
  amlMethod(name, arguments: 0, body: amlStore(wakeInteger(value), to: "PSXN"))
}

private func controlDeviceTable() -> [UInt8] {
  let power0 = amlPowerResource(
    "PWR0",
    body: wakeName("PRST", wakeInteger(0))
      + amlMethod("_ON_", arguments: 0, body: amlStore(wakeInteger(1), to: "PRST"))
      + amlMethod("_OFF", arguments: 0, body: amlStore(wakeInteger(0), to: "PRST"))
      + amlReturningMethod("_STA", arguments: 0, returning: wakeInteger(1))
      + amlMethod("_RST", arguments: 0, body: amlStore(wakeInteger(0x51), to: "PRST")))
  let power1 = amlPowerResource(
    "PWR1", body: amlReturningMethod("_STA", arguments: 0, returning: wakeInteger(0)))
  let power2 = amlPowerResource("PWR2", body: [])
  let device0 = wakeDevice(
    "PDV0",
    wakeName("PSXN", wakeInteger(0xff))
      + amlReturningMethod("_PSC", arguments: 0, returning: wakeInteger(2))
      + stateMethod("_PS0", record: 0x30)
      + stateMethod("_PS1", record: 0x31)
      + stateMethod("_PS2", record: 0x32)
      + stateMethod("_PS3", record: 0x33)
      + wakeName("PSEA", wakeInteger(0xff))
      + amlMethod("_PSE", arguments: 1, body: amlStore(amlArgument(0), to: "PSEA"))
      + wakeName("DSW0", wakeInteger(0xff)) + wakeName("DSW1", wakeInteger(0xff))
      + wakeName("DSW2", wakeInteger(0xff))
      + amlMethod(
        "_DSW", arguments: 3,
        body: amlStore(amlArgument(0), to: "DSW0") + amlStore(amlArgument(1), to: "DSW1")
          + amlStore(amlArgument(2), to: "DSW2"))
      + amlMethod("_RST", arguments: 0, body: amlStore(wakeInteger(0x52), to: "PSXN")))
  let device1 = wakeDevice(
    "PDV1",
    wakeName("PSWA", wakeInteger(0xff))
      + amlMethod("_PSW", arguments: 1, body: amlStore(amlArgument(0), to: "PSWA")))
  return wakeDefinitionBlock(power0 + power1 + power2 + device0 + device1)
}

private func device(_ acpi: Firmware, _ name: String) throws -> AcpiNodeID {
  try XCTUnwrap(acpiNode(acpi, path: ["_SB_", name]))
}

final class AcpiDevicePowerControlTests: XCTestCase {
  func testDevicePowerStateReadsPresentMethodAndAbsenceIsNotAState() throws {
    var acpi = loaded(controlDeviceTable())
    let controlled = try device(acpi, "PDV0")
    let passive = try device(acpi, "PDV1")

    XCTAssertEqual(try acpiDevicePowerState(&acpi, device: controlled).get(), .d2)
    XCTAssertNil(try acpiDevicePowerState(&acpi, device: passive).get())
  }

  func testDevicePowerStateRejectsMalformedResultsAndWrongNodeKinds() throws {
    for value in [wakeInteger(4), wakeString("bad"), wakePackage([])] {
      var acpi = loaded(
        wakeDefinitionBlock(
          wakeDevice("PDV0", amlReturningMethod("_PSC", arguments: 0, returning: value))))
      let node = try device(acpi, "PDV0")
      XCTAssertEqual(acpiDevicePowerState(&acpi, device: node).failure, .malformedResult)
    }
    var wrongArguments = loaded(
      wakeDefinitionBlock(wakeDevice("PDV0", amlMethod("_PSC", arguments: 1, body: []))))
    let wrongNode = try device(wrongArguments, "PDV0")
    XCTAssertEqual(
      acpiDevicePowerState(&wrongArguments, device: wrongNode).failure, .malformedControlMethod)

    var acpi = loaded(controlDeviceTable())
    let resource = try device(acpi, "PWR0")
    XCTAssertEqual(acpiDevicePowerState(&acpi, device: resource).failure, .wrongNodeKind)
  }

  func testSetDevicePowerStateInvokesTheExactStateMethodOrReportsAbsence() throws {
    var acpi = loaded(controlDeviceTable())
    let node = try device(acpi, "PDV0")

    XCTAssertEqual(try acpiSetDevicePowerState(&acpi, device: node, state: .d3).get(), .invoked)
    XCTAssertEqual(acpiInteger(&acpi, path: ["_SB_", "PDV0", "PSXN"]), 0x33)
    XCTAssertEqual(try acpiSetDevicePowerState(&acpi, device: node, state: .d0).get(), .invoked)
    XCTAssertEqual(acpiInteger(&acpi, path: ["_SB_", "PDV0", "PSXN"]), 0x30)

    let passive = try device(acpi, "PDV1")
    XCTAssertEqual(try acpiSetDevicePowerState(&acpi, device: passive, state: .d0).get(), .absent)
  }

  func testNoReturnControlMethodsReturningValuesAreMalformed() throws {
    var acpi = loaded(
      wakeDefinitionBlock(
        wakeDevice("PDV0", amlReturningMethod("_PS3", arguments: 0, returning: wakeInteger(0)))))
    let node = try device(acpi, "PDV0")
    XCTAssertEqual(
      acpiSetDevicePowerState(&acpi, device: node, state: .d3).failure, .malformedControlMethod)
  }

  func testEnumerationPowerPassesExactlyOneBooleanInteger() throws {
    var acpi = loaded(controlDeviceTable())
    let node = try device(acpi, "PDV0")

    XCTAssertEqual(try acpiSetDeviceEnumerationPower(&acpi, device: node, on: true).get(), .invoked)
    XCTAssertEqual(acpiInteger(&acpi, path: ["_SB_", "PDV0", "PSEA"]), 1)
    XCTAssertEqual(try acpiSetDeviceEnumerationPower(&acpi, device: node, on: false).get(), .invoked)
    XCTAssertEqual(acpiInteger(&acpi, path: ["_SB_", "PDV0", "PSEA"]), 0)
  }

  func testDeviceSleepWakePassesEnableSystemStateAndDeviceStateExactly() throws {
    var acpi = loaded(controlDeviceTable())
    let node = try device(acpi, "PDV0")

    XCTAssertEqual(
      try acpiDeviceSleepWake(
        &acpi, device: node, enable: true, targetSystemState: .s3, targetDeviceState: .d2
      ).get(), .invoked)
    XCTAssertEqual(acpiInteger(&acpi, path: ["_SB_", "PDV0", "DSW0"]), 1)
    XCTAssertEqual(acpiInteger(&acpi, path: ["_SB_", "PDV0", "DSW1"]), 3)
    XCTAssertEqual(acpiInteger(&acpi, path: ["_SB_", "PDV0", "DSW2"]), 2)

    XCTAssertEqual(acpiDeviceSleepWake(
      &acpi, device: node, enable: false, targetSystemState: .s5, targetDeviceState: .d3
    ).failure, .invalidState)
    XCTAssertEqual(acpiInteger(&acpi, path: ["_SB_", "PDV0", "DSW0"]), 1)
  }

  func testWakeControlPrefersDeviceSleepWakeAndFallsBackToLegacyPowerStateWake() throws {
    var acpi = loaded(controlDeviceTable())
    let modern = try device(acpi, "PDV0")
    let legacy = try device(acpi, "PDV1")

    XCTAssertEqual(
      try acpiDeviceWakeControl(
        &acpi, device: modern, enable: true, targetSystemState: .s3, targetDeviceState: .d3
      ).get(), .deviceSleepWake)
    XCTAssertEqual(
      try acpiDeviceWakeControl(
        &acpi, device: legacy, enable: false, targetSystemState: .s3, targetDeviceState: .d3
      ).get(), .legacyPowerStateWake)
    XCTAssertEqual(acpiInteger(&acpi, path: ["_SB_", "PDV1", "PSWA"]), 0)

    var absent = loaded(wakeDefinitionBlock(wakeDevice("PDV0", [])))
    let passive = try device(absent, "PDV0")
    XCTAssertEqual(
      try acpiDeviceWakeControl(
        &absent, device: passive, enable: true, targetSystemState: .s3, targetDeviceState: .d3
      ).get(), .absent)
  }

  func testMalformedDeviceSleepWakeNeverSilentlyFallsBack() throws {
    var acpi = loaded(
      wakeDefinitionBlock(
        wakeDevice(
          "PDV0",
          wakeName("PSWA", wakeInteger(0xff))
            + amlReturningMethod("_DSW", arguments: 3, returning: wakeInteger(0))
            + amlMethod("_PSW", arguments: 1, body: amlStore(amlArgument(0), to: "PSWA")))))
    let node = try device(acpi, "PDV0")

    XCTAssertEqual(
      acpiDeviceWakeControl(
        &acpi, device: node, enable: true, targetSystemState: .s3, targetDeviceState: .d3
      ).failure, .malformedControlMethod)
    XCTAssertEqual(acpiInteger(&acpi, path: ["_SB_", "PDV0", "PSWA"]), 0xff)
  }

  func testPowerResourceStatusAndControlUseExactOnOffVocabulary() throws {
    var acpi = loaded(controlDeviceTable())
    let on = try device(acpi, "PWR0")
    let off = try device(acpi, "PWR1")
    let unknown = try device(acpi, "PWR2")

    XCTAssertEqual(try acpiPowerResourceStatus(&acpi, powerResource: on).get(), .on)
    XCTAssertEqual(try acpiPowerResourceStatus(&acpi, powerResource: off).get(), .off)
    XCTAssertEqual(try acpiPowerResourceStatus(&acpi, powerResource: unknown).get(), .unknown)

    XCTAssertEqual(try acpiSetPowerResource(&acpi, powerResource: on, on: false).get(), .invoked)
    XCTAssertEqual(acpiInteger(&acpi, path: ["_SB_", "PWR0", "PRST"]), 0)
    XCTAssertEqual(try acpiSetPowerResource(&acpi, powerResource: on, on: true).get(), .invoked)
    XCTAssertEqual(acpiInteger(&acpi, path: ["_SB_", "PWR0", "PRST"]), 1)
    XCTAssertEqual(try acpiSetPowerResource(&acpi, powerResource: unknown, on: true).get(), .absent)
  }

  func testPowerResourceRejectsMalformedStatusAndDeviceNodes() throws {
    for value in [wakeInteger(2), wakeString("bad"), wakePackage([])] {
      var acpi = loaded(
        wakeDefinitionBlock(
          amlPowerResource(
            "PWR0", body: amlReturningMethod("_STA", arguments: 0, returning: value))))
      let node = try device(acpi, "PWR0")
      XCTAssertEqual(acpiPowerResourceStatus(&acpi, powerResource: node).failure, .malformedResult)
    }
    var acpi = loaded(controlDeviceTable())
    let deviceNode = try device(acpi, "PDV0")
    XCTAssertEqual(acpiPowerResourceStatus(&acpi, powerResource: deviceNode).failure, .wrongNodeKind)
    XCTAssertEqual(acpiSetPowerResource(&acpi, powerResource: deviceNode, on: true).failure, .wrongNodeKind)
  }

  func testResetRunsOnDevicesAndResetPowerResourcesOnly() throws {
    var acpi = loaded(controlDeviceTable())
    let deviceNode = try device(acpi, "PDV0")
    let resource = try device(acpi, "PWR0")
    let systemBus = try XCTUnwrap(acpiNode(acpi, path: ["_SB_"]))

    XCTAssertEqual(try acpiResetPowerManagedObject(&acpi, node: deviceNode).get(), .invoked)
    XCTAssertEqual(acpiInteger(&acpi, path: ["_SB_", "PDV0", "PSXN"]), 0x52)
    XCTAssertEqual(try acpiResetPowerManagedObject(&acpi, node: resource).get(), .invoked)
    XCTAssertEqual(acpiInteger(&acpi, path: ["_SB_", "PWR0", "PRST"]), 0x51)
    XCTAssertEqual(acpiResetPowerManagedObject(&acpi, node: systemBus).failure, .wrongNodeKind)
  }

  func testFirmwareEvaluationFailureIsDistinctFromMalformedShape() throws {
    var acpi = loaded(
      wakeDefinitionBlock(
        wakeDevice(
          "PDV0",
          amlMethod("_PS3", arguments: 0, body: amlStore(wakeInteger(0), to: "MISS")))))
    let node = try device(acpi, "PDV0")
    XCTAssertEqual(acpiSetDevicePowerState(&acpi, device: node, state: .d3).failure, .evaluation)
  }
}
