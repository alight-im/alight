import TarwinPowerFirmware
import XCTest

private struct DecodedPowerSupplies {
  var batteries: [DeviceTreeBattery]
  var ocvTables: [DeviceTreeBatteryOcvTable]
  var voltageDropTables: [DeviceTreeBatteryVoltageDropTable]
  var monitors: [DeviceTreeMonitoredBattery]
  var links: [DeviceTreePowerSupplyLink]
}

private func decodePowerSupplies(
  _ root: TreeNode, batteryCapacity: Int = 16, tableCapacity: Int = 32,
  voltageDropCapacity: Int = 16, monitorCapacity: Int = 16, linkCapacity: Int = 16,
  handleCapacity: Int = 64, scratchCapacity: Int = 16
) -> Result<DecodedPowerSupplies, DeviceTreePowerSupplyFailure> {
  let blob = flatten(root)
  let batteries = UnsafeMutableBufferPointer<DeviceTreeBattery>.allocate(capacity: batteryCapacity)
  let tables = UnsafeMutableBufferPointer<DeviceTreeBatteryOcvTable>.allocate(
    capacity: tableCapacity)
  let voltageDropTables = UnsafeMutableBufferPointer<DeviceTreeBatteryVoltageDropTable>.allocate(
    capacity: voltageDropCapacity)
  let monitors = UnsafeMutableBufferPointer<DeviceTreeMonitoredBattery>.allocate(
    capacity: monitorCapacity)
  let links = UnsafeMutableBufferPointer<DeviceTreePowerSupplyLink>.allocate(capacity: linkCapacity)
  let scratch = UnsafeMutableBufferPointer<DeviceTreePowerSupplyScanFrame>.allocate(
    capacity: scratchCapacity)
  let handles = UnsafeMutableBufferPointer<DeviceTreePowerSupplyHandleRow>.allocate(
    capacity: handleCapacity)
  scratch.initialize(repeating: DeviceTreePowerSupplyScanFrame())
  handles.initialize(repeating: DeviceTreePowerSupplyHandleRow())
  defer {
    batteries.deallocate()
    tables.deallocate()
    voltageDropTables.deallocate()
    monitors.deallocate()
    links.deallocate()
    scratch.deallocate()
    handles.deallocate()
  }
  return deviceTreePowerSupplies(
    blob, batteries: batteries, ocvTables: tables, voltageDropTables: voltageDropTables,
    monitors: monitors, links: links, scratchNodes: scratch, scratchHandles: handles
  ).map {
    DecodedPowerSupplies(
      batteries: Array(batteries[0..<$0.batteryCount]),
      ocvTables: Array(tables[0..<$0.ocvTableCount]),
      voltageDropTables: Array(voltageDropTables[0..<$0.voltageDropTableCount]),
      monitors: Array(monitors[0..<$0.monitorCount]),
      links: Array(links[0..<$0.linkCount]))
  }
}

private func batteryTree() -> TreeNode {
  TreeNode(
    "", [],
    [
      TreeNode(
        "battery",
        [
          ("compatible", .texts(["simple-battery"])),
          ("phandle", .cells([40])),
          ("voltage-min-design-microvolt", .cells([3_200_000])),
          ("voltage-max-design-microvolt", .cells([4_200_000])),
          ("energy-full-design-microwatt-hours", .cells([12_000_000])),
          ("charge-full-design-microamp-hours", .cells([3_000_000])),
          ("precharge-current-microamp", .cells([120_000])),
          ("charge-term-current-microamp", .cells([150_000])),
          ("constant-charge-current-max-microamp", .cells([1_500_000])),
          ("constant-charge-voltage-max-microvolt", .cells([4_200_000])),
          ("factory-internal-resistance-micro-ohms", .cells([90_000])),
          ("device-chemistry", .text("lithium-ion-iron-phosphate")),
          ("over-voltage-threshold-microvolt", .cells([4_500_000])),
          ("re-charge-voltage-microvolt", .cells([250_000])),
          ("trickle-charge-current-microamp", .cells([80_000])),
          ("tricklecharge-upper-limit-microvolt", .cells([2_000_000])),
          ("precharge-upper-limit-microvolt", .cells([2_500_000])),
          ("volt-drop-thresh-microvolt", .cells([3_600_000])),
          ("volt-drop-soc-bp", .cells([10_000, 5_000, 0])),
          (
            "volt-drop-temperatures-millicelsius",
            .cells([UInt32(bitPattern: Int32(-10_000)), 0, 10_000])),
          ("volt-drop-0-microvolt", .cells([1_000, 700, 300])),
          ("volt-drop-2-microvolt", .cells([900, 650, 250])),
          (
            "resistance-temp-table",
            .cells([
              20, 100, 10, 90, 0, 80, UInt32(bitPattern: Int32(-10)), 60,
            ])),
          (
            "ocv-capacity-celsius",
            .cells([UInt32(bitPattern: Int32(-10)), 0])),
          (
            "operating-range-celsius",
            .cells([UInt32(bitPattern: Int32(-30)), 50])),
          (
            "ambient-celsius",
            .cells([UInt32(bitPattern: Int32(-5)), 50])),
          ("alert-celsius", .cells([0, 40])),
          ("ocv-capacity-table-0", .cells([4_150_000, 100, 3_800_000, 60, 3_300_000, 0])),
          ("ocv-capacity-table-1", .cells([4_100_000, 100, 3_250_000, 0])),
        ]),
      TreeNode(
        "charger@0",
        [
          ("compatible", .texts(["example,charger"])),
          ("monitored-battery", .cells([40])),
        ]),
    ])
}

