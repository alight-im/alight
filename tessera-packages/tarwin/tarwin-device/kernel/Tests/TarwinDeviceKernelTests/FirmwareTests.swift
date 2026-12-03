import Foundation
import TarwinABI
import TarwinCallKernel
import TarwinDevice
import TarwinDeviceKernel
import TarwinKernelCalls
import TarwinObject
import TarwinSyscall
import XCTest

private func status(_ code: UInt32) -> UInt64 { syscallStatus(code, 5) }

extension DeviceKernel {
  /// `DeviceSlot.firmwareCall` with `input` placed in user memory at word
  /// 0 and the answer read back from word 32.
  mutating func firmwareCall(
    _ slot: UInt64, _ service: UInt64, _ input: [UInt64], outputs: Int
  ) -> (result: CallResult, words: [UInt64]) {
    for (index, word) in input.enumerated() { host.words[index] = word }
    for index in 0..<16 { host.words[32 + index] = 0xdead }
    let result = call(
      TarwinCall.deviceSlotFirmwareCall,
      [
        slot, service, input.isEmpty ? 0 : Host.userBase, UInt64(input.count),
        outputs == 0 ? 0 : Host.userBase + 32 * 8, UInt64(outputs),
      ])
    return (result, (0..<outputs).map { host.words[32 + $0] })
  }
}

/// Tarwin §19.2 `DeviceSlot.firmwareCall`: a driver reaches the firmware
/// services enumeration bound to its own device, by index, with scalar
/// words, and nothing else.
final class FirmwareTests: XCTestCase {
  private func host() -> Host {
    let host = Host(slots: 4)
    XCTAssertTrue(host.plug([function(1, group: 7), function(2, group: 8)]))
    // Node 1: a two-in two-out method, a no-argument notification and a
    // query with one answer. Node 2: one service of another shape.
    host.board.bindFirmware(host.node(1), [(2, 2), (0, 0), (0, 1)])
    host.board.bindFirmware(host.node(2), [(1, 0)])
    return host
  }

  func testACallReachesTheServiceOfItsOwnDeviceWithItsWords() {
    let host = host()
    var driver = DeviceKernel(host, host.process(handles: 16))
    let node = host.node(1)
    let slot = driver.slot(node)
    let answer = driver.firmwareCall(slot, 0, [10, 20], outputs: 2)
    XCTAssertEqual(answer.result.status, 0)
    XCTAssertEqual(answer.result.first, 2)
    XCTAssertEqual(answer.words, [11, 21])
    XCTAssertEqual(driver.firmwareCall(slot, 1, [], outputs: 0).result.status, 0)
    let query = driver.firmwareCall(slot, 2, [], outputs: 1)
    XCTAssertEqual(query.result.status, 0)
    XCTAssertEqual(query.words, [0])
    let epoch = host.board.isolated[0].epoch
    XCTAssertEqual(
      host.board.firmwareRequests,
      [
        .init(node: node, group: 7, epoch: epoch, service: 0, input: [10, 20]),
        .init(node: node, group: 7, epoch: epoch, service: 1, input: []),
        .init(node: node, group: 7, epoch: epoch, service: 2, input: []),
      ])
  }

  func testACallThatDoesNotMatchTheServiceNeverReachesFirmware() {
    let host = host()
    var driver = DeviceKernel(host, host.process(handles: 16))
    let slot = driver.slot(host.node(1))
    let other = driver.slot(host.node(2))
    // A service the device does not have, though another device does.
    XCTAssertEqual(driver.firmwareCall(slot, 3, [], outputs: 0).result.status, status(1))
    XCTAssertEqual(driver.firmwareCall(other, 1, [], outputs: 0).result.status, status(1))
    // The wrong number of words in either direction.
    XCTAssertEqual(driver.firmwareCall(slot, 0, [1], outputs: 2).result.status, status(1))
    XCTAssertEqual(driver.firmwareCall(slot, 0, [1, 2], outputs: 1).result.status, status(1))
    XCTAssertEqual(
      driver.firmwareCall(slot, 0, Array(repeating: 1, count: 17), outputs: 2).result.status,
      status(1))
    // An address without a count, a count without an address, a misaligned
    // array.
    let call = TarwinCall.deviceSlotFirmwareCall
    XCTAssertEqual(driver.call(call, [slot, 1, Host.userBase, 0, 0, 0]).status, status(1))
    XCTAssertEqual(driver.call(call, [slot, 2, 0, 0, 0, 1]).status, status(1))
    XCTAssertEqual(
      driver.call(call, [slot, 0, Host.userBase + 4, 2, Host.userBase + 64, 2]).status, status(1))
    // Input the caller cannot be read from, and a name that is no slot.
    XCTAssertEqual(
      driver.call(call, [slot, 0, 0x8000_0000, 2, Host.userBase + 64, 2]).status, status(1))
    XCTAssertEqual(driver.call(call, [driver.me, 1, 0, 0, 0, 0]).status, status(3))
    XCTAssertEqual(driver.call(call, [0x7777, 1, 0, 0, 0, 0]).status, status(2))
    XCTAssertEqual(host.board.firmwareRequests, [])
  }

