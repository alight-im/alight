import KCore
import XCTest

@testable import TarwinArchHostedMachine

/// A virtual machine with `pages` pages of memory at `ram`, a guest that
/// writes its own DMA tables into that memory, and an IOMMU.
private final class AssignedGuest {
  let machine: HostedMachine
  let space: HostedGuestSpace
  let unit: HostedIOMMU
  let memory: GuestPages
  let ram: UInt64 = 0x100_0000
  let page: UInt64
  /// Guest pages handed out for tables, from the top of memory down.
  private var nextTable: Int

  init(pages: Int, cacheEntries: Int = 64) throws {
    machine = try XCTUnwrap(HostedMachine(cpuCount: 1, lineCount: 1))
    let hardware = try XCTUnwrap(HostedVirtualizationUnit(machine: machine))
    space = hardware.makeSpace()
    unit = try XCTUnwrap(
      HostedIOMMU(translationCacheEntries: cacheEntries, machine: machine, faultLine: 0))
    memory = GuestPages(pages)
    page = UInt64(memory.pageBytes)
    nextTable = pages
    XCTAssertTrue(space.map(ram, host: memory.page(0), pageCount: pages, access: [.read, .write]))
  }

  func guestAddress(_ index: Int) -> UInt64 { ram + UInt64(index) * page }

  /// A zeroed page of guest memory for a table; its index in `memory`.
  func makeTable() -> Int {
    nextTable -= 1
    return nextTable
  }

  /// What the guest does to map `address` for its device: it walks its
  /// own tables from `root`, adding the tables that are missing.
  func guestMap(root: Int, levels: Int, address: UInt64, to guestPage: Int, access: HostedDMAAccess) {
    var table = root
    for level in 0..<levels {
      let offset = unit.guestStageIndex(address: address, level: level, levels: levels) * 8
      if level == levels - 1 {
        let entry = HostedGuestDMAEntry.page(at: guestAddress(guestPage), access: access)
        memory.page(table).storeBytes(of: entry.littleEndian, toByteOffset: offset, as: UInt64.self)
      } else {
        let present = UInt64(littleEndian: memory.word(table, at: offset))
        if present == 0 {
          let next = makeTable()
          memory.page(table).storeBytes(
            of: HostedGuestDMAEntry.table(at: guestAddress(next)).littleEndian,
            toByteOffset: offset, as: UInt64.self)
          table = next
        } else {
          table = Int((present & ~(page - 1) - ram) / page)
        }
      }
    }
  }

  func write(_ device: UInt64, _ address: UInt64, _ bytes: [UInt8]) -> Int {
    bytes.withUnsafeBytes { unit.deviceWrite(device: device, address: address, from: $0) }
  }

  func read(_ device: UInt64, _ address: UInt64, _ count: Int) -> [UInt8] {
    var bytes = [UInt8](repeating: 0xEE, count: count)
    let got = bytes.withUnsafeMutableBytes { unit.deviceRead(device: device, address: address, into: $0) }
    return Array(bytes[0..<got])
  }

  func byte(_ index: Int, _ offset: Int) -> UInt8 {
    memory.page(index).load(fromByteOffset: offset, as: UInt8.self)
  }

  func dirty(_ index: Int, clear: Bool = false) -> Bool {
    var word: UInt64 = 0
    let found = withUnsafeMutablePointer(to: &word) {
      space.collectDirty(
        guestAddress(index), pageCount: 1, clear: clear,
        into: UnsafeMutableBufferPointer(start: $0, count: 1))
    }
    return found == 1
  }
}

