import XCTest
@testable import TarwinGPU

final class DeviceMemoryTests: XCTestCase {
  func testApertureRejectsDriverControlledOverflowAndCpuOutsideDeviceWindow() {
    XCTAssertNil(GpuMemoryAperture(deviceBase: 3, deviceBytes: 4096, pageBytes: 4096))
    XCTAssertNil(GpuMemoryAperture(deviceBase: 0x1000, deviceBytes: 4095, pageBytes: 4096))
    XCTAssertNil(GpuMemoryAperture(deviceBase: UInt64.max - 2048, deviceBytes: 4096, pageBytes: 4096))
    XCTAssertNil(
      GpuMemoryAperture(
        deviceBase: 0x1_0000, deviceBytes: 0x1_0000, cpuBase: 0x1_f000, cpuBytes: 0x2000,
        pageBytes: 4096))
    XCTAssertNil(
      GpuMemoryAperture(
        deviceBase: 0x1_0000, deviceBytes: 0x1_0000, cpuBase: 0x8000, cpuBytes: 0x1000,
        pageBytes: 4096))
  }

  func testRegistrationValidatesBoundsCpuVisibilityAndOverlapExactly() {
    guard
      let aperture = GpuMemoryAperture(
        deviceBase: 0x10_0000, deviceBytes: 0x10_0000,
        cpuBase: 0x14_0000, cpuBytes: 0x8000, pageBytes: 0x1000)
    else {
      XCTFail("valid aperture rejected")
      return
    }
    let storage = UnsafeMutableBufferPointer<DeviceMemoryRecord>.allocate(capacity: 3)
    storage.initialize(repeating: DeviceMemoryRecord())
    defer {
      storage.deinitialize()
      storage.deallocate()
    }
    guard var table = DeviceMemoryTable(storage: storage, aperture: aperture) else {
      XCTFail("clean storage rejected")
      return
    }

    XCTAssertFalse(table.register(base: 0x10_0800, bytes: 0x1000, cpuVisible: false))
    XCTAssertFalse(table.register(base: 0x10_0000, bytes: 0x1800, cpuVisible: false))
    XCTAssertFalse(table.register(base: 0x10_0000, bytes: 0x11_0000, cpuVisible: false))
    XCTAssertFalse(table.register(base: 0x10_0000, bytes: 0x1000, cpuVisible: true))

    XCTAssertTrue(table.register(base: 0x18_0000, bytes: 0x2000, cpuVisible: false))
    XCTAssertTrue(table.register(base: 0x10_0000, bytes: 0x1000, cpuVisible: false))
    XCTAssertTrue(table.register(base: 0x14_0000, bytes: 0x1000, cpuVisible: true))
    XCTAssertEqual(table.count, 3)

    XCTAssertFalse(table.register(base: 0x18_1000, bytes: 0x1000, cpuVisible: false))
    XCTAssertFalse(table.register(base: 0xf_f000, bytes: 0x2000, cpuVisible: false))
    XCTAssertFalse(table.register(base: 0x13_f000, bytes: 0x2000, cpuVisible: false))
    XCTAssertEqual(table.count, 3)

    XCTAssertTrue(table.contains(base: 0x14_0000, bytes: 0x1000))
    XCTAssertFalse(table.contains(base: 0x14_0000, bytes: 0x2000))
    XCTAssertFalse(table.unregister(base: 0x18_0000, bytes: 0x1000))
    XCTAssertTrue(table.unregister(base: 0x18_0000, bytes: 0x2000))
    XCTAssertTrue(table.register(base: 0x18_0000, bytes: 0x1000, cpuVisible: false))
  }

  func testOverlapAtTopOfPhysicalAddressSpaceCannotDuplicateARegistration() {
    let base = UInt64.max - 0xfff
    guard let aperture = GpuMemoryAperture(deviceBase: base, deviceBytes: 0x1000, pageBytes: 0x1000)
    else {
      XCTFail("top-of-space aperture rejected")
      return
    }
    let storage = UnsafeMutableBufferPointer<DeviceMemoryRecord>.allocate(capacity: 2)
    storage.initialize(repeating: DeviceMemoryRecord())
    defer {
      storage.deinitialize()
      storage.deallocate()
    }
    guard var table = DeviceMemoryTable(storage: storage, aperture: aperture) else {
      XCTFail("clean storage rejected")
      return
    }
    XCTAssertTrue(table.register(base: base, bytes: 0x1000, cpuVisible: false))
    XCTAssertFalse(table.register(base: base, bytes: 0x1000, cpuVisible: false))
    XCTAssertEqual(table.count, 1)
  }

  func testDirtyFixedStorageIsRejected() {
    guard let aperture = GpuMemoryAperture(deviceBase: 0x1000, deviceBytes: 0x1000, pageBytes: 0x1000)
    else {
      XCTFail("valid aperture rejected")
      return
    }
    let storage = UnsafeMutableBufferPointer<DeviceMemoryRecord>.allocate(capacity: 1)
    storage.initialize(repeating: DeviceMemoryRecord())
    defer {
      storage.deinitialize()
      storage.deallocate()
    }
    storage[0].base = 0x1000
    XCTAssertTrue(DeviceMemoryTable(storage: storage, aperture: aperture) == nil)
  }
}