  func testOnlyTheDriverOfTheSlotCallsItsFirmware() {
    let host = host()
    var manager = DeviceKernel(host, host.process(handles: 16))
    let driverProcess = host.process(handles: 16)
    let theirs = manager.install(
      driverProcess.pointee.header, rights: TarwinRights.manage | TarwinRights.inspect)
    let made = manager.devices.createSlot(root: manager.root, node: host.node(1), driver: theirs)
    XCTAssertEqual(made.status, 0)
    XCTAssertEqual(manager.firmwareCall(made.first, 1, [], outputs: 0).result.status, status(4))
    XCTAssertEqual(host.board.firmwareRequests, [])
  }

  func testFirmwareAnswersBecomeDefiniteResults() {
    let host = host()
    var driver = DeviceKernel(host, host.process(handles: 16))
    let node = host.node(1)
    let slot = driver.slot(node)
    host.board.firmwareAnswers[node] = [
      0: .completed([5]),  // one word where the service declares two
      1: .uncertain,
      2: .unsupported,
    ]
    let malformed = driver.firmwareCall(slot, 0, [1, 2], outputs: 2)
    XCTAssertEqual(malformed.result.status, status(70))
    // Nothing of a malformed answer reaches the driver.
    XCTAssertEqual(malformed.words, [0xdead, 0xdead])
    XCTAssertEqual(driver.firmwareCall(slot, 1, [], outputs: 0).result.status, status(24))
    XCTAssertEqual(driver.firmwareCall(slot, 2, [], outputs: 1).result.status, status(10))
    // An uncertain invocation is not retried by the kernel.
    XCTAssertEqual(host.board.firmwareRequests.count, 3)
    host.board.firmwareAnswers[node] = [2: .fault]
    XCTAssertEqual(driver.firmwareCall(slot, 2, [], outputs: 1).result.status, status(70))
    // An answer the caller's memory cannot take is reported; the service
    // has acted once.
    host.board.firmwareAnswers[node] = nil
    let before = host.board.firmwareRequests.count
    XCTAssertEqual(
      driver.call(TarwinCall.deviceSlotFirmwareCall, [slot, 2, 0, 0, 0x8000_0000, 1]).status,
      status(1))
    XCTAssertEqual(host.board.firmwareRequests.count, before + 1)
  }

  func testARevokedOrDepartedDeviceIsNotCalled() {
    let host = host()
    var driver = DeviceKernel(host, host.process(handles: 16))
    let gone = driver.slot(host.node(1))
    let kept = driver.slot(host.node(2))
    XCTAssertTrue(host.plug([function(2, group: 8)], reason: .surprise))
    XCTAssertEqual(driver.firmwareCall(gone, 1, [], outputs: 0).result.status, status(70))
    XCTAssertEqual(host.board.firmwareRequests, [])
    XCTAssertEqual(driver.firmwareCall(kept, 0, [9], outputs: 0).result.status, 0)
    driver.close(kept)
    XCTAssertEqual(driver.firmwareCall(kept, 0, [9], outputs: 0).result.status, status(2))
    XCTAssertEqual(host.board.firmwareRequests.count, 1)
  }

  func testAReplacementDriverCallsInItsOwnEpoch() {
    let host = host()
    var manager = DeviceKernel(host, host.process(handles: 16))
    let first = host.process(handles: 16)
    var old = DeviceKernel(host, first)
    let node = host.node(1)
    let slot = old.slot(node)
    XCTAssertEqual(old.firmwareCall(slot, 1, [], outputs: 0).result.status, 0)
    XCTAssertTrue(
      host.tasks.pointee.terminate(
        first, cause: TaskExit(.crashed, code: 1), machine: old.devices.calls.machine))
    host.settleAll()
    let again = manager.slot(node)
    XCTAssertEqual(manager.firmwareCall(again, 1, [], outputs: 0).result.status, 0)
    let epochs = host.board.firmwareRequests.map(\.epoch)
    XCTAssertEqual(epochs.count, 2)
    XCTAssertGreaterThan(epochs[1], epochs[0])
  }

