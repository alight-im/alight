import TarwinPowerFirmware
import XCTest

private struct DecodedRegulatorConstraints {
  var count: Int
  var constraints: [DeviceTreeRegulatorConstraints]
}

private func decodeConstraints(
  _ root: TreeNode, capacity: Int = 32, scratchCapacity: Int = 16
) -> Result<DecodedRegulatorConstraints, DeviceTreeRegulatorConstraintsFailure> {
  let blob = flatten(root)
  let constraints = UnsafeMutableBufferPointer<DeviceTreeRegulatorConstraints>.allocate(
    capacity: capacity)
  let scratch = UnsafeMutableBufferPointer<DeviceTreeRegulatorConstraintScanFrame>.allocate(
    capacity: scratchCapacity)
  scratch.initialize(repeating: DeviceTreeRegulatorConstraintScanFrame())
  defer {
    constraints.deallocate()
    scratch.deallocate()
  }
  return deviceTreeRegulatorConstraints(blob, into: constraints, scratchNodes: scratch).map {
    DecodedRegulatorConstraints(count: $0, constraints: Array(constraints[0..<$0]))
  }
}

private func constraintNode(
  _ name: String, handle: UInt32? = nil, status: String? = nil,
  properties: [(String, TreeNode.Value)] = []
) -> TreeNode {
  var all = properties
  if let handle { all.append(("phandle", .cells([handle]))) }
  if let status { all.append(("status", .text(status))) }
  return TreeNode(name, all)
}

final class DeviceTreeRegulatorConstraintTests: XCTestCase {
  func testConstraintsDecodeExactLimitsTimingModesAndFlags() throws {
    let tree = TreeNode(
      "", [],
      [
        constraintNode(
          "vdd-main", handle: 7,
          properties: [
            ("regulator-name", .text("main rail")),
            ("regulator-min-microvolt", .cells([1_700_000])),
            ("regulator-max-microvolt", .cells([1_900_000])),
            ("regulator-microvolt-offset", .cells([25_000])),
            ("regulator-min-microamp", .cells([10])),
            ("regulator-max-microamp", .cells([500_000])),
            ("regulator-input-current-limit-microamp", .cells([700_000])),
            ("regulator-system-load", .cells([125_000])),
            ("regulator-power-budget-milliwatt", .cells([2_500])),
            ("regulator-max-step-microvolt", .cells([100_000])),
            ("regulator-active-discharge", .cells([1])),
            ("regulator-ramp-delay", .cells([1_200])),
            ("regulator-enable-ramp-delay", .cells([80])),
            ("regulator-settling-time-us", .cells([120])),
            ("regulator-settling-time-up-us", .cells([90])),
            ("regulator-settling-time-down-us", .cells([140])),
            ("regulator-initial-mode", .cells([2])),
            ("regulator-allowed-modes", .cells([1, 2, 4])),
            ("regulator-always-on", .empty),
            ("regulator-boot-on", .empty),
            ("regulator-allow-bypass", .empty),
            ("regulator-allow-set-load", .empty),
            ("regulator-soft-start", .empty),
            ("regulator-pull-down", .empty),
            ("system-critical-regulator", .empty),
            ("regulator-over-current-protection", .empty),
          ])
      ])
    let decoded = try decodeConstraints(tree).get()
    let blob = flatten(tree)
    XCTAssertTrue(decoded.count == 1)
    let rail = decoded.constraints[0]
    XCTAssertTrue(
      rail.handle == 7 && rail.enabled && rail.nodeIsNamed("vdd-main", in: blob)
        && rail.isNamed("main rail", in: blob)
        && rail.minimumMicrovolts == 1_700_000 && rail.maximumMicrovolts == 1_900_000
        && rail.microvoltOffset == 25_000
        && rail.minimumMicroamps == 10 && rail.maximumMicroamps == 500_000
        && rail.inputCurrentLimitMicroamps == 700_000
        && rail.systemLoadMicroamps == 125_000
        && rail.powerBudgetMilliwatts == 2_500
        && rail.maximumStepMicrovolts == 100_000 && rail.activeDischarge == true
        && rail.rampMicrovoltsPerMicrosecond == 1_200
        && rail.enableRampMicroseconds == 80
        && rail.settlingMicroseconds == 120 && rail.settlingUpMicroseconds == 90
        && rail.settlingDownMicroseconds == 140 && rail.initialMode == 2
        && rail.allowedModesCount == 3 && rail.allowedMode(0, in: blob) == 1
        && rail.allowedMode(2, in: blob) == 4 && rail.allowedMode(3, in: blob) == nil
        && rail.flags == 0xff)
  }

