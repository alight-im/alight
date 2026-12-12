import Testing

import TarwinDebugImage

/// A word-register serial port model: the PL011's identification words, its
/// flags from the state the test gives the FIFOs, and a log of every write
/// in order so the programming sequence is observable.
private final class PL011Model: DebugSerialWordRegisters {
  var incoming: [UInt8] = []
  var sent: [UInt8] = []
  var transmitFull = false
  var busyReads = 0
  var primeCell = true
  var writes: [(UInt32, UInt32)] = []
  /// What the flags register last reported busy; reads of the flags word
  /// consume this many busy reports before the port settles.
  var control: UInt32 = 0x7fff_ffff

  func load(_ offset: UInt32) -> UInt32 {
    switch offset {
    case 0x00:
      return incoming.isEmpty ? 0 : UInt32(incoming.removeFirst())
    case 0x18:
      var flags: UInt32 = 0
      if incoming.isEmpty { flags |= 1 << 4 }  // receive FIFO empty
      if transmitFull { flags |= 1 << 5 }  // transmit FIFO full
      if busyReads > 0 {
        busyReads -= 1
        flags |= 1 << 3  // busy
      }
      flags |= 1 << 7  // transmit FIFO empty
      return flags
    case 0xfe0: return primeCell ? 0x11 : 0
    case 0xfe4: return primeCell ? 0x10 : 0
    case 0xfe8: return primeCell ? 0x14 : 0
    case 0xfec: return primeCell ? 0x00 : 0
    case 0xff0: return primeCell ? 0x0d : 0
    case 0xff4: return primeCell ? 0xf0 : 0
    case 0xff8: return primeCell ? 0x05 : 0
    case 0xffc: return primeCell ? 0xb1 : 0
    default: return 0
    }
  }

  func store(_ offset: UInt32, _ value: UInt32) {
    writes.append((offset, value))
    switch offset {
    case 0x00:
      sent.append(UInt8(truncatingIfNeeded: value))
    case 0x30:
      control = value
    default:
      break
    }
  }
}

/// A 24 MHz clock at 115,200 baud is 13.0208 in units of 1/64: the divisor
/// is integer 13, fraction 1. The exactness is the hardware contract, not a
/// tunable value.
@Test func pl011TakeoverProgramsThePortInOrderAndComputesTheDivisor() throws {
  let model = PL011Model()
  let line = PolledSerialPL011(registers: model, clockHertz: 24_000_000, bitsPerSecond: 115_200)
  #expect(line != nil)
  // Control off first, then the divisors, the line control that applies
  // them, interrupts masked and cleared, receive status cleared and the
  // port enabled for transmit and receive exactly last.
  #expect(
    model.writes.map { $0.0 } == [
      0x30, 0x24, 0x28, 0x2c, 0x38, 0x44, 0x04, 0x30,
    ])
  let writes = model.writes
  #expect(writes[0].1 == 0)
  #expect(writes[1].1 == 13)
  #expect(writes[2].1 == 1)
  #expect(writes[3].1 == 0x70)
  #expect(writes[4].1 == 0)
  #expect(writes[5].1 == 0x7ff)
  #expect(writes[6].1 == 0)
  #expect(writes[7].1 == 0x301)
}

@Test func pl011TakeoverRefusesRegistersThatAreNotAPrimeCellUART() throws {
  let model = PL011Model()
  model.primeCell = false
  #expect(PolledSerialPL011(registers: model, clockHertz: 24_000_000, bitsPerSecond: 115_200) == nil)
  #expect(model.writes.isEmpty)
}

@Test func pl011TakeoverRefusesARateTheClockCannotDivide() throws {
  let model = PL011Model()
  #expect(PolledSerialPL011(registers: model, clockHertz: 24_000_000, bitsPerSecond: 0) == nil)
  // Faster than the clock's sixteenth is a divisor below one.
  #expect(
    PolledSerialPL011(registers: model, clockHertz: 24_000_000, bitsPerSecond: 24_000_000) == nil)
}

@Test func pl011TakeoverFailsAPortThatNeverSettles() throws {
  let model = PL011Model()
  model.busyReads = .max
  #expect(
    PolledSerialPL011(
      registers: model, clockHertz: 24_000_000, bitsPerSecond: 115_200, settlePolls: 8) == nil)
}

