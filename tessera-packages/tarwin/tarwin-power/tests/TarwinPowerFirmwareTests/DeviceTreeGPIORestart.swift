import TarwinPowerFirmware
import XCTest

private struct DecodedGPIORestart {
  var providerCount: Int
  var methodCount: Int
  var rows: [DeviceTreeGPIORestartMethod]
}

private func restartGPIOProvider(
  _ name: String, handle: UInt32, cells: UInt32 = 2, status: String? = nil,
  omitController: Bool = false, omitCells: Bool = false
) -> TreeNode {
  var properties: [(String, TreeNode.Value)] = [("phandle", .cells([handle]))]
  if !omitController { properties.append(("gpio-controller", .empty)) }
  if !omitCells { properties.append(("#gpio-cells", .cells([cells]))) }
  if let status { properties.append(("status", .text(status))) }
  return TreeNode(name, properties)
}

private func gpioRestart(
  _ name: String, tuple: [UInt32], status: String? = nil,
  openSource: Bool = false, activeDelay: UInt32? = nil, inactiveDelay: UInt32? = nil,
  waitDelay: UInt32? = nil, priority: UInt32? = nil,
  extraProperties: [(String, TreeNode.Value)] = []
) -> TreeNode {
  var properties: [(String, TreeNode.Value)] = [
    ("compatible", .text("gpio-restart")),
    ("gpios", .cells(tuple)),
  ]
  if openSource { properties.append(("open-source", .empty)) }
  if let activeDelay { properties.append(("active-delay", .cells([activeDelay]))) }
  if let inactiveDelay { properties.append(("inactive-delay", .cells([inactiveDelay]))) }
  if let waitDelay { properties.append(("wait-delay", .cells([waitDelay]))) }
  if let priority { properties.append(("priority", .cells([priority]))) }
  if let status { properties.append(("status", .text(status))) }
  properties += extraProperties
  return TreeNode(name, properties)
}

private func decodeGPIORestart(
  _ root: TreeNode,
  rowCapacity: Int = 256,
  providerCapacity: Int = 256,
  scratchCapacity: Int = 16
) -> Result<DecodedGPIORestart, DeviceTreeSystemPowerFailure> {
  let blob = flatten(root)
  let rows = UnsafeMutableBufferPointer<DeviceTreeGPIORestartMethod>.allocate(
    capacity: rowCapacity)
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
  return deviceTreeGPIORestartMethods(
    blob, into: rows, providers: providers, scratchNodes: scratch
  ).map {
    DecodedGPIORestart(
      providerCount: $0.providerCount, methodCount: $0.methodCount,
      rows: Array(rows[0..<$0.methodCount]))
  }
}

final class DeviceTreeGPIORestartTests: XCTestCase {
  func testRestartDecodesExactSpecifierPolarityOpenSourceAndTiming() throws {
    let tree = TreeNode(
      "", [],
      [
        restartGPIOProvider("gpio@0", handle: 5),
        gpioRestart(
          "restart", tuple: [5, 30, 1], openSource: true,
          activeDelay: 20, inactiveDelay: 30, waitDelay: 900, priority: 255,
          extraProperties: [("phandle", .cells([12]))]),
        gpioRestart("default-restart", tuple: [5, 31, 0], status: "disabled"),
      ])
    let decoded = try decodeGPIORestart(tree).get()
    let blob = flatten(tree)

    XCTAssertEqual(decoded.providerCount, 1)
    XCTAssertEqual(decoded.methodCount, 2)
    XCTAssertTrue(decoded.rows[0].nodeIsNamed("restart", in: blob))
    XCTAssertTrue(decoded.rows[0].providerIsNamed("gpio@0", in: blob))
    XCTAssertEqual(decoded.rows[0].handle, 12)
    XCTAssertEqual(decoded.rows[0].gpioSpecifierCell(blob, at: 0), 30)
    XCTAssertEqual(decoded.rows[0].gpioSpecifierCell(blob, at: 1), 1)
    XCTAssertNil(decoded.rows[0].gpioSpecifierCell(blob, at: 2))
    XCTAssertEqual(decoded.rows[0].gpioIsActiveLow(blob), true)
    XCTAssertTrue(decoded.rows[0].openSource)
    XCTAssertEqual(decoded.rows[0].timing.activeDelayMilliseconds, 20)
    XCTAssertEqual(decoded.rows[0].timing.inactiveDelayMilliseconds, 30)
    XCTAssertEqual(decoded.rows[0].timing.waitDelayMilliseconds, 900)
    XCTAssertEqual(decoded.rows[0].resolvedPriority, 255)
    XCTAssertFalse(decoded.rows[1].enabled)
    XCTAssertFalse(decoded.rows[1].openSource)
    XCTAssertEqual(decoded.rows[1].gpioIsActiveLow(blob), false)
    XCTAssertEqual(decoded.rows[1].timing.activeDelayMilliseconds, 100)
    XCTAssertEqual(decoded.rows[1].timing.inactiveDelayMilliseconds, 100)
    XCTAssertEqual(decoded.rows[1].timing.waitDelayMilliseconds, 3_000)
    XCTAssertEqual(decoded.rows[1].resolvedPriority, 129)
  }

