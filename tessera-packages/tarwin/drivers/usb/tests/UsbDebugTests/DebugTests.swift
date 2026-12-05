import UsbDebug
import UsbDebugSimulation
import XCTest

/// The polled debug capability engine against the register-level hardware
/// model: cable and enumeration, the byte stream in both directions, ring
/// wrap and the loss the wire itself makes. Every test ends with the
/// model asked what the engine did that the specification does not allow.
final class UsbDebugTests: XCTestCase {
  struct Rig {
    let allocation: UnsafeMutableRawBufferPointer
    let memory: UsbDebugMemory
    let model: SimulatedDebugCapability
    var engine: PolledUsbDebug<SimulatedDebugCapability>

    init?() {
      let allocation = UnsafeMutableRawBufferPointer.allocate(
        byteCount: UsbDebugMemory.requiredBytes, alignment: 64)
      allocation.initializeMemory(as: UInt8.self, repeating: 0)
      guard
        let memory = UsbDebugMemory(
          bytes: allocation,
          deviceBase: UInt64(UInt(bitPattern: allocation.baseAddress)))
      else {
        allocation.deallocate()
        return nil
      }
      self.allocation = allocation
      self.memory = memory
      model = SimulatedDebugCapability(memory: memory)
      guard
        let engine = PolledUsbDebug(
          registers: model, memory: memory,
          vendor: 0x1d6b, product: 0x0010, revision: 0x0010, protocol: 1,
          manufacturer: "Tarwin", productName: "Tarwin Debug", serial: "0001")
      else {
        allocation.deallocate()
        return nil
      }
      self.engine = engine
    }

    func deallocate() {
      allocation.deallocate()
    }

    /// Turns hardware time and the engine over each other until nothing
    /// changes or the bound runs out.
    mutating func settle(turns: Int = 16) {
      for _ in 0..<turns {
        model.step()
        engine.poll()
      }
    }

    mutating func connect() {
      model.connectHost()
      settle()
    }
  }

  func testDiscoveryFindsTheCapabilityAndRequiresIt() {
    guard var rig = Rig() else {
      XCTFail("rig did not build")
      return
    }
    defer { rig.deallocate() }
    XCTAssertEqual(rig.engine.phase, .waitingCable)
    // A register space without the capability in its list yields no
    // engine.
    struct Empty: UsbDebugRegisters {
      func load32(_ offset: Int) -> UInt32 { 0 }
      func store32(_ offset: Int, _ value: UInt32) {}
    }
    XCTAssertNil(UsbDebugCapability.offset(in: Empty()))
  }

  func testEnumerationConfiguresTheDevice() {
    guard var rig = Rig() else {
      XCTFail("rig did not build")
      return
    }
    defer { rig.deallocate() }
    rig.engine.poll()
    XCTAssertEqual(rig.engine.phase, .waitingCable)
    rig.model.connectHost()
    rig.model.step()
    rig.engine.poll()
    XCTAssertEqual(rig.engine.phase, .enumerating)
    rig.settle()
    XCTAssertEqual(rig.engine.phase, .ready)
    XCTAssertTrue(rig.model.violations.isEmpty)
  }

  func testHostBytesArriveInOrder() {
    guard var rig = Rig() else {
      XCTFail("rig did not build")
      return
    }
    defer { rig.deallocate() }
    rig.connect()
    let message = [UInt8]("debug console probe".utf8)
    rig.model.hostWrite(message)
    rig.settle()
    var received: [UInt8] = []
    while let byte = rig.engine.receive() { received.append(byte) }
    XCTAssertEqual(received, message)
    XCTAssertTrue(rig.model.violations.isEmpty)
  }

  func testDeviceBytesReachTheHostInOrder() {
    guard var rig = Rig() else {
      XCTFail("rig did not build")
      return
    }
    defer { rig.deallocate() }
    rig.connect()
    let message = [UInt8]("$OK#9a".utf8)
    for byte in message { XCTAssertTrue(rig.engine.sendNow(byte)) }
    rig.settle()
    XCTAssertEqual(rig.model.hostRead(), message)
    XCTAssertFalse(rig.engine.transmitPending)
    XCTAssertTrue(rig.model.violations.isEmpty)
  }