final class DeviceAssignmentTests: XCTestCase {
  func testAnAssignedDeviceAddressesMemoryAsItsGuestDoes() throws {
    let guest = try AssignedGuest(pages: 4)
    let unit = guest.unit
    XCTAssertTrue(unit.assign(device: 1, to: guest.space))
    XCTAssertTrue(unit.assignedSpace(of: 1) === guest.space)

    XCTAssertEqual(guest.write(1, guest.guestAddress(2) + 3, [5, 6, 7]), 3)
    XCTAssertEqual(guest.byte(2, 4), 6)
    XCTAssertEqual(guest.read(1, guest.guestAddress(2) + 4, 2), [6, 7])
    XCTAssertNil(unit.takeFault())

    // A guest physical address the machine does not have.
    let beyond = guest.guestAddress(4)
    XCTAssertEqual(guest.read(1, beyond, 8), [])
    XCTAssertEqual(
      unit.takeFault(),
      HostedDMAFault(device: 1, address: beyond, write: false, reason: .notMapped, guestAddress: beyond))
    // A transfer ends at the first page stage two refuses.
    XCTAssertEqual(guest.write(1, beyond - 2, [1, 2, 3, 4]), 2)
    XCTAssertEqual(guest.byte(3, Int(guest.page) - 1), 2)
    XCTAssertEqual(unit.takeFault()?.address, beyond)

    // Another device of the same unit is not in the machine.
    XCTAssertEqual(guest.read(2, guest.guestAddress(2), 4), [])
    XCTAssertEqual(unit.takeFault()?.reason, .noDomain)
  }

  func testADeviceIsAssignedOrAttachedNeverBoth() throws {
    let guest = try AssignedGuest(pages: 1)
    let unit = guest.unit
    let domain = try XCTUnwrap(unit.createDomain())
    XCTAssertTrue(unit.attach(device: 1, to: domain))
    XCTAssertFalse(unit.assign(device: 1, to: guest.space))
    XCTAssertNil(unit.assignedSpace(of: 1))
    XCTAssertFalse(unit.bindGuestStage(device: 1, root: guest.ram, addressBits: 32))

    XCTAssertTrue(unit.assign(device: 2, to: guest.space))
    XCTAssertFalse(unit.assign(device: 2, to: guest.space))
    XCTAssertFalse(unit.attach(device: 2, to: domain))
    // Its addresses are the guest's: no process tables are bound to it.
    XCTAssertFalse(unit.enableSharedAddressing(device: 2))

    XCTAssertTrue(unit.detach(device: 2))
    XCTAssertEqual(guest.read(2, guest.ram, 4), [])
    XCTAssertEqual(unit.takeFault()?.reason, .noDomain)
    XCTAssertTrue(unit.attach(device: 2, to: domain))
    XCTAssertTrue(unit.detach(device: 1))
    XCTAssertTrue(unit.assign(device: 1, to: guest.space))
    XCTAssertEqual(guest.read(1, guest.ram, 4).count, 4)
  }

  func testStageTwoAccessBoundsTheDeviceAndItsStoresReachTheDirtyLog() throws {
    let guest = try AssignedGuest(pages: 3)
    let unit = guest.unit
    XCTAssertTrue(unit.assign(device: 1, to: guest.space))
    XCTAssertTrue(guest.space.protect(guest.guestAddress(1), pageCount: 1, access: .read))

    XCTAssertEqual(guest.read(1, guest.guestAddress(1), 4).count, 4)
    XCTAssertEqual(guest.write(1, guest.guestAddress(1), [9]), 0)
    XCTAssertEqual(guest.byte(1, 0), 0)
    XCTAssertEqual(
      unit.takeFault(),
      HostedDMAFault(
        device: 1, address: guest.guestAddress(1), write: true, reason: .permission,
        guestAddress: guest.guestAddress(1)))
    XCTAssertFalse(guest.dirty(1))

    // A read leaves no mark; a store does, as a guest CPU's would.
    XCTAssertEqual(guest.read(1, guest.guestAddress(2), 4).count, 4)
    XCTAssertFalse(guest.dirty(2))
    XCTAssertEqual(guest.write(1, guest.guestAddress(2), [9]), 1)
    XCTAssertTrue(guest.dirty(2))
    XCTAssertFalse(guest.dirty(0))
  }

