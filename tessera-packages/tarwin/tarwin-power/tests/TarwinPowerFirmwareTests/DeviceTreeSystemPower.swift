import TarwinPower
import TarwinPowerFirmware
import XCTest

private struct DecodedSystemPower {
  var providerCount: Int
  var methodCount: Int
  var rows: [DeviceTreeSystemPowerMethod]
}

private func sysconProvider(
  _ name: String, handle: UInt32, status: String? = nil
) -> TreeNode {
  var properties: [(String, TreeNode.Value)] = [
    ("compatible", .texts(["syscon", "simple-mfd"])),
    ("phandle", .cells([handle])),
  ]
  if let status { properties.append(("status", .text(status))) }
  return TreeNode(name, properties)
}

private func powerMethod(
  _ name: String, compatible: String, map: UInt32?, offset: UInt32?,
  value: UInt32? = nil, mask: UInt32? = nil, status: String? = nil,
  extraProperties: [(String, TreeNode.Value)] = []
) -> TreeNode {
  var properties: [(String, TreeNode.Value)] = [
    ("compatible", .text(compatible)),
  ]
  if let map { properties.append(("regmap", .cells([map]))) }
  if let offset { properties.append(("offset", .cells([offset]))) }
  if let value { properties.append(("value", .cells([value]))) }
  if let mask { properties.append(("mask", .cells([mask]))) }
  if let status { properties.append(("status", .text(status))) }
  properties += extraProperties
  return TreeNode(name, properties)
}

private func decodeSystemPower(
  _ root: TreeNode,
  rowCapacity: Int = 256,
  providerCapacity: Int = 256,
  scratchCapacity: Int = 16
) -> Result<DecodedSystemPower, DeviceTreeSystemPowerFailure> {
  let blob = flatten(root)
  let rows = UnsafeMutableBufferPointer<DeviceTreeSystemPowerMethod>.allocate(capacity: rowCapacity)
  let providers = UnsafeMutableBufferPointer<DeviceTreeFirmwareProvider>.allocate(
    capacity: providerCapacity)
  let scratch = UnsafeMutableBufferPointer<DeviceTreeSystemPowerScanFrame>.allocate(
    capacity: scratchCapacity)
  scratch.initialize(repeating: DeviceTreeSystemPowerScanFrame())
  defer {
    rows.deallocate()
    providers.deallocate()
    scratch.deallocate()
  }
  return deviceTreeSystemPowerMethods(
    blob, into: rows, providers: providers, scratchNodes: scratch
  ).map {
    DecodedSystemPower(
      providerCount: $0.providerCount, methodCount: $0.methodCount,
      rows: Array(rows[0..<$0.methodCount]))
  }
}

final class DeviceTreeSystemPowerTests: XCTestCase {
  func testSysconPoweroffAndRebootDecodeExactRowsInTreeOrder() throws {
    let tree = TreeNode(
      "", [],
      [
        sysconProvider("pmu-syscon@0", handle: 7),
        powerMethod(
          "poweroff", compatible: "syscon-poweroff", map: 7, offset: 16,
          value: 2, mask: 3, extraProperties: [("phandle", .cells([21]))]),
        powerMethod(
          "reboot", compatible: "syscon-reboot", map: 7, offset: 32, value: 0x5a),
        powerMethod(
          "disabled-poweroff", compatible: "syscon-poweroff", map: 7, offset: 48,
          value: 1, mask: 1, status: "disabled"),
      ])
    let decoded = try decodeSystemPower(tree).get()
    let blob = flatten(tree)

    XCTAssertEqual(decoded.providerCount, 1)
    XCTAssertEqual(decoded.methodCount, 3)
    XCTAssertEqual(decoded.rows.map(\.kind), [.powerOff, .restart, .powerOff])
    XCTAssertTrue(decoded.rows[0].nodeIsNamed("poweroff", in: blob))
    XCTAssertEqual(decoded.rows[0].handle, 21)
    XCTAssertTrue(decoded.rows[0].mapIsNamed("pmu-syscon@0", in: blob))
    XCTAssertEqual(decoded.rows[0].mapHandle, 7)
    XCTAssertEqual(decoded.rows[0].write.offset, 16)
    XCTAssertEqual(decoded.rows[0].write.value, 2)
    XCTAssertEqual(decoded.rows[0].write.mask, 3)
    XCTAssertEqual(decoded.rows[1].write.mask, .max)
    XCTAssertEqual(decoded.rows[1].write.value, 0x5a)
    XCTAssertFalse(decoded.rows[2].enabled)
  }

