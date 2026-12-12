import Synchronization
import TarwinCallKernel
import TarwinIPCChannels
import TarwinIPCKernel
import XCTest

final class RingPollAccountTableTests: XCTestCase {
  private func stampStorage(
    _ count: Int
  ) -> UnsafeMutableBufferPointer<Atomic<UInt64>> {
    UnsafeMutableBufferPointer<Atomic<UInt64>>.allocate(capacity: count)
  }

  /// The table recovers exact process slots by pinned-slab arithmetic,
  /// publishes account stamps atomically and withdraws them without touching
  /// the account owner. Two processes of one task space never share a slot.
  func testExactProcessSlotsPublishAndWithdrawAccountStamps() {
    let host = Host(channels: 2, processes: 4)
    let storage = stampStorage(host.processStates.count)
    defer {
      storage.baseAddress?.deinitialize(count: storage.count)
      storage.deallocate()
    }
    guard
      let table = KernelRingPollAccountTable(
        processStates: host.processStates, stamps: storage)
    else {
      XCTFail("valid process-state geometry was refused")
      return
    }

    let first = host.process(handles: 8)
    let second = host.process(handles: 8)
    guard let firstSlot = table.slot(of: first), let secondSlot = table.slot(of: second) else {
      XCTFail("a live process state did not resolve to its slot")
      return
    }
    XCTAssertNotEqual(firstSlot, secondSlot)
    XCTAssertEqual(table.count, host.processStates.count)
    XCTAssertEqual(table.bufferAccount(for: first), 0)
    XCTAssertEqual(table.bufferAccount(for: second), 0)

    XCTAssertTrue(table.publish(process: first, account: 0x1100_0000_0000 | UInt64(firstSlot)))
    XCTAssertTrue(table.publish(process: second, account: 0x2200_0000_0000 | UInt64(secondSlot)))
    XCTAssertEqual(table.bufferAccount(for: first), 0x1100_0000_0000 | UInt64(firstSlot))
    XCTAssertEqual(table.bufferAccount(for: second), 0x2200_0000_0000 | UInt64(secondSlot))

    XCTAssertEqual(
      table.withdraw(process: first), 0x1100_0000_0000 | UInt64(firstSlot))
    XCTAssertEqual(table.bufferAccount(for: first), 0)
    XCTAssertEqual(table.withdraw(process: first), 0)
    XCTAssertEqual(
      table.bufferAccount(for: second), 0x2200_0000_0000 | UInt64(secondSlot))
  }

  /// A real `ChannelBufferAccounts` use is opened at the same slot the table
  /// exposes. Reopening that use changes the generation half of the stamp,
  /// so withdrawing and replacing a terminated process's publication cannot
  /// make the earlier stamp route bytes to the next use.
  func testAccountUseGenerationsPairWithDirectProcessSlots() {
    let host = Host(channels: 2, processes: 4)
    let storage = stampStorage(host.processStates.count)
    let accountStorage = UnsafeMutableBufferPointer<ChannelBufferAccount>.allocate(
      capacity: host.processStates.count)
    defer {
      storage.baseAddress?.deinitialize(count: storage.count)
      storage.deallocate()
      accountStorage.baseAddress?.deinitialize(count: accountStorage.count)
      accountStorage.deallocate()
    }
    guard
      let table = KernelRingPollAccountTable(
        processStates: host.processStates, stamps: storage),
      let accounts = ChannelBufferAccounts(storage: accountStorage)
    else {
      XCTFail("valid fixed account geometry was refused")
      return
    }

    let process = host.process(handles: 8)
    guard let slot = table.slot(of: process), let firstUse = accounts.open(slot) else {
      XCTFail("the process's account use did not open")
      return
    }
    XCTAssertTrue(table.publish(process: process, account: firstUse))
    XCTAssertEqual(table.bufferAccount(for: process), firstUse)
    XCTAssertEqual(accounts.bytes(firstUse), 0)

    XCTAssertEqual(table.withdraw(process: process), firstUse)
    accounts.close(firstUse)
    XCTAssertEqual(accounts.bytes(firstUse), 0)
    guard let secondUse = accounts.open(slot) else {
      XCTFail("the process slot's next account use did not open")
      return
    }
    XCTAssertNotEqual(secondUse, firstUse)
    XCTAssertEqual(secondUse & 0xff_ffff, UInt64(slot))
    XCTAssertTrue(table.publish(process: process, account: secondUse))
    XCTAssertEqual(table.bufferAccount(for: process), secondUse)
  }