  func testTheGuestsOwnTablesAreTheFirstStage() throws {
    let guest = try AssignedGuest(pages: 16)
    let unit = guest.unit
    let bits = 40
    let levels = try XCTUnwrap(unit.guestStageLevels(addressBits: bits))
    XCTAssertGreaterThan(levels, 1)
    let root = guest.makeTable()
    let low: UInt64 = 0x4000_0000
    let high = UInt64(1) << UInt64(bits) - guest.page
    guest.guestMap(root: root, levels: levels, address: low, to: 1, access: [.deviceRead, .deviceWrite])
    guest.guestMap(root: root, levels: levels, address: low + guest.page, to: 3, access: .deviceRead)
    guest.guestMap(root: root, levels: levels, address: high, to: 2, access: [.deviceRead, .deviceWrite])

    XCTAssertTrue(unit.assign(device: 1, to: guest.space))
    XCTAssertTrue(unit.bindGuestStage(device: 1, root: guest.guestAddress(root), addressBits: bits))

    // The device's addresses are the guest's I/O addresses now.
    XCTAssertEqual(guest.write(1, low + 8, [1, 2]), 2)
    XCTAssertEqual(guest.byte(1, 9), 2)
    XCTAssertEqual(guest.write(1, high + 8, [3]), 1)
    XCTAssertEqual(guest.byte(2, 8), 3)
    XCTAssertEqual(guest.read(1, low + 8, 2), [1, 2])
    // A transfer crosses pages that are neighbours only for the guest.
    guest.memory.page(3).storeBytes(of: 0x55, as: UInt8.self)
    XCTAssertEqual(guest.read(1, low + guest.page - 1, 2), [0, 0x55])
    XCTAssertNil(unit.takeFault())

    // What the guest gave its device bounds it, whatever stage two allows.
    XCTAssertEqual(guest.write(1, low + guest.page, [7]), 0)
    XCTAssertEqual(
      unit.takeFault(),
      HostedDMAFault(device: 1, address: low + guest.page, write: true, reason: .guestPermission))
    XCTAssertEqual(guest.read(1, low + 2 * guest.page, 1), [])
    XCTAssertEqual(unit.takeFault()?.reason, .guestNotMapped)
    // A guest physical address is no address of the device any more.
    XCTAssertEqual(guest.read(1, guest.guestAddress(1), 1), [])
    XCTAssertEqual(unit.takeFault()?.reason, .guestNotMapped)
    XCTAssertEqual(guest.read(1, UInt64(1) << UInt64(bits), 1), [])
    XCTAssertEqual(unit.takeFault()?.reason, .addressSize)

    // Without its tables the device is back to guest physical addresses.
    XCTAssertTrue(unit.unbindGuestStage(device: 1))
    XCTAssertTrue(unit.invalidateGuestStage(device: 1))
    XCTAssertEqual(guest.read(1, guest.guestAddress(1) + 8, 2), [1, 2])
  }

