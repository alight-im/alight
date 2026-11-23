import KCore
import XCTest

#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

@testable import TarwinArchHostedMachine

/// Asks the host whether one byte at an address can be read or written,
/// without touching it from this process: the host's own copy routines
/// refuse an address the mapping does not allow.
private struct HostAccessProbe {
  private var ends: [Int32] = [0, 0]
  init?() { guard pipe(&ends) == 0 else { return nil } }
  func close() {
    _ = hostClose(ends[0])
    _ = hostClose(ends[1])
  }
  func readable(_ address: UnsafeRawPointer) -> Bool {
    guard write(ends[1], address, 1) == 1 else { return false }
    var sink: UInt8 = 0
    return read(ends[0], &sink, 1) == 1
  }
  /// Writes the byte already there, so a writable page is left unchanged.
  func writable(_ address: UnsafeRawPointer, holding byte: UInt8) -> Bool {
    var source = byte
    guard write(ends[1], &source, 1) == 1 else { return false }
    if read(ends[0], UnsafeMutableRawPointer(mutating: address), 1) == 1 { return true }
    var sink: UInt8 = 0
    _ = read(ends[0], &sink, 1)
    return false
  }
}

private func hostClose(_ descriptor: Int32) -> Int32 { close(descriptor) }

final class ProtectedMemoryTests: XCTestCase {
  func testProtectedPagesAreReadOnlyExceptThroughTheOpenAlias() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1))
    let memory = try XCTUnwrap(HostedProtectedMemory(machine: machine, pageCount: 3))
    let probe = try XCTUnwrap(HostAccessProbe())
    defer { probe.close() }
    let offset = memory.pageBytes + 24
    XCTAssertTrue(probe.readable(memory.base + offset))
    XCTAssertFalse(probe.writable(memory.base + offset, holding: 0))

    machine.run(cpu: 0) {
      let token = machine.maskInterrupts()
      let alias = memory.openAlias(containing: offset)
      XCTAssertNotNil(alias)
      XCTAssertTrue(machine.protectedAliasOpen)
      if let alias { XCTAssertTrue(probe.writable(UnsafeRawPointer(alias), holding: 0)) }
      XCTAssertTrue(memory.storeWord(0x1122_3344_5566_7788, at: offset))
      // The read-only view is still not writable while the alias is open.
      XCTAssertFalse(probe.writable(memory.base + offset, holding: 0x88))
      XCTAssertTrue(memory.closeAlias())
      XCTAssertFalse(machine.protectedAliasOpen)
      if let alias {
        XCTAssertFalse(probe.readable(UnsafeRawPointer(alias)))
        XCTAssertFalse(probe.writable(UnsafeRawPointer(alias), holding: 0))
      }
      machine.restoreInterrupts(token)
    }
    XCTAssertEqual(memory.loadWord(at: offset), 0x1122_3344_5566_7788)
    XCTAssertEqual(memory.loadWord(at: 0), 0)
    XCTAssertEqual(memory.loadWord(at: 2 * memory.pageBytes), 0)
  }

  func testAliasNeedsMaskedInterruptsAndACPU() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1))
    let memory = try XCTUnwrap(HostedProtectedMemory(machine: machine, pageCount: 1))
    // A thread that executes for no CPU has no alias window.
    let unbound = machine.maskInterrupts()
    XCTAssertNil(memory.openAlias(containing: 0))
    machine.restoreInterrupts(unbound)
    machine.run(cpu: 0) {
      machine.restoreInterrupts(0)
      XCTAssertNil(memory.openAlias(containing: 0))
      XCTAssertFalse(memory.storeWord(1, at: 0))
      XCTAssertFalse(memory.closeAlias())
      let token = machine.maskInterrupts()
      XCTAssertNil(memory.openAlias(containing: -1))
      XCTAssertNil(memory.openAlias(containing: memory.byteCount))
      XCTAssertFalse(machine.protectedAliasOpen)
      machine.restoreInterrupts(token)
    }
    XCTAssertEqual(memory.loadWord(at: 0), 0)
  }

  func testAliasCoversOnePageOfOneMemory() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1))
    let memory = try XCTUnwrap(HostedProtectedMemory(machine: machine, pageCount: 2))
    let other = try XCTUnwrap(HostedProtectedMemory(machine: machine, pageCount: 1))
    let page = memory.pageBytes
    machine.run(cpu: 0) {
      _ = machine.maskInterrupts()
      XCTAssertNotNil(memory.openAlias(containing: 8))
      // One alias per CPU: no second page, no other memory.
      XCTAssertNil(memory.openAlias(containing: page))
      XCTAssertNil(other.openAlias(containing: 0))
      // Only the aliased page, and never across its end.
      XCTAssertFalse(memory.storeWord(7, at: page))
      XCTAssertFalse(memory.storeWord(7, at: page - 4))
      XCTAssertFalse(other.storeWord(7, at: 0))
      XCTAssertFalse(other.closeAlias())
      XCTAssertTrue(memory.storeWord(7, at: page - 8))
      XCTAssertTrue(memory.closeAlias())
      XCTAssertFalse(memory.closeAlias())
      XCTAssertFalse(memory.storeWord(9, at: 8))
      // Closed, the window serves another memory.
      XCTAssertNotNil(other.openAlias(containing: 0))
      XCTAssertTrue(other.storeWord(11, at: 16))
      XCTAssertTrue(other.closeAlias())
      machine.restoreInterrupts(0)
    }
    XCTAssertEqual(memory.loadWord(at: page - 8), 7)
    XCTAssertEqual(memory.loadWord(at: page), 0)
    XCTAssertEqual(memory.loadWord(at: 8), 0)
    XCTAssertEqual(other.loadWord(at: 16), 11)
    XCTAssertEqual(other.loadWord(at: 0), 0)
  }

  func testEachCPUHasItsOwnAlias() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 2))
    let memory = try XCTUnwrap(HostedProtectedMemory(machine: machine, pageCount: 2))
    let page = memory.pageBytes
    let secondOpened = KernelAtomicUInt32(0)
    let firstDone = KernelAtomicUInt32(0)
    let failures = KernelAtomicUInt32(0)
    let thread = try XCTUnwrap(
      machine.start(cpu: 1) {
        _ = machine.maskInterrupts()
        if memory.openAlias(containing: page) == nil { _ = failures.wrappingAddRelease(1) }
        secondOpened.storeRelease(1)
        while firstDone.loadAcquire() == 0 { hostedSpinPause() }
        if !memory.storeWord(2, at: page) { _ = failures.wrappingAddRelease(1) }
        if !memory.closeAlias() { _ = failures.wrappingAddRelease(1) }
        machine.restoreInterrupts(0)
      })
    machine.run(cpu: 0) {
      _ = machine.maskInterrupts()
      while secondOpened.loadAcquire() == 0 { hostedSpinPause() }
      // CPU 1's open alias gives CPU 0 nothing.
      XCTAssertFalse(machine.protectedAliasOpen)
      XCTAssertFalse(memory.storeWord(5, at: page))
      XCTAssertFalse(memory.closeAlias())
      let own = memory.openAlias(containing: 0)
      XCTAssertNotNil(own)
      XCTAssertTrue(memory.storeWord(1, at: 0))
      XCTAssertTrue(memory.closeAlias())
      firstDone.storeRelease(1)
      machine.restoreInterrupts(0)
    }
    thread.join()
    XCTAssertEqual(failures.loadAcquire(), 0)
    XCTAssertEqual(memory.loadWord(at: 0), 1)
    XCTAssertEqual(memory.loadWord(at: page), 2)
  }

  func testACPUGoingOfflineKeepsNoAlias() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1))
    let memory = try XCTUnwrap(HostedProtectedMemory(machine: machine, pageCount: 1))
    let probe = try XCTUnwrap(HostAccessProbe())
    defer { probe.close() }
    var window: UnsafeMutableRawPointer?
    machine.run(cpu: 0) {
      _ = machine.maskInterrupts()
      window = memory.openAlias(containing: 0)
    }
    let alias = try XCTUnwrap(window)
    XCTAssertFalse(probe.writable(UnsafeRawPointer(alias), holding: 0))
    machine.run(cpu: 0) {
      _ = machine.maskInterrupts()
      XCTAssertFalse(machine.protectedAliasOpen)
      XCTAssertNotNil(memory.openAlias(containing: 0))
      XCTAssertTrue(memory.closeAlias())
    }
  }

  /// A write that fails validation between open and close, the way the
  /// gated writer runs it, changes nothing.
  func testGatedWriteSequenceLeavesInterruptsAsFound() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1, lineCount: 1))
    let memory = try XCTUnwrap(HostedProtectedMemory(machine: machine, pageCount: 1))
    let delivered = KernelAtomicUInt32(0)
    machine.setInterruptHandler { interrupt in
      _ = delivered.wrappingAddRelease(1)
      _ = machine.completeLine(0, sequence: interrupt.sequence)
    }
    machine.enableLine(0, target: 0)
    machine.run(cpu: 0) {
      machine.restoreInterrupts(0)
      func gatedWrite(_ value: UInt64, valid: Bool) -> Bool {
        let token = machine.maskInterrupts()
        defer { machine.restoreInterrupts(token) }
        guard memory.openAlias(containing: 0) != nil else { return false }
        // Raised while the alias is open: it must wait for the close.
        machine.raiseLine(0)
        machine.pollInterrupts()
        let wrote = valid && memory.storeWord(value, at: 0)
        XCTAssertEqual(delivered.loadAcquire() % 2, 0, "delivered beside an open alias")
        return memory.closeAlias() && wrote
      }
      XCTAssertFalse(gatedWrite(3, valid: false))
      XCTAssertEqual(delivered.loadAcquire(), 1)
      XCTAssertEqual(memory.loadWord(at: 0), 0)
      _ = delivered.wrappingAddRelease(1)
      XCTAssertTrue(gatedWrite(4, valid: true))
      XCTAssertEqual(delivered.loadAcquire(), 3)
      XCTAssertEqual(memory.loadWord(at: 0), 4)
      XCTAssertFalse(machine.interruptsMasked)
    }
  }
}
