import TarwinPanicRecovery
import Testing

// Tarwin §30.3: the recovery kernel's end of a serial cable (decision
// PN-056), against models of the two UARTs that behave as the hardware
// does: a receive FIFO that overruns when it is not emptied, a transmit
// FIFO that loses what is written to it while it is full, error bits that
// travel with the byte they belong to.

/// The line between a model UART and the host: what the host has sent and
/// not yet delivered, what the UART has put on the wire.
private final class Line {
  var toDevice: [UInt8] = []
  /// For each byte still to deliver, whether it arrives damaged.
  var damage: [Int: UInt8] = [:]
  var delivered = 0
  var fromDevice: [UInt8] = []
  /// Bytes written to a full transmitter or read from an empty receiver:
  /// a driver that does either has a bug.
  var misuse = 0
}

/// A PL011: 16-byte FIFOs, error bits in bits 8 to 11 of the data register.
private final class ModelPL011: SerialRegisterIO {
  let line: Line
  var receive: [UInt32] = []
  var transmit: [UInt8] = []
  var enabled = false
  var overrun = false
  var integer: UInt32 = 0
  var fraction: UInt32 = 0
  var lineControl: UInt32 = 0
  var interruptMask: UInt32 = 0xffff
  /// Flag reads that still report a character leaving.
  var busyReads = 0

  init(line: Line) { self.line = line }

  /// The wire moves: up to `count` bytes arrive and everything queued leaves.
  func clock(arriving count: Int) {
    for _ in 0..<count where line.delivered < line.toDevice.count {
      let index = line.delivered
      line.delivered += 1
      guard enabled else { continue }
      if receive.count == 16 {
        overrun = true
        continue
      }
      var entry = UInt32(line.toDevice[index]) | (UInt32(line.damage[index] ?? 0) << 8)
      if overrun {
        entry |= 0x800
        overrun = false
      }
      receive.append(entry)
    }
    line.fromDevice += transmit
    transmit = []
  }

  func read(_ offset: UInt32) -> UInt32 {
    switch offset {
    case 0x000:
      guard !receive.isEmpty else {
        line.misuse += 1
        return 0
      }
      return receive.removeFirst()
    case 0x018:
      var flags: UInt32 = 0
      if busyReads > 0 {
        busyReads -= 1
        flags |= 1 << 3
      }
      if !transmit.isEmpty { flags |= 1 << 3 }
      if receive.isEmpty { flags |= 1 << 4 }
      if transmit.count == 16 { flags |= 1 << 5 }
      if transmit.isEmpty { flags |= 1 << 7 }
      return flags
    default: return 0
    }
  }

  func write(_ offset: UInt32, _ value: UInt32) {
    switch offset {
    case 0x000:
      guard enabled, transmit.count < 16 else {
        line.misuse += 1
        return
      }
      transmit.append(UInt8(truncatingIfNeeded: value))
    case 0x024: integer = value
    case 0x028: fraction = value
    case 0x02c:
      lineControl = value
      receive = []
    case 0x030: enabled = value & 0x301 == 0x301
    case 0x038: interruptMask = value
    default: break
    }
  }
}

/// A 16550A, or with `fifo` false an 8250: one holding register each way.
private final class Model16550: SerialRegisterIO {
  let line: Line
  let fifo: Bool
  var receive: [(UInt8, UInt8)] = []
  var transmit: [UInt8] = []
  var overrun = false
  var latch = false
  var divisor: UInt32 = 0
  var interruptEnable: UInt32 = 0xff
  var lineControl: UInt32 = 0
  var modemControl: UInt32 = 0
  var fifoEnabled = false

  init(line: Line, fifo: Bool) {
    self.line = line
    self.fifo = fifo
  }

  var depth: Int { fifo && fifoEnabled ? 16 : 1 }

  func clock(arriving count: Int) {
    for _ in 0..<count where line.delivered < line.toDevice.count {
      let index = line.delivered
      line.delivered += 1
      if receive.count == depth {
        overrun = true
        continue
      }
      receive.append((line.toDevice[index], line.damage[index] ?? 0))
    }
    line.fromDevice += transmit
    transmit = []
  }

  func read(_ offset: UInt32) -> UInt32 {
    switch offset {
    case 0:
      guard !receive.isEmpty else {
        line.misuse += 1
        return 0
      }
      return UInt32(receive.removeFirst().0)
    case 2: return fifo && fifoEnabled ? 0xc1 : 0x01
    case 5:
      var status: UInt32 = 0
      if let first = receive.first { status |= 1 | UInt32(first.1) }
      if overrun {
        status |= 1 << 1
        overrun = false
      }
      if transmit.isEmpty { status |= (1 << 5) | (1 << 6) }
      return status
    default: return 0
    }
  }

