import KCore
import XCTest

@testable import TarwinArchHostedMachine

/// A device whose registers are plain bytes, recording every access.
private final class Device: HostedDeviceRegisters, @unchecked Sendable {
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
  var stores: [Access] { accesses.filter(\.store) }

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

private final class Flags: @unchecked Sendable {
  let stage = KernelAtomicUInt32(0)
  let refused = KernelAtomicUInt32(0)
}

final class UserDeviceMemoryTests: XCTestCase {
  private let page = UInt64(hostPageBytes())
  private var at: UInt64 { 64 * page }

  func testADriverReachesItsRegistersOnceAtTheWidthOfEachAccess() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1))
    let space = HostedAddressSpace(machine: machine)
    let device = Device(byteCount: Int(4 * page))
    // The second and third page of the device.
    XCTAssertTrue(
      space.mapDevice(
        UInt(at), registers: device, deviceOffset: page, pageCount: 2, access: [.read, .write]))
    XCTAssertEqual(space.deviceMappedPageCount, 2)
    XCTAssertEqual(space.deviceAccess(at: UInt(at + page)), [.read, .write])
    XCTAssertNil(space.deviceAccess(at: UInt(at + 2 * page)))
    machine.run(cpu: 0) {
      machine.activate(space)
      XCTAssertNil(machine.userDeviceStore(0x1122_3344_5566_7788, to: at + 8, width: 8))
      XCTAssertEqual(try? machine.userDeviceLoad(from: at + 8, width: 4).get(), 0x5566_7788)
      XCTAssertEqual(try? machine.userDeviceLoad(from: at + 15, width: 1).get(), 0x11)
      // A narrow store carries only its own bytes, on the second page too.
      XCTAssertNil(machine.userDeviceStore(0xFFFF_FFAB, to: at + page + 2, width: 2))
      XCTAssertEqual(try? machine.userDeviceLoad(from: at + page, width: 8).get(), 0xFFAB_0000)
    }
    XCTAssertEqual(
      device.accesses,
      [
        .init(store: true, offset: page + 8, width: 8, value: 0x1122_3344_5566_7788),
        .init(store: false, offset: page + 8, width: 4, value: 0x5566_7788),
        .init(store: false, offset: page + 15, width: 1, value: 0x11),
        .init(store: true, offset: 2 * page + 2, width: 2, value: 0xFFAB),
        .init(store: false, offset: 2 * page, width: 8, value: 0xFFAB_0000),
      ])
  }

  func testAnAccessTheHardwareWouldNotPerformFaultsAndLeavesTheDeviceAlone() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1))
    let space = HostedAddressSpace(machine: machine)
    let other = HostedAddressSpace(machine: machine)
    let device = Device(byteCount: Int(2 * page))
    XCTAssertTrue(space.mapDevice(UInt(at), registers: device, pageCount: 1, access: .read))
    machine.run(cpu: 0) {
      // No address space, then one that does not map the device.
      XCTAssertNotNil(machine.userDeviceStore(1, to: at, width: 4))
      XCTAssertNil(try? machine.userDeviceLoad(from: at, width: 4).get())
      machine.activate(other)
      XCTAssertNil(try? machine.userDeviceLoad(from: at, width: 4).get())
      machine.activate(space)
      // Read-only registers take no store.
      XCTAssertEqual(
        machine.userDeviceStore(1, to: at, width: 4), .access(address: at, access: .write))
      // Widths and alignments no instruction has.
      for (address, width) in [(at + 1, 2), (at + 2, 4), (at + 4, 8), (at, 3), (at, 16), (at, 0)] {
        XCTAssertNil(try? machine.userDeviceLoad(from: address, width: width).get())
      }
      // Past the mapping, and outside the user half.
      XCTAssertNil(try? machine.userDeviceLoad(from: at + page, width: 1).get())
      XCTAssertNil(try? machine.userDeviceLoad(from: UInt64(HostedAddressSpace.userLimit), width: 1).get())
      XCTAssertNil(try? machine.userDeviceLoad(from: (0xFF << 56) | at, width: 1).get())
      // The fault is the process's page fault (section 11.4).
      var frame = HostedTrapFrame(origin: .user)
      machine.setExceptionHandler { _, _, _ in }
      XCTAssertEqual(
        machine.takeExecutionFault(.access(address: at, access: .write), frame: &frame),
        .userFault(.dataFault))
      XCTAssertEqual(try? machine.userDeviceLoad(from: at, width: 4).get(), 0)
    }
    XCTAssertEqual(device.accesses, [.init(store: false, offset: 0, width: 4, value: 0)])
  }

  func testDeviceMemoryIsNeverExecutedAndNeverCopiedByTheKernel() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1))
    let space = HostedAddressSpace(machine: machine)
    let device = Device(byteCount: Int(page))
    for access: HostedUserAccess in [
      [], .execute, [.read, .execute], [.read, .write, .execute], .shadowStack, [.read, .tagged],
    ] {
      XCTAssertFalse(space.mapDevice(UInt(at), registers: device, pageCount: 1, access: access))
    }
    XCTAssertTrue(space.mapDevice(UInt(at), registers: device, pageCount: 1, access: [.read, .write]))
    machine.run(cpu: 0) {
      machine.activate(space)
      XCTAssertEqual(machine.userFetch(at: at), .access(address: at, access: .execute))
      XCTAssertEqual(machine.userIndirectBranch(to: at), .access(address: at, access: .execute))
      XCTAssertNotNil(machine.kernelFetch(at: at))
      let copy = HostedUserCopy(machine: machine)
      var buffer = [UInt8](repeating: 7, count: 16)
      XCTAssertFalse(buffer.withUnsafeMutableBytes { copy.copyIn(from: at, to: $0) })
      XCTAssertFalse(buffer.withUnsafeBytes { copy.copyOut($0, to: at) })
      XCTAssertFalse(buffer.withUnsafeBytes { copy.storeUserBytes($0, to: at) })
      XCTAssertNil(copy.loadUserByte(from: at))
      XCTAssertNil(copy.loadUserWord(from: at))
      XCTAssertFalse(copy.storeUserWord(1, to: at))
      XCTAssertNil(try? machine.kernelDirectLoad(from: at).get())
    }
    XCTAssertEqual(device.accesses, [])
  }

  func testADevicePageAndAMemoryPageNeverShareAnAddress() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1))
    let space = HostedAddressSpace(machine: machine)
    let device = Device(byteCount: Int(4 * page))
    let memory = GuestPages(2)
    XCTAssertTrue(space.map(UInt(at), host: memory.page(0), pageCount: 1, access: [.read, .write]))
    // Over memory, unaligned, and off the end of the offsets there are.
    XCTAssertFalse(space.mapDevice(UInt(at - page), registers: device, pageCount: 2, access: .read))
    XCTAssertFalse(space.mapDevice(UInt(at + 1), registers: device, pageCount: 1, access: .read))
    XCTAssertFalse(
      space.mapDevice(UInt(at + page), registers: device, deviceOffset: 8, pageCount: 1, access: .read))
    XCTAssertFalse(
      space.mapDevice(
        UInt(at + page), registers: device, deviceOffset: 0 &- page, pageCount: 2, access: .read))
    XCTAssertFalse(space.mapDevice(UInt(at + page), registers: device, pageCount: 0, access: .read))
    XCTAssertEqual(space.deviceMappedPageCount, 0)
    XCTAssertTrue(space.mapDevice(UInt(at + page), registers: device, pageCount: 2, access: .read))
    // Over a device page, with memory or with another device mapping.
    XCTAssertFalse(space.map(UInt(at + 2 * page), host: memory.page(1), pageCount: 1, access: .read))
    XCTAssertFalse(space.mapDevice(UInt(at + 2 * page), registers: device, pageCount: 1, access: .write))
    // A device mapping keeps the access it was made with.
    XCTAssertFalse(space.protect(UInt(at + page), pageCount: 1, access: [.read, .write]))
    XCTAssertFalse(space.protect(UInt(at), pageCount: 2, access: .read))
    XCTAssertEqual(machine.userDeviceMappedPageCount, 2)
    // One unmap takes memory and device pages alike.
    XCTAssertEqual(space.unmap(UInt(at), pageCount: 4), 3)
    XCTAssertEqual(space.deviceMappedPageCount, 0)
    XCTAssertEqual(machine.userDeviceMappedPageCount, 0)
    XCTAssertTrue(space.map(UInt(at + 2 * page), host: memory.page(1), pageCount: 1, access: .read))
  }

  func testADoorbellTakesStoresOnlyWhereTheHardwareCanSaySo() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1))
    XCTAssertTrue(machine.offersWriteOnlyUserMappings)
    let driver = HostedAddressSpace(machine: machine)
    let client = HostedAddressSpace(machine: machine)
    let device = Device(byteCount: Int(2 * page))
    XCTAssertTrue(driver.mapDevice(UInt(at), registers: device, pageCount: 2, access: [.read, .write]))
    // The doorbell is the device's second page.
    XCTAssertTrue(
      client.mapDevice(UInt(at), registers: device, deviceOffset: page, pageCount: 1, access: .write))
    // Translation hardware does not change under mappings made for it.
    XCTAssertFalse(machine.setWriteOnlyUserMappings(false))
    machine.run(cpu: 0) {
      machine.activate(client)
      XCTAssertNil(machine.userDeviceStore(0xD00D, to: at, width: 4))
      XCTAssertEqual(
        machine.userDeviceLoad(from: at, width: 4), .failure(.access(address: at, access: .read)))
      XCTAssertEqual(machine.userFetch(at: at), .access(address: at, access: .execute))
      machine.activate(driver)
      XCTAssertEqual(try? machine.userDeviceLoad(from: at + page, width: 4).get(), 0xD00D)
    }
    XCTAssertEqual(machine.writeOnlyDeviceLoadCount, 0)
    // Revoking the grant leaves the driver its registers.
    XCTAssertEqual(client.unmap(UInt(at), pageCount: 1), 1)
    machine.run(cpu: 0) {
      machine.activate(client)
      XCTAssertNotNil(machine.userDeviceStore(1, to: at, width: 4))
      machine.activate(driver)
      XCTAssertNil(machine.userDeviceStore(2, to: at + page, width: 4))
    }
    XCTAssertEqual(device.stores.map(\.value), [0xD00D, 2])
  }

  func testAMachineWithoutStoreOnlyMappingsLetsADoorbellBeRead() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1))
    XCTAssertTrue(machine.setWriteOnlyUserMappings(false))
    XCTAssertFalse(machine.offersWriteOnlyUserMappings)
    let client = HostedAddressSpace(machine: machine)
    let device = Device(byteCount: Int(page))
    XCTAssertTrue(client.mapDevice(UInt(at), registers: device, pageCount: 1, access: .write))
    machine.run(cpu: 0) {
      machine.activate(client)
      XCTAssertNil(machine.userDeviceStore(0x5A, to: at, width: 1))
      // What the kernel must have known before it granted the page.
      XCTAssertEqual(try? machine.userDeviceLoad(from: at, width: 1).get(), 0x5A)
      XCTAssertEqual(machine.writeOnlyDeviceLoadCount, 1)
      // It is still never executable.
      XCTAssertNotNil(machine.userFetch(at: at))
    }
    XCTAssertEqual(client.unmap(UInt(at), pageCount: 1), 1)
    XCTAssertTrue(machine.setWriteOnlyUserMappings(true))
  }

  func testWriteCombinedStoresArriveInOrderAtABarrierALoadOrTheUnmap() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1))
    let space = HostedAddressSpace(machine: machine)
    let device = Device(byteCount: Int(2 * page))
    XCTAssertTrue(
      space.mapDevice(
        UInt(at), registers: device, pageCount: 2, access: [.read, .write],
        attribute: .writeCombining))
    machine.run(cpu: 0) {
      machine.activate(space)
      XCTAssertNil(machine.userDeviceStore(1, to: at, width: 4))
      XCTAssertNil(machine.userDeviceStore(2, to: at + 4, width: 4))
      XCTAssertEqual(device.accesses, [])
      machine.mmioOrder()
      XCTAssertEqual(device.stores.map(\.value), [1, 2])
      XCTAssertNil(machine.userDeviceStore(3, to: at + 8, width: 4))
      XCTAssertEqual(try? machine.userDeviceLoad(from: at + 8, width: 4).get(), 3)
      // Unmapping one page delivers what the mapping held, for the page
      // that stays as well; the other page goes on combining.
      XCTAssertNil(machine.userDeviceStore(4, to: at + page, width: 4))
      XCTAssertNil(machine.userDeviceStore(5, to: at, width: 4))
      XCTAssertEqual(space.unmap(UInt(at + page), pageCount: 1), 1)
      XCTAssertEqual(device.stores.map(\.value), [1, 2, 3, 4, 5])
      XCTAssertNotNil(machine.userDeviceStore(6, to: at + page, width: 4))
      XCTAssertNil(machine.userDeviceStore(7, to: at, width: 4))
      XCTAssertEqual(device.stores.count, 5)
      XCTAssertEqual(space.unmap(UInt(at), pageCount: 1), 1)
      XCTAssertEqual(device.stores.map(\.value), [1, 2, 3, 4, 5, 7])
      // Nothing is delivered later for a mapping that is gone.
      XCTAssertNotNil(machine.userDeviceStore(8, to: at, width: 4))
      machine.mmioOrder()
    }
    XCTAssertEqual(device.stores.map(\.value), [1, 2, 3, 4, 5, 7])
  }

  func testAnAddressSpaceThatGoesAwayDeliversWhatItHeldAndGivesItsPagesBack() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1))
    let device = Device(byteCount: Int(page))
    do {
      let space = HostedAddressSpace(machine: machine)
      XCTAssertTrue(
        space.mapDevice(
          UInt(at), registers: device, pageCount: 1, access: .write, attribute: .writeCombining))
      machine.run(cpu: 0) {
        machine.activate(space)
        XCTAssertNil(machine.userDeviceStore(9, to: at, width: 8))
        machine.activate(nil)
      }
      XCTAssertEqual(machine.userDeviceMappedPageCount, 1)
      XCTAssertEqual(device.accesses, [])
    }
    XCTAssertEqual(machine.userDeviceMappedPageCount, 0)
    XCTAssertEqual(device.stores.map(\.value), [9])
  }

  func testNoCPUReachesADeviceOnceItsMappingIsGone() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 2))
    let space = HostedAddressSpace(machine: machine)
    let device = Device(byteCount: Int(page))
    XCTAssertTrue(space.mapDevice(UInt(at), registers: device, pageCount: 1, access: [.read, .write]))
    let at = self.at
    let flags = Flags()
    let other = try XCTUnwrap(
      machine.start(cpu: 1) {
        machine.activate(space)
        // The CPU has used the mapping before it is removed.
        _ = machine.userDeviceStore(1, to: at, width: 4)
        flags.stage.storeRelease(1)
        while flags.stage.loadAcquire() != 2 { machine.pollInterrupts() }
        if machine.userDeviceStore(2, to: at, width: 4) != nil { flags.refused.storeRelease(1) }
        machine.activate(nil)
      })
    machine.run(cpu: 0) {
      while flags.stage.loadAcquire() != 1 { machine.pollInterrupts() }
      XCTAssertEqual(space.unmap(UInt(at), pageCount: 1), 1)
      flags.stage.storeRelease(2)
    }
    other.join()
    XCTAssertEqual(flags.refused.loadAcquire(), 1)
    XCTAssertEqual(device.stores.map(\.value), [1])
  }

  func testTheTopByteOfADevicePointerIsATagOnlyWhileTagsAreChecked() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1))
    let space = HostedAddressSpace(machine: machine)
    let device = Device(byteCount: Int(page))
    XCTAssertTrue(space.mapDevice(UInt(at), registers: device, pageCount: 1, access: [.read, .write]))
    let tagged = (UInt64(5) << HostedMemoryTag.shift) | at
    machine.run(cpu: 0) {
      machine.activate(space)
      XCTAssertNotNil(machine.userDeviceStore(1, to: tagged, width: 4))
      XCTAssertTrue(machine.setUserTagChecking(.synchronous))
      // Device memory has no allocation tags to check the pointer against.
      XCTAssertNil(machine.userDeviceStore(1, to: tagged, width: 4))
      XCTAssertEqual(try? machine.userDeviceLoad(from: tagged, width: 4).get(), 1)
    }
  }
}
