import TarwinPower
import TarwinPowerFirmware
import XCTest

private func sysconPowerOff(enabled: Bool = true, handle: UInt32 = 0) -> DeviceTreeSystemPowerMethod {
  DeviceTreeSystemPowerMethod(
    kind: .powerOff, nodeNameOffset: 1, nodeNameLength: 2, handle: handle, enabled: enabled,
    mapNameOffset: 3, mapNameLength: 4, mapHandle: 9,
    write: SystemPowerRegisterWrite(offset: 0, value: 1, mask: .max)!)
}

private func gpioPowerOffRow(_ priority: UInt32?, enabled: Bool = true, handle: UInt32 = 0) -> DeviceTreeGPIOPowerOffMethod {
  DeviceTreeGPIOPowerOffMethod(
    nodeNameOffset: 5, nodeNameLength: 6, handle: handle, enabled: enabled,
    providerNameOffset: 7, providerNameLength: 8, providerHandle: 10,
    gpioSpecifierOffset: 11, gpioSpecifierCells: 2, input: false,
    activeDelayMilliseconds: nil, inactiveDelayMilliseconds: nil,
    timeoutMilliseconds: nil, priority: priority)
}

private func powerOffChain(
  _ syscon: [DeviceTreeSystemPowerMethod], _ gpio: [DeviceTreeGPIOPowerOffMethod],
  capacity: Int? = nil
) -> (count: Int?, rows: [DeviceTreePowerOffChainEntry]) {
  let rowCapacity = capacity ?? syscon.count + gpio.count
  let entries = UnsafeMutableBufferPointer<DeviceTreePowerOffChainEntry>.allocate(capacity: rowCapacity)
  defer { entries.deallocate() }
  let count = syscon.withUnsafeBufferPointer { sysconBuffer in
    gpio.withUnsafeBufferPointer { gpioBuffer in
      deviceTreePowerOffChain(sysconMethods: sysconBuffer, gpioMethods: gpioBuffer, into: entries)
    }
  }
  return (count, count.map { Array(entries[0..<$0]) } ?? [])
}

final class DeviceTreePowerOffChainTests: XCTestCase {
  func testChainJoinsRowsDecodedFromOneFirmwareTree() throws {
    let tree = TreeNode(
      "", [],
      [
        TreeNode(
          "pmu-syscon@0",
          [
            ("compatible", .texts(["syscon", "simple-mfd"])),
            ("phandle", .cells([7])),
          ]),
        TreeNode(
          "syscon-poweroff",
          [
            ("compatible", .text("syscon-poweroff")),
            ("regmap", .cells([7])), ("offset", .cells([16])),
            ("value", .cells([2])), ("mask", .cells([3])),
          ]),
        TreeNode(
          "syscon-reboot",
          [
            ("compatible", .text("syscon-reboot")),
            ("regmap", .cells([7])), ("offset", .cells([32])), ("value", .cells([0x5a])),
          ]),
        TreeNode(
          "gpio@0",
          [
            ("phandle", .cells([5])), ("gpio-controller", .empty),
            ("#gpio-cells", .cells([2])),
          ]),
        TreeNode(
          "gpio-poweroff",
          [
            ("compatible", .text("gpio-poweroff")),
            ("gpios", .cells([5, 30, 1])), ("priority", .cells([44])),
          ]),
        TreeNode(
          "disabled-poweroff",
          [
            ("compatible", .text("gpio-poweroff")),
            ("gpios", .cells([5, 31, 0])), ("priority", .cells([255])),
            ("status", .text("disabled")),
          ]),
      ])
    let blob = flatten(tree)
    let sysconRows = UnsafeMutableBufferPointer<DeviceTreeSystemPowerMethod>.allocate(capacity: 4)
    let gpioRows = UnsafeMutableBufferPointer<DeviceTreeGPIOPowerOffMethod>.allocate(capacity: 4)
    let providers = UnsafeMutableBufferPointer<DeviceTreeFirmwareProvider>.allocate(capacity: 8)
    let scratch = UnsafeMutableBufferPointer<DeviceTreeSystemPowerScanFrame>.allocate(capacity: 16)
    scratch.initialize(repeating: DeviceTreeSystemPowerScanFrame())
    defer {
      sysconRows.deallocate()
      gpioRows.deallocate()
      providers.deallocate()
      scratch.deallocate()
    }
    let sysconTables = try deviceTreeSystemPowerMethods(
      blob, into: sysconRows, providers: providers, scratchNodes: scratch).get()
    let syscon = Array(sysconRows[0..<sysconTables.methodCount])
    let gpioTables = try deviceTreeGPIOPowerOffMethods(
      blob, into: gpioRows, providers: providers, scratchNodes: scratch).get()
    let gpio = Array(gpioRows[0..<gpioTables.methodCount])
    let result = powerOffChain(syscon, gpio)

    XCTAssertEqual(result.count, 2)
    XCTAssertEqual(result.rows.map(\.priority), [44, 0])
    guard case .gpio = result.rows[0].primitive, case .syscon = result.rows[1].primitive else {
      XCTFail("decoded rows did not produce a GPIO-then-syscon chain")
      return
    }
  }

