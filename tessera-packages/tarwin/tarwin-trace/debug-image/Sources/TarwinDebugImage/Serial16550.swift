// §28.5: the debugger's serial line. A polled driver for the 16550 family of
// serial ports (PC ports, PCI serial cards, the ns16550 of device-tree
// machines): it takes no interrupt and waits on nothing but the port, so the
// stub can run with every processor stopped.

/// Access to the port's eight byte registers, by register number. The
/// composition knows whether they are I/O ports or memory, and how far apart.
public protocol DebugSerialRegisters {
  func load(_ register: UInt8) -> UInt8
  func store(_ register: UInt8, _ value: UInt8)
}

public struct PolledSerial16550<Registers: DebugSerialRegisters> {
  private let registers: Registers

  /// Takes the port over: no interrupts, eight data bits, no parity, one
  /// stop bit, the divisor given (1 is 115,200 baud on the standard clock),
  /// both FIFOs on and emptied, DTR and RTS asserted. Nil when no port
  /// answers at these registers.
  public init?(registers: Registers, divisor: UInt16) {
    guard divisor != 0 else { return nil }
    self.registers = registers
    // The scratch register holds what is written to it; nothing else does.
    registers.store(7, 0x5a)
    guard registers.load(7) == 0x5a else { return nil }
    registers.store(7, 0xa5)
    guard registers.load(7) == 0xa5 else { return nil }
    registers.store(1, 0)
    registers.store(3, 0x80)
    registers.store(0, UInt8(truncatingIfNeeded: divisor))
    registers.store(1, UInt8(truncatingIfNeeded: divisor >> 8))
    registers.store(3, 0x03)
    registers.store(2, 0x07)
    registers.store(4, 0x03)
  }

  /// The next received byte, or nil when the line has delivered none.
  public func receive() -> UInt8? {
    registers.load(5) & 0x01 != 0 ? registers.load(0) : nil
  }

  /// Whether the transmitter holding register can take one byte now.
  public var transmitterReady: Bool { registers.load(5) & 0x20 != 0 }

  /// Sends one byte without waiting, or returns false when the transmitter
  /// holding register is still occupied.
  public func sendNow(_ byte: UInt8) -> Bool {
    guard transmitterReady else { return false }
    registers.store(0, byte)
    return true
  }

  /// Sends one byte. `wait` is one bounded step of waiting for the
  /// transmitter and returns false when the composition will wait no longer;
  /// false then, and the byte was not sent.
  public func send(_ byte: UInt8, wait: () -> Bool) -> Bool {
    while !sendNow(byte) {
      if !wait() { return false }
    }
    return true
  }
}

/// One polled serial line as the serial composition boundaries consume it.
/// The 16550 family and the Arm PrimeCell PL011 are the two UARTs of the
/// machines Tarwin's debugger runs on; the byte pump above them never knows
/// which one carries it.
public protocol DebugSerialLine {
  /// The next received byte, or nil when the line has delivered none.
  func receive() -> UInt8?
  /// Sends one byte without waiting, or returns false when the transmitter
  /// cannot take it now.
  func sendNow(_ byte: UInt8) -> Bool
}

extension PolledSerial16550: DebugSerialLine {}