final class DeviceTreePowerSupplyTests: XCTestCase {
  func testBatteryDesignFactsDecodeExactly() throws {
    let tree = batteryTree()
    let blob = flatten(tree)
    let decoded = try decodePowerSupplies(tree).get()

    XCTAssertEqual(decoded.batteries.count, 1)
    let battery = decoded.batteries[0]
    XCTAssertTrue(battery.nodeIsNamed("battery", in: blob))
    XCTAssertEqual(battery.handle, 40)
    XCTAssertTrue(battery.enabled)
    XCTAssertEqual(battery.voltageMinimumMicrovolt, 3_200_000)
    XCTAssertEqual(battery.voltageMaximumMicrovolt, 4_200_000)
    XCTAssertEqual(battery.energyFullDesignMicrowattHours, 12_000_000)
    XCTAssertEqual(battery.chargeFullDesignMicroampHours, 3_000_000)
    XCTAssertEqual(battery.prechargeCurrentMicroamp, 120_000)
    XCTAssertEqual(battery.chargeTerminationCurrentMicroamp, 150_000)
    XCTAssertEqual(battery.constantChargeCurrentMaximumMicroamp, 1_500_000)
    XCTAssertEqual(battery.constantChargeVoltageMaximumMicrovolt, 4_200_000)
    XCTAssertEqual(battery.factoryInternalResistanceMicroohms, 90_000)
    XCTAssertEqual(battery.chemistry, .lithiumIonIronPhosphate)
    XCTAssertEqual(battery.overVoltageThresholdMicrovolt, 4_500_000)
    XCTAssertEqual(battery.rechargeVoltageMicrovolt, 250_000)
    XCTAssertEqual(battery.trickleChargeCurrentMicroamp, 80_000)
    XCTAssertEqual(battery.trickleChargeUpperLimitMicrovolt, 2_000_000)
    XCTAssertEqual(battery.prechargeUpperLimitMicrovolt, 2_500_000)
    XCTAssertEqual(battery.voltageDropThresholdMicrovolt, 3_600_000)
    XCTAssertEqual(battery.voltageDropSocCount, 3)
    XCTAssertEqual(battery.voltageDropTemperatureCount, 3)
    XCTAssertEqual(battery.firstVoltageDropTable, 0)
    XCTAssertEqual(battery.voltageDropTableCount, 2)
    XCTAssertEqual(decoded.voltageDropTables[0].nextVoltageDropTable, 1)
    XCTAssertEqual(decoded.voltageDropTables[1].nextVoltageDropTable, UInt32.max)
    XCTAssertEqual(battery.firstOcvTable, 0)
    XCTAssertEqual(battery.ocvTableCount, 2)
    XCTAssertEqual(decoded.ocvTables[0].nextOcvTable, 1)
    XCTAssertEqual(decoded.ocvTables[1].nextOcvTable, UInt32.max)
    XCTAssertEqual(
      battery.operatingRangeCelsius,
      DeviceTreeBatteryTemperatureRange(minimumCelsius: -30, maximumCelsius: 50))
    XCTAssertEqual(
      battery.ambientRangeCelsius,
      DeviceTreeBatteryTemperatureRange(minimumCelsius: -5, maximumCelsius: 50))
    XCTAssertEqual(
      battery.alertRangeCelsius,
      DeviceTreeBatteryTemperatureRange(minimumCelsius: 0, maximumCelsius: 40))
  }

  func testBatteryTemperatureTablesDecodeExactly() throws {
    let tree = batteryTree()
    let blob = flatten(tree)
    let battery = try decodePowerSupplies(tree).get().batteries[0]

    XCTAssertEqual(battery.resistanceTemperaturePairs, 4)
    XCTAssertEqual(
      battery.resistanceTemperaturePair(blob, at: 0)?.celsius, 20)
    XCTAssertEqual(
      battery.resistanceTemperaturePair(blob, at: 0)?.resistancePercent, 100)
    XCTAssertEqual(
      battery.resistanceTemperaturePair(blob, at: 3)?.celsius, -10)
    XCTAssertEqual(
      battery.resistanceTemperaturePair(blob, at: 3)?.resistancePercent, 60)
    XCTAssertNil(battery.resistanceTemperaturePair(blob, at: 4))
    XCTAssertEqual(battery.ocvCapacityCelsiusCount, 2)
    XCTAssertEqual(battery.ocvCapacityCelsius(blob, at: 0), -10)
    XCTAssertEqual(battery.ocvCapacityCelsius(blob, at: 1), 0)
    XCTAssertNil(battery.ocvCapacityCelsius(blob, at: 2))
  }

  func testOcvTablesDecodeWithExactIndexAndPairs() throws {
    let tree = batteryTree()
    let blob = flatten(tree)
    let decoded = try decodePowerSupplies(tree).get()

    XCTAssertEqual(decoded.ocvTables.count, 2)
    let first = decoded.ocvTables[0]
    XCTAssertTrue(first.batteryIsNamed("battery", in: blob))
    XCTAssertEqual(first.index, 0)
    XCTAssertEqual(first.pairs, 3)
    XCTAssertEqual(first.pair(blob, at: 0)?.microvolt, 4_150_000)
    XCTAssertEqual(first.pair(blob, at: 0)?.capacityPercent, 100)
    XCTAssertEqual(first.pair(blob, at: 2)?.microvolt, 3_300_000)
    XCTAssertEqual(first.pair(blob, at: 2)?.capacityPercent, 0)
    XCTAssertNil(first.pair(blob, at: 3))
    XCTAssertEqual(decoded.ocvTables[1].index, 1)
    XCTAssertEqual(decoded.ocvTables[1].pairs, 2)
  }

  func testMonitoredBatteryResolvesToTheBatteryNode() throws {
    let tree = batteryTree()
    let blob = flatten(tree)
    let decoded = try decodePowerSupplies(tree).get()

    XCTAssertEqual(decoded.monitors.count, 1)
    let monitor = decoded.monitors[0]
    XCTAssertTrue(monitor.consumerIsNamed("charger@0", in: blob))
    XCTAssertTrue(monitor.consumerEnabled)
    XCTAssertEqual(monitor.batteryHandle, 40)
    XCTAssertEqual(monitor.batteryNameLength, UInt64("battery".count))
  }

  func testVoltageDropEvidenceDecodesExactlyAndSelectsExactTable() throws {
    let tree = batteryTree()
    let blob = flatten(tree)
    let decoded = try decodePowerSupplies(tree).get()
    let battery = decoded.batteries[0]

    XCTAssertEqual(decoded.voltageDropTables.count, 2)
    let cold = decoded.voltageDropTables[0]
    XCTAssertTrue(cold.batteryIsNamed("battery", in: blob))
    XCTAssertEqual(cold.index, 0)
    XCTAssertEqual(cold.entries, 3)
    XCTAssertEqual(cold.entry(blob, at: 0), 1_000)
    XCTAssertEqual(cold.entry(blob, at: 2), 300)
    XCTAssertNil(cold.entry(blob, at: 3))
    XCTAssertEqual(decoded.voltageDropTables[1].index, 2)
    XCTAssertEqual(decoded.voltageDropTables[1].entry(blob, at: 1), 650)

    XCTAssertEqual(battery.voltageDropSocBasisPoints(blob, at: 0), 10_000)
    XCTAssertEqual(battery.voltageDropSocBasisPoints(blob, at: 1), 5_000)
    XCTAssertNil(battery.voltageDropSocBasisPoints(blob, at: 3))
    XCTAssertEqual(battery.voltageDropTemperatureMillicelsius(blob, at: 0), -10_000)
    XCTAssertEqual(battery.voltageDropTemperatureMillicelsius(blob, at: 2), 10_000)
    XCTAssertNil(battery.voltageDropTemperatureMillicelsius(blob, at: 3))

    decoded.voltageDropTables.withUnsafeBufferPointer { tables in
      XCTAssertEqual(
        battery.voltageDropTable(atTableIndex: 2, tables: tables, in: blob)?.entry(blob, at: 0),
        900)
      XCTAssertNil(battery.voltageDropTable(atTableIndex: 1, tables: tables, in: blob))
      XCTAssertNil(battery.voltageDropTable(atTableIndex: 3, tables: tables, in: blob))
    }
  }