  func testTheUnitReadsTheGuestsTablesThroughStageTwo() throws {
    let guest = try AssignedGuest(pages: 16)
    let unit = guest.unit
    let bits = 40
    let levels = try XCTUnwrap(unit.guestStageLevels(addressBits: bits))
    let root = guest.makeTable()
    let address: UInt64 = 0x1000_0000
    guest.guestMap(root: root, levels: levels, address: address, to: 1, access: .deviceRead)
    // The last table the guest made holds the page entry.
    let leaf = guest.makeTable() + 1
    let entryOffset = unit.guestStageIndex(address: address, level: levels - 1, levels: levels) * 8
    XCTAssertTrue(unit.assign(device: 1, to: guest.space))
    XCTAssertTrue(unit.bindGuestStage(device: 1, root: guest.guestAddress(root), addressBits: bits))
    XCTAssertEqual(guest.read(1, address, 1).count, 1)

    // The kernel takes the table's page from the guest: the walk stops
    // there, and the fault names the entry the unit could not read.
    XCTAssertEqual(guest.space.unmap(guest.guestAddress(leaf), pageCount: 1), 1)
    unit.invalidateStageTwo(guest.space)
    XCTAssertEqual(guest.read(1, address, 1), [])
    XCTAssertEqual(
      unit.takeFault(),
      HostedDMAFault(
        device: 1, address: address, write: false, reason: .notMapped,
        guestAddress: guest.guestAddress(leaf) + UInt64(entryOffset), duringTableWalk: true))
    XCTAssertTrue(
      guest.space.map(guest.guestAddress(leaf), host: guest.memory.page(leaf), pageCount: 1, access: [.read, .write]))
    XCTAssertEqual(guest.read(1, address, 1).count, 1)

    // An entry that is no entry, and one that leaves the guest's memory.
    XCTAssertTrue(unit.invalidateGuestStage(device: 1, address: address, pageCount: 1))
    let good = guest.memory.word(leaf, at: entryOffset)
    guest.memory.page(leaf).storeBytes(of: (UInt64(littleEndian: good) | 0x40).littleEndian, toByteOffset: entryOffset, as: UInt64.self)
    XCTAssertEqual(guest.read(1, address, 1), [])
    XCTAssertEqual(unit.takeFault()?.reason, .guestTable)
    guest.memory.page(leaf).storeBytes(
      of: HostedGuestDMAEntry.page(at: guest.space.addressLimit, access: .deviceRead).littleEndian,
      toByteOffset: entryOffset, as: UInt64.self)
    XCTAssertEqual(guest.read(1, address, 1), [])
    XCTAssertEqual(unit.takeFault()?.reason, .guestTable)
    // A page entry where a table entry belongs.
    guest.memory.page(root).storeBytes(
      of: HostedGuestDMAEntry.page(at: guest.guestAddress(1), access: .deviceRead).littleEndian,
      toByteOffset: unit.guestStageIndex(address: address, level: 0, levels: levels) * 8, as: UInt64.self)
    XCTAssertEqual(guest.read(1, address, 1), [])
    XCTAssertEqual(unit.takeFault()?.reason, .guestTable)

    // A root or a width the unit or the guest cannot have.
    XCTAssertFalse(unit.bindGuestStage(device: 1, root: guest.guestAddress(root) + 8, addressBits: bits))
    XCTAssertFalse(unit.bindGuestStage(device: 1, root: guest.space.addressLimit, addressBits: bits))
    XCTAssertFalse(unit.bindGuestStage(device: 1, root: guest.guestAddress(root), addressBits: unit.addressBits + 1))
    XCTAssertNil(unit.guestStageLevels(addressBits: unit.pageBytes.trailingZeroBitCount))
  }

  func testAPageTakenFromTheGuestStaysReachableUntilStageTwoIsInvalidated() throws {
    let guest = try AssignedGuest(pages: 4)
    let unit = guest.unit
    XCTAssertTrue(unit.assign(device: 1, to: guest.space))
    XCTAssertEqual(guest.write(1, guest.guestAddress(1), [1]), 1)
    XCTAssertEqual(guest.write(1, guest.guestAddress(2), [1]), 1)
    XCTAssertEqual(unit.staleAssignedTranslationCount(in: guest.space), 0)

    XCTAssertEqual(guest.space.unmap(guest.guestAddress(1), pageCount: 1), 1)
    XCTAssertEqual(unit.staleAssignedTranslationCount(in: guest.space), 1)
    // The device still reaches the host page: it must not be reused yet.
    XCTAssertEqual(guest.write(1, guest.guestAddress(1), [2]), 1)
    XCTAssertEqual(guest.byte(1, 0), 2)

    // Invalidating other pages does not help; naming this one does.
    XCTAssertTrue(unit.invalidateStageTwo(guest.space, guestAddress: guest.guestAddress(2), pageCount: 2))
    XCTAssertEqual(unit.staleAssignedTranslationCount(in: guest.space), 1)
    XCTAssertTrue(unit.invalidateStageTwo(guest.space, guestAddress: guest.guestAddress(1), pageCount: 1))
    XCTAssertEqual(unit.staleAssignedTranslationCount(in: guest.space), 0)
    XCTAssertEqual(guest.write(1, guest.guestAddress(1), [3]), 0)
    XCTAssertEqual(guest.byte(1, 0), 2)
    XCTAssertEqual(unit.takeFault()?.reason, .notMapped)

    XCTAssertFalse(unit.invalidateStageTwo(guest.space, guestAddress: guest.guestAddress(1) + 1, pageCount: 1))
    XCTAssertFalse(unit.invalidateStageTwo(guest.space, guestAddress: guest.space.addressLimit, pageCount: 1))
  }

