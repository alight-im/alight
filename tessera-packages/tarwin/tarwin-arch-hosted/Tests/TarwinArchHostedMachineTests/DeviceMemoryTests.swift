import KCore
import XCTest

@testable import TarwinArchHostedMachine

/// A device whose registers are plain bytes, recording every access.
private final class RecordingDevice: HostedDeviceRegisters, @unchecked Sendable {
  struct Access: Equatable {
    var store: Bool
    var offset: UInt64
    var width: Int
    var value: UInt64
  }
  private let lock = HostMonitor()
  private var bytes: [UInt8]
  private var log: [Access] = []
  init(byteCount: Int) { bytes = [UInt8](repeating: 0, count: byteCount) }

  var accesses: [Access] { lock.withLock { log } }

  func load(offset: UInt64, width: Int) -> UInt64 {
    lock.withLock {
      var value: UInt64 = 0
      for index in 0..<width { value |= UInt64(bytes[Int(offset) + index]) << UInt64(8 * index) }
      log.append(Access(store: false, offset: offset, width: width, value: value))
      return value
    }
  }

  func store(offset: UInt64, width: Int, value: UInt64) {
    lock.withLock {
      for index in 0..<width {
        bytes[Int(offset) + index] = UInt8(truncatingIfNeeded: value >> UInt64(8 * index))
      }
      log.append(Access(store: true, offset: offset, width: width, value: value))
    }
  }
}

