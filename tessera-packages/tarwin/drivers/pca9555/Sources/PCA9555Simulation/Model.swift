// A device-level model of the PCA9555 (DeviceKit.md section 20.3): the
// eight registers, the pins' other side, the INT output, power loss and
// removal, and an oracle. The model speaks the `I2CDeviceEndpoint`
// contract directly, because what the driver does with bus-level evidence
// — arbitration loss, a missing acknowledge — is the controller's model's
// evidence in `drivers/i2c-designware`; here every transfer arrives or
// fails whole.

import I2CBus
import PCA9555GPIO
import Synchronization
import TarwinDeviceKit

/// The simulated chip. Pins are numbered zero through fifteen as the
/// driver numbers them; port zero is lines zero through seven. An
/// eight-line chip (the PCA9554/9534/9538 geometry) has only the first
/// port: its command bytes stop at register 3, its input answer is one
/// port and pins eight and up do not exist.
public final class SimulatedPCA9555: I2CDeviceEndpoint, @unchecked Sendable {
  private struct State: Sendable {
    /// What drives each pin from the board's side. An input pin reads
    /// this; an output pin reads what the chip drives unless the board
    /// drives against it, which is a finding.
    var boardLevels: UInt16 = 0
    var boardDriving: UInt16 = 0
    var output = (UInt8(0xff), UInt8(0xff))
    var polarity = (UInt8(0), UInt8(0))
    var configuration = (UInt8(0xff), UInt8(0xff))
    /// The pin states when the interrupt evidence was last taken, which
    /// an input-port read refreshes. INT is low exactly while an
    /// input-configured pin differs from this reference.
    var reference: UInt16 = 0
    /// Transactions that never update interrupt evidence are not input
    /// reads; the input read itself is marked by its command byte.
    var pendingCommand: UInt8?
    var removed = false
    var powered = true
    var findings: [String] = []
    var transactions: UInt64 = 0
  }
  private let state = Mutex(State())
  /// The chip geometry being simulated.
  public let variant: PCA9555Variant

  public init(variant: PCA9555Variant = .sixteen) {
    self.variant = variant
  }

  // MARK: The test's side

  public var findings: [String] { state.withLock { $0.findings } }
  public var transactions: UInt64 { state.withLock { $0.transactions } }

  private static func inputLevels(_ state: State, lines: Int) -> UInt16 {
    var levels: UInt16 = 0
    for line in 0..<lines {
      let bit = UInt16(1) << UInt16(line)
      let port = line / 8
      let pin = UInt8(1) << UInt8(line % 8)
      let configuredInput = (port == 0 ? state.configuration.0 : state.configuration.1) & pin != 0
      let driven = (port == 0 ? state.output.0 : state.output.1) & pin != 0
      var level: Bool
      if configuredInput {
        level = state.boardLevels & bit != 0
      } else {
        level = driven
        if state.boardDriving & bit != 0, (state.boardLevels & bit != 0) != level {
          // Both sides drive and disagree. The pin takes no modelled
          // level; the chip reads what it drives, as real hardware with a
          // strong output stage does, and the fight is the oracle's.
          level = driven
        }
      }
      // Polarity inversion applies to what an input reads as.
      let inverted = (port == 0 ? state.polarity.0 : state.polarity.1) & pin != 0
      if inverted { level = !level }
      if level { levels |= bit }
    }
    return levels
  }

  /// Whether the chip's open-drain INT output holds the line low: an
  /// input-configured pin differs from the reference the last input read
  /// left. Output pins never interrupt.
  public var interruptAsserted: Bool {
    state.withLock { state in
      guard state.powered, !state.removed else { return false }
      let levels = Self.inputLevels(state, lines: variant.lineCount)
      let inputs = UInt16(state.configuration.0) | UInt16(state.configuration.1) << 8
      return (levels ^ state.reference) & inputs != 0
    }
  }

  /// What the chip drives onto an output pin, for the board model.
  public func drivenLevel(line: Int) -> Bool? {
    state.withLock { state in
      let port = line / 8
      let pin = UInt8(1) << UInt8(line % 8)
      let configuredInput = (port == 0 ? state.configuration.0 : state.configuration.1) & pin != 0
      guard !configuredInput else { return nil }
      return (port == 0 ? state.output.0 : state.output.1) & pin != 0
    }
  }

