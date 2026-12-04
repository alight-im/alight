import Foundation
import TarwinABI
import TarwinCallKernel
import TarwinGPU
import TarwinGPUKernel
import TarwinObject
import TarwinSyscall
import XCTest

/// The driver's calls of Tarwin §22 by their numbers (decisions GP-060 and
/// GP-064): what
/// the register words mean, and that the providers stand beside each other
/// in one composition. What each operation does is tested through the same
/// numbers in `FenceSpaceTests`, `DeviceMemorySpaceTests` and
/// `AddressReservationSpaceTests`.
final class DriverCallTests: XCTestCase {
  typealias Router = CallProviderRouter<
    CallProviderRouter<
      CallProviderRouter<FenceCalls<Fences>, FenceDriverCalls<Fences>>,
      DeviceMemoryCalls<DeviceMemory>
    >,
    AddressReservationCalls<Addresses>
  >

  private func router(_ host: Host, _ process: UnsafeMutablePointer<ProcessCallState>, thread: Int)
    -> Router
  {
    let context = host.context(process, thread: thread)
    let fences = Fences(calls: context, space: UnsafePointer(host.fences))
    let memory = DeviceMemory(calls: context, space: UnsafePointer(host.deviceMemory))
    let addresses = Addresses(calls: context, space: UnsafePointer(host.addresses))
    return CallProviderRouter(
      first: CallProviderRouter(
        first: CallProviderRouter(first: FenceCalls(fences), second: FenceDriverCalls(fences)),
        second: DeviceMemoryCalls(memory)),
      second: AddressReservationCalls(addresses))
  }

  private static let driverCalls = [
    TarwinCall.fenceCreate, TarwinCall.deviceSlotSetCompletionThread,
    TarwinCall.mmioRangeDescribeMemory, TarwinCall.mmioRangeReleaseMemory,
    TarwinCall.mmioRangeMapMemory, TarwinCall.mmioRangeUnmapMemory,
    TarwinCall.deviceSlotReserveAddresses, TarwinCall.deviceSlotReleaseAddresses,
  ]

  func testOneCompositionServesEveryCallOfTheSectionAndNoOther() {
    let host = Host(slots: 4)
    let calls = router(host, host.process(handles: 8), thread: 0)
    let served = Self.driverCalls + [TarwinCall.fenceWait, TarwinCall.fenceSignal]
    // Each number has one owner: a number two providers claimed would be
    // hidden by the router.
    for number in served { XCTAssertNotNil(calls.argumentCount(for: number), "\(number)") }
    XCTAssertEqual(Set(served).count, served.count)
    for number in served {
      XCTAssertNil(calls.argumentCount(for: number - 16), "\(number - 16)")
      XCTAssertNil(calls.argumentCount(for: number + 16), "\(number + 16)")
    }
  }

  func testAFenceMadeByNumberIsWaitedAndSignalledByNumber() {
    let host = Host(slots: 4)
    XCTAssertTrue(host.plug([function(1, group: 7)]))
    var kernel = FenceKernel(host, host.process(handles: 32), thread: 2)
    kernel.installRoots()
    let slot = kernel.slot(host.node(1))
    let memory = kernel.memory(words: 4)
    var calls = router(host, kernel.process, thread: 2)

    let made = calls.call(TarwinCall.fenceCreate, [slot, memory.name, 16, 40])
    XCTAssertEqual(made.status, 0)
    // The timeline's value is the word of the driver's memory the call
    // named, and holds the initial value.
    XCTAssertEqual(host.word(memory.object, 2), 40)
    XCTAssertEqual(calls.call(TarwinCall.fenceWait, [made.first, 40]).status, 0)
    XCTAssertEqual(calls.call(TarwinCall.fenceSignal, [made.first, 41]).status, 0)
    XCTAssertEqual(host.word(memory.object, 2), 41)
    XCTAssertEqual(calls.call(TarwinCall.fenceWait, [made.first, 41]).status, 0)

    // The slot is the first word and the memory the second: swapped, each
    // name is of the wrong type.
    XCTAssertEqual(calls.call(TarwinCall.fenceCreate, [memory.name, slot, 16, 0]).status, status(3))
  }