  func testUnknownRegulatorPropertiesKeepTheNodeButInventNoConstraints() throws {
    let tree = TreeNode(
      "", [],
      [constraintNode("future", properties: [("regulator-future-control", .cells([1]))])])
    let decoded = try decodeConstraints(tree).get()
    XCTAssertTrue(
      decoded.count == 1 && decoded.constraints[0].minimumMicrovolts == nil
        && decoded.constraints[0].flags == 0
        && decoded.constraints[0].allowedModesCount == 0
        && decoded.constraints[0].protection == DeviceTreeRegulatorProtectionLimits())
  }

  func testProtectionLimitsDecodeExactFirmwareCells() throws {
    let tree = TreeNode(
      "", [],
      [
        constraintNode(
          "protected", handle: 9,
          properties: [
            ("regulator-oc-protection-microamp", .cells([900_000])),
            ("regulator-oc-error-microamp", .cells([700_000])),
            ("regulator-oc-warn-microamp", .cells([500_000])),
            ("regulator-ov-protection-microvolt", .cells([150_000])),
            ("regulator-ov-error-microvolt", .cells([100_000])),
            ("regulator-ov-warn-microvolt", .cells([50_000])),
            ("regulator-uv-protection-microvolt", .cells([160_000])),
            ("regulator-uv-error-microvolt", .cells([110_000])),
            ("regulator-uv-warn-microvolt", .cells([60_000])),
            ("regulator-uv-less-critical-window-ms", .cells([20])),
            ("regulator-temp-protection-kelvin", .cells([393])),
            ("regulator-temp-error-kelvin", .cells([373])),
            ("regulator-temp-warn-kelvin", .cells([353])),
          ])
      ])
    let protection = try decodeConstraints(tree).get().constraints[0].protection
    XCTAssertTrue(
      protection.overCurrentProtectionMicroamps == 900_000
        && protection.overCurrentErrorMicroamps == 700_000
        && protection.overCurrentWarningMicroamps == 500_000
        && protection.overVoltageProtectionMicrovolts == 150_000
        && protection.overVoltageErrorMicrovolts == 100_000
        && protection.overVoltageWarningMicrovolts == 50_000
        && protection.underVoltageProtectionMicrovolts == 160_000
        && protection.underVoltageErrorMicrovolts == 110_000
        && protection.underVoltageWarningMicrovolts == 60_000
        && protection.underVoltageLessCriticalWindowMilliseconds == 20
        && protection.temperatureProtectionKelvin == 393
        && protection.temperatureErrorKelvin == 373
        && protection.temperatureWarningKelvin == 353)
  }

  func testProtectionZeroAndOneRemainDistinctFirmwareCommands() throws {
    let tree = TreeNode(
      "", [],
      [
        constraintNode(
          "protected",
          properties: [
            ("regulator-oc-protection-microamp", .cells([0])),
            ("regulator-ov-protection-microvolt", .cells([1])),
          ])
      ])
    let protection = try decodeConstraints(tree).get().constraints[0].protection
    XCTAssertTrue(
      protection.overCurrentProtectionMicroamps == 0
        && protection.overVoltageProtectionMicrovolts == 1
        && protection.temperatureProtectionKelvin == nil)
  }

  func testMalformedProtectionShapesAndDuplicatesFailTheWholeRead() throws {
    let badShape = TreeNode(
      "", [],
      [
        constraintNode(
          "rail", properties: [("regulator-temp-warn-kelvin", .cells([350, 360]))])
      ])
    XCTAssertEqual(decodeConstraints(badShape).failure, .malformedConstraints)

    let duplicate = TreeNode(
      "", [],
      [
        constraintNode(
          "rail",
          properties: [
            ("regulator-uv-error-microvolt", .cells([100])),
            ("regulator-uv-error-microvolt", .cells([100])),
          ])
      ])
    XCTAssertEqual(decodeConstraints(duplicate).failure, .malformedConstraints)
  }