  func write(_ offset: UInt32, _ value: UInt32) {
    switch offset {
    case 0:
      if latch {
        divisor = (divisor & 0xff00) | (value & 0xff)
      } else if transmit.count < depth {
        transmit.append(UInt8(truncatingIfNeeded: value))
      } else {
        line.misuse += 1
      }
    case 1:
      if latch { divisor = (divisor & 0xff) | ((value & 0xff) << 8) } else { interruptEnable = value }
    case 2:
      fifoEnabled = value & 1 != 0
      if value & 0x06 != 0 { receive = [] }
    case 3:
      latch = value & 0x80 != 0
      lineControl = value & 0x7f
    case 4: modemControl = value
    default: break
    }
  }
}

/// Each idle poll moves the wire, `burst` bytes at a time; the wait gives
/// up once the line has been still for `patience` polls in a row.
private struct ClockedWait: SerialLinkWait {
  let line: Line
  let clock: (Int) -> Void
  var burst = 5
  var patience = 3
  var still = 0
  var polls = 0

  mutating func idle() -> Bool {
    polls += 1
    let before = (line.delivered, line.fromDevice.count)
    clock(burst)
    if before == (line.delivered, line.fromDevice.count) {
      still += 1
    } else {
      still = 0
    }
    return still < patience
  }
}

private func pattern(_ count: Int) -> [UInt8] {
  (0..<count).map { UInt8(truncatingIfNeeded: $0 &* 37 &+ 11) }
}

private func receive<L: RecoveryLink>(_ link: inout L, _ count: Int) -> [UInt8]? {
  var bytes = [UInt8](repeating: 0, count: count)
  let got = bytes.withUnsafeMutableBytes { link.receive(into: $0) }
  return got ? bytes : nil
}

private func drain<P: SerialPort, W: SerialLinkWait>(_ link: inout SerialRecoveryLink<P, W>) -> Bool {
  link.drain()
}

private let speed = SerialLineSpeed(clockHertz: 24_000_000, bitsPerSecond: 115_200)

@Suite struct SerialLinkTests {
  @Test func aPL011DeliversWhatTheHostSentInOrderAcrossManyFIFOs() throws {
    let line = Line()
    let uart = ModelPL011(line: line)
    let port = try #require(PL011Port(io: uart, speed: speed))
    var link = SerialRecoveryLink(
      port: port, wait: ClockedWait(line: line, clock: { uart.clock(arriving: $0) }))
    line.toDevice = pattern(1000)
    #expect(receive(&link, 600) == Array(pattern(1000)[0..<600]))
    #expect(receive(&link, 400) == Array(pattern(1000)[600...]))
    #expect(line.misuse == 0)
    #expect(link.overruns == 0 && link.damagedBytes == 0)
    // The link polls: it left every interrupt of the UART masked.
    #expect(uart.interruptMask == 0)
  }

  @Test func aPL011SendsEveryByteWithoutWritingToAFullTransmitter() throws {
    let line = Line()
    let uart = ModelPL011(line: line)
    let port = try #require(PL011Port(io: uart, speed: speed))
    var link = SerialRecoveryLink(
      port: port, wait: ClockedWait(line: line, clock: { uart.clock(arriving: $0) }))
    let sent = pattern(500)
    #expect(sent.withUnsafeBytes { link.send($0) })
    // The last bytes are still in the transmitter until the line is drained.
    #expect(line.fromDevice.count < sent.count)
    #expect(drain(&link))
    #expect(line.fromDevice == sent)
    #expect(line.misuse == 0)
  }

  @Test func aSilentHostEndsTheReceiveAndAStuckLineEndsTheSend() throws {
    let line = Line()
    let uart = ModelPL011(line: line)
    let port = try #require(PL011Port(io: uart, speed: speed))
    var link = SerialRecoveryLink(
      port: port, wait: ClockedWait(line: line, clock: { uart.clock(arriving: $0) }))
    line.toDevice = pattern(10)
    #expect(receive(&link, 11) == nil)

    // A line that takes nothing: the transmitter fills and stays full.
    let stuck = Line()
    let stuckUart = ModelPL011(line: stuck)
    let stuckPort = try #require(PL011Port(io: stuckUart, speed: speed))
    var stuckLink = SerialRecoveryLink(
      port: stuckPort, wait: ClockedWait(line: stuck, clock: { _ in }))
    #expect(!pattern(40).withUnsafeBytes { stuckLink.send($0) })
    #expect(!drain(&stuckLink))
    #expect(stuck.misuse == 0)
  }

