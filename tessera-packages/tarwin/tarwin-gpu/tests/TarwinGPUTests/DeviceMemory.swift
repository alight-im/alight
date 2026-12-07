import TarwinObject
import XCTest
@testable import TarwinGPU

func gpuTestMemoryObject(_ source: borrowing KoidSource) -> UnsafeMutablePointer<ObjectHeader> {
  let pointer = UnsafeMutablePointer<ObjectHeader>.allocate(capacity: 1)
  pointer.initialize(
    to: ObjectHeader(source: source, ownerJob: 0, kind: TarwinKind.memory, maximumRights: 0x300)!)
  return pointer
}

func releaseGpuTestObject(_ pointer: UnsafeMutablePointer<ObjectHeader>, file: StaticString = #filePath, line: UInt = #line) {
  XCTAssertEqual(pointer.pointee.release(), .destroy, file: file, line: line)
  pointer.deinitialize(count: 1)
  pointer.deallocate()
}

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
    XCTAssertTrue(DeviceMemoryTable(storage: storage, aperture: aperture, device: 0) == nil)
    guard var table = DeviceMemoryTable(storage: storage, aperture: aperture, device: 55) else {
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
    XCTAssertEqual(table.lookup(base: 0x14_0000, bytes: 0x1000)?.cpuVisible, true)
    XCTAssertEqual(table.lookup(base: 0x10_0000, bytes: 0x1000)?.cpuVisible, false)
    XCTAssertNil(table.lookup(base: 0x14_0000, bytes: 0x2000))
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
    guard var table = DeviceMemoryTable(storage: storage, aperture: aperture, device: 55) else {
      XCTFail("clean storage rejected")
      return
    }
    XCTAssertTrue(table.register(base: base, bytes: 0x1000, cpuVisible: false))
    XCTAssertFalse(table.register(base: base, bytes: 0x1000, cpuVisible: false))
    XCTAssertEqual(table.count, 1)
  }

  func testRandomizedChurnMatchesReferenceIntervals() {
    guard let aperture = GpuMemoryAperture(
      deviceBase: 0, deviceBytes: 512 * 4096, cpuBase: 0, cpuBytes: 0, pageBytes: 4096)
    else {
      XCTFail("valid aperture rejected")
      return
    }
    let storage = UnsafeMutableBufferPointer<DeviceMemoryRecord>.allocate(capacity: 96)
    storage.initialize(repeating: DeviceMemoryRecord())
    defer {
      storage.deinitialize()
      storage.deallocate()
    }
    guard var table = DeviceMemoryTable(storage: storage, aperture: aperture, device: 55) else {
      XCTFail("clean storage rejected")
      return
    }
    var model: [UInt64: UInt64] = [:]
    var random: UInt64 = 0x243f_6a88_85a3_08d3
    func draw() -> UInt64 {
      random = random &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
      return random >> 11
    }
    func overlaps(_ firstBase: UInt64, _ firstBytes: UInt64, _ secondBase: UInt64,
      _ secondBytes: UInt64
    ) -> Bool {
      if firstBase <= secondBase { return secondBase - firstBase < firstBytes }
      return firstBase - secondBase < secondBytes
    }

    for step in 0..<600 {
      if draw() % 2 == 0 || model.isEmpty {
        let base = (draw() % 512) * 4096
        let bytes = (1 + draw() % 4) * 4096
        let expected = model.count < 96 && base + bytes <= 512 * 4096
          && !model.contains { overlaps($0.key, $0.value, base, bytes) }
        XCTAssertEqual(
          table.register(base: base, bytes: bytes, cpuVisible: false), expected,
          "insert step \(step)")
        if expected { model[base] = bytes }
      } else {
        let keys = model.keys.sorted()
        let base = keys[Int(draw() % UInt64(keys.count))]
        let exact = draw() % 4 != 0
        let bytes = exact ? model[base]! : model[base]! + 4096
        XCTAssertEqual(table.unregister(base: base, bytes: bytes), exact, "remove step \(step)")
        if exact { model.removeValue(forKey: base) }
      }
      XCTAssertEqual(table.count, model.count, "count step \(step)")
      if step % 25 == 0 {
        for (base, bytes) in model {
          XCTAssertEqual(
            table.lookup(base: base, bytes: bytes)?.base, base, "lookup step \(step)")
        }
      }
    }

    for (base, bytes) in model {
      XCTAssertTrue(table.unregister(base: base, bytes: bytes))
    }
    XCTAssertEqual(table.count, 0)
  }

  func testCpuMappingUsesChargedCpuVisibleObjectAndBlocksUnregisterUntilDrained() {
    XCTAssertNil(GpuDeviceCpuAccess(read: false, write: false))
    guard let access = GpuDeviceCpuAccess(read: true, write: true),
      let aperture = GpuMemoryAperture(
        deviceBase: 0x10_0000, deviceBytes: 0x10_0000,
        cpuBase: 0x14_0000, cpuBytes: 0x8000, pageBytes: 0x1000)
    else {
      XCTFail("valid CPU mapping inputs rejected")
      return
    }
    let storage = UnsafeMutableBufferPointer<DeviceMemoryRecord>.allocate(capacity: 2)
    storage.initialize(repeating: DeviceMemoryRecord())
    defer {
      storage.deinitialize()
      storage.deallocate()
    }
    guard var table = DeviceMemoryTable(storage: storage, aperture: aperture, device: 55) else {
      XCTFail("clean storage rejected")
      return
    }
    XCTAssertTrue(table.register(base: 0x14_0000, bytes: 0x2000, cpuVisible: true))
    XCTAssertTrue(table.register(base: 0x10_0000, bytes: 0x2000, cpuVisible: false))

    accounting { client, driver, tree, _, _, _ in
      guard case .installed(let name) = driver.install(client.header, rights: 0x200) else {
        return XCTFail("process handle rejected")
      }
      let retire: (UnsafePointer<ObjectHeader>) -> Void = { _ in XCTFail() }
      var ledger = GpuFootprint(member: client.member, limit: .max, objectLimit: 1)
      var allocation = GpuAllocation(id: 90, bytes: 0x2000, backing: .deviceLocal)!
      XCTAssertTrue(
        ledger.charge(
          &allocation, client: client, name: name, driver: driver.reader, nonGpu: client.member.fixedFootprint,
          tree: tree, retire: retire))
      let ids = KoidSource()
      let physical = gpuTestMemoryObject(ids)
      defer { releaseGpuTestObject(physical) }
      XCTAssertFalse(
        table.bindAllocation(&allocation, base: 0x14_0000, memoryObject: client.header),
        "a process header must never prove physical Memory-object identity")
      XCTAssertTrue(table.bindAllocation(&allocation, base: 0x14_0000, memoryObject: physical))
      XCTAssertEqual(allocation.deviceMemoryObject, physical.pointee.koid)
      XCTAssertEqual(table.lookup(base: 0x14_0000, bytes: 0x2000)?.memoryObject, physical.pointee.koid)
      XCTAssertFalse(table.bindAllocation(&allocation, base: 0x14_0000, memoryObject: physical))
      var installed: [GpuDeviceCpuMapping] = []
      let install: (GpuDeviceCpuMapping) -> Bool = { mapping in
        installed.append(mapping)
        return true
      }
      guard let first = table.mapCpu(
        allocation: allocation, memoryBase: 0x14_0000, memoryBytes: 0x2000,
        process: client.member, context: 44, slotEpoch: 9, access: access,
        installNeverExecutableDeviceMemory: install)
      else {
        return XCTFail("valid CPU-visible object mapping rejected")
      }
      XCTAssertEqual(first.process, client.member.id)
      XCTAssertEqual(first.context, 44)
      XCTAssertEqual(first.device, 55)
      XCTAssertEqual(first.allocation, 90)
      XCTAssertEqual(first.base, 0x14_0000)
      XCTAssertEqual(first.bytes, 0x2000)
      XCTAssertEqual(first.slotEpoch, 9)
      XCTAssertEqual(first.access, access)
      XCTAssertNotEqual(first.alias, 0)
      XCTAssertEqual(installed, [first])
      XCTAssertFalse(table.unregister(base: 0x14_0000, bytes: 0x2000))

      // A second CPU alias of the same allocation is another drain reference,
      // never another memory charge.
      guard let second = table.mapCpu(
        allocation: allocation, memoryBase: 0x14_0000, memoryBytes: 0x2000,
        process: client.member, context: 44, slotEpoch: 9, access: access,
        installNeverExecutableDeviceMemory: install)
      else {
        return XCTFail("valid CPU alias rejected")
      }
      XCTAssertNotEqual(second.alias, first.alias)
      XCTAssertEqual(installed, [first, second])
      var retiredAliases = Set<UInt64>()
      let synchronize: (GpuDeviceCpuMapping) -> Bool = { mapping in
        retiredAliases.insert(mapping.alias).inserted
      }

      let failingInstall: (GpuDeviceCpuMapping) -> Bool = { _ in false }
      XCTAssertNil(
        table.mapCpu(
          allocation: allocation, memoryBase: 0x14_0000, memoryBytes: 0x2000,
          process: client.member, context: 44, slotEpoch: 9, access: access,
          installNeverExecutableDeviceMemory: failingInstall))
      XCTAssertNil(
        table.mapCpu(
          allocation: allocation, memoryBase: 0x10_0000, memoryBytes: 0x2000,
          process: client.member, context: 44, slotEpoch: 9, access: access,
          installNeverExecutableDeviceMemory: install))
      XCTAssertNil(
        table.mapCpu(
          allocation: allocation, memoryBase: 0x14_0000, memoryBytes: 0x1000,
          process: client.member, context: 44, slotEpoch: 9, access: access,
          installNeverExecutableDeviceMemory: install))
      XCTAssertNil(
        table.mapCpu(
          allocation: allocation, memoryBase: 0x14_0000, memoryBytes: 0x2000,
          process: client.member, context: 0, slotEpoch: 9, access: access,
          installNeverExecutableDeviceMemory: install))
      XCTAssertEqual(installed, [first, second])

      XCTAssertFalse(table.unmapCpu(first) { _ in false })
      XCTAssertFalse(table.unregister(base: 0x14_0000, bytes: 0x2000))
      XCTAssertTrue(table.unmapCpu(first, unmapAndSynchronize: synchronize))
      XCTAssertFalse(table.unmapCpu(first, unmapAndSynchronize: synchronize))
      XCTAssertFalse(table.unregister(base: 0x14_0000, bytes: 0x2000))
      XCTAssertTrue(table.unmapCpu(second, unmapAndSynchronize: synchronize))
      XCTAssertFalse(table.unregister(base: 0x14_0000, bytes: 0x2000))
      XCTAssertFalse(
        ledger.release(
          &allocation, nonGpu: client.member.fixedFootprint, tree: tree,
          isRetired: { $0 == 90 }))
      XCTAssertFalse(table.unbindAllocation(&allocation) { _ in false })
      XCTAssertTrue(table.unbindAllocation(&allocation) { $0 == 90 })
      XCTAssertTrue(table.unregister(base: 0x14_0000, bytes: 0x2000))
      XCTAssertTrue(
        ledger.release(
          &allocation, nonGpu: client.member.fixedFootprint, tree: tree,
          isRetired: { $0 == 90 }))
    }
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
    XCTAssertTrue(DeviceMemoryTable(storage: storage, aperture: aperture, device: 55) == nil)
  }
}
