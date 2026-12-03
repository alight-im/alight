import KCore
import XCTest

@testable import TarwinArchHostedMachine

/// The serial port behind the early console and the debugger line
/// (sections 4, 6 and 28.5).
final class SerialPortTests: XCTestCase {
  /// A polled driver, as an early console is: it waits for the
  /// transmitter before each byte and gives up after `patience` looks.
  private struct PolledDriver {
    let machine: HostedMachine
    let base: UInt64

    func read(_ register: UInt64) -> UInt8 { UInt8(machine.mmioLoad(base + register, width: 1) ?? 0) }
    func write(_ register: UInt64, _ value: UInt8) {
      XCTAssertTrue(machine.mmioStore(UInt64(value), to: base + register, width: 1))
    }

    func configure(divisor: UInt16, fifo: Bool = true, trigger: UInt8 = 0) {
      write(3, 0x80)
      write(0, UInt8(divisor & 0xFF))
      write(1, UInt8(divisor >> 8))
      write(3, 0x03)
      write(2, fifo ? 0x07 | trigger << 6 : 0)
    }

    /// False when the transmitter never took the byte.
    func put(_ byte: UInt8, patience: Int = 1) -> Bool {
      for _ in 0..<patience where read(5) & 0x20 != 0 {
        write(0, byte)
        return true
      }
      return false
    }

    func get() -> UInt8? { read(5) & 0x01 != 0 ? read(0) : nil }
  }

