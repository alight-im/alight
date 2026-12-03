import Foundation
import TarwinABI
import TarwinDevice
import TarwinDeviceKernel
import TarwinObject
import TarwinSyscall
import XCTest

private func status(_ code: UInt32) -> UInt64 { syscallStatus(code, 5) }

private let deviceRead: UInt64 = 1
private let deviceWrite: UInt64 = 2

/// Tarwin §19.4 rule 2 on a machine whose memory manager may wait before a
/// page is pinned: the pages are pinned ahead of the call's locks, the
/// mapping uses that pin, and a call that maps nothing keeps none.
final class DmaPrepareTests: XCTestCase {
  private func host(mappings: Int = 8, buffers: Int = 16, iommu: Bool = false) -> Host {
    let host = Host(slots: 4, mappings: mappings, buffers: buffers)
    if iommu {
      let unit = BoardIommu(groups: 4) { _ in }
      unit.requesters = [7: [0x108], 8: [0x110]]
      host.board.iommu = unit
    }
    host.board.preparesPins = true
    XCTAssertTrue(host.plug([function(1, group: 7), function(2, group: 8)]))
    return host
  }

  private func mapsThroughThePinMadeAheadOfTheLocks(iommu: Bool) {
    let host = host(iommu: iommu)
    var driver = DeviceKernel(host, host.process(handles: 32))
    let domain = driver.domain(of: driver.slot(host.node(1)))
    let header = host.memory(bytes: 16 * 4096)
    let memory = driver.install(header, rights: TarwinRights.read | TarwinRights.write)

    let made = driver.map(domain, memory, offset: 4096, bytes: 2 * 4096)
    XCTAssertEqual(made.status, 0)
    XCTAssertEqual(host.board.preparedPins, 1)
    // Under the locks the machine was asked nothing about the Memory.
    XCTAssertEqual(host.board.lockedMemoryQuestions, 0)
    // Exactly the span asked for is pinned, once.
    XCTAssertEqual(host.board.pins.count, 1)
    XCTAssertEqual(host.board.pins.values.first?.memory, header.pointee.koid)
    XCTAssertEqual(host.board.pins.values.first?.offset, 4096)
    XCTAssertEqual(host.board.pins.values.first?.bytes, 2 * 4096)
    if let unit = host.board.iommu {
      XCTAssertEqual(
        unit.reach(0x108, made.second + 4096), Board.frame(memory: header.pointee.koid, page: 2))
    } else {
      XCTAssertTrue(host.board.reaches(group: 7, made.second + 2 * 4096 - 1))
    }
    // The buffer's end gives the pin back like any other.
    driver.close(made.first)
    host.settleAll()
    XCTAssertTrue(host.board.pins.isEmpty)
    XCTAssertEqual(host.board.lockedMemoryQuestions, 0)
  }

  func testTheMappingUsesThePinMadeAheadOfTheLocks() {
    mapsThroughThePinMadeAheadOfTheLocks(iommu: false)
  }

  func testATranslationUnitMapsThePinMadeAheadOfTheLocks() {
    mapsThroughThePinMadeAheadOfTheLocks(iommu: true)
  }