  func testAYesOrNoWordIsOneOrZero() {
    let host = Host(slots: 4, deviceMemory: 8)
    XCTAssertTrue(host.plug([gpuWithMemory(1, group: 7)]))
    var driver = MemoryKernel(host, host.process(handles: 64))
    let slot = driver.base.slot(host.node(1))
    let ranges = driver.base.ranges(slot)
    let client = driver.base.client()
    var calls = router(host, driver.base.process, thread: 5)

    for word in [2, 3, 0x100, UInt64.max] as [UInt64] {
      XCTAssertEqual(
        calls.call(TarwinCall.deviceSlotSetCompletionThread, [slot, word]).status, status(1))
    }
    XCTAssertNil(host.completionGroup(thread: 5))
    XCTAssertEqual(calls.call(TarwinCall.deviceSlotSetCompletionThread, [slot, 1]).status, 0)
    XCTAssertEqual(host.completionGroup(thread: 5), 7)
    XCTAssertEqual(calls.call(TarwinCall.deviceSlotSetCompletionThread, [slot, 0]).status, 0)
    XCTAssertNil(host.completionGroup(thread: 5))

    let name = driver.described(ranges[1], client.name, 0, registerPage)
    for word in [2, 0x8000_0000_0000_0001] as [UInt64] {
      XCTAssertEqual(
        calls.call(TarwinCall.mmioRangeMapMemory, [ranges[1], name, client.name, word]).status,
        status(1))
    }
    XCTAssertEqual(host.board.memoryMappings, [])
    let readOnly = calls.call(TarwinCall.mmioRangeMapMemory, [ranges[1], name, client.name, 0])
    XCTAssertEqual(readOnly.status, 0)
    XCTAssertEqual(host.board.memoryMappings.map(\.mapping.writable), [false])
    XCTAssertEqual(calls.call(TarwinCall.mmioRangeUnmapMemory, [ranges[1], readOnly.second]).status, 0)
    XCTAssertEqual(calls.call(TarwinCall.mmioRangeReleaseMemory, [ranges[1], name]).status, 0)
    XCTAssertEqual(host.charged(client.header), 0)
  }

  func testACallWithTheWrongNumberOfWordsDoesNothing() {
    let host = Host(slots: 4, deviceMemory: 8)
    XCTAssertTrue(host.plug([gpuWithMemory(1, group: 7)]))
    var driver = MemoryKernel(host, host.process(handles: 64))
    let slot = driver.base.slot(host.node(1))
    let ranges = driver.base.ranges(slot)
    let client = driver.base.client()
    var calls = router(host, driver.base.process, thread: 0)
    for number in Self.driverCalls {
      guard let count = calls.argumentCount(for: number) else { return XCTFail("\(number)") }
      for words in [Int(count) - 1, Int(count) + 1] {
        let arguments = [ranges[1], client.name, 0, registerPage, 0].prefix(words)
        XCTAssertEqual(calls.call(number, Array(arguments)).status, status(1), "\(number)")
      }
    }
    XCTAssertEqual(host.deviceMemory.pointee.memoryCount, 0)
    XCTAssertEqual(host.charged(client.header), 0)
    XCTAssertEqual(host.fences.pointee.fenceCount, 0)
    XCTAssertEqual(host.addresses.pointee.reservationCount, 0)
  }

  func testAnAddressSpaceIsPlacedAndGivenBackByNumber() {
    let host = Host(slots: 4)
    XCTAssertTrue(host.plug([gpu(1, group: 7)]))
    var driver = AddressKernel(host, host.process(handles: 64))
    let slot = driver.base.slot(host.node(1))
    let client = driver.client()
    var calls = router(host, driver.base.process, thread: 1)
    let bytes: UInt64 = 1 << 30
    let made = calls.call(TarwinCall.deviceSlotReserveAddresses, [slot, client.name, bytes])
    XCTAssertEqual(made.status, 0)
    XCTAssertTrue(gpuAddressReservationRegion.contains(made.first))
    // The slot is the first word and the client the second: swapped, each
    // name is of the wrong type.
    XCTAssertEqual(
      calls.call(TarwinCall.deviceSlotReleaseAddresses, [client.name, slot, made.first]).status,
      status(3))
    XCTAssertEqual(
      calls.call(TarwinCall.deviceSlotReleaseAddresses, [slot, client.name, made.first]).status, 0)
    XCTAssertEqual(host.addresses.pointee.reservationCount, 0)
  }
}
