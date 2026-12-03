import Foundation
import KCore
import XCTest

@testable import TarwinArchHostedMachine

/// The members of `ProtectionKeyHardware` (and of the `ProtectedPortProcessor`
/// it refines) in tarwin-security, restated so the port proves the shape
/// without importing it.
protocol ProtectionKeyHardwareShape {
  associatedtype InterruptState
  var cpuCount: Int { get }
  func currentCPU() -> Int?
  func maskInterrupts() -> InterruptState
  func restoreInterrupts(_ state: InterruptState)
  func spinPause()
  func openWrites() -> Bool
  func closeWrites() -> Bool
}

extension HostedProtectionKey: ProtectionKeyHardwareShape {}

/// The gated write of section 25.2.1 over a key, as
/// `KeyedProtectedMemoryPort` and `GatedWriter.write` do it together.
private func gatedStore<Key: ProtectionKeyHardwareShape>(
  _ key: Key, _ memory: HostedKeyedMemory, _ value: UInt64, at offset: Int
) -> Bool {
  let state = key.maskInterrupts()
  defer { key.restoreInterrupts(state) }
  guard key.openWrites() else {
    _ = key.closeWrites()
    return false
  }
  let stored = memory.storeWord(value, at: offset)
  return key.closeWrites() && stored
}

