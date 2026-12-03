import DesignWareI2C
import DesignWareI2CSimulation
import I2CBus
import TarwinDeviceKit
import XCTest

/// What the master does when the bus or a device on it goes wrong, and
/// that the next transaction works.
final class FaultTests: XCTestCase {
  private func recovers(_ rig: inout Rig, file: StaticString = #filePath, line: UInt = #line) {
    rig.memory.forgetEvents()
    let answer = try? rig.transfer([2], 3).get()
    XCTAssertEqual(answer?.count, 3, file: file, line: line)
    XCTAssertEqual(
      rig.memory.events, expectedEvents(write: [2], read: answer ?? []), file: file, line: line)
    XCTAssertEqual(rig.model.findings, [], file: file, line: line)
    XCTAssertFalse(rig.model.interruptAsserted, file: file, line: line)
  }

  func testAddressNobodyAnswersIsNotResponding() throws {
    for interruptDriven in [true, false] {
      var rig = try Rig(interruptDriven: interruptDriven)
      let nobody = I2CTarget(address: 0x33, hertz: 400_000)!
      for (write, read) in [([UInt8(1)], 0), ([], 4), ([1], 4), ([UInt8](repeating: 1, count: 300), 300)] {
        XCTAssertEqual(
          rig.master.transfer(to: nobody, write: write, readLength: read),
          .failure(.deviceNotResponding))
      }
      XCTAssertEqual(rig.master.counters.addressRefusals, 4)
      XCTAssertEqual(rig.memory.events, [])
      recovers(&rig)
    }
  }

  func testDeviceThatStopsAcknowledgingIsAHardwareError() throws {
    for interruptDriven in [true, false] {
      var rig = try Rig({ $0.transmitDepth = 8 }, interruptDriven: interruptDriven)
      for accepted in [1, 3, 40] {
        rig.memory.refuseWrites(after: accepted)
        rig.memory.forgetEvents()
        let write = [UInt8](repeating: 6, count: 100)
        guard case .failure(.hardware) = rig.transfer(write, 5) else {
          return XCTFail("a refused byte went unnoticed")
        }
        // The device saw what it acknowledged, then the stop, and no read.
        XCTAssertEqual(
          rig.memory.events,
          [.start(reading: false)] + write.prefix(accepted).map { .write($0) } + [.stop])
      }
      XCTAssertEqual(rig.master.counters.dataRefusals, 3)
      rig.memory.refuseWrites(after: nil)
      recovers(&rig)
    }
  }

  func testBusLostToAnotherMasterIsAHardwareError() throws {
    var rig = try Rig()
    rig.model.loseArbitrationOnce()
    guard case .failure(.hardware) = rig.transfer([1, 2, 3], 2) else {
      return XCTFail("losing the bus went unnoticed")
    }
    XCTAssertEqual(rig.master.counters.busLosses, 1)
    recovers(&rig)
  }

  func testHeldClockEndsInATimeoutAndTheBusWorksOnceReleased() throws {
    for interruptDriven in [true, false] {
      var rig = try Rig(interruptDriven: interruptDriven)
      XCTAssertEqual(try rig.transfer([1], 1).get().count, 1)
      rig.model.holdClock(true)
      let before = rig.model.nanoseconds
      XCTAssertEqual(rig.transfer([1, 2], 2), .failure(.deviceNotResponding))
      // Bounded: well under a second of bus time for a four-byte transaction.
      XCTAssertLessThan(rig.model.nanoseconds - before, 1_000_000_000)
      XCTAssertEqual(rig.master.counters.timeouts, 1)
      // Still held: the next one fails too, and no faster than the bus allows.
      XCTAssertEqual(rig.transfer([1, 2], 2), .failure(.deviceNotResponding))
      rig.model.holdClock(false)
      recovers(&rig)
    }
  }

  func testClockHeldInTheMiddleOfATransactionIsATimeout() throws {
    var rig = try Rig({ $0.transmitDepth = 4 })
    // The device takes the first bytes; then the clock stops.
    final class Staller: SimulatedI2CTarget, @unchecked Sendable {
      var model: SimulatedDesignWareI2C?
      var seen = 0
      var stops = 0
      func start(reading: Bool) -> Bool { true }
      func write(_ byte: UInt8) -> Bool {
        seen += 1
        return true
      }
      func read() -> UInt8 { 0 }
      func stop() { stops += 1 }
    }
    let staller = Staller()
    rig.model.attach(staller, address: 0x40, hertz: 400_000)
    let target = I2CTarget(address: 0x40, hertz: 400_000)!
    XCTAssertEqual(try rig.master.transfer(to: target, write: [1, 2], readLength: 0).get(), [])
    // A waiter that stops the clock once the transaction is under way.
    final class Stopper: DesignWareI2CWaiter, @unchecked Sendable {
      let inner: Clock
      let staller: Staller
      init(_ inner: Clock, _ staller: Staller) {
        self.inner = inner
        self.staller = staller
      }
      private var stopped = false
      private func look() {
        guard !stopped, staller.seen >= 10 else { return }
        stopped = true
        inner.model.holdClock(true)
      }
      func awaitInterrupt(microseconds: UInt32) -> Bool {
        look()
        return inner.awaitInterrupt(microseconds: microseconds)
      }
      func interruptHandled() { inner.interruptHandled() }
      func pause(microseconds: UInt32) {
        look()
        inner.pause(microseconds: microseconds)
      }
      func nanoseconds() -> UInt64 { inner.nanoseconds() }
    }
    var master = try DesignWareI2CMaster(
      backend: rig.model, waiter: Stopper(rig.clock, staller),
      configuration: DesignWareI2CConfiguration(
        timing: DesignWareI2CTiming(inputClockHertz: 100_000_000), interruptDriven: true))
    XCTAssertEqual(
      master.transfer(to: target, write: [UInt8](repeating: 3, count: 200), readLength: 4),
      .failure(.deviceNotResponding))
    XCTAssertLessThan(staller.seen, 202)
    rig.model.holdClock(false)
    let stops = staller.stops
    XCTAssertEqual(try master.transfer(to: target, write: [1], readLength: 2).get().count, 2)
    XCTAssertEqual(staller.stops, stops + 2)
    XCTAssertEqual(rig.model.findings, [])
  }

