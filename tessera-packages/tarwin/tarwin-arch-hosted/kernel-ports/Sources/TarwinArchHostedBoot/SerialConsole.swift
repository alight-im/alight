import TarwinArchHostedMachine
import TarwinBoot

// Tarwin.md sections 4, 6 and 28.5 on the hosted machine: tarwin-boot's
// 16550A early-console driver drives the hosted UART through the same
// byte-wide register contract it uses on hardware. The machine model owns
// FIFO state, divisor-latch routing, wire pacing, loopback and interrupt
// identification; this conformance only names the register operation in the
// order the driver requested it.

extension HostedSerialPort: @retroactive UART16550Registers {
  /// Read one byte-wide 16550A register through the hosted device's real
  /// register file. The register enum cannot name an offset outside the
  /// eight-byte window, so every access is the exact device access a memory
  /// or port-I/O implementation would make in the same driver sequence.
  public func readUART16550(_ register: UART16550Register) -> UInt8 {
    UInt8(truncatingIfNeeded: load(offset: UInt64(register.rawValue), width: 1))
  }

  /// Write one byte-wide 16550A register through the hosted device's real
  /// register file. Ordering is the caller's: the adapter adds neither a
  /// queue nor a second transmitter in front of the machine model.
  public func writeUART16550(_ register: UART16550Register, value: UInt8) {
    store(offset: UInt64(register.rawValue), width: 1, value: UInt64(value))
  }
}