  func testACallThatMapsNothingKeepsNoPin() {
    let host = host(mappings: 2, buffers: 3)
    var driver = DeviceKernel(host, host.process(handles: 32))
    let slot = driver.slot(host.node(1))
    let domain = driver.domain(of: slot)
    let other = driver.domain(of: driver.slot(host.node(2)))
    let memory = driver.memory(bytes: 4 * 4096)
    let readOnly = driver.install(host.memory(bytes: 4096), rights: TarwinRights.read)

    // What the call names wrongly is answered as on any machine, whatever
    // was pinned for it meanwhile.
    XCTAssertEqual(driver.map(domain, memory, offset: 12, bytes: 4096).status, status(1))
    XCTAssertEqual(driver.map(domain, memory, bytes: 4096, access: 9).status, status(1))
    XCTAssertEqual(driver.map(0x7777, memory, bytes: 4096).status, status(2))
    XCTAssertEqual(driver.map(slot, memory, bytes: 4096).status, status(3))
    XCTAssertEqual(driver.map(domain, domain, bytes: 4096).status, status(3))
    XCTAssertEqual(driver.map(domain, 0x7777, bytes: 4096).status, status(2))
    XCTAssertEqual(
      driver.map(domain, readOnly, bytes: 4096, access: deviceWrite).status, status(4))
    XCTAssertTrue(host.board.pins.isEmpty)

    // A span outside the Memory, and Memory that cannot be pinned now: the
    // memory manager's own answer reaches the caller.
    XCTAssertEqual(driver.map(domain, memory, offset: 4 * 4096, bytes: 4096).status, status(6))
    XCTAssertEqual(driver.map(domain, memory, offset: 4096, bytes: 4 * 4096).status, status(6))
    host.board.refusePin = true
    XCTAssertEqual(driver.map(domain, memory, bytes: 4096).status, status(30))
    host.board.refusePin = false
    XCTAssertTrue(host.board.pins.isEmpty)
    XCTAssertTrue(host.board.translations.isEmpty)

    // A full domain and an empty buffer pool refuse after the pages were
    // pinned: the pin is given back.
    XCTAssertEqual(driver.map(domain, memory, bytes: 4096).status, 0)
    XCTAssertEqual(driver.map(domain, memory, bytes: 4096).status, 0)
    XCTAssertEqual(driver.map(domain, memory, bytes: 4096).status, status(31))
    XCTAssertEqual(driver.map(other, memory, bytes: 4096).status, 0)
    XCTAssertEqual(driver.map(other, memory, bytes: 4096).status, status(30))
    host.settleAll()
    XCTAssertEqual(host.board.pins.count, 3)
    XCTAssertEqual(host.board.translations.count, 3)
    XCTAssertEqual(host.board.lockedMemoryQuestions, 0)
  }

  func testAHandleReplacedWhileItsPagesWerePinnedNeverMapsTheWrongMemory() {
    let host = Host(slots: 4, threads: 8, mappings: 8, buffers: 16)
    host.board.preparesPins = true
    XCTAssertTrue(host.plug([function(1, group: 7)]))
    let process = host.process(handles: 32)
    var driver = DeviceKernel(host, process, thread: 0)
    let domain = driver.domain(of: driver.slot(host.node(1)))
    let first = driver.memory(bytes: 4096)
    // One thread maps the name while another closes it and gives the name
    // to other Memory. Each call maps the Memory it pinned or nothing.
    let rounds = 2000
    let lock = NSLock()
    nonisolated(unsafe) var current = first
    let replacing = Running { () -> Int in
      var other = DeviceKernel(host, process, thread: 1)
      var name = first
      for _ in 0..<rounds {
        let next = other.memory(bytes: 4096)
        lock.withLock { current = next }
        _ = other.call(TarwinCall.handleClose, [name])
        name = next
      }
      return 0
    }
    var wrong = 0
    var mapped = 0
    for _ in 0..<rounds {
      let made = driver.map(domain, lock.withLock { current }, bytes: 4096)
      guard made.status == 0 else { continue }
      mapped += 1
      // The translation the device has is of a pin still held.
      let held = host.board.note { board in
        (board.tables[7] ?? []).contains { $0.address == made.second && board.pins[$0.pin] != nil }
      }
      if !held { wrong += 1 }
      _ = driver.call(TarwinCall.handleClose, [made.first])
    }
    XCTAssertEqual(replacing.result(), 0)
    XCTAssertEqual(wrong, 0)
    print("mapped \(mapped) of \(rounds) while the name was replaced")
    waitUntil {
      host.settleAll()
      host.devices.pointee.reclaim()
      return host.devices.pointee.pendingCount == 0
    }
    XCTAssertTrue(host.board.translations.isEmpty)
    // Every pin made ahead of the locks was mapped and released with its
    // buffer, or released by the call that could not use it.
    XCTAssertTrue(host.board.pins.isEmpty)
    XCTAssertGreaterThanOrEqual(host.board.preparedPins, mapped)
    XCTAssertEqual(host.board.lockedMemoryQuestions, 0)
  }
}
