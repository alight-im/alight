import TarwinPowerFirmware
import XCTest

private struct DecodedGPIOPowerOff {
  var providerCount: Int
  var methodCount: Int
  var rows: [DeviceTreeGPIOPowerOffMethod]
}

private func gpioProvider(
  _ name: String, handle: UInt32, cells: UInt32 = 2, status: String? = nil,
  omitController: Bool = false, omitCells: Bool = false
) -> TreeNode {
  var properties: [(String, TreeNode.Value)] = [("phandle", .cells([handle]))]
  if !omitController { properties.append(("gpio-controller", .empty)) }
  if !omitCells { properties.append(("#gpio-cells", .cells([cells]))) }
  if let status { properties.append(("status", .text(status))) }
  return TreeNode(name, properties)
}

private func gpioPowerOff(
  _ name: String, tuple: [UInt32], status: String? = nil,
  input: Bool = false, activeDelay: UInt32? = nil, inactiveDelay: UInt32? = nil,
  timeout: UInt32? = nil, priority: UInt32? = nil,
  extraProperties: [(String, TreeNode.Value)] = []
) -> TreeNode {
  var properties: [(String, TreeNode.Value)] = [
    ("compatible", .text("gpio-poweroff")),
    ("gpios", .cells(tuple)),
  ]
  if input { properties.append(("input", .empty)) }
  if let activeDelay { properties.append(("active-delay-ms", .cells([activeDelay]))) }
  if let inactiveDelay { properties.append(("inactive-delay-ms", .cells([inactiveDelay]))) }
  if let timeout { properties.append(("timeout-ms", .cells([timeout]))) }
  if let priority { properties.append(("priority", .cells([priority]))) }
  if let status { properties.append(("status", .text(status))) }
  properties += extraProperties
  return TreeNode(name, properties)
}

