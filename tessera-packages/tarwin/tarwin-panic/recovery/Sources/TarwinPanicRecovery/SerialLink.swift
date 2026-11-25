// Tarwin §30.3: the recovery kernel's end of the cable when the cable is a
// serial line (decision PN-056). `SerialRecoveryLink` is a `RecoveryLink`
// over a UART it polls: the recovery kernel takes no interrupt from it, so
// the link works before any interrupt controller is set up and inside a
// kernel that masks them. Two UARTs are here, the Arm PrimeCell PL011 and
// the 16550, each over `SerialRegisterIO`.
//
// A serial line loses and damages bytes. The link does not hide that: a
// byte that arrived with a framing or parity error, or inside a break, is
// dropped and counted; a byte that arrived after an overrun is kept and the
// overrun counted. Either way the frame it belonged to fails its checksum
// and the program rejects it (PN-053).

/// A UART's registers, mapped by the composition.
public protocol SerialRegisterIO {
  /// Read the register at `offset`. For a PL011 the offset is in bytes from
  /// the start of its frame and the access is 32 bits wide; for a 16550 it
  /// is the register's number (0 to 7), and the composition applies the
  /// device's register spacing and width.
  mutating func read(_ offset: UInt32) -> UInt32
  mutating func write(_ offset: UInt32, _ value: UInt32)
}

/// What the link does while the line has nothing for it or takes nothing
/// from it: the composition's place to service the watchdog, rest the CPU
/// and decide that the host is gone.
public protocol SerialLinkWait {
  /// Called once for each poll that found the line not ready. False ends
  /// the wait: the receive or send in progress fails and the program
  /// reports the link lost.
  mutating func idle() -> Bool
}

/// Waits for as long as it takes.
public struct SerialWaitForever: SerialLinkWait {
  public init() {}
  public mutating func idle() -> Bool { true }
}

/// The line's speed: the UART's reference clock and the bit rate wanted.
public struct SerialLineSpeed: Equatable, Sendable {
  public var clockHertz: UInt32
  public var bitsPerSecond: UInt32
  public init(clockHertz: UInt32, bitsPerSecond: UInt32) {
    self.clockHertz = clockHertz
    self.bitsPerSecond = bitsPerSecond
  }
}

/// One poll of a UART's receiver.
public enum SerialReceived: Equatable, Sendable {
  /// Nothing has arrived.
  case nothing
  case byte(UInt8)
  /// A byte arrived whole, but one before it was lost to an overrun.
  case byteAfterOverrun(UInt8)
  /// What arrived is not a byte the host sent: a framing or parity error,
  /// or a break.
  case damaged
}

/// A UART as the link drives it: eight data bits, no parity, one stop bit,
/// no flow control, polled.
public protocol SerialPort {
  /// Take what the receiver holds next.
  mutating func take() -> SerialReceived
  /// Hand `byte` to the transmitter. False when it has no room; the byte
  /// was not taken.
  mutating func offer(_ byte: UInt8) -> Bool
  /// Whether everything offered has left the line.
  mutating func drained() -> Bool
}

/// A `RecoveryLink` over a serial port.
public struct SerialRecoveryLink<Port: SerialPort, Wait: SerialLinkWait>: RecoveryLink {
  public var port: Port
  public var wait: Wait
  /// Bytes dropped because they arrived damaged.
  public private(set) var damagedBytes: UInt64 = 0
  /// Times the receiver lost a byte because it was not polled in time.
  public private(set) var overruns: UInt64 = 0

  public init(port: consuming Port, wait: consuming Wait) {
    self.port = port
    self.wait = wait
  }

  // Invariant: the serial port owns its registers and each byte is written only inside the caller-provided buffer.
  public mutating func receive(into buffer: UnsafeMutableRawBufferPointer) -> Bool {
    var filled = 0
    while filled < buffer.count {
      switch port.take() {
      case .byte(let byte):
        unsafe buffer[filled] = byte
        filled += 1
      case .byteAfterOverrun(let byte):
        overruns &+= 1
        unsafe buffer[filled] = byte
        filled += 1
      case .damaged:
        damagedBytes &+= 1
      case .nothing:
        guard wait.idle() else { return false }
      }
    }
    return true
  }