  func testAGuestEditOfItsTablesTakesEffectOnceItsStageIsInvalidated() throws {
    let guest = try AssignedGuest(pages: 16)
    let unit = guest.unit
    let bits = 36
    let levels = try XCTUnwrap(unit.guestStageLevels(addressBits: bits))
    let root = guest.makeTable()
    let address: UInt64 = 0x20_0000
    guest.guestMap(root: root, levels: levels, address: address, to: 1, access: [.deviceRead, .deviceWrite])
    XCTAssertTrue(unit.assign(device: 1, to: guest.space))
    XCTAssertTrue(unit.bindGuestStage(device: 1, root: guest.guestAddress(root), addressBits: bits))
    XCTAssertEqual(guest.write(1, address, [1]), 1)

    // The guest points the address at another of its pages.
    guest.guestMap(root: root, levels: levels, address: address, to: 2, access: [.deviceRead, .deviceWrite])
    XCTAssertEqual(unit.staleAssignedTranslationCount(in: guest.space), 1)
    XCTAssertEqual(guest.write(1, address, [2]), 1)
    XCTAssertEqual(guest.byte(1, 0), 2)
    XCTAssertEqual(guest.byte(2, 0), 0)

    XCTAssertTrue(unit.invalidateGuestStage(device: 1, address: address + guest.page, pageCount: 4))
    XCTAssertEqual(unit.staleAssignedTranslationCount(in: guest.space), 1)
    XCTAssertTrue(unit.invalidateGuestStage(device: 1, address: address, pageCount: 1))
    XCTAssertEqual(unit.staleAssignedTranslationCount(in: guest.space), 0)
    XCTAssertEqual(guest.write(1, address, [3]), 1)
    XCTAssertEqual(guest.byte(2, 0), 3)
    XCTAssertEqual(guest.byte(1, 0), 2)

    XCTAssertFalse(unit.invalidateGuestStage(device: 1, address: address + 1, pageCount: 1))
    XCTAssertFalse(unit.invalidateGuestStage(device: 9, address: address, pageCount: 1))
  }

  func testClearingTheDirtyLogWithoutInvalidatingLosesTheDevicesStores() throws {
    let guest = try AssignedGuest(pages: 2)
    let unit = guest.unit
    XCTAssertTrue(unit.assign(device: 1, to: guest.space))
    XCTAssertEqual(guest.write(1, guest.guestAddress(1), [1]), 1)
    XCTAssertTrue(guest.dirty(1, clear: true))

    XCTAssertEqual(guest.write(1, guest.guestAddress(1), [2]), 1)
    XCTAssertFalse(guest.dirty(1))
    XCTAssertEqual(unit.staleAssignedTranslationCount(in: guest.space), 1)

    XCTAssertTrue(unit.invalidateStageTwo(guest.space, guestAddress: guest.guestAddress(1), pageCount: 1))
    XCTAssertEqual(guest.write(1, guest.guestAddress(1), [3]), 1)
    XCTAssertTrue(guest.dirty(1))
    XCTAssertEqual(unit.staleAssignedTranslationCount(in: guest.space), 0)
  }