  func testVoltageDropCorrespondenceAndShapeAreValidated() throws {
    func battery(_ properties: [(String, TreeNode.Value)]) -> TreeNode {
      TreeNode(
        "", [],
        [TreeNode("battery", [("compatible", .texts(["simple-battery"]))] + properties)])
    }
    let soc: (String, TreeNode.Value) = ("volt-drop-soc-bp", .cells([10_000, 0]))
    let temperatures: (String, TreeNode.Value) = (
      "volt-drop-temperatures-millicelsius", .cells([0, 10_000])
    )
    let table: (String, TreeNode.Value) = ("volt-drop-0-microvolt", .cells([100, 50]))

    XCTAssertNoThrow(try decodePowerSupplies(battery([soc, temperatures, table])).get())
    // A table index may be sparse when its temperature entry exists: entry N
    // of the temperature array is what gives table N meaning.
    XCTAssertNoThrow(
      try decodePowerSupplies(
        battery([
          soc, ("volt-drop-temperatures-millicelsius", .cells([0, 10_000, 20_000])),
          ("volt-drop-2-microvolt", .cells([100, 50])),
        ])).get())

    XCTAssertEqual(
      decodePowerSupplies(battery([temperatures, table])).failure, .malformedBattery)
    XCTAssertEqual(decodePowerSupplies(battery([soc, table])).failure, .malformedBattery)
    XCTAssertEqual(
      decodePowerSupplies(
        battery([soc, temperatures, ("volt-drop-0-microvolt", .cells([100]))])).failure,
      .malformedBattery)
    XCTAssertEqual(
      decodePowerSupplies(
        battery([soc, temperatures, ("volt-drop-2-microvolt", .cells([100, 50]))])).failure,
      .malformedBattery)
    XCTAssertEqual(
      decodePowerSupplies(
        battery([soc, temperatures, table, table])).failure, .malformedBattery)
    XCTAssertEqual(
      decodePowerSupplies(
        battery([soc, temperatures, ("volt-drop-x-microvolt", .cells([100, 50]))])).failure,
      .malformedBattery)
    XCTAssertEqual(
      decodePowerSupplies(
        battery([soc, temperatures, ("volt-drop-10-microvolt", .cells([100, 50]))])).failure,
      .malformedBattery)
    XCTAssertEqual(
      decodePowerSupplies(
        battery([soc, temperatures, ("volt-drop--microvolt", .cells([100, 50]))])).failure,
      .malformedBattery)
    XCTAssertEqual(
      decodePowerSupplies(
        battery([soc, temperatures, ("volt-drop-microvolt", .cells([100, 50]))])).failure,
      .malformedBattery)
    XCTAssertEqual(
      decodePowerSupplies(
        battery([
          soc, temperatures, table, ("volt-drop-thresh-microvolt", .cells([48_000_001])),
        ])).failure,
      .malformedBattery)
    XCTAssertEqual(
      decodePowerSupplies(
        battery([soc, temperatures, table, ("volt-drop-soc-bp", .cells([]))])).failure,
      .malformedBattery)
  }

  func testPowerSupplyTopologyResolvesExactSupplierRows() throws {
    let tree = TreeNode(
      "", [],
      [
        TreeNode("adapter@0", [("phandle", .cells([10]))]),
        TreeNode("charger@1", [("phandle", .cells([20])), ("power-supplies", .cells([10]))]),
        TreeNode("gauge@2", [("power-supplies", .cells([10, 20]))]),
      ])
    let blob = flatten(tree)
    let decoded = try decodePowerSupplies(tree).get()

    XCTAssertEqual(decoded.links.count, 3)
    let charger = decoded.links[0]
    XCTAssertTrue(charger.consumerIsNamed("charger@1", in: blob))
    XCTAssertEqual(charger.consumerHandle, 20)
    XCTAssertTrue(charger.consumerEnabled)
    XCTAssertEqual(charger.index, 0)
    XCTAssertTrue(charger.supplierIsNamed("adapter@0", in: blob))
    XCTAssertEqual(charger.supplierHandle, 10)

    let firstGauge = decoded.links[1]
    XCTAssertTrue(firstGauge.consumerIsNamed("gauge@2", in: blob))
    XCTAssertEqual(firstGauge.consumerHandle, 0)
    XCTAssertEqual(firstGauge.index, 0)
    XCTAssertEqual(firstGauge.supplierHandle, 10)
    XCTAssertEqual(decoded.links[2].index, 1)
    XCTAssertEqual(decoded.links[2].supplierHandle, 20)
    XCTAssertTrue(decoded.links[2].supplierIsNamed("charger@1", in: blob))
  }

  func testPowerSupplyTopologyResolvesForwardReferencesAndPreservesDuplicateOrder() throws {
    let tree = TreeNode(
      "", [],
      [
        TreeNode("consumer@1", [("power-supplies", .cells([10, 10]))]),
        TreeNode("adapter@0", [("phandle", .cells([10]))]),
      ])
    let decoded = try decodePowerSupplies(tree).get()

    XCTAssertEqual(decoded.links.count, 2)
    XCTAssertEqual(decoded.links[0].index, 0)
    XCTAssertEqual(decoded.links[0].supplierHandle, 10)
    XCTAssertEqual(decoded.links[1].index, 1)
    XCTAssertEqual(decoded.links[1].supplierHandle, 10)
    XCTAssertEqual(
      decoded.links[0].supplierNameOffset, decoded.links[1].supplierNameOffset)
  }

  func testPowerSupplyTopologyReportsADisabledConsumerWithoutErasingEvidence() throws {
    let tree = TreeNode(
      "", [],
      [
        TreeNode("adapter@0", [("phandle", .cells([10]))]),
        TreeNode(
          "consumer@1",
          [("status", .text("disabled")), ("power-supplies", .cells([10]))]),
      ])
    let decoded = try decodePowerSupplies(tree).get()

    XCTAssertEqual(decoded.links.count, 1)
    XCTAssertFalse(decoded.links[0].consumerEnabled)
    XCTAssertEqual(decoded.links[0].supplierHandle, 10)
  }