  func testZeroDelaysAreExactEvidenceRatherThanOmission() throws {
    let tree = TreeNode(
      "", [],
      [
        restartGPIOProvider("gpio@0", handle: 5),
        gpioRestart("restart", tuple: [5, 1, 0], activeDelay: 0, inactiveDelay: 0, waitDelay: 0),
      ])
    let decoded = try decodeGPIORestart(tree).get()
    XCTAssertEqual(decoded.rows[0].activeDelayMilliseconds, 0)
    XCTAssertEqual(decoded.rows[0].inactiveDelayMilliseconds, 0)
    XCTAssertEqual(decoded.rows[0].waitDelayMilliseconds, 0)
    XCTAssertEqual(decoded.rows[0].timing.waitDelayMilliseconds, 0)
  }

  func testRestartPulseUsesActiveInactiveActiveThenWaitDeadline() throws {
    let tree = TreeNode(
      "", [],
      [
        restartGPIOProvider("gpio@0", handle: 5),
        gpioRestart(
          "restart", tuple: [5, 1, 0], activeDelay: 2, inactiveDelay: 3, waitDelay: 4),
      ])
    let decoded = try decodeGPIORestart(tree).get()
    var pulse = decoded.rows[0].pulse()
    let start: UInt64 = 1_000
    let first = pulse.begin(at: start)
    XCTAssertEqual(first.drive, .active)
    XCTAssertEqual(first.nextDeadline, start + 2_000_000)
    let second = pulse.advance()
    XCTAssertEqual(second?.drive, .inactive)
    XCTAssertEqual(second?.nextDeadline, start + 5_000_000)
    let third = pulse.advance()
    XCTAssertEqual(third?.drive, .active)
    XCTAssertEqual(third?.nextDeadline, start + 9_000_000)
    XCTAssertEqual(pulse.advance()?.timedOut, true)
    XCTAssertTrue(pulse.timedOut)
    XCTAssertNil(pulse.advance())
  }

  func testUnknownDisabledOrMalformedGPIOProviderFailsClosed() throws {
    let unknown = TreeNode(
      "", [], [gpioRestart("restart", tuple: [99, 1, 0])])
    XCTAssertEqual(decodeGPIORestart(unknown).failure, .malformedMethod)

    let disabled = TreeNode(
      "", [],
      [
        restartGPIOProvider("gpio@0", handle: 5, status: "disabled"),
        gpioRestart("restart", tuple: [5, 1, 0]),
      ])
    XCTAssertEqual(decodeGPIORestart(disabled).failure, .malformedMethod)

    let missingController = TreeNode(
      "", [],
      [
        restartGPIOProvider("gpio@0", handle: 5, omitController: true),
        gpioRestart("restart", tuple: [5, 1, 0]),
      ])
    XCTAssertEqual(decodeGPIORestart(missingController).failure, .malformedProvider)

    let missingCells = TreeNode(
      "", [],
      [
        restartGPIOProvider("gpio@0", handle: 5, omitCells: true),
        gpioRestart("restart", tuple: [5, 1, 0]),
      ])
    XCTAssertEqual(decodeGPIORestart(missingCells).failure, .malformedProvider)
  }

  func testSpecifierWidthAndTupleShapeAreExact() throws {
    let tooNarrow = TreeNode(
      "", [],
      [
        restartGPIOProvider("gpio@0", handle: 5, cells: 1),
        gpioRestart("restart", tuple: [5, 1]),
      ])
    XCTAssertEqual(decodeGPIORestart(tooNarrow).failure, .malformedMethod)

    let wrongLength = TreeNode(
      "", [],
      [
        restartGPIOProvider("gpio@0", handle: 5),
        gpioRestart("restart", tuple: [5, 1]),
      ])
    XCTAssertEqual(decodeGPIORestart(wrongLength).failure, .malformedMethod)

    let twoTuples = TreeNode(
      "", [],
      [
        restartGPIOProvider("gpio@0", handle: 5),
        gpioRestart("restart", tuple: [5, 1, 0, 5, 2, 0]),
      ])
    XCTAssertEqual(decodeGPIORestart(twoTuples).failure, .malformedMethod)

    let wideProvider = TreeNode(
      "", [],
      [
        restartGPIOProvider("gpio@0", handle: 5, cells: 3),
        gpioRestart("restart", tuple: [5, 8, 44, 1]),
      ])
    let decoded = try decodeGPIORestart(wideProvider).get()
    XCTAssertEqual(decoded.rows.count, 1)
    XCTAssertEqual(decoded.rows[0].gpioSpecifierCells, 3)
    XCTAssertEqual(decoded.rows[0].gpioFlags(flatten(wideProvider)), 1)
  }