  // Invariant: the serial port owns its registers and each byte is written only inside the caller-provided buffer.
  public mutating func send(_ bytes: UnsafeRawBufferPointer) -> Bool {
    var sent = 0
    while sent < bytes.count {
      if unsafe port.offer(bytes[sent]) {
        sent += 1
      } else {
        guard wait.idle() else { return false }
      }
    }
    return true
  }

  /// Wait until every byte sent has left the line: what a composition does
  /// before it resets the machine, so the host gets the answer to its
  /// `restart`. False when the wait gave up first.
  public mutating func drain() -> Bool {
    while !port.drained() {
      guard wait.idle() else { return false }
    }
    return true
  }
}

/// The Arm PrimeCell UART (PL011).
public struct PL011Port<IO: SerialRegisterIO>: SerialPort {
  private enum Register {
    static var data: UInt32 { 0x000 }
    static var receiveStatus: UInt32 { 0x004 }
    static var flags: UInt32 { 0x018 }
    static var integerDivisor: UInt32 { 0x024 }
    static var fractionalDivisor: UInt32 { 0x028 }
    static var lineControl: UInt32 { 0x02c }
    static var control: UInt32 { 0x030 }
    static var interruptMask: UInt32 { 0x038 }
    static var interruptClear: UInt32 { 0x044 }
  }
  private enum Flag {
    static var busy: UInt32 { 1 << 3 }
    static var receiveEmpty: UInt32 { 1 << 4 }
    static var transmitFull: UInt32 { 1 << 5 }
    static var transmitEmpty: UInt32 { 1 << 7 }
  }

  /// The registers the port drives.
  public var io: IO

  /// Take the UART over: stop it, let the character in flight leave, set
  /// the speed (nil keeps the divisors firmware programmed), eight data
  /// bits without parity and one stop bit with the FIFOs on, no interrupt,
  /// and start the receiver and the transmitter. Nil when the speed has no
  /// divisor on this clock, or the UART never finishes its last character
  /// within `settlePolls` reads of its flags.
  public init?(io: consuming IO, speed: SerialLineSpeed?, settlePolls: Int = 1 << 20) {
    var io = io
    var integer: UInt32 = 0
    var fraction: UInt32 = 0
    if let speed {
      // The divisor is clock / (16 x rate), in units of 1/64.
      guard speed.bitsPerSecond != 0 else { return nil }
      let scaled =
        (UInt64(speed.clockHertz) * 8 / UInt64(speed.bitsPerSecond) + 1) / 2
      guard scaled >= 64, scaled >> 6 <= 0xffff else { return nil }
      integer = UInt32(scaled >> 6)
      fraction = UInt32(scaled & 63)
      // The largest integer part takes no fraction.
      if integer == 0xffff { fraction = 0 }
    }
    io.write(Register.control, 0)
    var polls = 0
    while io.read(Register.flags) & Flag.busy != 0 {
      polls += 1
      guard polls < settlePolls else { return nil }
    }
    if speed != nil {
      io.write(Register.integerDivisor, integer)
      io.write(Register.fractionalDivisor, fraction)
    }
    // The divisors take effect with this write, which also empties the FIFOs.
    io.write(Register.lineControl, 0x70)
    io.write(Register.interruptMask, 0)
    io.write(Register.interruptClear, 0x7ff)
    io.write(Register.receiveStatus, 0)
    io.write(Register.control, 0x301)
    self.io = io
  }

  public mutating func take() -> SerialReceived {
    guard io.read(Register.flags) & Flag.receiveEmpty == 0 else { return .nothing }
    let data = io.read(Register.data)
    // Bits 8 to 10: framing error, parity error, break. Bit 11: overrun.
    if data & 0x700 != 0 {
      io.write(Register.receiveStatus, 0)
      return .damaged
    }
    if data & 0x800 != 0 {
      io.write(Register.receiveStatus, 0)
      return .byteAfterOverrun(UInt8(truncatingIfNeeded: data))
    }
    return .byte(UInt8(truncatingIfNeeded: data))
  }