  func testDisabledRegulatorsKeepTheirFirmwareFactsAndState() throws {
    let tree = TreeNode(
      "", [],
      [
        constraintNode(
          "off", handle: 4, status: "disabled",
          properties: [
            ("regulator-name", .text("off rail")),
            ("regulator-min-microvolt", .cells([1_800_000])),
          ])
      ])
    let rail = try decodeConstraints(tree).get().constraints[0]
    XCTAssertTrue(!rail.enabled && rail.handle == 4 && rail.minimumMicrovolts == 1_800_000)
  }

  func testSuspendStateChildrenDoNotBecomeEmptyConstraintRecords() throws {
    var rail = constraintNode(
      "rail", properties: [("regulator-name", .text("rail"))])
    rail.children.append(
      TreeNode("regulator-state-standby", [("regulator-on-in-suspend", .empty)]))
    let decoded = try decodeConstraints(TreeNode("", [], [rail])).get()
    XCTAssertTrue(
      decoded.count == 1 && decoded.constraints[0].nodeIsNamed("rail", in: flatten(TreeNode("", [], [rail]))))
  }

  func testMalformedScalarShapesAndDuplicatesFailTheWholeRead() throws {
    let badShape = TreeNode(
      "", [],
      [constraintNode("rail", properties: [("regulator-min-microvolt", .cells([1, 2]))])])
    XCTAssertEqual(decodeConstraints(badShape).failure, .malformedConstraints)

    let duplicate = TreeNode(
      "", [],
      [
        constraintNode(
          "rail",
          properties: [
            ("regulator-min-microvolt", .cells([1])),
            ("regulator-min-microvolt", .cells([1])),
          ])
      ])
    XCTAssertEqual(decodeConstraints(duplicate).failure, .malformedConstraints)
  }

  func testBooleanConstraintsMustBeEmptyAndUnrepeated() throws {
    let valued = TreeNode(
      "", [],
      [constraintNode("rail", properties: [("regulator-always-on", .cells([1]))])])
    XCTAssertEqual(decodeConstraints(valued).failure, .malformedConstraints)

    let repeated = TreeNode(
      "", [],
      [
        constraintNode(
          "rail",
          properties: [("regulator-boot-on", .empty), ("regulator-boot-on", .empty)])
      ])
    XCTAssertEqual(decodeConstraints(repeated).failure, .malformedConstraints)
  }

  func testActiveDischargeIsTheBindingsBooleanCell() throws {
    let bad = TreeNode(
      "", [],
      [constraintNode("rail", properties: [("regulator-active-discharge", .cells([2]))])])
    XCTAssertEqual(decodeConstraints(bad).failure, .malformedConstraints)

    let off = TreeNode(
      "", [],
      [constraintNode("rail", properties: [("regulator-active-discharge", .cells([0]))])])
    XCTAssertEqual(try decodeConstraints(off).get().constraints[0].activeDischarge, false)
  }

  func testContradictoryRangesAreMalformedWhileIndependentModesAreFacts() throws {
    let voltage = TreeNode(
      "", [],
      [
        constraintNode(
          "rail",
          properties: [
            ("regulator-min-microvolt", .cells([2_000_000])),
            ("regulator-max-microvolt", .cells([1_000_000])),
          ])
      ])
    XCTAssertEqual(decodeConstraints(voltage).failure, .malformedConstraints)

    let current = TreeNode(
      "", [],
      [
        constraintNode(
          "rail",
          properties: [
            ("regulator-min-microamp", .cells([20])),
            ("regulator-max-microamp", .cells([10])),
          ])
      ])
    XCTAssertEqual(decodeConstraints(current).failure, .malformedConstraints)

    let mode = TreeNode(
      "", [],
      [
        constraintNode(
          "rail",
          properties: [
            ("regulator-initial-mode", .cells([3])),
            ("regulator-allowed-modes", .cells([1, 2])),
          ])
      ])
    XCTAssertEqual(try decodeConstraints(mode).get().constraints[0].initialMode, 3)
  }