  /// The board drives or releases a pin. `driving` false is a pin left
  /// to whatever weakly holds it, which the model reads as low.
  public func driveBoard(line: Int, high: Bool, driving: Bool = true) {
    state.withLock { state in
      let bit = UInt16(1) << UInt16(line)
      state.boardLevels = high ? state.boardLevels | bit : state.boardLevels & ~bit
      state.boardDriving = driving ? state.boardDriving | bit : state.boardDriving & ~bit
    }
  }

  /// Power loss: the registers return to the power-on defaults (all
  /// pins inputs, output latches high, no inversion) and the interrupt
  /// reference is whatever the pins then read.
  public func losePower() {
    state.withLock { state in
      state.powered = false
      state.output = (0xff, 0xff)
      state.polarity = (0, 0)
      state.configuration = (0xff, 0xff)
      state.pendingCommand = nil
      state.reference = Self.inputLevels(state, lines: variant.lineCount)
    }
  }

  public func restorePower() {
    state.withLock { $0.powered = true }
  }

  /// The chip is gone: transactions fail as the bus reports a device
  /// that does not answer.
  public func remove() { state.withLock { $0.removed = true } }

  /// Which kind of register a command byte names on this chip. The
  /// geometry decides: on an eight-line chip register 1 is the output
  /// port, where a sixteen-line chip answers its second input port there.
  private enum RegisterKind { case input, output, polarity, configuration }

  private func registerKind(_ register: UInt8) -> RegisterKind {
    if variant.inputRegister(0) == register
      || (variant.portCount > 1 && variant.inputRegister(1) == register)
    {
      return .input
    }
    if variant.outputRegister(0) == register
      || (variant.portCount > 1 && variant.outputRegister(1) == register)
    {
      return .output
    }
    if variant.polarityRegister(0) == register
      || (variant.portCount > 1 && variant.polarityRegister(1) == register)
    {
      return .polarity
    }
    return .configuration
  }

  /// The port a command byte serves: on the sixteen-line geometry the
  /// odd registers are port one; the eight-line geometry has only port
  /// zero.
  private func registerPort(_ register: UInt8) -> Int {
    guard variant.portCount > 1 else { return 0 }
    return register % 2
  }

  // MARK: The driver's side

  public func transfer(write: [UInt8], readLength: Int) -> Result<[UInt8], DriverError> {
    state.withLock { state in
      state.transactions &+= 1
      guard !state.removed else { return .failure(.deviceRemoved) }
      guard state.powered else { return .failure(.deviceNotResponding) }
      guard !write.isEmpty else {
        state.findings.append("a transaction with no command byte")
        return .failure(.deviceNotResponding)
      }
      let highest: UInt8 = variant.portCount > 1 ? 7 : 3
      guard write[0] <= highest else {
        state.findings.append("command byte \(write[0]) names no register")
        return .failure(.deviceNotResponding)
      }
      let register = write[0]
      if write.count > 1 {
        // A write: one data byte. The chip ignores further bytes of the
        // transaction, so they are the oracle's evidence rather than an
        // error.
        if write.count > 2 {
          state.findings.append("write of \(write.count - 1) bytes to one register")
        }
        if readLength != 0 {
          state.findings.append("a write transaction that also reads")
        }
        let value = write[1]
        let port = registerPort(register)
        switch registerKind(register) {
        case .input:
          state.findings.append("the input register is read-only and was written")
        case .output:
          if port == 0 { state.output.0 = value } else { state.output.1 = value }
        case .polarity:
          if port == 0 { state.polarity.0 = value } else { state.polarity.1 = value }
        case .configuration:
          if port == 0 { state.configuration.0 = value } else { state.configuration.1 = value }
        }
        return .success([])
      }
      guard readLength == 1 else {
        state.findings.append("read of \(readLength) bytes; a register is one")
        return .failure(.deviceNotResponding)
      }
      let levels = Self.inputLevels(state, lines: variant.lineCount)
      let port = registerPort(register)
      let byte: UInt8
      switch registerKind(register) {
      case .input:
        byte = UInt8(truncatingIfNeeded: levels >> UInt16(port * 8))
      case .output:
        byte = port == 0 ? state.output.0 : state.output.1
      case .polarity:
        byte = port == 0 ? state.polarity.0 : state.polarity.1
      case .configuration:
        byte = port == 0 ? state.configuration.0 : state.configuration.1
      }
      // Reading an input port is what clears its interrupt evidence.
      if registerKind(register) == .input {
        let current = Self.inputLevels(state, lines: variant.lineCount)
        if port == 0 {
          state.reference = state.reference & 0xff00 | current & 0x00ff
        } else {
          state.reference = state.reference & 0x00ff | current & 0xff00
        }
      }
      return .success([byte])
    }
  }
}