private func decodeGPIOPowerOff(
  _ root: TreeNode,
  rowCapacity: Int = 256,
  providerCapacity: Int = 256,
  scratchCapacity: Int = 16
) -> Result<DecodedGPIOPowerOff, DeviceTreeSystemPowerFailure> {
  let blob = flatten(root)
  let rows = UnsafeMutableBufferPointer<DeviceTreeGPIOPowerOffMethod>.allocate(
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
  return deviceTreeGPIOPowerOffMethods(
    blob, into: rows, providers: providers, scratchNodes: scratch
  ).map {
    DecodedGPIOPowerOff(
      providerCount: $0.providerCount, methodCount: $0.methodCount,
      rows: Array(rows[0..<$0.methodCount]))
  }
}

final class DeviceTreeGPIOPowerOffTests: XCTestCase {
  func testPowerOffDecodesExactSpecifierPolarityInputAndTiming() throws {
    let tree = TreeNode(
      "", [],
      [
        gpioProvider("gpio@0", handle: 5),
        gpioPowerOff(
          "poweroff", tuple: [5, 30, 1], input: true,
          activeDelay: 20, inactiveDelay: 30, timeout: 900, priority: 44,
          extraProperties: [("phandle", .cells([12]))]),
        gpioPowerOff("default-poweroff", tuple: [5, 31, 0], status: "disabled"),
      ])
    let decoded = try decodeGPIOPowerOff(tree).get()
    let blob = flatten(tree)

    XCTAssertEqual(decoded.providerCount, 1)
    XCTAssertEqual(decoded.methodCount, 2)
    XCTAssertTrue(decoded.rows[0].nodeIsNamed("poweroff", in: blob))
    XCTAssertTrue(decoded.rows[0].providerIsNamed("gpio@0", in: blob))
    XCTAssertEqual(decoded.rows[0].handle, 12)
    XCTAssertEqual(decoded.rows[0].gpioSpecifierCell(blob, at: 0), 30)
    XCTAssertEqual(decoded.rows[0].gpioSpecifierCell(blob, at: 1), 1)
    XCTAssertNil(decoded.rows[0].gpioSpecifierCell(blob, at: 2))
    XCTAssertEqual(decoded.rows[0].gpioIsActiveLow(blob), true)
    XCTAssertTrue(decoded.rows[0].input)
    XCTAssertEqual(decoded.rows[0].timing.activeDelayMilliseconds, 20)
    XCTAssertEqual(decoded.rows[0].timing.inactiveDelayMilliseconds, 30)
    XCTAssertEqual(decoded.rows[0].timing.timeoutMilliseconds, 900)
    XCTAssertEqual(decoded.rows[0].resolvedPriority, 44)
    XCTAssertFalse(decoded.rows[1].enabled)
    XCTAssertFalse(decoded.rows[1].input)
    XCTAssertEqual(decoded.rows[1].gpioIsActiveLow(blob), false)
    XCTAssertEqual(decoded.rows[1].timing.activeDelayMilliseconds, 100)
    XCTAssertEqual(decoded.rows[1].timing.inactiveDelayMilliseconds, 100)
    XCTAssertEqual(decoded.rows[1].timing.timeoutMilliseconds, 3_000)
    XCTAssertEqual(decoded.rows[1].resolvedPriority, 0)
  }

  func testUnknownDisabledOrMalformedGPIOProviderFailsClosed() throws {
    let unknown = TreeNode(
      "", [], [gpioPowerOff("poweroff", tuple: [99, 1, 0])])
    XCTAssertEqual(decodeGPIOPowerOff(unknown).failure, .malformedMethod)

    let disabled = TreeNode(
      "", [],
      [
        gpioProvider("gpio@0", handle: 5, status: "disabled"),
        gpioPowerOff("poweroff", tuple: [5, 1, 0]),
      ])
    XCTAssertEqual(decodeGPIOPowerOff(disabled).failure, .malformedMethod)

    let missingController = TreeNode(
      "", [],
      [
        gpioProvider("gpio@0", handle: 5, omitController: true),
        gpioPowerOff("poweroff", tuple: [5, 1, 0]),
      ])
    XCTAssertEqual(decodeGPIOPowerOff(missingController).failure, .malformedProvider)

    let missingCells = TreeNode(
      "", [],
      [
        gpioProvider("gpio@0", handle: 5, omitCells: true),
        gpioPowerOff("poweroff", tuple: [5, 1, 0]),
      ])
    XCTAssertEqual(decodeGPIOPowerOff(missingCells).failure, .malformedProvider)
  }

  func testSpecifierWidthAndTupleShapeAreExact() throws {
    let tooNarrow = TreeNode(
      "", [],
      [
        gpioProvider("gpio@0", handle: 5, cells: 1),
        gpioPowerOff("poweroff", tuple: [5, 1]),
      ])
    XCTAssertEqual(decodeGPIOPowerOff(tooNarrow).failure, .malformedMethod)

    let wrongLength = TreeNode(
      "", [],
      [
        gpioProvider("gpio@0", handle: 5),
        gpioPowerOff("poweroff", tuple: [5, 1]),
      ])
    XCTAssertEqual(decodeGPIOPowerOff(wrongLength).failure, .malformedMethod)

    let twoTuples = TreeNode(
      "", [],
      [
        gpioProvider("gpio@0", handle: 5),
        gpioPowerOff("poweroff", tuple: [5, 1, 0, 5, 2, 0]),
      ])
    XCTAssertEqual(decodeGPIOPowerOff(twoTuples).failure, .malformedMethod)

    let wideProvider = TreeNode(
      "", [],
      [
        gpioProvider("gpio@0", handle: 5, cells: 3),
        gpioPowerOff("poweroff", tuple: [5, 8, 44, 1]),
      ])
    let decoded = try decodeGPIOPowerOff(wideProvider).get()
    XCTAssertEqual(decoded.rows.count, 1)
    XCTAssertEqual(decoded.rows[0].gpioSpecifierCells, 3)
    XCTAssertEqual(decoded.rows[0].gpioFlags(flatten(wideProvider)), 1)
  }

  func testMalformedOptionalPropertiesAndCapacityFailClosed() throws {
    let valuedInput = TreeNode(
      "", [],
      [
        gpioProvider("gpio@0", handle: 5),
        gpioPowerOff(
          "poweroff", tuple: [5, 1, 0], extraProperties: [("input", .cells([1]))]),
      ])
    XCTAssertEqual(decodeGPIOPowerOff(valuedInput).failure, .malformedMethod)

    let duplicateTimeout = TreeNode(
      "", [],
      [
        gpioProvider("gpio@0", handle: 5),
        gpioPowerOff(
          "poweroff", tuple: [5, 1, 0], timeout: 5,
          extraProperties: [("timeout-ms", .cells([6]))]),
      ])
    XCTAssertEqual(decodeGPIOPowerOff(duplicateTimeout).failure, .malformedMethod)

    let tree = TreeNode(
      "", [],
      [
        gpioProvider("gpio@0", handle: 5),
        gpioPowerOff("poweroff", tuple: [5, 1, 0]),
      ])
    XCTAssertEqual(decodeGPIOPowerOff(tree, rowCapacity: 0).failure, .capacity)
    XCTAssertEqual(decodeGPIOPowerOff(tree, providerCapacity: 0).failure, .capacity)
    XCTAssertEqual(decodeGPIOPowerOff(tree, scratchCapacity: 1).failure, .capacity)
  }

  func testPriorityOutsideTheHandlerRangeIsMalformed() throws {
    let tree = TreeNode(
      "", [],
      [
        gpioProvider("gpio@0", handle: 5),
        gpioPowerOff("poweroff", tuple: [5, 1, 0], priority: 256),
      ])
    XCTAssertEqual(decodeGPIOPowerOff(tree).failure, .malformedMethod)
  }

  func testDuplicateProviderHandleIsMalformedProviderEvidence() throws {
    let tree = TreeNode(
      "", [],
      [
        gpioProvider("first@0", handle: 5),
        gpioProvider("second@0", handle: 5),
        gpioPowerOff("poweroff", tuple: [5, 1, 0]),
      ])
    XCTAssertEqual(decodeGPIOPowerOff(tree).failure, .malformedProvider)
  }

  func testFailureBeforeOutputPublicationLeavesMethodStorageUntouched() throws {
    let tree = TreeNode(
      "", [],
      [
        gpioProvider("gpio@0", handle: 5),
        gpioPowerOff("good", tuple: [5, 1, 0]),
        gpioPowerOff("bad", tuple: [5, 2]),
      ])
    let blob = flatten(tree)
    let rows = UnsafeMutableBufferPointer<DeviceTreeGPIOPowerOffMethod>.allocate(capacity: 2)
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
      to: DeviceTreeGPIOPowerOffMethod(
        nodeNameOffset: 1, nodeNameLength: 2, handle: 77, enabled: false,
        providerNameOffset: 3, providerNameLength: 4, providerHandle: 78,
        gpioSpecifierOffset: 5, gpioSpecifierCells: 2, input: true,
        activeDelayMilliseconds: 6, inactiveDelayMilliseconds: 7,
        timeoutMilliseconds: 8))
    XCTAssertEqual(
      deviceTreeGPIOPowerOffMethods(blob, into: rows, providers: providers, scratchNodes: scratch)
        .failure,
      .malformedMethod)
    XCTAssertEqual(rows[0].handle, 77)
    XCTAssertEqual(rows[0].gpioSpecifierOffset, 5)
  }

  /// GPIO provider lookup is binary after sorting and validation/publication
  /// use fixed immutable passes, so large tables stay proportional to rows
  /// rather than quadratic in the number of power-off methods.
  func testDecodeScalesLinearlyWithGPIOPowerOffRows() throws {
    func tree(_ rows: Int) -> TreeNode {
      TreeNode(
        "", [],
        [gpioProvider("gpio@0", handle: 5)]
          + (0..<rows).map {
            gpioPowerOff("poweroff\($0)", tuple: [5, UInt32($0 % 32), UInt32($0 & 1)])
          })
    }
    func nanosecondsPerRow(_ rowsCount: Int) throws -> Double {
      let blob = flatten(tree(rowsCount))
      let rows = UnsafeMutableBufferPointer<DeviceTreeGPIOPowerOffMethod>.allocate(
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
        let decoded = try deviceTreeGPIOPowerOffMethods(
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
    print("devicetree GPIO poweroff: \(small) ns/row at 64, \(large) at 4,096")
    XCTAssertLessThan(large, max(small, 50) * 8)
  }
}
