import TarwinPower
import TarwinPowerFirmware
import XCTest

private func sysconRestart(_ priority: UInt32?, enabled: Bool = true, handle: UInt32 = 0) -> DeviceTreeSystemPowerMethod {
  DeviceTreeSystemPowerMethod(
    kind: .restart, nodeNameOffset: 1, nodeNameLength: 2, handle: handle, enabled: enabled,
    mapNameOffset: 3, mapNameLength: 4, mapHandle: 9,
    write: SystemPowerRegisterWrite(offset: 0, value: 1, mask: .max)!,
    priority: priority)
}

private func gpioRestartRow(_ priority: UInt32?, enabled: Bool = true, handle: UInt32 = 0) -> DeviceTreeGPIORestartMethod {
  DeviceTreeGPIORestartMethod(
    nodeNameOffset: 5, nodeNameLength: 6, handle: handle, enabled: enabled,
    providerNameOffset: 7, providerNameLength: 8, providerHandle: 10,
    gpioSpecifierOffset: 11, gpioSpecifierCells: 2, openSource: false,
    activeDelayMilliseconds: nil, inactiveDelayMilliseconds: nil,
    waitDelayMilliseconds: nil, priority: priority)
}

private func restartChain(
  _ syscon: [DeviceTreeSystemPowerMethod], _ gpio: [DeviceTreeGPIORestartMethod],
  capacity: Int? = nil
) -> (count: Int?, rows: [DeviceTreeRestartChainEntry]) {
  let rowCapacity = capacity ?? syscon.count + gpio.count
  let entries = UnsafeMutableBufferPointer<DeviceTreeRestartChainEntry>.allocate(capacity: rowCapacity)
  defer { entries.deallocate() }
  let count = syscon.withUnsafeBufferPointer { sysconBuffer in
    gpio.withUnsafeBufferPointer { gpioBuffer in
      deviceTreeRestartChain(sysconMethods: sysconBuffer, gpioMethods: gpioBuffer, into: entries)
    }
  }
  return (count, count.map { Array(entries[0..<$0]) } ?? [])
}

final class DeviceTreeRestartChainTests: XCTestCase {
  func testChainOrdersEnabledHandlersByFirmwarePriority() throws {
    let result = restartChain(
      [sysconRestart(3, handle: 1), sysconRestart(nil, enabled: false, handle: 2), sysconRestart(255, handle: 3)],
      [gpioRestartRow(128, handle: 4), gpioRestartRow(nil, enabled: false, handle: 5)])
    XCTAssertEqual(result.count, 3)
    XCTAssertEqual(result.rows.map(\.priority), [255, 128, 3])
    guard case .syscon(let first) = result.rows[0].primitive else {
      XCTFail("highest-priority row is not syscon")
      return
    }
    XCTAssertEqual(first.handle, 3)
    guard case .gpio(let second) = result.rows[1].primitive else {
      XCTFail("middle row is not GPIO")
      return
    }
    XCTAssertEqual(second.handle, 4)
  }

  func testDefaultsAndDeterministicEqualPriorityOrder() throws {
    let result = restartChain([sysconRestart(nil, handle: 1)], [gpioRestartRow(192, handle: 2)])
    XCTAssertEqual(result.rows.map(\.priority), [192, 192])
    guard case .syscon = result.rows[0].primitive, case .gpio = result.rows[1].primitive else {
      XCTFail("equal-priority tie order is not deterministic")
      return
    }
  }

  func testPowerOffAndDisabledRowsNeverEnterTheRestartChain() throws {
    let powerOff = DeviceTreeSystemPowerMethod(
      kind: .powerOff, nodeNameOffset: 1, nodeNameLength: 2, handle: 8, enabled: true,
      mapNameOffset: 3, mapNameLength: 4, mapHandle: 9,
      write: SystemPowerRegisterWrite(offset: 0, value: 1, mask: .max)!)
    let result = restartChain([powerOff, sysconRestart(1, enabled: false)], [gpioRestartRow(2, enabled: false)])
    XCTAssertEqual(result.count, 0)
    XCTAssertTrue(result.rows.isEmpty)
  }

  func testCapacityFailureLeavesOutputUntouched() throws {
    let entries = UnsafeMutableBufferPointer<DeviceTreeRestartChainEntry>.allocate(capacity: 1)
    defer { entries.deallocate() }
    let sentinel = DeviceTreeRestartChainEntry(priority: 99, primitive: .gpio(gpioRestartRow(4)))
    entries.initializeElement(at: 0, to: sentinel)
    let syscon = [sysconRestart(1), sysconRestart(2)]
    let count = syscon.withUnsafeBufferPointer { sysconBuffer in
      deviceTreeRestartChain(
        sysconMethods: sysconBuffer,
        gpioMethods: UnsafeBufferPointer(start: nil, count: 0), into: entries)
    }
    XCTAssertNil(count)
    XCTAssertEqual(entries[0], sentinel)
  }

  func testManuallyConstructedOutOfRangePriorityIsRejectedBeforePublication() throws {
    let entries = UnsafeMutableBufferPointer<DeviceTreeRestartChainEntry>.allocate(capacity: 1)
    defer { entries.deallocate() }
    let sentinel = DeviceTreeRestartChainEntry(priority: 99, primitive: .gpio(gpioRestartRow(4)))
    entries.initializeElement(at: 0, to: sentinel)
    let gpio = [gpioRestartRow(256)]
    let count = gpio.withUnsafeBufferPointer { gpioBuffer in
      deviceTreeRestartChain(
        sysconMethods: UnsafeBufferPointer(start: nil, count: 0),
        gpioMethods: gpioBuffer, into: entries)
    }
    XCTAssertNil(count)
    XCTAssertEqual(entries[0], sentinel)
  }

  /// Chain formation sorts only the rows it publishes, in caller-pinned
  /// storage, so per-row cost remains level as firmware handler count grows.
  func testRestartChainFormationScalesWithoutHistoryGrowth() throws {
    func measure(_ count: Int) throws -> Double {
      let syscon = (0..<count).map { sysconRestart(UInt32(($0 * 37) & 255), handle: UInt32($0 + 1)) }
      let entries = UnsafeMutableBufferPointer<DeviceTreeRestartChainEntry>.allocate(capacity: count)
      defer { entries.deallocate() }
      var best = Double.infinity
      for _ in 0..<5 {
        var start = timespec()
        var end = timespec()
        clock_gettime(CLOCK_MONOTONIC, &start)
        try syscon.withUnsafeBufferPointer { sysconBuffer in
          XCTAssertEqual(
            deviceTreeRestartChain(
              sysconMethods: sysconBuffer,
              gpioMethods: UnsafeBufferPointer(start: nil, count: 0), into: entries),
            count)
        }
        clock_gettime(CLOCK_MONOTONIC, &end)
        XCTAssertEqual(entries[0].priority, syscon.compactMap(\.restartPriority).max())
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
    print("devicetree restart chain: \(small) ns/row at 64, \(large) at 4,096")
    XCTAssertLessThan(large, max(small, 50) * 8)
  }
}