  func testDevicesOfOneMachineHaveTheirOwnFirstStagesAndOfTwoMachinesTheirOwnSecond() throws {
    let guest = try AssignedGuest(pages: 16)
    let unit = guest.unit
    let bits = 36
    let levels = try XCTUnwrap(unit.guestStageLevels(addressBits: bits))
    let address: UInt64 = 0x40_0000
    let firstRoot = guest.makeTable()
    guest.guestMap(root: firstRoot, levels: levels, address: address, to: 1, access: [.deviceRead, .deviceWrite])
    let secondRoot = guest.makeTable()
    guest.guestMap(root: secondRoot, levels: levels, address: address, to: 2, access: [.deviceRead, .deviceWrite])
    XCTAssertTrue(unit.assign(device: 1, to: guest.space))
    XCTAssertTrue(unit.assign(device: 2, to: guest.space))
    XCTAssertTrue(unit.bindGuestStage(device: 1, root: guest.guestAddress(firstRoot), addressBits: bits))
    XCTAssertTrue(unit.bindGuestStage(device: 2, root: guest.guestAddress(secondRoot), addressBits: bits))

    XCTAssertEqual(guest.write(1, address, [1]), 1)
    XCTAssertEqual(guest.write(2, address, [2]), 1)
    XCTAssertEqual(guest.byte(1, 0), 1)
    XCTAssertEqual(guest.byte(2, 0), 2)

    // Another machine's memory at the same guest physical address.
    let hardware = try XCTUnwrap(HostedVirtualizationUnit(machine: guest.machine))
    let other = hardware.makeSpace()
    let otherMemory = GuestPages(1)
    XCTAssertTrue(other.map(guest.guestAddress(1), host: otherMemory.page(0), pageCount: 1, access: [.read, .write]))
    XCTAssertTrue(unit.assign(device: 3, to: other))
    XCTAssertEqual(guest.write(3, guest.guestAddress(1), [3]), 1)
    XCTAssertEqual(otherMemory.page(0).load(as: UInt8.self), 3)
    XCTAssertEqual(guest.byte(1, 0), 1)
    XCTAssertEqual(guest.write(3, guest.guestAddress(2), [3]), 0)
    XCTAssertEqual(unit.takeFault()?.device, 3)

    // One device leaving takes its translations and leaves the other's.
    XCTAssertTrue(unit.detach(device: 1))
    XCTAssertEqual(guest.write(1, address, [4]), 0)
    XCTAssertEqual(unit.takeFault()?.reason, .noDomain)
    XCTAssertEqual(guest.write(2, address, [5]), 1)
    XCTAssertEqual(guest.byte(2, 0), 5)
    XCTAssertTrue(unit.assign(device: 1, to: guest.space))
    XCTAssertEqual(guest.write(1, guest.guestAddress(3), [6]), 1)
    XCTAssertEqual(guest.byte(3, 0), 6)
  }

  func testInvalidationWaitsOutADevicesAccesses() throws {
    let guest = try AssignedGuest(pages: 2)
    let unit = guest.unit
    let space = guest.space
    let address = guest.guestAddress(1)
    XCTAssertTrue(unit.assign(device: 1, to: space))
    let stop = KernelAtomicUInt32(0)
    let landed = KernelAtomicUInt64(0)
    let writer = Thread {
      var word = UInt64(1)
      while stop.loadAcquire() == 0 {
        let moved = withUnsafeBytes(of: &word) { unit.deviceWrite(device: 1, address: address, from: $0) }
        if moved == 8 { _ = landed.wrappingAddRelease(1) }
      }
      stop.storeRelease(2)
    }
    writer.start()
    while landed.loadAcquire() < 100 { Thread.sleep(forTimeInterval: 0.001) }
    XCTAssertEqual(space.unmap(address, pageCount: 1), 1)
    XCTAssertTrue(unit.invalidateStageTwo(space, guestAddress: address, pageCount: 1))
    // Nothing the device does reaches the page from here on.
    guest.memory.page(1).storeBytes(of: UInt64(0), as: UInt64.self)
    Thread.sleep(forTimeInterval: 0.02)
    stop.storeRelease(1)
    while stop.loadAcquire() != 2 { Thread.sleep(forTimeInterval: 0.001) }
    XCTAssertEqual(guest.memory.word(1), 0)
  }
}