  func testPowerSupplyTopologyRejectsUnresolvedDisabledAndMisshapenReferences() throws {
    func tree(_ supplierStatus: TreeNode.Value?, _ reference: TreeNode.Value) -> TreeNode {
      var supplierProperties: [(String, TreeNode.Value)] = [("phandle", .cells([10]))]
      if let supplierStatus { supplierProperties.append(("status", supplierStatus)) }
      return TreeNode(
        "", [],
        [
          TreeNode("adapter@0", supplierProperties),
          TreeNode("consumer@1", [("power-supplies", reference)]),
        ])
    }

    XCTAssertEqual(
      decodePowerSupplies(tree(nil, .cells([99]))).failure, .malformedSupplyLink)
    XCTAssertEqual(
      decodePowerSupplies(tree(.text("disabled"), .cells([10]))).failure, .malformedSupplyLink)
    XCTAssertEqual(
      decodePowerSupplies(tree(nil, .cells([0]))).failure, .malformedSupplyLink)
    XCTAssertEqual(
      decodePowerSupplies(tree(nil, .cells([UInt32.max]))).failure, .malformedSupplyLink)
    XCTAssertEqual(
      decodePowerSupplies(tree(nil, .cells([]))).failure, .malformedSupplyLink)
    XCTAssertEqual(
      decodePowerSupplies(tree(nil, .bytes([0, 0, 10]))).failure, .malformedSupplyLink)

    let repeated = TreeNode(
      "", [],
      [
        TreeNode("adapter@0", [("phandle", .cells([10]))]),
        TreeNode(
          "consumer@1",
          [("power-supplies", .cells([10])), ("power-supplies", .cells([10]))]),
      ])
    XCTAssertEqual(decodePowerSupplies(repeated).failure, .malformedSupplyLink)
  }

  func testAbsentFactsAreNilAndAbsentTablesProduceNoRows() throws {
    let tree = TreeNode(
      "", [],
      [
        TreeNode(
          "battery",
          [("compatible", .texts(["simple-battery"]))]),
      ])
    let decoded = try decodePowerSupplies(tree).get()
    XCTAssertEqual(decoded.batteries.count, 1)
    XCTAssertNil(decoded.batteries[0].voltageMinimumMicrovolt)
    XCTAssertNil(decoded.batteries[0].energyFullDesignMicrowattHours)
    XCTAssertNil(decoded.batteries[0].factoryInternalResistanceMicroohms)
    XCTAssertNil(decoded.batteries[0].chemistry)
    XCTAssertNil(decoded.batteries[0].overVoltageThresholdMicrovolt)
    XCTAssertNil(decoded.batteries[0].trickleChargeUpperLimitMicrovolt)
    XCTAssertNil(decoded.batteries[0].voltageDropThresholdMicrovolt)
    XCTAssertNil(decoded.batteries[0].voltageDropSocOffset)
    XCTAssertNil(decoded.batteries[0].voltageDropTemperaturesOffset)
    XCTAssertEqual(decoded.batteries[0].firstVoltageDropTable, UInt32.max)
    XCTAssertEqual(decoded.batteries[0].voltageDropTableCount, 0)
    XCTAssertNil(decoded.batteries[0].operatingRangeCelsius)
    XCTAssertNil(decoded.batteries[0].resistanceTemperatureTableOffset)
    XCTAssertNil(decoded.batteries[0].ocvCapacityCelsiusOffset)
    XCTAssertEqual(decoded.batteries[0].handle, 0)
    XCTAssertTrue(decoded.ocvTables.isEmpty)
    XCTAssertTrue(decoded.voltageDropTables.isEmpty)
    XCTAssertTrue(decoded.monitors.isEmpty)
    XCTAssertTrue(decoded.links.isEmpty)
  }

  func testNodesWithoutPowerSupplyEvidenceProduceNoRows() throws {
    let tree = TreeNode(
      "", [],
      [
        TreeNode("plain@0", [("phandle", .cells([7]))]),
        TreeNode("nested", [], [TreeNode("child@0", [])]),
      ])
    let decoded = try decodePowerSupplies(tree).get()
    XCTAssertTrue(decoded.batteries.isEmpty)
    XCTAssertTrue(decoded.ocvTables.isEmpty)
    XCTAssertTrue(decoded.voltageDropTables.isEmpty)
    XCTAssertTrue(decoded.monitors.isEmpty)
    XCTAssertTrue(decoded.links.isEmpty)
  }

  func testDisabledBatteryIsReportedButNotResolvable() throws {
    let tree = TreeNode(
      "", [],
      [
        TreeNode(
          "battery",
          [
            ("compatible", .texts(["simple-battery"])),
            ("phandle", .cells([41])),
            ("status", .text("disabled")),
          ]),
      ])
    let decoded = try decodePowerSupplies(tree).get()
    XCTAssertEqual(decoded.batteries.count, 1)
    XCTAssertFalse(decoded.batteries[0].enabled)

    let referencing = TreeNode(
      "", [],
      [
        TreeNode(
          "battery",
          [
            ("compatible", .texts(["simple-battery"])),
            ("phandle", .cells([41])),
            ("status", .text("disabled")),
          ]),
        TreeNode("gauge@0", [("monitored-battery", .cells([41]))]),
      ])
    XCTAssertEqual(decodePowerSupplies(referencing).failure, .malformedMonitor)
  }

  func testMonitorToUnknownOrNonBatteryHandleIsMalformed() throws {
    let unknown = TreeNode(
      "", [],
      [TreeNode("gauge@0", [("monitored-battery", .cells([99]))])])
    XCTAssertEqual(decodePowerSupplies(unknown).failure, .malformedMonitor)

    let nonBattery = TreeNode(
      "", [],
      [
        TreeNode("device@0", [("phandle", .cells([50]))]),
        TreeNode("gauge@0", [("monitored-battery", .cells([50]))]),
      ])
    XCTAssertEqual(decodePowerSupplies(nonBattery).failure, .malformedMonitor)
  }

  func testRepeatedOrMisshapenMonitorPropertyIsMalformed() throws {
    let repeated = TreeNode(
      "", [],
      [
        TreeNode(
          "gauge@0",
          [("monitored-battery", .cells([40])), ("monitored-battery", .cells([40]))]),
      ])
    XCTAssertEqual(decodePowerSupplies(repeated).failure, .malformedMonitor)

    let zero = TreeNode(
      "", [],
      [TreeNode("gauge@0", [("monitored-battery", .cells([0]))])])
    XCTAssertEqual(decodePowerSupplies(zero).failure, .malformedMonitor)

    let wide = TreeNode(
      "", [],
      [TreeNode("gauge@0", [("monitored-battery", .cells([40, 41]))])])
    XCTAssertEqual(decodePowerSupplies(wide).failure, .malformedMonitor)
  }

  func testRepeatedOrMisshapenDesignFactIsMalformed() throws {
    let repeated = TreeNode(
      "", [],
      [
        TreeNode(
          "battery",
          [
            ("compatible", .texts(["simple-battery"])),
            ("voltage-min-design-microvolt", .cells([3_200_000])),
            ("voltage-min-design-microvolt", .cells([3_200_000])),
          ]),
      ])
    XCTAssertEqual(decodePowerSupplies(repeated).failure, .malformedBattery)

    let wide = TreeNode(
      "", [],
      [
        TreeNode(
          "battery",
          [
            ("compatible", .texts(["simple-battery"])),
            ("energy-full-design-microwatt-hours", .cells([1, 2])),
          ]),
      ])
    XCTAssertEqual(decodePowerSupplies(wide).failure, .malformedBattery)
  }

