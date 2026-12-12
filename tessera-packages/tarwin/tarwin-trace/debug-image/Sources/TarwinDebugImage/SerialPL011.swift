// §28.5: the debugger's serial line on Arm machines. A polled driver for the
// Arm PrimeCell PL011 UART, the serial port of the device-tree machines and
// the SBSA reference platforms: it takes no interrupt and waits on nothing
// but the port, so the stub can run with every processor stopped. Where the
// 16550 answers byte-wide registers, the PL011 answers word registers at
// word-aligned byte offsets; the composition knows which machine it stands
// on and how the registers are reached.

/// Access to the port's word registers, by byte offset from their base. The
/// composition knows whether they are memory or a system register window,
/// and what ordering the device needs.
public protocol DebugSerialWordRegisters {
  func load(_ offset: UInt32) -> UInt32
  func store(_ offset: UInt32, _ value: UInt32)
}

public struct PolledSerialPL011<Registers: DebugSerialWordRegisters> {
  private let registers: Registers

  /// Takes the port over: no interrupts, eight data bits, no parity, one
  /// stop bit, both FIFOs on, the divisor the clock and rate give, receiver
  /// and transmitter enabled. Nil when the registers are not an Arm
  /// PrimeCell PL011 — the peripheral and PrimeCell identity words are
  /// read-only and nothing else carries them — when the rate has no divisor
  /// on this clock, or when the port never finishes its character in flight
  /// within `settlePolls` reads of its flags while being taken over. A
  /// debugger must never emit bytes on registers that are not the serial
  /// port it believes them to be: emitting into another device is worse
  /// than no debugger.
  public init?(
    registers: Registers, clockHertz: UInt32, bitsPerSecond: UInt32,
    settlePolls: UInt32 = 1 << 20
  ) {
    // The ARM PrimeCell identification is fixed read-only evidence: the
    // component identity in the top four words and the PL011's own part
    // number beneath them. The revision word is deliberately not part of
    // the proof; every revision is a PL011.
    guard registers.load(0xff0) == 0x0d, registers.load(0xff4) == 0xf0,
      registers.load(0xff8) == 0x05, registers.load(0xffc) == 0xb1,
      registers.load(0xfe0) == 0x11, registers.load(0xfe4) == 0x10,
      registers.load(0xfec) == 0x00
    else { return nil }
    // The divisor is clock / (16 x rate), in units of 1/64, exactly as the
    // recovery kernel's serial link computes it.
    guard bitsPerSecond != 0 else { return nil }
    let scaled = (UInt64(clockHertz) * 8 / UInt64(bitsPerSecond) + 1) / 2
    guard scaled >= 64, scaled >> 6 <= 0xffff else { return nil }
    let integer = UInt32(scaled >> 6)
    var fraction = UInt32(scaled & 63)
    // The largest integer part takes no fraction.
    if integer == 0xffff { fraction = 0 }
    self.registers = registers
    registers.store(0x30, 0)
    var polls: UInt32 = 0
    while registers.load(0x18) & (1 << 3) != 0 {  // UART busy
      polls += 1
      guard polls < settlePolls else { return nil }
    }
    registers.store(0x24, integer)
    registers.store(0x28, fraction)
    // Eight data bits, the FIFOs on; the divisors take effect with this
    // write, which also empties them. No parity, one stop bit.
    registers.store(0x2c, 0x70)
    registers.store(0x38, 0)
    registers.store(0x44, 0x7ff)
    registers.store(0x04, 0)
    registers.store(0x30, 0x301)  // UART enable, transmit and receive
  }

  /// The next received byte, or nil when the line has delivered none. Wire
  /// damage is the byte pump's to refuse by framing and checksum: a byte
  /// the UART flagged erroneous is noise either way, and a byte dropped to
  /// an overrun is loss the protocol's acknowledgements recover from.
  public func receive() -> UInt8? {
    guard registers.load(0x18) & (1 << 4) == 0 else { return nil }  // receive FIFO empty
    return UInt8(truncatingIfNeeded: registers.load(0x00))
  }

  /// Whether the transmit FIFO can take one byte now.
  public var transmitterReady: Bool {
    registers.load(0x18) & (1 << 5) == 0  // transmit FIFO not full
  }

  /// Sends one byte without waiting, or returns false when the transmit
  /// FIFO is full.
  public func sendNow(_ byte: UInt8) -> Bool {
    guard transmitterReady else { return false }
    registers.store(0x00, UInt32(byte))
    return true
  }

  /// Sends one byte. `wait` is one bounded step of waiting for the
  /// transmitter and returns false when the composition will wait no
  /// longer; false then, and the byte was not sent.
  public func send(_ byte: UInt8, wait: () -> Bool) -> Bool {
    while !sendNow(byte) {
      if !wait() { return false }
    }
    return true
  }
}

extension PolledSerialPL011: DebugSerialLine {}