  func testStreamLargerThanEverySlotKeepsOrder() {
    guard var rig = Rig() else {
      XCTFail("rig did not build")
      return
    }
    defer { rig.deallocate() }
    rig.connect()
    // Three thousand bytes in: past every slot and the ring's first wrap
    // of offers, each byte its position's low byte.
    var expected: [UInt8] = []
    for position in 0..<3000 {
      expected.append(UInt8(truncatingIfNeeded: position))
    }
    // Written in wire-sized chunks so short packets end transfers as a
    // real host's writes do.
    var written = 0
    while written < expected.count {
      let chunk = min(997, expected.count - written)
      rig.model.hostWrite(Array(expected[written..<written + chunk]))
      written += chunk
      rig.settle(turns: 2)
    }
    rig.settle()
    var received: [UInt8] = []
    while let byte = rig.engine.receive() { received.append(byte) }
    XCTAssertEqual(received, expected)

    // Two thousand bytes out: more than one transmit transfer and more
    // than one turn of the ring.
    var outbound: [UInt8] = []
    for position in 0..<2000 {
      outbound.append(UInt8(truncatingIfNeeded: position &* 7))
    }
    for byte in outbound {
      if !rig.engine.sendNow(byte) {
        rig.settle(turns: 2)
        XCTAssertTrue(rig.engine.sendNow(byte))
      }
      rig.settle(turns: 1)
    }
    rig.settle()
    XCTAssertEqual(rig.model.hostRead(), outbound)
    XCTAssertTrue(rig.model.violations.isEmpty)
  }

  func testCablePullReturnsToWaitingAndReconnectCarriesBytesAgain() {
    guard var rig = Rig() else {
      XCTFail("rig did not build")
      return
    }
    defer { rig.deallocate() }
    rig.connect()
    rig.model.hostWrite([UInt8]("first".utf8))
    rig.settle()
    rig.model.disconnectHost()
    rig.engine.poll()
    XCTAssertEqual(rig.engine.phase, .waitingCable)
    // The first session's receive bytes are lost with the cable.
    rig.model.connectHost()
    rig.settle()
    XCTAssertEqual(rig.engine.phase, .ready)
    rig.model.hostWrite([UInt8]("second".utf8))
    rig.settle()
    var received: [UInt8] = []
    while let byte = rig.engine.receive() { received.append(byte) }
    XCTAssertEqual(received, [UInt8]("second".utf8))
    XCTAssertTrue(rig.model.violations.isEmpty)
  }

  func testPortResetReenumeratesWithoutLosingTheStream() {
    guard var rig = Rig() else {
      XCTFail("rig did not build")
      return
    }
    defer { rig.deallocate() }
    rig.connect()
    rig.model.resetPort()
    rig.engine.poll()
    XCTAssertEqual(rig.engine.phase, .enumerating)
    rig.settle()
    XCTAssertEqual(rig.engine.phase, .ready)
    rig.model.hostWrite([UInt8]("after reset".utf8))
    rig.settle()
    var received: [UInt8] = []
    while let byte = rig.engine.receive() { received.append(byte) }
    XCTAssertEqual(received, [UInt8]("after reset".utf8))
    XCTAssertTrue(rig.model.violations.isEmpty)
  }

  func testEnableLostUnderneathTheEngineFailsIt() {
    guard var rig = Rig() else {
      XCTFail("rig did not build")
      return
    }
    defer { rig.deallocate() }
    rig.connect()
    // A controller reset clears the enable the engine wrote: the port is
    // dead until a new engine takes it over.
    rig.model.store32(
      SimulatedDebugCapability.capabilityOffset + UsbDebugCapability.control, 0)
    rig.engine.poll()
    XCTAssertEqual(rig.engine.phase, .failed)
    XCTAssertTrue(rig.model.violations.isEmpty)
  }
}