  func testMalformedOcvTablesAreRefused() throws {
    func treeWith(_ table: (String, TreeNode.Value)) -> TreeNode {
      TreeNode(
        "", [],
        [
          TreeNode(
            "battery",
            [("compatible", .texts(["simple-battery"])), table]),
        ])
    }
    // Odd cell count is not a table of pairs.
    XCTAssertEqual(
      decodePowerSupplies(treeWith(("ocv-capacity-table-0", .cells([4_150_000])))).failure,
      .malformedBattery)
    // An empty table carries no evidence.
    XCTAssertEqual(
      decodePowerSupplies(treeWith(("ocv-capacity-table-0", .cells([])))).failure,
      .malformedBattery)
    // Capacity beyond the percent range violates the binding.
    XCTAssertEqual(
      decodePowerSupplies(treeWith(("ocv-capacity-table-0", .cells([4_150_000, 101])))).failure,
      .malformedBattery)
    // The binding admits the complete zero-through-one-hundred percent table
    // and refuses the first shape beyond it.
    let complete = (0..<101).flatMap { _ in [UInt32(4_100_000), UInt32(100)] }
    XCTAssertNoThrow(
      try decodePowerSupplies(treeWith(("ocv-capacity-table-0", .cells(complete)))).get())
    let tooLong = (0..<102).flatMap { _ in [UInt32(4_100_000), UInt32(100)] }
    XCTAssertEqual(
      decodePowerSupplies(treeWith(("ocv-capacity-table-0", .cells(tooLong)))).failure,
      .malformedBattery)
    // A leading-zero index is not the canonical decimal form.
    XCTAssertEqual(
      decodePowerSupplies(treeWith(("ocv-capacity-table-01", .cells([4_150_000, 100])))).failure,
      .malformedBattery)
    // A nondecimal suffix is not an index.
    XCTAssertEqual(
      decodePowerSupplies(treeWith(("ocv-capacity-table-x", .cells([4_150_000, 100])))).failure,
      .malformedBattery)
    // A repeated index is duplicate evidence.
    let duplicate = TreeNode(
      "", [],
      [
        TreeNode(
          "battery",
          [
            ("compatible", .texts(["simple-battery"])),
            ("ocv-capacity-table-2", .cells([4_150_000, 100])),
            ("ocv-capacity-table-2", .cells([4_100_000, 100])),
          ]),
      ])
    XCTAssertEqual(decodePowerSupplies(duplicate).failure, .malformedBattery)
  }

  func testFailurePublishesNothing() throws {
    let tree = TreeNode(
      "", [],
      [
        TreeNode(
          "battery",
          [
            ("compatible", .texts(["simple-battery"])),
            ("phandle", .cells([40])),
            ("voltage-min-design-microvolt", .cells([3_200_000])),
          ]),
        TreeNode("gauge@0", [("monitored-battery", .cells([99]))]),
      ])
    let blob = flatten(tree)
    let batteries = UnsafeMutableBufferPointer<DeviceTreeBattery>.allocate(capacity: 4)
    let tables = UnsafeMutableBufferPointer<DeviceTreeBatteryOcvTable>.allocate(capacity: 4)
    let voltageDropTables = UnsafeMutableBufferPointer<DeviceTreeBatteryVoltageDropTable>.allocate(
      capacity: 4)
    let monitors = UnsafeMutableBufferPointer<DeviceTreeMonitoredBattery>.allocate(capacity: 4)
    let links = UnsafeMutableBufferPointer<DeviceTreePowerSupplyLink>.allocate(capacity: 4)
    let scratch = UnsafeMutableBufferPointer<DeviceTreePowerSupplyScanFrame>.allocate(capacity: 8)
    let handles = UnsafeMutableBufferPointer<DeviceTreePowerSupplyHandleRow>.allocate(capacity: 8)
    scratch.initialize(repeating: DeviceTreePowerSupplyScanFrame())
    handles.initialize(repeating: DeviceTreePowerSupplyHandleRow())
    defer {
      batteries.deallocate()
      tables.deallocate()
      voltageDropTables.deallocate()
      monitors.deallocate()
      links.deallocate()
      scratch.deallocate()
      handles.deallocate()
    }
    switch deviceTreePowerSupplies(
      blob, batteries: batteries, ocvTables: tables, voltageDropTables: voltageDropTables,
      monitors: monitors, links: links, scratchNodes: scratch, scratchHandles: handles)
    {
    case .success: XCTFail("an unresolvable reference must fail the scan")
    case .failure(let failure): XCTAssertEqual(failure, .malformedMonitor)
    }
  }

  func testSmallOutputStorageIsCapacity() throws {
    let tree = batteryTree()
    XCTAssertEqual(
      decodePowerSupplies(tree, batteryCapacity: 0).failure, .capacity)
    XCTAssertEqual(
      decodePowerSupplies(tree, tableCapacity: 1).failure, .capacity)
    XCTAssertEqual(
      decodePowerSupplies(tree, voltageDropCapacity: 1).failure, .capacity)
    XCTAssertEqual(
      decodePowerSupplies(tree, monitorCapacity: 0).failure, .capacity)

    let linked = TreeNode(
      "", [],
      [
        TreeNode("adapter@0", [("phandle", .cells([10]))]),
        TreeNode("consumer@1", [("power-supplies", .cells([10]))]),
      ])
    XCTAssertEqual(decodePowerSupplies(linked, linkCapacity: 0).failure, .capacity)
  }

  func testDuplicatePhandlesAreMalformedTreeInput() throws {
    let tree = TreeNode(
      "", [],
      [
        TreeNode(
          "battery",
          [("compatible", .texts(["simple-battery"])), ("phandle", .cells([42]))]),
        TreeNode("other@0", [("phandle", .cells([42]))]),
      ])
    XCTAssertEqual(decodePowerSupplies(tree).failure, .malformedTree)
  }

  func testDuplicateStatusOrMalformedCompatibleIsMalformedTreeInput() throws {
    let duplicateStatus = TreeNode(
      "", [],
      [
        TreeNode(
          "battery",
          [
            ("compatible", .texts(["simple-battery"])),
            ("status", .text("okay")), ("status", .text("disabled")),
          ]),
      ])
    XCTAssertEqual(decodePowerSupplies(duplicateStatus).failure, .malformedTree)

    let badCompatible = TreeNode(
      "", [],
      [
        TreeNode(
          "battery",
          [("compatible", .bytes([1, 2]))]),
      ])
    XCTAssertEqual(decodePowerSupplies(badCompatible).failure, .malformedTree)
  }