  private func makePort(
    lines: Int = 1, line: Int? = nil, wireCapacity: Int? = nil, logBytes: Int = 1 << 16
  ) throws -> (HostedMachine, HostedSerialPort, PolledDriver) {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1, lineCount: lines))
    let port = try XCTUnwrap(
      HostedSerialPort(
        machine: machine, line: line, wireCapacity: wireCapacity, transmitLogBytes: logBytes))
    let mapping = try XCTUnwrap(
      machine.mapDeviceMemory(port, byteCount: HostedSerialPort.registerBytes))
    return (machine, port, PolledDriver(machine: machine, base: mapping.base))
  }

  func testWhatAPolledConsoleWritesArrivesInOrder() throws {
    let (machine, port, driver) = try makePort()
    machine.run(cpu: 0) {
      driver.configure(divisor: 0x1234)
      for byte in Array("early console\n".utf8) { XCTAssertTrue(driver.put(byte)) }
    }
    XCTAssertEqual(port.takeTransmitted(), Array("early console\n".utf8))
    XCTAssertEqual(port.takeTransmitted(), [], "taken once")
    XCTAssertEqual(port.transmittedCount, 14)
    XCTAssertEqual(port.baudDivisor, 0x1234, "both halves of the latch were written")
    XCTAssertEqual(port.lineControl, 0x03)
    XCTAssertEqual(port.droppedTransmitCount, 0)
  }

  func testTheDivisorLatchHidesTheDataAndInterruptRegisters() throws {
    let (machine, port, driver) = try makePort()
    machine.run(cpu: 0) {
      driver.write(1, 0x05)
      driver.write(3, 0x83)
      driver.write(0, 0x41)
      driver.write(1, 0x00)
      XCTAssertEqual(driver.read(0), 0x41)
      XCTAssertEqual(driver.read(1), 0x00)
      driver.write(3, 0x03)
      XCTAssertEqual(driver.read(1), 0x05, "the interrupt enables were not touched")
      driver.write(7, 0xA5)
      XCTAssertEqual(driver.read(7), 0xA5)
    }
    XCTAssertEqual(port.transmittedCount, 0, "a latch write transmits nothing")
    XCTAssertEqual(port.baudDivisor, 0x41)
  }

  func testAFullTransmitterLosesWhatADriverDoesNotWaitFor() throws {
    let (machine, port, driver) = try makePort(wireCapacity: 2)
    let depth = HostedSerialPort.fifoDepth
    machine.run(cpu: 0) {
      driver.configure(divisor: 1)
      // Two bytes go onto the wire, sixteen fill the transmitter.
      for value in 0..<UInt8(depth + 2) { driver.write(0, value) }
      XCTAssertEqual(driver.read(5) & 0x60, 0, "neither empty nor idle")
      XCTAssertFalse(driver.put(0xEE), "a driver that looks first keeps its byte")
      driver.write(0, 0xFF)
      XCTAssertEqual(port.droppedTransmitCount, 1)

      XCTAssertEqual(port.takeTransmitted(max: 4), [0, 1, 2, 3])
      XCTAssertEqual(driver.read(5) & 0x60, 0)
      XCTAssertEqual(port.takeTransmitted(), (4..<UInt8(depth + 2)).map { $0 })
      XCTAssertEqual(driver.read(5) & 0x60, 0x60, "everything left the port")
      XCTAssertTrue(driver.put(0xEE))
      XCTAssertEqual(driver.read(5) & 0x60, 0x20, "empty, with a byte still on the wire")
    }
    XCTAssertEqual(port.takeTransmitted(), [0xEE])
  }

  func testWithoutFIFOsThePortHoldsOneByteEachWay() throws {
    let (machine, port, driver) = try makePort(wireCapacity: 1)
    machine.run(cpu: 0) {
      driver.configure(divisor: 1, fifo: false)
      XCTAssertEqual(driver.read(2) & 0xC0, 0)
      XCTAssertTrue(driver.put(1))
      XCTAssertTrue(driver.put(2))
      XCTAssertFalse(driver.put(3))
      XCTAssertEqual(port.receive([7, 8, 9]), 1)
      XCTAssertEqual(port.overrunCount, 2)
      XCTAssertEqual(driver.read(5) & 0x03, 0x03, "data and an overrun")
      XCTAssertEqual(driver.read(5) & 0x03, 0x01, "the overrun is reported once")
      XCTAssertEqual(driver.get(), 7)
      XCTAssertNil(driver.get())
    }
    XCTAssertEqual(port.takeTransmitted(max: 1), [1])
    XCTAssertEqual(port.takeTransmitted(), [2], "the second waited in the holding register")
  }

  func testReceivedBytesArePolledInOrderAndOverrunPastTheFIFO() throws {
    let (machine, port, driver) = try makePort()
    machine.run(cpu: 0) {
      driver.configure(divisor: 1)
      XCTAssertEqual(driver.read(2) & 0xC0, 0xC0, "the FIFOs are on")
      XCTAssertNil(driver.get())
      let sent = (0..<UInt8(HostedSerialPort.fifoDepth + 3)).map { $0 }
      XCTAssertEqual(port.receive(sent), HostedSerialPort.fifoDepth)
      var got: [UInt8] = []
      while let byte = driver.get() { got.append(byte) }
      XCTAssertEqual(got, Array(sent.prefix(HostedSerialPort.fifoDepth)))
      XCTAssertEqual(port.overrunCount, 3)
      // Clearing the receiver discards what the driver has not read.
      XCTAssertEqual(port.receive([1, 2]), 2)
      driver.write(2, 0x03)
      XCTAssertNil(driver.get())
    }
  }

  func testTheInterruptLineFollowsReceiveAndTransmitConditions() throws {
    let (machine, port, driver) = try makePort(line: 0, wireCapacity: 1)
    let deliveries = Recorder<HostedInterrupt>()
    machine.setInterruptHandler { deliveries.append($0) }
    machine.run(cpu: 0) {
      XCTAssertTrue(machine.enableLine(0, target: 0, trigger: .level))
      driver.configure(divisor: 1, trigger: 1)  // four bytes
      func take() -> Bool {
        let before = deliveries.count
        machine.restoreInterrupts(0)
        machine.pollInterrupts()
        _ = machine.maskInterrupts()
        return deliveries.count > before
      }
      func complete() {
        XCTAssertTrue(machine.completeLine(0, sequence: deliveries.values.last!.sequence))
      }
      XCTAssertEqual(driver.read(2) & 0x0F, 0x01, "nothing enabled, nothing pending")

      // Receive: the trigger level, then the timeout for a short tail.
      driver.write(1, 0x01)
      XCTAssertEqual(port.receive([1, 2, 3, 4, 5]), 5)
      XCTAssertTrue(take())
      XCTAssertEqual(driver.read(2) & 0x0F, 0x04)
      XCTAssertEqual(driver.get(), 1)
      XCTAssertEqual(driver.get(), 2)
      XCTAssertEqual(driver.read(2) & 0x0F, 0x0C, "below the trigger: the character timeout")
      complete()
      XCTAssertTrue(take(), "a level stays asserted while bytes are unread")
      while driver.get() != nil {}
      XCTAssertEqual(driver.read(2) & 0x0F, 0x01)
      XCTAssertFalse(port.interruptAsserted)
      complete()
      XCTAssertFalse(take())

      // Transmit: enabling it with an empty transmitter reports once.
      driver.write(1, 0x02)
      XCTAssertTrue(take())
      XCTAssertEqual(driver.read(2) & 0x0F, 0x02)
      XCTAssertEqual(driver.read(2) & 0x0F, 0x01, "told once")
      complete()
      XCTAssertFalse(take())
      driver.write(0, 0x10)  // onto the wire: the transmitter is empty again
      XCTAssertTrue(take())
      driver.write(0, 0x11)  // waits for the far end
      XCTAssertFalse(port.interruptAsserted, "storing a byte withdraws it")
      complete()
      XCTAssertFalse(take())
      XCTAssertEqual(port.takeTransmitted(max: 1), [0x10])
      XCTAssertTrue(take(), "the far end made room and the transmitter emptied")
      XCTAssertEqual(driver.read(2) & 0x0F, 0x02)
      complete()

      // Line status outranks the rest.
      driver.write(1, 0x05)
      let sent = [UInt8](repeating: 9, count: HostedSerialPort.fifoDepth + 1)
      XCTAssertEqual(port.receive(sent), HostedSerialPort.fifoDepth)
      XCTAssertEqual(driver.read(2) & 0x0F, 0x06)
      XCTAssertEqual(driver.read(5) & 0x02, 0x02)
      XCTAssertEqual(driver.read(2) & 0x0F, 0x04)
      driver.write(1, 0x00)
      XCTAssertFalse(port.interruptAsserted, "nothing enabled")
    }
  }

  func testLoopbackFeedsTheTransmitterToTheReceiver() throws {
    let (machine, port, driver) = try makePort()
    machine.run(cpu: 0) {
      driver.configure(divisor: 1)
      driver.write(4, 0x10)
      XCTAssertTrue(driver.put(0x5A))
      XCTAssertEqual(driver.get(), 0x5A)
      XCTAssertEqual(port.receive([1]), 0, "the far end is disconnected")
      XCTAssertNil(driver.get())
      driver.write(4, 0x1F)
      XCTAssertEqual(driver.read(6) & 0xF0, 0xF0, "the modem outputs come back")
      driver.write(4, 0x00)
      XCTAssertTrue(driver.put(0x33))
    }
    XCTAssertEqual(port.takeTransmitted(), [0x33], "only what was sent outside loopback")
  }

  func testOnlyByteAccessesReachTheRegisters() throws {
    let (machine, port, driver) = try makePort()
    machine.run(cpu: 0) {
      driver.configure(divisor: 1)
      XCTAssertTrue(machine.mmioStore(0x4142_4344, to: driver.base, width: 4))
      XCTAssertEqual(machine.mmioLoad(driver.base, width: 4), 0xFFFF_FFFF)
      XCTAssertEqual(machine.mmioLoad(driver.base, width: 8), .max)
      XCTAssertNil(machine.mmioLoad(driver.base + HostedSerialPort.registerBytes, width: 1))
    }
    XCTAssertEqual(port.refusedAccessCount, 3)
    XCTAssertEqual(port.transmittedCount, 0)
  }

  func testAnUnpacedPortKeepsItsNewestOutput() throws {
    let (machine, port, driver) = try makePort(logBytes: 4)
    machine.run(cpu: 0) {
      driver.configure(divisor: 1)
      for value in 0..<UInt8(10) { XCTAssertTrue(driver.put(value)) }
      XCTAssertEqual(driver.read(5) & 0x60, 0x60, "the far end takes every byte at once")
    }
    XCTAssertEqual(port.transmittedCount, 10)
    XCTAssertEqual(port.takeTransmitted(), [6, 7, 8, 9])
    XCTAssertNil(HostedSerialPort(machine: machine, line: 1), "no such line")
    XCTAssertNil(HostedSerialPort(machine: machine, wireCapacity: 0))
  }

  func testADebuggerLineCarriesBytesBetweenTwoThreads() throws {
    // The far end is another thread, as a debugger is: it sends a packet
    // and collects the echo while the kernel polls with interrupts masked.
    let (machine, port, driver) = try makePort(wireCapacity: 4)
    let packet = Array("$qSupported#37".utf8)
    // Before the far end speaks: turning the FIFOs on discards what arrived.
    machine.run(cpu: 0) { driver.configure(divisor: 1) }
    let echoed = Recorder<UInt8>()
    let farEnd = try XCTUnwrap(
      HostThreadHandle(stack: nil) {
        var sent = 0
        while echoed.count < packet.count {
          if sent < packet.count { sent += port.receive([packet[sent]]) }
          for byte in port.takeTransmitted() { echoed.append(byte) }
          sched_yield()
        }
      })
    machine.run(cpu: 0) {
      var handled = 0
      while handled < packet.count {
        guard let byte = driver.get() else { continue }
        while !driver.put(byte) {}
        handled += 1
      }
    }
    farEnd.join()
    XCTAssertEqual(echoed.values, packet)
    XCTAssertEqual(port.overrunCount, 0)
    XCTAssertEqual(port.droppedTransmitCount, 0)
  }
}