  func testHeldDataLineIsClockedFreeWhereTheControllerCan() throws {
    var rig = try Rig({ $0.busClear = true })
    XCTAssertTrue(rig.master.recoversBus)
    rig.model.holdData(freedAfter: 6)
    XCTAssertEqual(rig.transfer([1], 2), .failure(.deviceNotResponding))
    XCTAssertEqual(rig.master.counters.busRecoveries, 1)
    recovers(&rig)

    // A line that never lets go: every transaction fails, in bounded time.
    rig.model.holdData(freedAfter: nil)
    for _ in 0..<3 {
      let before = rig.model.nanoseconds
      XCTAssertEqual(rig.transfer([1], 2), .failure(.deviceNotResponding))
      XCTAssertLessThan(rig.model.nanoseconds - before, 1_000_000_000)
    }
    rig.model.releaseData()
    recovers(&rig)
  }

  func testHeldDataLineIsATimeoutWhereTheControllerCannotClear() throws {
    var rig = try Rig()
    XCTAssertFalse(rig.master.recoversBus)
    rig.model.holdData(freedAfter: nil)
    XCTAssertEqual(rig.transfer([1], 2), .failure(.deviceNotResponding))
    XCTAssertEqual(rig.memory.events, [])
    rig.model.releaseData()
    recovers(&rig)
  }

  func testTransactionTheControllerCutShortIsNotTakenForWhole() throws {
    // A controller that ends the transaction when it runs out of commands,
    // and a driver too late to keep it fed.
    var rig = try Rig(
      {
        $0.holdsOnEmpty = false
        $0.transmitDepth = 2
      }, interruptDriven: false)
    rig.clock.lateness = 400
    guard case .failure(.hardware) = rig.transfer([UInt8](repeating: 4, count: 64), 0) else {
      return XCTFail("a transaction cut in two was reported whole")
    }
    rig.clock.lateness = 1
    rig.memory.forgetEvents()
    XCTAssertEqual(try rig.transfer([2], 0).get(), [])
    XCTAssertEqual(rig.memory.events, expectedEvents(write: [2], read: []))
  }

  func testControllerThatIsGoneReportsRemoval() throws {
    var rig = try Rig()
    rig.model.remove()
    XCTAssertEqual(rig.transfer([1], 2), .failure(.deviceRemoved))
    guard case .failure(.deviceRemoved) = rig.master.quiesce() else {
      return XCTFail("a controller that is gone was quiesced")
    }
  }

  func testFaultsAtRandomNeverLeaveTheBusUnusable() throws {
    var random = Lehmer(state: 0xfeed_beef)
    for round in 0..<6 {
      var rig = try Rig(
        {
          $0.transmitDepth = [4, 16, 64][round % 3]
          $0.receiveDepth = [8, 4, 32][round % 3]
          $0.busClear = round % 2 == 0
        }, interruptDriven: round % 2 == 1)
      for _ in 0..<60 {
        let fault = Int.random(in: 0..<6, using: &random)
        switch fault {
        case 0: rig.memory.setAbsent(true)
        case 1: rig.memory.refuseWrites(after: Int.random(in: 0..<20, using: &random))
        case 2: rig.model.loseArbitrationOnce()
        case 3: rig.model.holdClock(true)
        case 4: rig.model.holdData(freedAfter: Int.random(in: 1..<9, using: &random))
        default: break
        }
        let write = (0..<Int.random(in: 1...50, using: &random)).map { UInt8($0) }
        let result = rig.transfer(write, Int.random(in: 0...50, using: &random))
        switch (fault, result) {
        case (5, .success): break
        case (5, .failure(let error)): XCTFail("a clean transaction failed: \(error)")
        case (1, .success): break  // The device took every byte there was.
        case (_, .success): XCTFail("fault \(fault) went unnoticed")
        case (0, .failure(let error)), (3, .failure(let error)), (4, .failure(let error)):
          XCTAssertEqual(error, .deviceNotResponding)
        case (_, .failure(let error)):
          guard case .hardware = error else {
            XCTFail("fault \(fault) reported as \(error)")
            continue
          }
        }
        rig.memory.setAbsent(false)
        rig.memory.refuseWrites(after: nil)
        rig.model.holdClock(false)
        rig.model.releaseData()
        recovers(&rig)
      }
      XCTAssertEqual(rig.clock.handled, rig.clock.deliveries)
    }
  }
}