  func testDeepNestingBeyondScratchIsCapacity() throws {
    let tree = TreeNode(
      "", [],
      [
        TreeNode(
          "a", [],
          [
            TreeNode(
              "b", [],
              [
                TreeNode(
                  "battery",
                  [("compatible", .texts(["simple-battery"]))]),
              ]),
          ]),
      ])
    XCTAssertEqual(decodePowerSupplies(tree, scratchCapacity: 2).failure, .capacity)
  }

  func testUnknownRepeatedOrMisshapenChemistryIsMalformed() throws {
    func treeWith(_ properties: [(String, TreeNode.Value)]) -> TreeNode {
      TreeNode(
        "", [],
        [
          TreeNode(
            "battery",
            [("compatible", .texts(["simple-battery"]))] + properties),
        ])
    }
    XCTAssertEqual(
      decodePowerSupplies(treeWith([("device-chemistry", .text("lithium"))])).failure,
      .malformedBattery)
    XCTAssertEqual(
      decodePowerSupplies(
        treeWith([("device-chemistry", .texts(["lithium-ion", "lithium-ion-polymer"]))])
      ).failure,
      .malformedBattery)
    XCTAssertEqual(
      decodePowerSupplies(
        treeWith([
          ("device-chemistry", .text("lithium-ion")),
          ("device-chemistry", .text("lithium-ion")),
        ])
      ).failure,
      .malformedBattery)
  }

  func testMalformedTemperatureRangesAndResistanceTablesAreRefused() throws {
    func treeWith(_ properties: [(String, TreeNode.Value)]) -> TreeNode {
      TreeNode(
        "", [],
        [
          TreeNode(
            "battery",
            [("compatible", .texts(["simple-battery"]))] + properties),
        ])
    }
    XCTAssertEqual(
      decodePowerSupplies(treeWith([("operating-range-celsius", .cells([50, 0]))])).failure,
      .malformedBattery)
    XCTAssertEqual(
      decodePowerSupplies(treeWith([("ambient-celsius", .cells([0]))])).failure,
      .malformedBattery)
    XCTAssertEqual(
      decodePowerSupplies(
        treeWith([
          ("alert-celsius", .cells([0, 40])), ("alert-celsius", .cells([0, 40])),
        ])
      ).failure,
      .malformedBattery)
    XCTAssertEqual(
      decodePowerSupplies(treeWith([("resistance-temp-table", .cells([]))])).failure,
      .malformedBattery)
    XCTAssertEqual(
      decodePowerSupplies(treeWith([("resistance-temp-table", .cells([20]))])).failure,
      .malformedBattery)
    XCTAssertEqual(
      decodePowerSupplies(
        treeWith([
          ("resistance-temp-table", .cells([20, 100])),
          ("resistance-temp-table", .cells([20, 100])),
        ])
      ).failure,
      .malformedBattery)
  }

  func testOcvCelsiusMustExactlySelectDenseTables() throws {
    func treeWith(_ properties: [(String, TreeNode.Value)]) -> TreeNode {
      TreeNode(
        "", [],
        [
          TreeNode(
            "battery",
            [("compatible", .texts(["simple-battery"]))] + properties),
        ])
    }
    let celsius = (
      "ocv-capacity-celsius",
      TreeNode.Value.cells([UInt32(bitPattern: Int32(-10)), 0])
    )
    let table0 = ("ocv-capacity-table-0", TreeNode.Value.cells([4_100_000, 100, 3_200_000, 0]))
    let table1 = ("ocv-capacity-table-1", TreeNode.Value.cells([4_100_000, 100, 3_200_000, 0]))
    let table2 = ("ocv-capacity-table-2", TreeNode.Value.cells([4_100_000, 100, 3_200_000, 0]))

    XCTAssertEqual(decodePowerSupplies(treeWith([celsius])).failure, .malformedBattery)
    XCTAssertEqual(decodePowerSupplies(treeWith([celsius, table0])).failure, .malformedBattery)
    XCTAssertEqual(
      decodePowerSupplies(treeWith([celsius, table0, table2])).failure, .malformedBattery)
    XCTAssertNoThrow(try decodePowerSupplies(treeWith([celsius, table0, table1])).get())
    XCTAssertEqual(
      decodePowerSupplies(treeWith([("ocv-capacity-celsius", .bytes([0, 0, 0]))])).failure,
      .malformedBattery)
    XCTAssertEqual(
      decodePowerSupplies(treeWith([celsius, celsius])).failure, .malformedBattery)
  }

  func testOcvCapacityInterpolatesAndSelectsNearestTemperature() throws {
    let tree = batteryTree()
    let blob = flatten(tree)
    let decoded = try decodePowerSupplies(tree).get()
    let battery = decoded.batteries[0]
    XCTAssertEqual(decoded.ocvTables.count, 2)

    let cold = decoded.ocvTables.withUnsafeBufferPointer {
      battery.capacityPercent(
        atOpenCircuitMicrovolt: 3_975_000, celsius: -8, tables: $0, in: blob)
    }
    XCTAssertEqual(cold, 80)
    let truncating = decoded.ocvTables.withUnsafeBufferPointer {
      battery.capacityPercent(
        atOpenCircuitMicrovolt: 3_974_000, celsius: -8, tables: $0, in: blob)
    }
    XCTAssertEqual(truncating, 79)
    let warm = decoded.ocvTables.withUnsafeBufferPointer {
      battery.capacityPercent(
        atOpenCircuitMicrovolt: 3_675_000, celsius: -2, tables: $0, in: blob)
    }
    XCTAssertEqual(warm, 50)
    let above = decoded.ocvTables.withUnsafeBufferPointer {
      battery.capacityPercent(
        atOpenCircuitMicrovolt: 4_300_000, celsius: -8, tables: $0, in: blob)
    }
    XCTAssertEqual(above, 100)
    let below = decoded.ocvTables.withUnsafeBufferPointer {
      battery.capacityPercent(
        atOpenCircuitMicrovolt: 3_100_000, celsius: -8, tables: $0, in: blob)
    }
    XCTAssertEqual(below, 0)
  }