final class DeviceMemoryTests: XCTestCase {
  func testEachAccessReachesTheDeviceOnceAtItsWidth() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1))
    let device = RecordingDevice(byteCount: 64)
    let mapping = try XCTUnwrap(machine.mapDeviceMemory(device, byteCount: 64))
    XCTAssertTrue(machine.mmioStore(0x1122_3344_5566_7788, to: mapping.base + 8, width: 8))
    XCTAssertEqual(machine.mmioLoad(mapping.base + 8, width: 4), 0x5566_7788)
    XCTAssertEqual(machine.mmioLoad(mapping.base + 12, width: 2), 0x3344)
    XCTAssertEqual(machine.mmioLoad(mapping.base + 15, width: 1), 0x11)
    // A narrow store carries only its own bytes.
    XCTAssertTrue(machine.mmioStore(0xFFFF_FFFF_FFFF_FFAB, to: mapping.base + 9, width: 1))
    XCTAssertEqual(machine.mmioLoad(mapping.base + 8, width: 8), 0x1122_3344_5566_AB88)
    XCTAssertEqual(
      device.accesses,
      [
        .init(store: true, offset: 8, width: 8, value: 0x1122_3344_5566_7788),
        .init(store: false, offset: 8, width: 4, value: 0x5566_7788),
        .init(store: false, offset: 12, width: 2, value: 0x3344),
        .init(store: false, offset: 15, width: 1, value: 0x11),
        .init(store: true, offset: 9, width: 1, value: 0xAB),
        .init(store: false, offset: 8, width: 8, value: 0x1122_3344_5566_AB88),
      ])
  }

  func testInvalidAccessesNeverReachTheDevice() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1))
    let device = RecordingDevice(byteCount: 20)
    let mapping = try XCTUnwrap(machine.mapDeviceMemory(device, byteCount: 20))
    // Misaligned, unsupported width, past the end, straddling the end,
    // below the device address space, in a slot nothing is mapped at.
    XCTAssertNil(machine.mmioLoad(mapping.base + 2, width: 4))
    XCTAssertFalse(machine.mmioStore(1, to: mapping.base + 1, width: 2))
    XCTAssertNil(machine.mmioLoad(mapping.base, width: 3))
    XCTAssertNil(machine.mmioLoad(mapping.base, width: 0))
    XCTAssertNil(machine.mmioLoad(mapping.base, width: 16))
    XCTAssertNil(machine.mmioLoad(mapping.base + 20, width: 1))
    XCTAssertNil(machine.mmioLoad(mapping.base + 16, width: 8))
    XCTAssertFalse(machine.mmioStore(1, to: mapping.base + 24, width: 4))
    XCTAssertNil(machine.mmioLoad(0x1000, width: 4))
    XCTAssertNil(machine.mmioLoad(mapping.base + HostedMachine.maximumDeviceMappingBytes, width: 4))
    XCTAssertNil(machine.mmioLoad(UInt64.max - 7, width: 8))
    XCTAssertEqual(device.accesses, [])
    // The last whole word is still reachable.
    XCTAssertEqual(machine.mmioLoad(mapping.base + 16, width: 4), 0)
    XCTAssertNil(machine.mapDeviceMemory(device, byteCount: 0))
    XCTAssertNil(
      machine.mapDeviceMemory(device, byteCount: HostedMachine.maximumDeviceMappingBytes + 1))
  }

  func testAnUnmappedRangeReachesNothingAndIsNotTheNextOneMapped() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1))
    let first = RecordingDevice(byteCount: 16)
    let second = RecordingDevice(byteCount: 16)
    let stale = try XCTUnwrap(machine.mapDeviceMemory(first, byteCount: 16))
    XCTAssertTrue(machine.mmioStore(5, to: stale.base, width: 4))
    XCTAssertTrue(machine.unmapDeviceMemory(stale))
    XCTAssertFalse(machine.unmapDeviceMemory(stale))
    let fresh = try XCTUnwrap(machine.mapDeviceMemory(second, byteCount: 16))
    XCTAssertNotEqual(fresh.base, stale.base)
    XCTAssertNil(machine.mmioLoad(stale.base, width: 4))
    XCTAssertFalse(machine.mmioStore(6, to: stale.base, width: 4))
    XCTAssertEqual(first.accesses.count, 1)
    XCTAssertEqual(second.accesses, [])
    XCTAssertEqual(machine.mmioLoad(fresh.base, width: 4), 0)
  }

  func testEveryMappingCanBeInUseAndFreedOnesComeBack() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1))
    let device = RecordingDevice(byteCount: 8)
    var mappings: [HostedDeviceMapping] = []
    while let mapping = machine.mapDeviceMemory(device, byteCount: 8) { mappings.append(mapping) }
    XCTAssertEqual(Set(mappings.map(\.base)).count, mappings.count)
    XCTAssertFalse(mappings.isEmpty)
    let returned = mappings.removeFirst()
    XCTAssertTrue(machine.unmapDeviceMemory(returned))
    let again = try XCTUnwrap(machine.mapDeviceMemory(device, byteCount: 8))
    XCTAssertNil(machine.mapDeviceMemory(device, byteCount: 8))
    // The address is reused, the old mapping's identity is not.
    XCTAssertEqual(again.base, returned.base)
    XCTAssertFalse(machine.unmapDeviceMemory(returned))
    XCTAssertTrue(machine.mmioStore(1, to: again.base, width: 8))
    XCTAssertTrue(machine.unmapDeviceMemory(again))
    for mapping in mappings { XCTAssertTrue(machine.unmapDeviceMemory(mapping)) }
  }

  func testWriteCombinedStoresArriveInOrderAtABarrierLoadOrUnmap() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1))
    let device = RecordingDevice(byteCount: 4096)
    let mapping = try XCTUnwrap(
      machine.mapDeviceMemory(device, byteCount: 4096, attribute: .writeCombining))
    XCTAssertTrue(machine.mmioStore(1, to: mapping.base, width: 4))
    XCTAssertTrue(machine.mmioStore(2, to: mapping.base + 4, width: 4))
    XCTAssertEqual(device.accesses, [], "held back until something orders them")
    machine.mmioOrder()
    XCTAssertEqual(device.accesses.map(\.value), [1, 2])
    // A load from the mapping sees every store made before it.
    XCTAssertTrue(machine.mmioStore(3, to: mapping.base + 8, width: 4))
    XCTAssertEqual(machine.mmioLoad(mapping.base + 8, width: 4), 3)
    // Unmapping loses nothing.
    XCTAssertTrue(machine.mmioStore(4, to: mapping.base + 12, width: 4))
    XCTAssertTrue(machine.unmapDeviceMemory(mapping))
    XCTAssertEqual(device.accesses.filter(\.store).map(\.value), [1, 2, 3, 4])
    // An invalid store is refused, not held.
    XCTAssertFalse(machine.mmioStore(9, to: mapping.base, width: 4))
    machine.mmioOrder()
    XCTAssertEqual(device.accesses.filter(\.store).count, 4)
  }

  func testWriteCombiningNeverLosesOrReordersAnUnboundedStream() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1))
    let device = RecordingDevice(byteCount: 8)
    let mapping = try XCTUnwrap(
      machine.mapDeviceMemory(device, byteCount: 8, attribute: .writeCombining))
    let count: UInt64 = 1000
    for value in 0..<count { XCTAssertTrue(machine.mmioStore(value, to: mapping.base, width: 8)) }
    // Without any barrier the device has seen a prefix, in order.
    let early = device.accesses.map(\.value)
    XCTAssertEqual(early, Array(0..<UInt64(early.count)))
    machine.mmioOrder()
    XCTAssertEqual(device.accesses.map(\.value), Array(0..<count))
  }

  func testDeviceMemoryOrdersDirectStoresAcrossCPUs() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 2))
    let device = RecordingDevice(byteCount: 16)
    let mapping = try XCTUnwrap(machine.mapDeviceMemory(device, byteCount: 16))
    let rounds: UInt64 = 2000
    let thread = try XCTUnwrap(
      machine.start(cpu: 1) {
        for value in 0..<rounds { _ = machine.mmioStore(value, to: mapping.base + 8, width: 8) }
      })
    machine.run(cpu: 0) {
      for value in 0..<rounds { _ = machine.mmioStore(value, to: mapping.base, width: 8) }
    }
    thread.join()
    // Each CPU's own stores reached the device in the order it made them.
    for offset in [UInt64(0), 8] {
      XCTAssertEqual(
        device.accesses.filter { $0.offset == offset }.map(\.value), Array(0..<rounds))
    }
  }
}