  func testFirmwareIsNotCalledWhileTheKernelResetsTheDevice() {
    let host = host()
    var driver = DeviceKernel(host, host.process(handles: 16))
    let node = host.node(1)
    let slot = driver.slot(node)
    host.board.resetPolls[node] = 2
    XCTAssertEqual(driver.call(TarwinCall.deviceSlotReset, [slot, 1]).status, status(24))
    XCTAssertEqual(driver.firmwareCall(slot, 1, [], outputs: 0).result.status, status(22))
    XCTAssertEqual(host.board.firmwareRequests, [])
    XCTAssertEqual(driver.call(TarwinCall.deviceSlotReset, [slot, 1]).status, status(24))
    XCTAssertEqual(driver.call(TarwinCall.deviceSlotReset, [slot, 1]).status, 0)
    XCTAssertEqual(driver.firmwareCall(slot, 1, [], outputs: 0).result.status, 0)
  }

  func testAnUnplugWaitsForTheInvocationItRacesWith() {
    let host = host()
    var driver = DeviceKernel(host, host.process(handles: 16))
    let slot = driver.slot(host.node(1))
    let entered = DispatchSemaphore(value: 0)
    let unplugged = DispatchSemaphore(value: 0)
    host.board.duringFirmware = {
      entered.signal()
      // The hot-unplug cannot commit while firmware runs for the device.
      XCTAssertEqual(unplugged.wait(timeout: .now() + 0.2), .timedOut)
    }
    let unplug = Running<Bool> {
      entered.wait()
      let done = host.plug([function(2, group: 8)], reason: .surprise)
      unplugged.signal()
      return done
    }
    XCTAssertEqual(driver.firmwareCall(slot, 1, [], outputs: 0).result.status, 0)
    XCTAssertEqual(unplug.result(), true)
    host.board.duringFirmware = nil
    XCTAssertEqual(driver.firmwareCall(slot, 1, [], outputs: 0).result.status, status(70))
    XCTAssertEqual(host.board.firmwareRequests.count, 1)
  }

  private static func nanoseconds() -> UInt64 {
    var ts = timespec()
    clock_gettime(CLOCK_MONOTONIC, &ts)
    return UInt64(ts.tv_sec) &* 1_000_000_000 &+ UInt64(ts.tv_nsec)
  }

  /// Nanoseconds for one two-word firmware call while `population` other
  /// devices are assigned: the fastest of equal batches.
  private func measure(population: Int) -> Double {
    let host = Host(slots: population + 8, devices: population + 8)
    XCTAssertTrue(
      host.plug((1...population + 1).map { function(UInt16($0), group: UInt64($0)) }))
    var driver = DeviceKernel(host, host.process(handles: population + 16))
    for id in 1...population {
      let node = host.node(UInt16(id))
      host.board.bindFirmware(node, [(1, 1)])
      _ = driver.slot(node)
    }
    let node = host.node(UInt16(population + 1))
    host.board.bindFirmware(node, [(2, 2)])
    let slot = driver.slot(node)
    host.words[0] = 1
    host.words[1] = 2
    let arguments = [slot, 0, Host.userBase, 2, Host.userBase + 256, 2]
    var best = UInt64.max
    for _ in 0..<20 {
      let start = Self.nanoseconds()
      for _ in 0..<1_000 {
        guard driver.call(TarwinCall.deviceSlotFirmwareCall, arguments).status == 0 else {
          XCTFail("the firmware call failed")
          return .infinity
        }
      }
      best = min(best, Self.nanoseconds() - start)
      host.board.note { $0.firmwareRequests.removeAll(keepingCapacity: true) }
    }
    return Double(best) / 1_000
  }

  func testAFirmwareCallCostsTheSameHoweverManyDevicesAreAssigned() {
    _ = measure(population: 16)
    let small = measure(population: 16)
    let large = measure(population: 4_000)
    print("DeviceSlot.firmwareCall: \(small) ns at 16 slots, \(large) ns at 4000")
    XCTAssertLessThan(large, small * 4)
  }
}