  func testBatteryOcvRangesJumpToOwnedRowsInMachineWideOutput() throws {
    let tree = TreeNode(
      "", [],
      [
        TreeNode(
          "battery-a",
          [
            ("compatible", .texts(["simple-battery"])),
            ("ocv-capacity-celsius", .cells([0])),
            ("ocv-capacity-table-0", .cells([4_000_000, 100, 3_000_000, 0])),
          ]),
        TreeNode(
          "battery-b",
          [
            ("compatible", .texts(["simple-battery"])),
            ("ocv-capacity-celsius", .cells([0])),
            ("ocv-capacity-table-0", .cells([4_000_000, 80, 3_000_000, 20])),
          ]),
      ])
    let blob = flatten(tree)
    let decoded = try decodePowerSupplies(tree).get()
    XCTAssertEqual(decoded.batteries.count, 2)
    XCTAssertEqual(decoded.ocvTables.count, 2)
    XCTAssertEqual(decoded.batteries[0].firstOcvTable, 0)
    XCTAssertEqual(decoded.batteries[0].ocvTableCount, 1)
    XCTAssertEqual(decoded.batteries[1].firstOcvTable, 1)
    XCTAssertEqual(decoded.batteries[1].ocvTableCount, 1)

    let first = decoded.ocvTables.withUnsafeBufferPointer {
      decoded.batteries[0].capacityPercent(
        atOpenCircuitMicrovolt: 3_250_000, celsius: 0, tables: $0, in: blob)
    }
    let second = decoded.ocvTables.withUnsafeBufferPointer {
      decoded.batteries[1].capacityPercent(
        atOpenCircuitMicrovolt: 3_250_000, celsius: 0, tables: $0, in: blob)
    }
    XCTAssertEqual(first, 25)
    XCTAssertEqual(second, 35)
  }

  func testUnusableOcvAndResistanceTablesProduceNoEstimate() throws {
    func treeWith(_ properties: [(String, TreeNode.Value)]) -> TreeNode {
      TreeNode(
        "", [],
        [
          TreeNode(
            "battery",
            [("compatible", .texts(["simple-battery"]))] + properties),
        ])
    }
    let unorderedOcv = treeWith([
      ("ocv-capacity-celsius", .cells([0])),
      ("ocv-capacity-table-0", .cells([3_300_000, 0, 4_100_000, 100])),
    ])
    let unorderedOcvDecoded = try decodePowerSupplies(unorderedOcv).get()
    let unorderedOcvBlob = flatten(unorderedOcv)
    let unorderedCapacity = unorderedOcvDecoded.ocvTables.withUnsafeBufferPointer {
      unorderedOcvDecoded.batteries[0].capacityPercent(
        atOpenCircuitMicrovolt: 3_700_000, celsius: 0, tables: $0, in: unorderedOcvBlob)
    }
    XCTAssertNil(unorderedCapacity)

    let duplicateOcv = treeWith([
      ("ocv-capacity-celsius", .cells([0])),
      ("ocv-capacity-table-0", .cells([4_100_000, 100, 4_100_000, 50])),
    ])
    let duplicateOcvDecoded = try decodePowerSupplies(duplicateOcv).get()
    let duplicateOcvBlob = flatten(duplicateOcv)
    let duplicateCapacity = duplicateOcvDecoded.ocvTables.withUnsafeBufferPointer {
      duplicateOcvDecoded.batteries[0].capacityPercent(
        atOpenCircuitMicrovolt: 4_100_000, celsius: 0, tables: $0, in: duplicateOcvBlob)
    }
    XCTAssertNil(duplicateCapacity)

    let unorderedResistance = treeWith([
      ("resistance-temp-table", .cells([0, 80, 10, 90])),
    ])
    let unorderedResistanceDecoded = try decodePowerSupplies(unorderedResistance).get()
    let unorderedResistanceBlob = flatten(unorderedResistance)
    XCTAssertNil(
      unorderedResistanceDecoded.batteries[0].resistancePercent(
        atCelsius: 5, in: unorderedResistanceBlob))
  }

  func testResistanceInterpolatesAndClampsAtExactTemperatureEndpoints() throws {
    let tree = batteryTree()
    let blob = flatten(tree)
    let battery = try decodePowerSupplies(tree).get().batteries[0]

    XCTAssertEqual(battery.resistancePercent(atCelsius: 20, in: blob), 100)
    XCTAssertEqual(battery.resistancePercent(atCelsius: 15, in: blob), 95)
    XCTAssertEqual(battery.resistancePercent(atCelsius: 5, in: blob), 85)
    XCTAssertEqual(battery.resistancePercent(atCelsius: -5, in: blob), 70)
    XCTAssertEqual(battery.resistancePercent(atCelsius: 30, in: blob), 100)
    XCTAssertEqual(battery.resistancePercent(atCelsius: -20, in: blob), 60)
  }

  func testResistanceInterpolationUsesTheWholeSignedCellRangeExactly() throws {
    let tree = TreeNode(
      "", [],
      [
        TreeNode(
          "battery",
          [
            ("compatible", .texts(["simple-battery"])),
            (
              "resistance-temp-table",
              .cells([
                UInt32(bitPattern: Int32.max), UInt32.max,
                UInt32(bitPattern: Int32.min), 0,
              ])),
          ]),
      ])
    let blob = flatten(tree)
    let battery = try decodePowerSupplies(tree).get().batteries[0]
    XCTAssertEqual(battery.resistancePercent(atCelsius: 0, in: blob), 2_147_483_648)
  }

  /// A lookup must cost the battery's own temperature tables, not every
  /// battery's tables. The target here is deliberately the final row of the
  /// flattened machine-wide output, so a linear scan would grow with the
  /// battery population while the published same-node chain does not.
  func testOcvLookupDoesNotScanOtherBatteriesTables() throws {
    func tree(_ batteries: Int) -> TreeNode {
      TreeNode(
        "", [],
        (0..<batteries).map {
          TreeNode(
            "battery\($0)",
            [
              ("compatible", .texts(["simple-battery"])),
              ("ocv-capacity-celsius", .cells([0])),
              ("ocv-capacity-table-0", .cells([4_000_000, 100, 3_000_000, 0])),
            ])
        })
    }
    func nanosecondsPerLookup(_ batteryCount: Int) throws -> (Double, UInt32) {
      let root = tree(batteryCount)
      let blob = flatten(root)
      let decoded = try decodePowerSupplies(
        root, batteryCapacity: batteryCount, tableCapacity: batteryCount,
        monitorCapacity: 0, handleCapacity: 1
      ).get()
      let battery = decoded.batteries[batteryCount - 1]
      return decoded.ocvTables.withUnsafeBufferPointer { rows in
        var best = Double.infinity
        var total = UInt32(0)
        for _ in 0..<5 {
          var start = timespec()
          var end = timespec()
          clock_gettime(CLOCK_MONOTONIC, &start)
          for step in 0..<1_024 {
            total &+= battery.capacityPercent(
              atOpenCircuitMicrovolt: UInt32(3_000_000 + step * 1_000), celsius: 0,
              tables: rows, in: blob) ?? 0
          }
          clock_gettime(CLOCK_MONOTONIC, &end)
          let elapsed = Double(end.tv_sec - start.tv_sec) * 1e9 + Double(end.tv_nsec - start.tv_nsec)
          best = min(best, elapsed / 1_024)
        }
        return (best, total)
      }
    }
    let small = try nanosecondsPerLookup(16)
    let large = try nanosecondsPerLookup(256)
    print(
      "devicetree battery ocv lookup: \(small.0) ns at 16 batteries, "
        + "\(large.0) at 256 (\(small.1 + large.1) total)")
    XCTAssertLessThan(large.0, max(small.0, 20) * 8)
  }