  @Test func aDamagedByteIsDroppedAndAnOverrunIsCounted() throws {
    let line = Line()
    let uart = ModelPL011(line: line)
    let port = try #require(PL011Port(io: uart, speed: speed))
    var link = SerialRecoveryLink(
      port: port, wait: ClockedWait(line: line, clock: { uart.clock(arriving: $0) }))
    line.toDevice = pattern(8)
    line.damage = [2: 0x1, 5: 0x4]  // a framing error, a break
    #expect(receive(&link, 6) == [0, 1, 3, 4, 6, 7].map { pattern(8)[$0] })
    #expect(link.damagedBytes == 2)

    // Twenty bytes arrive before the link looks: the FIFO holds sixteen,
    // four are lost, and the next byte to arrive says so.
    line.toDevice += pattern(21)
    uart.clock(arriving: 20)
    uart.clock(arriving: 0)
    let kept = try #require(receive(&link, 17))
    #expect(kept == Array(pattern(21)[0..<16]) + [pattern(21)[20]])
    #expect(link.overruns == 1)
    #expect(line.misuse == 0)
  }

  @Test func aPL011TakesTheSpeedAskedOrLeavesFirmwaresAndRefusesOneItCannotMake() throws {
    let line = Line()
    let uart = ModelPL011(line: line)
    _ = try #require(PL011Port(io: uart, speed: speed))
    // 24 MHz / (16 x 115200) = 13.0208: the bit time the UART makes is
    // within a hundredth of the one asked.
    let made = 24_000_000.0 / (16 * (Double(uart.integer) + Double(uart.fraction) / 64))
    #expect(abs(made - 115_200) / 115_200 < 0.01)

    let kept = ModelPL011(line: Line())
    kept.integer = 77
    kept.fraction = 3
    _ = try #require(PL011Port(io: kept, speed: nil))
    #expect(kept.integer == 77 && kept.fraction == 3 && kept.enabled)

    #expect(PL011Port(io: ModelPL011(line: Line()), speed: SerialLineSpeed(clockHertz: 1_000_000, bitsPerSecond: 115_200)) == nil)
    #expect(PL011Port(io: ModelPL011(line: Line()), speed: SerialLineSpeed(clockHertz: 4_000_000_000, bitsPerSecond: 50)) == nil)
    #expect(PL011Port(io: ModelPL011(line: Line()), speed: SerialLineSpeed(clockHertz: 24_000_000, bitsPerSecond: 0)) == nil)

    // A UART that never finishes its last character is not taken over.
    let busy = ModelPL011(line: Line())
    busy.busyReads = 1000
    #expect(PL011Port(io: busy, speed: speed, settlePolls: 100) == nil)
    busy.busyReads = 50
    #expect(PL011Port(io: busy, speed: speed, settlePolls: 100) != nil)
  }

  @Test(arguments: [true, false])
  func a16550CarriesBothDirectionsWithAndWithoutAFIFO(fifo: Bool) throws {
    let line = Line()
    let uart = Model16550(line: line, fifo: fifo)
    let port = try #require(
      NS16550Port(io: uart, speed: SerialLineSpeed(clockHertz: 1_843_200, bitsPerSecond: 115_200)))
    #expect(uart.divisor == 1 && !uart.latch && uart.interruptEnable == 0)
    var wait = ClockedWait(line: line, clock: { uart.clock(arriving: $0) })
    // Without a FIFO the host may send one byte for each poll of the link.
    wait.burst = fifo ? 5 : 1
    var link = SerialRecoveryLink(port: port, wait: wait)
    line.toDevice = pattern(300)
    #expect(receive(&link, 300) == pattern(300))
    let sent = pattern(200)
    #expect(sent.withUnsafeBytes { link.send($0) })
    #expect(drain(&link))
    #expect(line.fromDevice == sent)
    #expect(line.misuse == 0)
    #expect(link.overruns == 0 && link.damagedBytes == 0)
    // With a FIFO the transmitter is asked once for sixteen bytes, not once
    // for each.
    if fifo { #expect(link.wait.polls < 300 / 5 + 200 / 16 + 8) }
  }

  @Test func a16550DropsADamagedByteAndCountsAnOverrun() throws {
    let line = Line()
    let uart = Model16550(line: line, fifo: true)
    let port = try #require(NS16550Port(io: uart, speed: nil))
    var link = SerialRecoveryLink(
      port: port, wait: ClockedWait(line: line, clock: { uart.clock(arriving: $0) }))
    line.toDevice = pattern(6)
    line.damage = [1: 0x08, 4: 0x04]  // a framing error, a parity error
    #expect(receive(&link, 4) == [0, 2, 3, 5].map { pattern(6)[$0] })
    #expect(link.damagedBytes == 2)

    line.toDevice += pattern(19)
    uart.clock(arriving: 19)
    #expect(receive(&link, 16) == Array(pattern(19)[0..<16]))
    #expect(link.overruns == 1)
    #expect(NS16550Port(io: Model16550(line: Line(), fifo: true), speed: SerialLineSpeed(clockHertz: 1_843_200, bitsPerSecond: 1)) == nil)
  }
}