  public mutating func offer(_ byte: UInt8) -> Bool {
    guard io.read(Register.flags) & Flag.transmitFull == 0 else { return false }
    io.write(Register.data, UInt32(byte))
    return true
  }

  public mutating func drained() -> Bool {
    let flags = io.read(Register.flags)
    return flags & Flag.transmitEmpty != 0 && flags & Flag.busy == 0
  }
}

/// The 16550 UART and its descendants.
public struct NS16550Port<IO: SerialRegisterIO>: SerialPort {
  private enum Register {
    /// Received data and transmit holding; the divisor's low byte while the
    /// divisor latch is open.
    static var data: UInt32 { 0 }
    /// Interrupt enable; the divisor's high byte while the latch is open.
    static var interruptEnable: UInt32 { 1 }
    /// FIFO control when written, interrupt identification when read.
    static var fifo: UInt32 { 2 }
    static var lineControl: UInt32 { 3 }
    static var modemControl: UInt32 { 4 }
    static var lineStatus: UInt32 { 5 }
  }
  private enum Status {
    static var dataReady: UInt8 { 1 << 0 }
    static var overrun: UInt8 { 1 << 1 }
    /// Parity error, framing error, break.
    static var damaged: UInt8 { 0x1c }
    static var holdingEmpty: UInt8 { 1 << 5 }
    static var transmitterEmpty: UInt8 { 1 << 6 }
  }

  /// The registers the port drives.
  public var io: IO
  /// Bytes the transmitter takes each time it reports itself empty: the
  /// FIFO's depth, or one on a UART without a working FIFO.
  let depth: UInt8
  /// Bytes it still takes before it has to be asked again.
  var room: UInt8 = 0
  /// The receiver reported an overrun that no byte has carried yet.
  var overran = false

  /// Take the UART over: no interrupt, the speed (nil keeps the divisor
  /// firmware programmed), eight data bits without parity and one stop bit,
  /// the FIFOs on and emptied, and the modem lines that tell the host the
  /// device is there. Nil when the speed has no divisor on this clock.
  public init?(io: consuming IO, speed: SerialLineSpeed?) {
    var io = io
    var divisor: UInt32 = 0
    if let speed {
      guard speed.bitsPerSecond != 0 else { return nil }
      let rate = UInt64(speed.bitsPerSecond) * 16
      let rounded = (UInt64(speed.clockHertz) + rate / 2) / rate
      guard rounded >= 1, rounded <= 0xffff else { return nil }
      divisor = UInt32(rounded)
    }
    io.write(Register.interruptEnable, 0)
    if speed != nil {
      io.write(Register.lineControl, 0x80)
      io.write(Register.data, divisor & 0xff)
      io.write(Register.interruptEnable, divisor >> 8)
    }
    io.write(Register.lineControl, 0x03)
    io.write(Register.fifo, 0x07)
    io.write(Register.modemControl, 0x03)
    // A 16550A answers with both FIFO bits set; an 8250 or a 16550 whose
    // FIFO is broken does not, and holds one byte.
    depth = io.read(Register.fifo) & 0xc0 == 0xc0 ? 16 : 1
    self.io = io
  }

  public mutating func take() -> SerialReceived {
    let status = UInt8(truncatingIfNeeded: io.read(Register.lineStatus))
    // Reading the status clears its overrun bit, so an overrun reported
    // with no byte ready is kept for the byte that follows it.
    if status & Status.overrun != 0 { overran = true }
    guard status & Status.dataReady != 0 else { return .nothing }
    let byte = UInt8(truncatingIfNeeded: io.read(Register.data))
    if status & Status.damaged != 0 { return .damaged }
    if overran {
      overran = false
      return .byteAfterOverrun(byte)
    }
    return .byte(byte)
  }

  public mutating func offer(_ byte: UInt8) -> Bool {
    if room == 0 {
      guard UInt8(truncatingIfNeeded: io.read(Register.lineStatus)) & Status.holdingEmpty != 0
      else { return false }
      room = depth
    }
    io.write(Register.data, UInt32(byte))
    room -= 1
    return true
  }

  public mutating func drained() -> Bool {
    UInt8(truncatingIfNeeded: io.read(Register.lineStatus)) & Status.transmitterEmpty != 0
  }
}