@Test func pl011ReceivesAndTransmitsByItsFlags() throws {
  let model = PL011Model()
  let line = try #require(PolledSerialPL011(registers: model, clockHertz: 24_000_000, bitsPerSecond: 115_200))
  #expect(line.receive() == nil)
  model.incoming = [0x41, 0x42]
  #expect(line.receive() == 0x41)
  #expect(line.receive() == 0x42)
  #expect(line.receive() == nil)
  model.sent = []
  #expect(line.sendNow(0x58))
  model.transmitFull = true
  #expect(!line.sendNow(0x59))
  model.transmitFull = false
  #expect(line.sendNow(0x59))
  #expect(model.sent == [0x58, 0x59])
  // A full transmitter never produces the byte, and the bounded send waits.
  model.transmitFull = true
  var waits = 0
  #expect(!line.send(0x60, wait: { waits += 1; return waits < 3 }))
  #expect(model.sent == [0x58, 0x59])
}

/// The generalized serial composition is the byte pump's own boundary: one
/// PL011 session must carry exactly what the 16550 carries. Feeding the
/// register-file read through the PL011 driver proves the generic line
/// rather than either UART.
@Test func pl011CarriesTheDebuggerBytePump() throws {
  let model = PL011Model()
  let line = try #require(PolledSerialPL011(registers: model, clockHertz: 24_000_000, bitsPerSecond: 115_200))
  var transport = DebugTransport()
  var output = DebugOutputBuffer()
  var scratch = DebugPacketScratch()
  var stops = 0
  var registers: [UInt8] = [0xab, 0xcd]

  func packet(_ text: String) -> [UInt8] {
    var payload: [UInt8] = []
    for byte in Array(text.utf8) {
      if byte == 36 || byte == 35 || byte == 125 || byte == 42 {
        payload.append(125)
        payload.append(byte ^ 0x20)
      } else {
        payload.append(byte)
      }
    }
    var sum: UInt8 = 0
    for byte in payload { sum = sum &+ byte }
    let digits = Array("0123456789abcdef".utf8)
    return [36] + payload + [35, digits[Int(sum >> 4)], digits[Int(sum & 15)]]
  }

  // Line noise before a session is nothing; the packet start connects.
  model.incoming = [0x41, 0x00, 0xff]
  for byte in packet("g") { model.incoming.append(byte) }
  var connected = false
  while !model.incoming.isEmpty {
    _ = pollDebugSerialTransport(
      line: line, transport: &transport, output: &output, scratch: &scratch,
      verifiedDebug: true, exclusiveTransport: true,
      stopAll: { stops += 1; return true },
      resumeAll: {},
      registerBytes: 2,
      getRegisterByte: { UInt64($0) < 2 ? registers[Int($0)] : 0 },
      setRegisterByte: { index, value in
        guard UInt64(index) < 2 else { return false }
        registers[Int(index)] = value
        return true
      },
      readMemory: { _ in nil },
      writeMemory: { _, _ in false },
      continueAll: { true },
      stepAll: { true })
    connected = transport.connected
  }
  // The connect stopped the machine once, the reply is the exact register
  // bytes behind the acknowledgement, and every output byte drained
  // through the PL011's transmit path alone.
  #expect(stops == 1)
  #expect(connected)
  // Read the Boolean evidence out of the noncopyable fixed buffer before the
  // assertion; the testing macro's property-access capture requires a copyable
  // value even though the bit itself is copyable.
  let outputOverflowed = output.overflowed
  #expect(!outputOverflowed)
  // Draining continues after the input runs out.
  var drainTurns = 0
  while output.count != 0, drainTurns < 100 {
    drainTurns += 1
    _ = pollDebugSerialTransport(
      line: line, transport: &transport, output: &output, scratch: &scratch,
      verifiedDebug: true, exclusiveTransport: true,
      stopAll: { stops += 1; return true },
      resumeAll: {},
      registerBytes: 2,
      getRegisterByte: { UInt64($0) < 2 ? registers[Int($0)] : 0 },
      setRegisterByte: { _, _ in false },
      readMemory: { _ in nil },
      writeMemory: { _, _ in false },
      continueAll: { true },
      stepAll: { true })
  }
  // The wire bytes are the acknowledgement and the exact hexadecimal frame
  // of the two registers, in order.
  let text = String(decoding: model.sent, as: UTF8.self)
  #expect(text.hasPrefix("+"))
  #expect(text.contains("$abcd#"))
}