  func testChainOrdersEnabledHandlersByEffectivePriority() throws {
    let result = powerOffChain(
      [sysconPowerOff(handle: 1), sysconPowerOff(enabled: false, handle: 2)],
      [gpioPowerOffRow(128, handle: 3), gpioPowerOffRow(nil, enabled: false, handle: 4)])
    XCTAssertEqual(result.count, 2)
    XCTAssertEqual(result.rows.map(\.priority), [128, 0])
    guard case .gpio(let first) = result.rows[0].primitive else {
      XCTFail("highest-priority row is not GPIO")
      return
    }
    XCTAssertEqual(first.handle, 3)
    guard case .syscon(let second) = result.rows[1].primitive else {
      XCTFail("normal-priority row is not syscon")
      return
    }
    XCTAssertEqual(second.handle, 1)
  }

  func testSysconUsesNormalPriorityAndEqualPriorityOrderIsDeterministic() throws {
    let result = powerOffChain([sysconPowerOff(handle: 1)], [gpioPowerOffRow(nil, handle: 2)])
    XCTAssertEqual(result.rows.map(\.priority), [0, 0])
    guard case .syscon = result.rows[0].primitive, case .gpio = result.rows[1].primitive else {
      XCTFail("equal-priority tie order is not deterministic")
      return
    }
  }

  func testRestartAndDisabledRowsNeverEnterThePowerOffChain() throws {
    let restart = DeviceTreeSystemPowerMethod(
      kind: .restart, nodeNameOffset: 1, nodeNameLength: 2, handle: 8, enabled: true,
      mapNameOffset: 3, mapNameLength: 4, mapHandle: 9,
      write: SystemPowerRegisterWrite(offset: 0, value: 1, mask: .max)!)
    let result = powerOffChain(
      [restart, sysconPowerOff(enabled: false)], [gpioPowerOffRow(2, enabled: false)])
    XCTAssertEqual(result.count, 0)
    XCTAssertTrue(result.rows.isEmpty)
  }

  func testCapacityFailureLeavesOutputUntouched() throws {
    let entries = UnsafeMutableBufferPointer<DeviceTreePowerOffChainEntry>.allocate(capacity: 1)
    defer { entries.deallocate() }
    let sentinel = DeviceTreePowerOffChainEntry(priority: 99, primitive: .gpio(gpioPowerOffRow(4)))
    entries.initializeElement(at: 0, to: sentinel)
    let syscon = [sysconPowerOff(), sysconPowerOff()]
    let count = syscon.withUnsafeBufferPointer { sysconBuffer in
      deviceTreePowerOffChain(
        sysconMethods: sysconBuffer,
        gpioMethods: UnsafeBufferPointer(start: nil, count: 0), into: entries)
    }
    XCTAssertNil(count)
    XCTAssertEqual(entries[0], sentinel)
  }

  func testManuallyConstructedOutOfRangePriorityIsRejectedBeforePublication() throws {
    let entries = UnsafeMutableBufferPointer<DeviceTreePowerOffChainEntry>.allocate(capacity: 1)
    defer { entries.deallocate() }
    let sentinel = DeviceTreePowerOffChainEntry(priority: 99, primitive: .gpio(gpioPowerOffRow(4)))
    entries.initializeElement(at: 0, to: sentinel)
    let gpio = [gpioPowerOffRow(256)]
    let count = gpio.withUnsafeBufferPointer { gpioBuffer in
      deviceTreePowerOffChain(
        sysconMethods: UnsafeBufferPointer(start: nil, count: 0),
        gpioMethods: gpioBuffer, into: entries)
    }
    XCTAssertNil(count)
    XCTAssertEqual(entries[0], sentinel)
  }

  /// Chain formation sorts only the rows it publishes, in caller-pinned
  /// storage, so per-row cost remains level as firmware handler count grows.
  func testPowerOffChainFormationScalesWithoutHistoryGrowth() throws {
    func measure(_ count: Int) throws -> Double {
      let gpio = (0..<count).map { gpioPowerOffRow(UInt32(($0 * 37) & 255), handle: UInt32($0 + 1)) }
      let entries = UnsafeMutableBufferPointer<DeviceTreePowerOffChainEntry>.allocate(capacity: count)
      defer { entries.deallocate() }
      var best = Double.infinity
      for _ in 0..<5 {
        var start = timespec()
        var end = timespec()
        clock_gettime(CLOCK_MONOTONIC, &start)
        gpio.withUnsafeBufferPointer { gpioBuffer in
          XCTAssertEqual(
            deviceTreePowerOffChain(
              sysconMethods: UnsafeBufferPointer(start: nil, count: 0),
              gpioMethods: gpioBuffer, into: entries),
            count)
        }
        clock_gettime(CLOCK_MONOTONIC, &end)
        XCTAssertEqual(entries[0].priority, gpio.compactMap(\.priority).max())
        for index in 1..<count {
          XCTAssertGreaterThanOrEqual(entries[index - 1].priority, entries[index].priority)
        }
        let elapsed = Double(end.tv_sec - start.tv_sec) * 1e9 + Double(end.tv_nsec - start.tv_nsec)
        best = min(best, elapsed / Double(count))
      }
      return best
    }
    let small = try measure(64)
    let large = try measure(4_096)
    print("devicetree power-off chain: \(small) ns/row at 64, \(large) at 4,096")
    XCTAssertLessThan(large, max(small, 50) * 8)
  }
}