  func testChildOfSysconUsesStructuralRegisterMapWithoutAPhandle() throws {
    let method = powerMethod(
      "poweroff", compatible: "syscon-poweroff", map: nil, offset: 12, value: 3, mask: 3)
    let tree = TreeNode(
      "", [],
      [
        TreeNode(
          "syscon@0",
          [("compatible", .texts(["syscon", "simple-mfd"]))],
          [method]),
      ])
    let decoded = try decodeSystemPower(tree).get()
    let blob = flatten(tree)
    XCTAssertEqual(decoded.methodCount, 1)
    XCTAssertTrue(decoded.rows[0].mapIsNamed("syscon@0", in: blob))
    XCTAssertEqual(decoded.rows[0].mapHandle, 0)
    XCTAssertEqual(decoded.rows[0].write.offset, 12)
  }

  func testStructuralChildOfDisabledOrNonSysconParentIsMalformed() throws {
    let method = powerMethod(
      "poweroff", compatible: "syscon-poweroff", map: nil, offset: 12, value: 3)
    let disabled = TreeNode(
      "", [],
      [
        TreeNode(
          "syscon@0",
          [("compatible", .text("syscon")), ("status", .text("disabled"))],
          [method]),
      ])
    XCTAssertEqual(decodeSystemPower(disabled).failure, .malformedMethod)

    let plain = TreeNode("", [], [TreeNode("plain@0", [], [method])])
    XCTAssertEqual(decodeSystemPower(plain).failure, .malformedMethod)
  }

  func testRegFormUsesParentAddressAndSizeWidthsAsTheRegisterOffset() throws {
    let method = powerMethod(
      "reboot", compatible: "syscon-reboot", map: nil, offset: nil, value: 1,
      extraProperties: [("reg", .cells([0x20, 4]))])
    let tree = TreeNode(
      "", [],
      [
        TreeNode(
          "syscon@0",
          [
            ("compatible", .texts(["syscon", "simple-mfd"])),
            ("#address-cells", .cells([1])),
            ("#size-cells", .cells([1])),
          ],
          [method]),
      ])
    let decoded = try decodeSystemPower(tree).get()
    XCTAssertEqual(decoded.rows.count, 1)
    XCTAssertEqual(decoded.rows[0].offsetSource, .reg)
    XCTAssertEqual(decoded.rows[0].write.offset, 0x20)

    let defaultWidthMethod = powerMethod(
      "default-width-reboot", compatible: "syscon-reboot", map: nil, offset: nil, value: 1,
      extraProperties: [("reg", .cells([0, 0x30, 4]))])
    let defaultWidthTree = TreeNode(
      "", [],
      [
        TreeNode(
          "syscon@1", [("compatible", .texts(["syscon", "simple-mfd"]))],
          [defaultWidthMethod]),
      ])
    let defaultWidth = try decodeSystemPower(defaultWidthTree).get()
    XCTAssertEqual(defaultWidth.rows[0].write.offset, 0x30)
  }