  func testMalformedNamesAndModeListsAreRejected() throws {
    let emptyName = TreeNode(
      "", [],
      [constraintNode("rail", properties: [("regulator-name", .text(""))])])
    XCTAssertEqual(decodeConstraints(emptyName).failure, .malformedConstraints)

    let badModes = TreeNode(
      "", [],
      [constraintNode("rail", properties: [("regulator-allowed-modes", .bytes([1, 2]))])])
    XCTAssertEqual(decodeConstraints(badModes).failure, .malformedConstraints)
  }

  func testOutputAndDepthCapacityAreExact() throws {
    let tree = TreeNode(
      "", [],
      [
        TreeNode(
          "soc", [],
          [constraintNode("rail", properties: [("regulator-name", .text("rail"))])])
      ])
    XCTAssertEqual(decodeConstraints(tree, capacity: 0).failure, .capacity)
    XCTAssertEqual(decodeConstraints(tree, scratchCapacity: 2).failure, .capacity)
  }

  func testALateMalformedNodeLeavesOutputStorageUntouched() throws {
    let tree = TreeNode(
      "", [],
      [
        constraintNode("good", properties: [("regulator-name", .text("good"))]),
        constraintNode("bad", properties: [("regulator-min-microvolt", .cells([1, 2]))]),
      ])
    let blob = flatten(tree)
    let output = UnsafeMutableBufferPointer<DeviceTreeRegulatorConstraints>.allocate(capacity: 1)
    let scratch = UnsafeMutableBufferPointer<DeviceTreeRegulatorConstraintScanFrame>.allocate(
      capacity: 4)
    scratch.initialize(repeating: DeviceTreeRegulatorConstraintScanFrame())
    defer {
      output.deallocate()
      scratch.deallocate()
    }
    let bytes = UnsafeMutableRawBufferPointer(
      start: output.baseAddress, count: MemoryLayout<DeviceTreeRegulatorConstraints>.stride)
    bytes.initializeMemory(as: UInt8.self, repeating: 0xa5)
    XCTAssertEqual(
      deviceTreeRegulatorConstraints(blob, into: output, scratchNodes: scratch).failure,
      .malformedConstraints)
    XCTAssertEqual(bytes[0], 0xa5)
  }

  /// Constraint decoding is a constant number of passes over the tree, so cost
  /// stays proportional to regulator nodes rather than growing quadratically
  /// with fixed capacity.
  func testDecodeScalesWithRegulators() throws {
    func tree(_ regulators: Int) -> TreeNode {
      var children: [TreeNode] = []
      for index in 0..<regulators {
        children.append(
          constraintNode(
            "rail\(index)",
            properties: [
              ("regulator-name", .text("rail \(index)")),
              ("regulator-min-microvolt", .cells([1_800_000])),
              ("regulator-max-microvolt", .cells([1_800_000])),
            ]))
      }
      return TreeNode("", [], children)
    }
    func nanosecondsPerRegulator(_ regulators: Int) throws -> Double {
      let blob = flatten(tree(regulators))
      let output = UnsafeMutableBufferPointer<DeviceTreeRegulatorConstraints>.allocate(
        capacity: regulators)
      let scratch = UnsafeMutableBufferPointer<DeviceTreeRegulatorConstraintScanFrame>.allocate(
        capacity: 4)
      scratch.initialize(repeating: DeviceTreeRegulatorConstraintScanFrame())
      defer {
        output.deallocate()
        scratch.deallocate()
      }
      var best = Double.infinity
      for _ in 0..<5 {
        var start = timespec()
        var end = timespec()
        clock_gettime(CLOCK_MONOTONIC, &start)
        let result = deviceTreeRegulatorConstraints(blob, into: output, scratchNodes: scratch)
        clock_gettime(CLOCK_MONOTONIC, &end)
        XCTAssertEqual(try result.get(), regulators)
        let elapsed =
          Double(end.tv_sec - start.tv_sec) * 1e9 + Double(end.tv_nsec - start.tv_nsec)
        best = min(best, elapsed / Double(regulators))
      }
      return best
    }
    let small = try nanosecondsPerRegulator(64)
    let large = try nanosecondsPerRegulator(4_096)
    print("devicetree regulator constraints: \(small) ns/regulator at 64, \(large) at 4,096")
    XCTAssertLessThan(large, max(small, 50) * 8)
  }
}