  func testMalformedOptionalPropertiesAndCapacityFailClosed() throws {
    let valuedOpenSource = TreeNode(
      "", [],
      [
        restartGPIOProvider("gpio@0", handle: 5),
        gpioRestart(
          "restart", tuple: [5, 1, 0], extraProperties: [("open-source", .cells([1]))]),
      ])
    XCTAssertEqual(decodeGPIORestart(valuedOpenSource).failure, .malformedMethod)

    let duplicateWait = TreeNode(
      "", [],
      [
        restartGPIOProvider("gpio@0", handle: 5),
        gpioRestart(
          "restart", tuple: [5, 1, 0], waitDelay: 5,
          extraProperties: [("wait-delay", .cells([6]))]),
      ])
    XCTAssertEqual(decodeGPIORestart(duplicateWait).failure, .malformedMethod)

    let tree = TreeNode(
      "", [],
      [
        restartGPIOProvider("gpio@0", handle: 5),
        gpioRestart("restart", tuple: [5, 1, 0]),
      ])
    XCTAssertEqual(decodeGPIORestart(tree, rowCapacity: 0).failure, .capacity)
    XCTAssertEqual(decodeGPIORestart(tree, providerCapacity: 0).failure, .capacity)
    XCTAssertEqual(decodeGPIORestart(tree, scratchCapacity: 1).failure, .capacity)
  }

  func testPowerMethodCompatiblesAreNotCombinable() throws {
    let tree = TreeNode(
      "", [],
      [
        restartGPIOProvider("gpio@0", handle: 5),
        TreeNode(
          "restart",
          [
            ("compatible", .texts(["gpio-restart", "gpio-poweroff"])),
            ("gpios", .cells([5, 1, 0])),
          ]),
      ])
    XCTAssertEqual(decodeGPIORestart(tree).failure, .malformedMethod)
  }

  func testPriorityOutsideTheHandlerRangeIsMalformed() throws {
    let tree = TreeNode(
      "", [],
      [
        restartGPIOProvider("gpio@0", handle: 5),
        gpioRestart("restart", tuple: [5, 1, 0], priority: 256),
      ])
    XCTAssertEqual(decodeGPIORestart(tree).failure, .malformedMethod)
  }

  func testDuplicateProviderHandleIsMalformedProviderEvidence() throws {
    let tree = TreeNode(
      "", [],
      [
        restartGPIOProvider("first@0", handle: 5),
        restartGPIOProvider("second@0", handle: 5),
        gpioRestart("restart", tuple: [5, 1, 0]),
      ])
    XCTAssertEqual(decodeGPIORestart(tree).failure, .malformedProvider)
  }

  func testFailureBeforeOutputPublicationLeavesMethodStorageUntouched() throws {
    let tree = TreeNode(
      "", [],
      [
        restartGPIOProvider("gpio@0", handle: 5),
        gpioRestart("good", tuple: [5, 1, 0]),
        gpioRestart("bad", tuple: [5, 2]),
      ])
    let blob = flatten(tree)
    let rows = UnsafeMutableBufferPointer<DeviceTreeGPIORestartMethod>.allocate(capacity: 2)
    let providers = UnsafeMutableBufferPointer<DeviceTreeFirmwareProvider>.allocate(capacity: 2)
    let scratch = UnsafeMutableBufferPointer<DeviceTreeSystemPowerScanFrame>.allocate(capacity: 4)
    scratch.initialize(repeating: DeviceTreeSystemPowerScanFrame())
    defer {
      rows.deallocate()
      providers.deallocate()
      scratch.deallocate()
    }
    rows.initializeElement(
      at: 0,
      to: DeviceTreeGPIORestartMethod(
        nodeNameOffset: 1, nodeNameLength: 2, handle: 77, enabled: false,
        providerNameOffset: 3, providerNameLength: 4, providerHandle: 78,
        gpioSpecifierOffset: 5, gpioSpecifierCells: 2, openSource: true,
        activeDelayMilliseconds: 6, inactiveDelayMilliseconds: 7,
        waitDelayMilliseconds: 8))
    XCTAssertEqual(
      deviceTreeGPIORestartMethods(blob, into: rows, providers: providers, scratchNodes: scratch)
        .failure,
      .malformedMethod)
    XCTAssertEqual(rows[0].handle, 77)
    XCTAssertEqual(rows[0].gpioSpecifierOffset, 5)
  }

  /// Provider lookup is binary after sorting and validation/publication use
  /// fixed immutable passes, so large tables stay proportional to rows rather
  /// than quadratic in the number of restart methods.
  func testDecodeScalesLinearlyWithGPIORestartRows() throws {
    func tree(_ rows: Int) -> TreeNode {
      TreeNode(
        "", [],
        [restartGPIOProvider("gpio@0", handle: 5)]
          + (0..<rows).map {
            gpioRestart("restart\($0)", tuple: [5, UInt32($0 % 32), UInt32($0 & 1)])
          })
    }
    func nanosecondsPerRow(_ rowsCount: Int) throws -> Double {
      let blob = flatten(tree(rowsCount))
      let rows = UnsafeMutableBufferPointer<DeviceTreeGPIORestartMethod>.allocate(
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
        let decoded = try deviceTreeGPIORestartMethods(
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
    print("devicetree GPIO restart: \(small) ns/row at 64, \(large) at 4,096")
    XCTAssertLessThan(large, max(small, 50) * 8)
  }
}