  func testExplicitOffsetWinsOverRegAndMalformedRegFailsClosed() throws {
    let both = powerMethod(
      "reboot", compatible: "syscon-reboot", map: nil, offset: 8, value: 1,
      extraProperties: [("reg", .cells([0x20, 4]))])
    let parentProperties: [(String, TreeNode.Value)] = [
      ("compatible", .texts(["syscon", "simple-mfd"])),
      ("#address-cells", .cells([1])),
      ("#size-cells", .cells([1])),
    ]
    let bothTree = TreeNode("", [], [TreeNode("syscon@0", parentProperties, [both])])
    let decoded = try decodeSystemPower(bothTree).get()
    XCTAssertEqual(decoded.rows[0].offsetSource, .offset)
    XCTAssertEqual(decoded.rows[0].write.offset, 8)

    let bad = powerMethod(
      "reboot", compatible: "syscon-reboot", map: nil, offset: nil, value: 1,
      extraProperties: [("reg", .cells([0x20, 2]))])
    let badTree = TreeNode("", [], [TreeNode("syscon@0", parentProperties, [bad])])
    XCTAssertEqual(decodeSystemPower(badTree).failure, .malformedMethod)
  }

  func testRestartPriorityIsExactAndDefaultsOnlyForRestart() throws {
    let tree = TreeNode(
      "", [],
      [
        sysconProvider("syscon@0", handle: 4),
        powerMethod(
          "reboot", compatible: "syscon-reboot", map: 4, offset: 0, value: 1,
          extraProperties: [("priority", .cells([33]))]),
        powerMethod("default-reboot", compatible: "syscon-reboot", map: 4, offset: 4, value: 1),
        powerMethod("poweroff", compatible: "syscon-poweroff", map: 4, offset: 8, value: 1),
      ])
    let decoded = try decodeSystemPower(tree).get()
    XCTAssertEqual(decoded.rows[0].restartPriority, 33)
    XCTAssertEqual(decoded.rows[1].restartPriority, 192)
    XCTAssertNil(decoded.rows[2].restartPriority)
  }

  func testPriorityOutsideTheHandlerRangeOrOnPoweroffIsMalformed() throws {
    let tooHigh = TreeNode(
      "", [],
      [
        sysconProvider("syscon@0", handle: 4),
        powerMethod(
          "reboot", compatible: "syscon-reboot", map: 4, offset: 0, value: 1,
          extraProperties: [("priority", .cells([256]))]),
      ])
    XCTAssertEqual(decodeSystemPower(tooHigh).failure, .malformedMethod)

    let poweroffPriority = TreeNode(
      "", [],
      [
        sysconProvider("syscon@0", handle: 4),
        powerMethod(
          "poweroff", compatible: "syscon-poweroff", map: 4, offset: 0, value: 1,
          extraProperties: [("priority", .cells([1]))]),
      ])
    XCTAssertEqual(decodeSystemPower(poweroffPriority).failure, .malformedMethod)
  }

  func testLegacyMaskOnlyFormUsesTheMaskAsTheValue() throws {
    let tree = TreeNode(
      "", [],
      [
        sysconProvider("syscon@0", handle: 4),
        powerMethod("poweroff", compatible: "syscon-poweroff", map: 4, offset: 8, mask: 0x7a),
      ])
    let decoded = try decodeSystemPower(tree).get()
    XCTAssertEqual(decoded.rows.count, 1)
    XCTAssertEqual(decoded.rows[0].write.value, 0x7a)
    XCTAssertEqual(decoded.rows[0].write.mask, .max)
  }

  func testUnknownDisabledOrNonSysconRegisterMapIsMalformed() throws {
    let unknown = TreeNode(
      "", [],
      [powerMethod("poweroff", compatible: "syscon-poweroff", map: 99, offset: 0, value: 1)])
    XCTAssertEqual(decodeSystemPower(unknown).failure, .malformedMethod)

    let disabled = TreeNode(
      "", [],
      [
        sysconProvider("syscon@0", handle: 4, status: "disabled"),
        powerMethod("poweroff", compatible: "syscon-poweroff", map: 4, offset: 0, value: 1),
      ])
    XCTAssertEqual(decodeSystemPower(disabled).failure, .malformedMethod)

    let notSyscon = TreeNode(
      "", [],
      [
        TreeNode("registers@0", [("phandle", .cells([4]))]),
        powerMethod("poweroff", compatible: "syscon-poweroff", map: 4, offset: 0, value: 1),
      ])
    XCTAssertEqual(decodeSystemPower(notSyscon).failure, .malformedMethod)
  }