  /// The convenience lifecycle opens the account use at the process-state
  /// slot, publishes it atomically, withdraws before closing and makes a
  /// second close the exact no-op evidence of an already ended publication.
  func testOpenAndCloseAccountLifecycleUsesTheProcessSlot() {
    let host = Host(channels: 2, processes: 4)
    let storage = stampStorage(host.processStates.count)
    let accountStorage = UnsafeMutableBufferPointer<ChannelBufferAccount>.allocate(
      capacity: host.processStates.count)
    defer {
      storage.baseAddress?.deinitialize(count: storage.count)
      storage.deallocate()
      accountStorage.baseAddress?.deinitialize(count: accountStorage.count)
      accountStorage.deallocate()
    }
    guard
      let table = KernelRingPollAccountTable(
        processStates: host.processStates, stamps: storage),
      let accounts = ChannelBufferAccounts(storage: accountStorage)
    else {
      XCTFail("valid fixed account geometry was refused")
      return
    }

    let process = host.process(handles: 8)
    guard let slot = table.slot(of: process),
      let firstUse = table.openAccount(for: process, in: accounts)
    else {
      XCTFail("the process account lifecycle did not open")
      return
    }
    XCTAssertEqual(firstUse & 0xff_ffff, UInt64(slot))
    XCTAssertEqual(table.bufferAccount(for: process), firstUse)

    XCTAssertTrue(table.closeAccount(for: process, in: accounts))
    XCTAssertEqual(table.bufferAccount(for: process), 0)
    XCTAssertEqual(accounts.bytes(firstUse), 0)
    XCTAssertFalse(table.closeAccount(for: process, in: accounts))

    guard let secondUse = table.openAccount(for: process, in: accounts) else {
      XCTFail("the slot's next account use did not open")
      return
    }
    XCTAssertNotEqual(secondUse, firstUse)
    XCTAssertEqual(secondUse & 0xff_ffff, UInt64(slot))
    XCTAssertEqual(table.bufferAccount(for: process), secondUse)
  }

  /// Only exact element starts of the pinned process-state slab resolve.
  /// Interior and foreign process-state pointers fail closed to the
  /// uncharged stamp rather than naming a neighbouring process's account.
  func testInteriorAndForeignProcessPointersHaveNoAccount() {
    let host = Host(channels: 2, processes: 4)
    let otherHost = Host(channels: 2, processes: 4)
    let storage = stampStorage(host.processStates.count)
    defer {
      storage.baseAddress?.deinitialize(count: storage.count)
      storage.deallocate()
    }
    guard
      let table = KernelRingPollAccountTable(
        processStates: host.processStates, stamps: storage)
    else {
      XCTFail("valid process-state geometry was refused")
      return
    }

    let process = host.process(handles: 8)
    XCTAssertTrue(table.publish(process: process, account: 77))
    let interior = UnsafeMutableRawPointer(process).advanced(by: 1)
      .assumingMemoryBound(to: ProcessCallState.self)
    XCTAssertNil(table.slot(of: interior))
    XCTAssertEqual(table.bufferAccount(for: interior), 0)

    let foreign = otherHost.process(handles: 8)
    XCTAssertNil(table.slot(of: foreign))
    XCTAssertEqual(table.bufferAccount(for: foreign), 0)
    XCTAssertFalse(table.publish(process: foreign, account: 99))
    XCTAssertEqual(table.withdraw(process: foreign), 0)
    XCTAssertEqual(table.bufferAccount(for: process), 77)
  }

  /// The initializer accepts only the exact same nonzero count for the
  /// process-state slab and its parallel stamp storage.
  func testRejectsMismatchedStorageGeometry() {
    let host = Host(channels: 2, processes: 4)
    let storage = stampStorage(host.processStates.count)
    let short = stampStorage(max(1, host.processStates.count - 1))
    defer {
      storage.baseAddress?.deinitialize(count: storage.count)
      storage.deallocate()
      short.baseAddress?.deinitialize(count: short.count)
      short.deallocate()
    }
    XCTAssertNil(
      KernelRingPollAccountTable(processStates: host.processStates, stamps: short))
    XCTAssertNotNil(
      KernelRingPollAccountTable(processStates: host.processStates, stamps: storage))
  }
}