final class ProtectionKeyTests: XCTestCase {
  private func keyed(cpus: Int = 1, pages: Int = 2, key: Int = 3) throws
    -> (HostedMachine, HostedKeyedMemory, HostedProtectionKey)
  {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: cpus, counter: .manual(start: 1_000)))
    XCTAssertTrue(machine.installProtectionKeys(count: 8))
    let memory = try XCTUnwrap(HostedKeyedMemory(machine: machine, pageCount: pages, key: key))
    return (machine, memory, try XCTUnwrap(HostedProtectionKey(machine: machine, key: key)))
  }

  func testAMachineWithoutKeysHasNoRegisterAndNoKeyedMemory() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1))
    XCTAssertEqual(machine.protectionKeyCount, 0)
    XCTAssertNil(HostedKeyedMemory(machine: machine, pageCount: 1, key: 1))
    XCTAssertNil(HostedProtectionKey(machine: machine, key: 1))
    machine.run(cpu: 0) {
      XCTAssertNil(machine.protectionKeyRegister)
      XCTAssertFalse(machine.loadProtectionKeyRegister(.open))
    }
    XCTAssertFalse(machine.installProtectionKeys(count: 1), "key zero alone guards nothing")
    XCTAssertFalse(machine.installProtectionKeys(count: HostedKeyRegister.maximumKeyCount + 1))
    XCTAssertTrue(machine.installProtectionKeys(count: 4))
    XCTAssertFalse(machine.installProtectionKeys(count: 8), "the hardware does not change")
    XCTAssertEqual(machine.protectionKeyCount, 4)
    XCTAssertNil(HostedKeyedMemory(machine: machine, pageCount: 1, key: 0), "key zero is never closed")
    XCTAssertNil(HostedKeyedMemory(machine: machine, pageCount: 1, key: 4))
    XCTAssertNil(HostedProtectionKey(machine: machine, key: 0))
    XCTAssertNil(HostedProtectionKey(machine: machine, key: 4))
    XCTAssertNotNil(HostedKeyedMemory(machine: machine, pageCount: 1, key: 3))
  }

  func testAStoreGoesThroughOnlyWhileTheCPUHasTheKeyOpen() throws {
    let (machine, memory, key) = try keyed()
    let offset = memory.pageBytes + 40
    machine.run(cpu: 0) {
      // What bring-up does before protected data is first read.
      XCTAssertTrue(key.closeWrites())
      XCTAssertFalse(key.writesOpen)
      XCTAssertFalse(memory.storeWord(1, at: offset))
      XCTAssertEqual(machine.takeProtectionKeyFault(), HostedKeyFault(key: 3, offset: offset, write: true))
      XCTAssertNil(machine.takeProtectionKeyFault(), "taken once")
      XCTAssertEqual(memory.loadWord(at: offset), 0, "closed for writes, it still reads")

      XCTAssertTrue(gatedStore(key, memory, 0xA1B2_C3D4, at: offset))
      XCTAssertFalse(key.writesOpen)
      XCTAssertEqual(memory.loadWord(at: offset), 0xA1B2_C3D4)
      // An open key opens every page under it, not one.
      let state = key.maskInterrupts()
      XCTAssertTrue(key.openWrites())
      XCTAssertTrue(memory.storeWord(5, at: 0))
      XCTAssertTrue(memory.storeWord(6, at: memory.byteCount - 8))
      XCTAssertFalse(memory.storeWord(7, at: memory.byteCount - 4), "past the end")
      XCTAssertFalse(memory.storeWord(7, at: -8))
      XCTAssertTrue(key.closeWrites())
      key.restoreInterrupts(state)
      XCTAssertFalse(memory.storeWord(9, at: 0))
    }
    XCTAssertEqual(machine.protectionKeyFaultCount, 2, "out-of-range stores are not key faults")
    // The view is the same memory, for a reader on no CPU as well.
    XCTAssertEqual(memory.base.load(fromByteOffset: 0, as: UInt64.self), 5)
    XCTAssertEqual(memory.loadWord(at: memory.byteCount - 8), 6)
    XCTAssertFalse(memory.storeWord(1, at: 0), "no CPU, no register to open")
  }

  func testOneCPUOpeningTheKeyOpensItForNoOther() throws {
    let (machine, memory, key) = try keyed(cpus: 2)
    let opened = DispatchSemaphore(value: 0)
    let tried = DispatchSemaphore(value: 0)
    let other = Recorder<Bool>()
    let writer = try XCTUnwrap(machine.start(cpu: 0) {
      _ = key.closeWrites()
      let state = key.maskInterrupts()
      other.append(key.openWrites())
      opened.signal()
      tried.wait()
      other.append(memory.storeWord(11, at: 0))
      other.append(key.closeWrites())
      key.restoreInterrupts(state)
    })
    let stray = try XCTUnwrap(machine.start(cpu: 1) {
      other.append(key.closeWrites())
      opened.wait()
      // CPU 0 has the key open right now; this CPU's register does not.
      other.append(!memory.storeWord(99, at: 8))
      other.append(machine.takeProtectionKeyFault() == HostedKeyFault(key: 3, offset: 8, write: true))
      tried.signal()
    })
    writer.join()
    stray.join()
    XCTAssertEqual(other.values.count, 6)
    XCTAssertFalse(other.values.contains(false))
    XCTAssertEqual(memory.loadWord(at: 0), 11)
    XCTAssertEqual(memory.loadWord(at: 8), 0)
    XCTAssertEqual(machine.protectionKeyFaultCount, 1)
  }

  func testACPUComesOnlineWithEveryKeyOpenUntilTheKernelLoadsTheRegister() throws {
    let (machine, memory, key) = try keyed()
    machine.run(cpu: 0) {
      XCTAssertEqual(machine.protectionKeyRegister, .open)
      XCTAssertTrue(key.writesOpen)
      XCTAssertTrue(memory.storeWord(1, at: 0), "nothing guards the pages before bring-up closes the key")
      XCTAssertTrue(machine.loadProtectionKeyRegister(key.closedKeys(.open)))
      XCTAssertFalse(memory.storeWord(2, at: 0))
    }
    // Offline and online again is a new register.
    machine.run(cpu: 0) {
      XCTAssertTrue(key.writesOpen)
      XCTAssertNil(machine.takeProtectionKeyFault())
    }
    XCTAssertEqual(memory.loadWord(at: 0), 1)
  }

  func testTheRegisterHoldsEachKeysRightsSeparately() throws {
    let (machine, memory, key) = try keyed(key: 3)
    let neighbour = try XCTUnwrap(HostedKeyedMemory(machine: machine, pageCount: 1, key: 5))
    machine.run(cpu: 0) {
      var register = HostedKeyRegister.open
      XCTAssertTrue(register.set(.readOnly, of: 3))
      XCTAssertTrue(register.set(.none, of: 5))
      XCTAssertFalse(register.set(.none, of: HostedKeyRegister.maximumKeyCount))
      XCTAssertTrue(machine.loadProtectionKeyRegister(register))
      XCTAssertEqual(machine.protectionKeyRegister?.rights(of: 3), .readOnly)
      XCTAssertEqual(machine.protectionKeyRegister?.rights(of: 5), HostedKeyRights.none)
      XCTAssertEqual(machine.protectionKeyRegister?.rights(of: 4), .readWrite)

      XCTAssertEqual(memory.loadWord(at: 0), 0)
      XCTAssertNil(neighbour.loadWord(at: 16), "loads are refused too")
      XCTAssertEqual(machine.takeProtectionKeyFault(), HostedKeyFault(key: 5, offset: 16, write: false))
      XCTAssertFalse(neighbour.storeWord(1, at: 16))

      // Opening one key leaves the other as it was.
      XCTAssertTrue(key.openWrites())
      XCTAssertTrue(memory.storeWord(4, at: 0))
      XCTAssertFalse(neighbour.storeWord(1, at: 16))
      XCTAssertTrue(key.closeWrites())
      XCTAssertEqual(machine.protectionKeyRegister, register)

      // Key zero guards the kernel's own memory, and the machine has
      // eight keys: neither load is one the kernel survives or can make.
      XCTAssertFalse(machine.loadProtectionKeyRegister(register.setting(.readOnly, of: 0)))
      XCTAssertFalse(machine.loadProtectionKeyRegister(register.setting(.readOnly, of: 8)))
      XCTAssertEqual(machine.protectionKeyRegister, register, "a refused load changes nothing")
    }
    XCTAssertEqual(neighbour.loadWord(at: 16), 0)
  }

  func testAnIdleStateThatLosesContextLosesTheRegister() throws {
    let (machine, memory, key) = try keyed()
    let states = [
      HostedIdleState.architectural,
      try XCTUnwrap(HostedIdleState(
        entryLatency: 100, wakeLatency: 300, minResidency: 1_000, localTimerStops: true,
        losesContext: false)),
      try XCTUnwrap(HostedIdleState(
        entryLatency: 1_000, wakeLatency: 5_000, minResidency: 50_000, localTimerStops: true,
        losesContext: true)),
    ]
    XCTAssertTrue(machine.installIdleStates(states, cpus: 0..<1))
    let checks = Recorder<Bool>()
    let result = Recorder<HostedIdleResult>()
    machine.setInterruptHandler { _ in }
    let thread = try XCTUnwrap(machine.start(cpu: 0) {
      checks.append(key.closeWrites())
      // A state that keeps context keeps the register.
      machine.sendReschedule(to: 0)
      _ = machine.enterIdleState(1)
      checks.append(!key.writesOpen)
      machine.restoreInterrupts(0)
      _ = machine.maskInterrupts()
      result.append(machine.enterIdleState(2))
      // Back from power-down the register is the reset one: the pages are
      // writable until the kernel reloads it, as its resume path must.
      checks.append(key.writesOpen)
      checks.append(memory.storeWord(3, at: 0))
      checks.append(key.closeWrites())
      checks.append(!memory.storeWord(4, at: 0))
      machine.restoreInterrupts(0)
    })
    while machine.currentIdleState(cpu: 0) != 2, result.count == 0 { usleep(100) }
    machine.advanceCounter(by: 20_000)
    machine.sendReschedule(to: 0)
    machine.advanceCounter(by: 10_000)
    thread.join()
    guard case .stayed(let stay)? = result.values.first else {
      return XCTFail("refused: \(result.values)")
    }
    XCTAssertTrue(stay.contextLost)
    XCTAssertEqual(checks.values, [Bool](repeating: true, count: 6))
    XCTAssertEqual(machine.idleContextLossCount(cpu: 0), 1)
    XCTAssertEqual(memory.loadWord(at: 0), 3)
  }

  func testAHandlerSeesTheKeyClosedWhenTheWriterMasksAroundIt() throws {
    let (machine, memory, key) = try keyed()
    let seenOpen = Recorder<Bool>()
    machine.setInterruptHandler { _ in seenOpen.append(key.writesOpen) }
    machine.run(cpu: 0) {
      XCTAssertTrue(key.closeWrites())
      machine.restoreInterrupts(0)
      let state = key.maskInterrupts()
      XCTAssertTrue(key.openWrites())
      // Arrives while the key is open; held until the mask is restored.
      machine.sendReschedule(to: 0)
      machine.pollInterrupts()
      XCTAssertTrue(memory.storeWord(8, at: 0))
      XCTAssertTrue(key.closeWrites())
      key.restoreInterrupts(state)
    }
    XCTAssertEqual(seenOpen.values, [false])
  }

  /// A gated store costs the same whatever the size of the memory under
  /// the key and of the machine: loading the register changes no mapping.
  func testGatedKeyWriteDoesNotGrowWithKeyedMemoryOrMachineSize() throws {
    func measure(cpus: Int, pages: Int) throws -> Double {
      let (machine, memory, key) = try keyed(cpus: cpus, pages: pages)
      let offset = (pages - 1) * memory.pageBytes + 64
      return machine.run(cpu: cpus - 1) {
        _ = key.closeWrites()
        machine.restoreInterrupts(0)
        var value: UInt64 = 0
        var best = Double.infinity
        for _ in 0..<5 {
          let start = hostMonotonicNanos()
          for _ in 0..<200_000 {
            value &+= 1
            _ = gatedStore(key, memory, value, at: offset)
          }
          best = min(best, Double(hostMonotonicNanos() - start) / 200_000)
        }
        XCTAssertEqual(memory.loadWord(at: offset), value)
        return best
      }!
    }
    let small = try measure(cpus: 1, pages: 1)
    let large = try measure(cpus: HostedMachine.maximumCPUCount, pages: 16_384)
    print("benchmark mask+open key+store+close+restore: small \(Int(small)) ns/op, large \(Int(large)) ns/op")
    XCTAssertLessThan(large, small * 8 + 2_000, "a gated key write grows with size")
  }
}