  func testMalformedWriteShapesAndMissingEvidenceFailBeforePublication() throws {
    let missingValue = TreeNode(
      "", [],
      [
        sysconProvider("syscon@0", handle: 4),
        powerMethod("poweroff", compatible: "syscon-poweroff", map: 4, offset: 0),
      ])
    XCTAssertEqual(decodeSystemPower(missingValue).failure, .malformedMethod)

    let unaligned = TreeNode(
      "", [],
      [
        sysconProvider("syscon@0", handle: 4),
        powerMethod("poweroff", compatible: "syscon-poweroff", map: 4, offset: 2, value: 1),
      ])
    XCTAssertEqual(decodeSystemPower(unaligned).failure, .malformedMethod)

    let outsideMask = TreeNode(
      "", [],
      [
        sysconProvider("syscon@0", handle: 4),
        powerMethod(
          "poweroff", compatible: "syscon-poweroff", map: 4, offset: 0, value: 3, mask: 1),
      ])
    XCTAssertEqual(decodeSystemPower(outsideMask).failure, .malformedMethod)

    let zeroMask = TreeNode(
      "", [],
      [
        sysconProvider("syscon@0", handle: 4),
        powerMethod(
          "poweroff", compatible: "syscon-poweroff", map: 4, offset: 0, value: 0, mask: 0),
      ])
    XCTAssertEqual(decodeSystemPower(zeroMask).failure, .malformedMethod)
  }

  func testDuplicateSysconProviderHandleIsMalformedProviderEvidence() throws {
    let tree = TreeNode(
      "", [],
      [
        sysconProvider("first@0", handle: 4),
        sysconProvider("second@0", handle: 4),
        powerMethod("poweroff", compatible: "syscon-poweroff", map: 4, offset: 0, value: 1),
      ])
    XCTAssertEqual(decodeSystemPower(tree).failure, .malformedProvider)
  }

  func testContradictoryCompatiblesDuplicatePropertiesAndCapacityFailClosed() throws {
    let both = TreeNode(
      "", [],
      [
        sysconProvider("syscon@0", handle: 4),
        TreeNode(
          "poweroff",
          [
            ("compatible", .texts(["syscon-poweroff", "syscon-reboot"])),
            ("regmap", .cells([4])),
            ("offset", .cells([0])),
            ("value", .cells([1])),
          ]),
      ])
    XCTAssertEqual(decodeSystemPower(both).failure, .malformedMethod)

    let duplicateCompatible = TreeNode(
      "", [],
      [
        sysconProvider("syscon@0", handle: 4),
        powerMethod(
          "poweroff", compatible: "syscon-poweroff", map: 4, offset: 0, value: 1,
          extraProperties: [("compatible", .text("syscon-reboot"))]),
      ])
    XCTAssertEqual(decodeSystemPower(duplicateCompatible).failure, .malformedTree)

    let duplicateOffset = TreeNode(
      "", [],
      [
        sysconProvider("syscon@0", handle: 4),
        powerMethod(
          "poweroff", compatible: "syscon-poweroff", map: 4, offset: 0, value: 1,
          extraProperties: [("offset", .cells([4]))]),
      ])
    XCTAssertEqual(decodeSystemPower(duplicateOffset).failure, .malformedMethod)

    let tree = TreeNode(
      "", [],
      [
        sysconProvider("syscon@0", handle: 4),
        powerMethod("poweroff", compatible: "syscon-poweroff", map: 4, offset: 0, value: 1),
      ])
    XCTAssertEqual(decodeSystemPower(tree, rowCapacity: 0).failure, .capacity)
    XCTAssertEqual(decodeSystemPower(tree, providerCapacity: 0).failure, .capacity)
    XCTAssertEqual(decodeSystemPower(tree, scratchCapacity: 1).failure, .capacity)
  }