  /// Voltage-drop table lookup must likewise cost only the battery's own
  /// chain. Every battery carries three tables and the lookup selects the
  /// last one, so following that chain is meaningful while scanning the
  /// machine-wide output would grow with unrelated batteries.
  func testVoltageDropLookupDoesNotScanOtherBatteriesTables() throws {
    func tree(_ batteries: Int) -> TreeNode {
      TreeNode(
        "", [],
        (0..<batteries).map {
          TreeNode(
            "battery\($0)",
            [
              ("compatible", .texts(["simple-battery"])),
              ("volt-drop-soc-bp", .cells([10_000, 0])),
              ("volt-drop-temperatures-millicelsius", .cells([0, 10_000, 20_000])),
              ("volt-drop-0-microvolt", .cells([100, 50])),
              ("volt-drop-1-microvolt", .cells([110, 55])),
              ("volt-drop-2-microvolt", .cells([120, 60])),
            ])
        })
    }
    func nanosecondsPerLookup(_ batteryCount: Int) throws -> (Double, UInt32) {
      let root = tree(batteryCount)
      let blob = flatten(root)
      let decoded = try decodePowerSupplies(
        root, batteryCapacity: batteryCount, tableCapacity: 0,
        voltageDropCapacity: batteryCount * 3, monitorCapacity: 0, linkCapacity: 0,
        handleCapacity: 1
      ).get()
      let battery = decoded.batteries[batteryCount - 1]
      return decoded.voltageDropTables.withUnsafeBufferPointer { rows in
        var best = Double.infinity
        var total = UInt32(0)
        for _ in 0..<5 {
          var start = timespec()
          var end = timespec()
          clock_gettime(CLOCK_MONOTONIC, &start)
          for _ in 0..<1_024 {
            total &+= battery.voltageDropTable(atTableIndex: 2, tables: rows, in: blob)?
              .entry(blob, at: 0) ?? 0
          }
          clock_gettime(CLOCK_MONOTONIC, &end)
          let elapsed = Double(end.tv_sec - start.tv_sec) * 1e9 + Double(end.tv_nsec - start.tv_nsec)
          best = min(best, elapsed / 1_024)
        }
        return (best, total)
      }
    }
    let small = try nanosecondsPerLookup(16)
    let large = try nanosecondsPerLookup(256)
    print(
      "devicetree battery voltage-drop lookup: \(small.0) ns at 16 batteries, "
        + "\(large.0) at 256 (\(small.1 + large.1) total)")
    XCTAssertEqual(small.1, large.1)
    XCTAssertLessThan(large.0, max(small.0, 20) * 8)
  }

  /// Decode cost is a constant number of tree passes plus handle-sort and
  /// logarithmic monitor and supplier resolution. Every row count also owns
  /// one OCV and one voltage-drop table, so a scan of unrelated rows for any
  /// output family would make the 1,024-consumer shape quadratic here.
  func testDecodeScalesWithPowerSupplyRowsNotWithReferencesSquared() throws {
    func tree(_ rows: Int) -> TreeNode {
      let tableBatteries = (0..<rows).map {
        TreeNode(
          "table-battery\($0)",
          [
            ("compatible", .texts(["simple-battery"])),
            ("ocv-capacity-table-0", .cells([4_000_000, 100])),
            ("volt-drop-soc-bp", .cells([10_000])),
            ("volt-drop-temperatures-millicelsius", .cells([0])),
            ("volt-drop-0-microvolt", .cells([100])),
          ])
      }
      let gauges = (0..<rows).map {
        TreeNode(
          "gauge\($0)@0",
          [
            ("phandle", .cells([UInt32($0) + 2])), ("monitored-battery", .cells([1])),
            ("power-supplies", .cells([1])),
          ])
      }
      return TreeNode(
        "", [],
        [
          TreeNode(
            "battery",
            [("compatible", .texts(["simple-battery"])), ("phandle", .cells([1]))])
        ] + tableBatteries + gauges)
    }
    func nanosecondsPerRow(_ rowCount: Int) throws -> Double {
      let blob = flatten(tree(rowCount))
      let batteries = UnsafeMutableBufferPointer<DeviceTreeBattery>.allocate(
        capacity: rowCount + 1)
      let tables = UnsafeMutableBufferPointer<DeviceTreeBatteryOcvTable>.allocate(
        capacity: rowCount)
      let voltageDropTables = UnsafeMutableBufferPointer<DeviceTreeBatteryVoltageDropTable>.allocate(
        capacity: rowCount)
      let monitors = UnsafeMutableBufferPointer<DeviceTreeMonitoredBattery>.allocate(
        capacity: rowCount)
      let links = UnsafeMutableBufferPointer<DeviceTreePowerSupplyLink>.allocate(
        capacity: rowCount)
      let scratch = UnsafeMutableBufferPointer<DeviceTreePowerSupplyScanFrame>.allocate(capacity: 4)
      let handles = UnsafeMutableBufferPointer<DeviceTreePowerSupplyHandleRow>.allocate(
        capacity: rowCount + 1)
      scratch.initialize(repeating: DeviceTreePowerSupplyScanFrame())
      handles.initialize(repeating: DeviceTreePowerSupplyHandleRow())
      defer {
        batteries.deallocate()
        tables.deallocate()
        voltageDropTables.deallocate()
        monitors.deallocate()
        links.deallocate()
        scratch.deallocate()
        handles.deallocate()
      }
      var best = Double.infinity
      for _ in 0..<5 {
        var start = timespec()
        var end = timespec()
        clock_gettime(CLOCK_MONOTONIC, &start)
        let decoded = try deviceTreePowerSupplies(
          blob, batteries: batteries, ocvTables: tables, voltageDropTables: voltageDropTables,
          monitors: monitors, links: links, scratchNodes: scratch, scratchHandles: handles
        ).get()
        clock_gettime(CLOCK_MONOTONIC, &end)
        XCTAssertEqual(decoded.batteryCount, rowCount + 1)
        XCTAssertEqual(decoded.ocvTableCount, rowCount)
        XCTAssertEqual(decoded.voltageDropTableCount, rowCount)
        XCTAssertEqual(decoded.monitorCount, rowCount)
        XCTAssertEqual(decoded.linkCount, rowCount)
        let elapsed = Double(end.tv_sec - start.tv_sec) * 1e9 + Double(end.tv_nsec - start.tv_nsec)
        best = min(best, elapsed / Double(rowCount))
      }
      return best
    }
    let small = try nanosecondsPerRow(64)
    let large = try nanosecondsPerRow(1_024)
    print("devicetree power supplies: \(small) ns/row at 64, \(large) at 1,024")
    XCTAssertLessThan(large, max(small, 50) * 8)
  }
}