  func testFailureBeforeOutputPublicationLeavesMethodStorageUntouched() throws {
    let tree = TreeNode(
      "", [],
      [
        sysconProvider("syscon@0", handle: 4),
        powerMethod("good", compatible: "syscon-poweroff", map: 4, offset: 0, value: 1),
        powerMethod("bad", compatible: "syscon-reboot", map: 4, offset: 2, value: 1),
      ])
    let blob = flatten(tree)
    let rows = UnsafeMutableBufferPointer<DeviceTreeSystemPowerMethod>.allocate(capacity: 2)
    let providers = UnsafeMutableBufferPointer<DeviceTreeFirmwareProvider>.allocate(capacity: 2)
    let scratch = UnsafeMutableBufferPointer<DeviceTreeSystemPowerScanFrame>.allocate(capacity: 4)
    scratch.initialize(repeating: DeviceTreeSystemPowerScanFrame())
    defer {
      rows.deallocate()
      providers.deallocate()
      scratch.deallocate()
    }
    let sentinelWrite = try XCTUnwrap(SystemPowerRegisterWrite(offset: 0, value: 9, mask: .max))
    rows.initializeElement(
      at: 0,
      to: DeviceTreeSystemPowerMethod(
        kind: .restart, nodeNameOffset: 1, nodeNameLength: 2, handle: 77, enabled: false,
        mapNameOffset: 3, mapNameLength: 4, mapHandle: 78, write: sentinelWrite))
    XCTAssertEqual(
      deviceTreeSystemPowerMethods(blob, into: rows, providers: providers, scratchNodes: scratch)
        .failure,
      .malformedMethod)
    XCTAssertEqual(rows[0].handle, 77)
    XCTAssertEqual(rows[0].write.value, 9)
  }

  /// Validation and publication are linear in the firmware rows they read.
  /// The large shape must not become quadratic in the number of syscon
  /// methods merely because references resolve through the sorted provider
  /// table and validation uses two immutable passes.
  func testDecodeScalesLinearlyWithSystemPowerRows() throws {
    func tree(_ rows: Int) -> TreeNode {
      TreeNode(
        "", [],
        [sysconProvider("syscon@0", handle: 4)]
          + (0..<rows).map {
            powerMethod(
              "poweroff\($0)", compatible: "syscon-poweroff", map: 4,
              offset: UInt32(($0 % 16) * 4), value: 1)
          })
    }
    func nanosecondsPerRow(_ rowsCount: Int) throws -> Double {
      let blob = flatten(tree(rowsCount))
      let rows = UnsafeMutableBufferPointer<DeviceTreeSystemPowerMethod>.allocate(
        capacity: rowsCount)
      let providers = UnsafeMutableBufferPointer<DeviceTreeFirmwareProvider>.allocate(capacity: 8)
      let scratch = UnsafeMutableBufferPointer<DeviceTreeSystemPowerScanFrame>.allocate(capacity: 4)
      scratch.initialize(repeating: DeviceTreeSystemPowerScanFrame())
      defer {
        rows.deallocate()
        providers.deallocate()
        scratch.deallocate()
      }
      var best = Double.infinity
      for _ in 0..<5 {
        var start = timespec()
        var end = timespec()
        clock_gettime(CLOCK_MONOTONIC, &start)
        let decoded = try deviceTreeSystemPowerMethods(
          blob, into: rows, providers: providers, scratchNodes: scratch
        ).get()
        clock_gettime(CLOCK_MONOTONIC, &end)
        XCTAssertEqual(decoded.methodCount, rowsCount)
        let elapsed = Double(end.tv_sec - start.tv_sec) * 1e9 + Double(end.tv_nsec - start.tv_nsec)
        best = min(best, elapsed / Double(rowsCount))
      }
      return best
    }
    let small = try nanosecondsPerRow(64)
    let large = try nanosecondsPerRow(4_096)
    print("devicetree syscon system power: \(small) ns/row at 64, \(large) at 4,096")
    XCTAssertLessThan(large, max(small, 50) * 8)
  }
}
