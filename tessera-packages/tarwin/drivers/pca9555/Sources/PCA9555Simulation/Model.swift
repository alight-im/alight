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
/// port and pins eight and up do not exist. The PCA9555/9554 hold their
/// undriven inputs high with fixed weak pull-ups; the low-power
/// PCA953x geometries leave them floating. The PCA9556/9557 share the
/// one-port registers but not their power-on image: output latches low,
/// pins four through seven inverted, no INT output, and line zero an
/// open-drain output whose logic-one latch releases the pin. A four-line
/// chip (PCA9536 or PCA9537) narrows that port further: pins four and up
/// do not exist, the input register's unused upper bits read one, and
/// the PCA9536 holds its undriven inputs high with fixed weak pull-ups
/// and has no INT output. An agile chip (PCAL9555A, PCAL6416A,
/// PCAL9535A or PCAL6408A) adds its register map at 40h through 4Fh.
/// The model stores every register at its power-on default, serves the
/// sixteen-line register pairs' alternating multi-byte transfers on the
/// plain and agile chips alike, gates the interrupt output and answers
/// the status register through the mask, and holds an undriven input at its selected
/// pull when that pull is enabled. The sixteen-line agile chips share one
/// extended layout; the one-port PCAL6408A packs the same features at
/// the one-port addresses its datasheet writes. The input latch's capture
/// behavior is not modelled: the driver keeps the latch at its power-on
/// disabled state, so what the model would do with it enabled is evidence
/// nothing here needs.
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
    /// The agile registers. Input latch is disabled, pull selection is
    /// up, every interrupt is masked, drive strength is full and outputs
    /// are push-pull on every agile chip. Whether the pull enables power
    /// up set is the variant's evidence: they do on the PCAL9555A and do
    /// not on the translating PCAL6408A/6416A or low-power PCAL9535A.
    /// The output-configuration bits choose an open-drain port whose
    /// logic-one latch releases its pins. These registers are meaningless
    /// on a plain chip, whose command bytes do not reach them.
    var inputLatch = (UInt8(0), UInt8(0))
    var pullEnable = (UInt8(0), UInt8(0))
    var pullSelect = (UInt8(0xff), UInt8(0xff))
    var interruptMask = (UInt8(0xff), UInt8(0xff))
    var driveStrength = (UInt8(0xff), UInt8(0xff), UInt8(0xff), UInt8(0xff))
    var outputConfiguration = UInt8(0)
    /// The pin states when the interrupt evidence was last taken, which
    /// an input-port read refreshes. INT is low exactly while an
    /// input-configured pin differs from this reference.
    var reference: UInt16 = 0
    /// Lines currently driven from both sides. Tracking the mask keeps
    /// one continuing fight from filling the oracle with a finding for
    /// every transaction.
    var contention: UInt16 = 0
    var removed = false
    var powered = true
    var findings: [String] = []
    var transactions: UInt64 = 0
  }
  private let state: Mutex<State>
  /// The chip geometry being simulated.
  public let variant: PCA9555Variant

  public init(variant: PCA9555Variant = .sixteen) {
    self.variant = variant
    var initial = State()
    initial.output = variant.powerOnOutputs
    initial.polarity = variant.powerOnPolarity
    initial.pullEnable = variant.pullsInputsUp ? (0xff, 0xff) : (0, 0)
    state = Mutex(initial)
    // The power-on interrupt reference is what the pins then read. On a
    // pulled-up chip this is what keeps a merely undriven pin from being
    // a power-on interrupt source.
    state.withLock { state in
      state.reference = Self.inputLevels(state, lines: variant.lineCount, variant: variant)
    }
  }

  // MARK: The test's side

  public var findings: [String] { state.withLock { $0.findings } }
  public var transactions: UInt64 { state.withLock { $0.transactions } }

  private static func outputIsOpenDrain(
    _ state: State, line: Int, port: Int, driven: Bool, variant: PCA9555Variant
  ) -> Bool {
    guard driven else { return false }
    if variant.firstOutputIsOpenDrain, line == 0 { return true }
    guard variant.hasInterruptMask else { return false }
    return state.outputConfiguration & UInt8(1 << port) != 0
  }

  /// Records new fights between the chip's strong output stage and the
  /// board, and forgets them when either side stops fighting so a later
  /// recurrence is evidence again. An open-drain logic one is released,
  /// not a high side that can fight the board.
  private static func noteContention(_ state: inout State, variant: PCA9555Variant) {
    var conflict: UInt16 = 0
    for line in 0..<variant.lineCount {
      let bit = UInt16(1) << UInt16(line)
      let port = line / 8
      let pin = UInt8(1) << UInt8(line % 8)
      let configuredInput = (port == 0 ? state.configuration.0 : state.configuration.1) & pin != 0
      guard !configuredInput, state.boardDriving & bit != 0 else { continue }
      let driven = (port == 0 ? state.output.0 : state.output.1) & pin != 0
      if Self.outputIsOpenDrain(state, line: line, port: port, driven: driven, variant: variant) {
        continue
      }
      if (state.boardLevels & bit != 0) != driven { conflict |= bit }
    }
    let new = conflict & ~state.contention
    for line in 0..<variant.lineCount where new & UInt16(1) << UInt16(line) != 0 {
      state.findings.append("line \(line) driven from both sides")
    }
    state.contention = conflict
  }

  private static func inputLevels(_ state: State, lines: Int, variant: PCA9555Variant) -> UInt16 {
    var levels: UInt16 = 0
    for line in 0..<lines {
      let bit = UInt16(1) << UInt16(line)
      let port = line / 8
      let pin = UInt8(1) << UInt8(line % 8)
      let configuredInput = (port == 0 ? state.configuration.0 : state.configuration.1) & pin != 0
      let driven = (port == 0 ? state.output.0 : state.output.1) & pin != 0
      var level: Bool
      if configuredInput {
        if state.boardDriving & bit != 0 {
          level = state.boardLevels & bit != 0
        } else if variant.hasInterruptMask {
          // An agile chip's weak resistors hold an undriven input: the
          // selected pull's level when enabled, a floating low without
          // one. Which pulls are enabled at power-on is the variant's
          // evidence; a test can program the registers either way.
          let enable = (port == 0 ? state.pullEnable.0 : state.pullEnable.1) & pin != 0
          let up = (port == 0 ? state.pullSelect.0 : state.pullSelect.1) & pin != 0
          level = enable && up
        } else if variant.pullsInputsUp {
          // A pulled-up plain chip's fixed weak pull-ups cannot be
          // disconnected: PCA9555/9554 and PCA9536 alike.
          level = true
        } else {
          // A floating input's model level is low.
          level = false
        }
      } else {
        if Self.outputIsOpenDrain(state, line: line, port: port, driven: driven, variant: variant) {
          // An open-drain output has no high-side FET: a logic-one
          // output latch releases the pin. The board's pull then decides;
          // with no driver the model's floating pin is low. A logic-zero
          // latch takes the ordinary strong-output path below. The
          // PCA9556/9557's IO0 is always this stage; an agile chip's
          // output-configuration register chooses it port-wise.
          level = state.boardDriving & bit != 0 && state.boardLevels & bit != 0
        } else {
          level = driven
          if state.boardDriving & bit != 0, (state.boardLevels & bit != 0) != level {
            // Both sides drive and disagree. The pin takes no modelled
            // level; the chip reads what it drives, as real hardware with
            // a strong output stage does, and the fight is the oracle's.
            level = driven
          }
        }
      }
      // Polarity inversion applies to the plain chips' Input port data
      // whether the pin is input or output. The agile datasheets gate it
      // by the configuration register instead.
      let inverted = (port == 0 ? state.polarity.0 : state.polarity.1) & pin != 0
      if inverted, configuredInput || !variant.polarityInversionIsInputOnly { level = !level }
      if level { levels |= bit }
    }
    return levels
  }

  /// Whether the chip's open-drain INT output holds the line low: an
  /// input-configured pin differs from the reference the last input read
  /// left. Output pins never interrupt, and on an agile chip a masked
  /// pin never does either: the mask gates exactly the assertion, so
  /// unmasking a pin that already differs asserts and masking the pin
  /// whose change holds the line low de-asserts.
  public var interruptAsserted: Bool {
    state.withLock { state in
      guard variant.hasInterruptOutput, state.powered, !state.removed else { return false }
      let levels = Self.inputLevels(state, lines: variant.lineCount, variant: variant)
      let inputs = UInt16(state.configuration.0) | UInt16(state.configuration.1) << 8
      let masked: UInt16 =
        variant.hasInterruptMask
        ? UInt16(state.interruptMask.0) | UInt16(state.interruptMask.1) << 8 : 0
      return (levels ^ state.reference) & inputs & ~masked != 0
    }
  }

  /// What the chip drives onto an output pin, for the board model. Nil
  /// means the pin is not driven low or high: either it is an input, or
  /// it is the PCA9556/9557's open-drain IO0 with a logic-one latch.
  public func drivenLevel(line: Int) -> Bool? {
    state.withLock { state in
      let port = line / 8
      let pin = UInt8(1) << UInt8(line % 8)
      let configuredInput = (port == 0 ? state.configuration.0 : state.configuration.1) & pin != 0
      guard !configuredInput else { return nil }
      let driven = (port == 0 ? state.output.0 : state.output.1) & pin != 0
      if Self.outputIsOpenDrain(state, line: line, port: port, driven: driven, variant: variant) {
        return nil
      }
      return driven
    }
  }

  /// The board drives or releases a pin. `driving` false is a pin left
  /// to whatever weakly holds it, which the model reads as low.
  public func driveBoard(line: Int, high: Bool, driving: Bool = true) {
    state.withLock { state in
      let bit = UInt16(1) << UInt16(line)
      state.boardLevels = high ? state.boardLevels | bit : state.boardLevels & ~bit
      state.boardDriving = driving ? state.boardDriving | bit : state.boardDriving & ~bit
      Self.noteContention(&state, variant: variant)
    }
  }

  /// Power loss: the registers return to the power-on defaults (all
  /// pins inputs, output latches high, no inversion) and the interrupt
  /// reference is whatever the pins then read.
  public func losePower() {
    state.withLock { state in
      state.powered = false
      state.output = variant.powerOnOutputs
      state.polarity = variant.powerOnPolarity
      state.configuration = (0xff, 0xff)
      state.inputLatch = (0, 0)
      state.pullEnable = variant.pullsInputsUp ? (0xff, 0xff) : (0, 0)
      state.pullSelect = (0xff, 0xff)
      state.interruptMask = (0xff, 0xff)
      state.driveStrength = (0xff, 0xff, 0xff, 0xff)
      state.outputConfiguration = 0
      state.reference = Self.inputLevels(state, lines: variant.lineCount, variant: variant)
      Self.noteContention(&state, variant: variant)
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
  /// port, where a sixteen-line chip answers its second input port
  /// there. The agile chip's second map sits at 40h through 4Fh. On a
  /// sixteen-line agile chip the per-port pairs are even for port zero
  /// and odd for port one, exactly as the base pairs are; the one-port
  /// PCAL6408A has its own packed order at 42h through 46h.
  private enum RegisterKind {
    case input, output, polarity, configuration
    case inputLatch, pullEnable, pullSelect, interruptMask, interruptStatus
    case driveStrength, outputConfiguration
  }

  private func registerKind(_ register: UInt8) -> RegisterKind {
    if variant.hasInterruptMask, register >= 0x40 {
      if variant.portCount == 1 {
        switch register {
        case 0x40, 0x41: return .driveStrength
        case 0x42: return .inputLatch
        case 0x43: return .pullEnable
        case 0x44: return .pullSelect
        case 0x45: return .interruptMask
        case 0x46: return .interruptStatus
        default: return .outputConfiguration
        }
      }
      switch register {
      case 0x40...0x43: return .driveStrength
      case 0x44, 0x45: return .inputLatch
      case 0x46, 0x47: return .pullEnable
      case 0x48, 0x49: return .pullSelect
      case 0x4a, 0x4b: return .interruptMask
      case 0x4c, 0x4d: return .interruptStatus
      default: return .outputConfiguration
      }
    }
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
    return Int(register % 2)
  }

  /// The input-register bits above a narrow chip's pins. On the four-line
  /// geometry they are not inputs and read one, as both datasheets' input
  /// register tables write; wider chips have no such bits.
  private func unusedInputBits(port: Int) -> UInt8 {
    guard port == 0, variant.lineCount < 8 else { return 0 }
    let used = UInt8((1 << variant.lineCount) - 1)
    return ~used
  }

  /// The other register of a sixteen-line chip's pair. Command byte 4Fh
  /// is the one unpaired agile register; every other pair — base or
  /// extended — alternates by its low address bit exactly as the
  /// datasheets' register-pair transactions describe.
  private func pairedRegister(_ register: UInt8) -> UInt8? {
    guard variant.portCount > 1, register != 0x4f else { return nil }
    return register ^ 1
  }

  private func writeByte(_ register: UInt8, _ value: UInt8, state: inout State) {
    let port = registerPort(register)
    switch registerKind(register) {
    case .input:
      state.findings.append("the input register is read-only and was written")
    case .interruptStatus:
      state.findings.append("the interrupt status register is read-only and was written")
    case .output:
      if port == 0 { state.output.0 = value } else { state.output.1 = value }
    case .polarity:
      if port == 0 { state.polarity.0 = value } else { state.polarity.1 = value }
    case .configuration:
      if port == 0 { state.configuration.0 = value } else { state.configuration.1 = value }
    case .inputLatch:
      if port == 0 { state.inputLatch.0 = value } else { state.inputLatch.1 = value }
    case .pullEnable:
      if port == 0 { state.pullEnable.0 = value } else { state.pullEnable.1 = value }
    case .pullSelect:
      if port == 0 { state.pullSelect.0 = value } else { state.pullSelect.1 = value }
    case .interruptMask:
      if port == 0 { state.interruptMask.0 = value } else { state.interruptMask.1 = value }
    case .driveStrength:
      switch register {
      case 0x40: state.driveStrength.0 = value
      case 0x41: state.driveStrength.1 = value
      case 0x42: state.driveStrength.2 = value
      default: state.driveStrength.3 = value
      }
    case .outputConfiguration:
      state.outputConfiguration = value
    }
  }

  private func readByte(_ register: UInt8, levels: UInt16, state: State) -> UInt8 {
    let port = registerPort(register)
    switch registerKind(register) {
    case .input:
      return UInt8(truncatingIfNeeded: levels >> UInt16(port * 8)) | unusedInputBits(port: port)
    case .output:
      return port == 0 ? state.output.0 : state.output.1
    case .polarity:
      return port == 0 ? state.polarity.0 : state.polarity.1
    case .configuration:
      return port == 0 ? state.configuration.0 : state.configuration.1
    case .inputLatch:
      return port == 0 ? state.inputLatch.0 : state.inputLatch.1
    case .pullEnable:
      return port == 0 ? state.pullEnable.0 : state.pullEnable.1
    case .pullSelect:
      return port == 0 ? state.pullSelect.0 : state.pullSelect.1
    case .interruptMask:
      return port == 0 ? state.interruptMask.0 : state.interruptMask.1
    case .interruptStatus:
      // A set bit is an input pin whose change asserts the interrupt
      // now: unmasked, configured as an input and differing from the
      // reference. Masked pins answer zero, as the datasheet writes.
      let inputs = UInt16(state.configuration.0) | UInt16(state.configuration.1) << 8
      let masked = UInt16(state.interruptMask.0) | UInt16(state.interruptMask.1) << 8
      let sources = (levels ^ state.reference) & inputs & ~masked
      return UInt8(truncatingIfNeeded: sources >> UInt16(port * 8))
    case .driveStrength:
      switch register {
      case 0x40: return state.driveStrength.0
      case 0x41: return state.driveStrength.1
      case 0x42: return state.driveStrength.2
      default: return state.driveStrength.3
      }
    case .outputConfiguration:
      return state.outputConfiguration
    }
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
      let known: Bool
      if variant.hasInterruptMask {
        // The agile map is sparse. Sixteen lines have the base bytes,
        // 40h through 4Dh and 4Fh; the one-port PCAL6408A has the base
        // bytes, 40h through 46h and 4Fh. Every hole names no register.
        if variant.portCount == 1 {
          known = write[0] <= 3 || (0x40...0x46).contains(write[0]) || write[0] == 0x4f
        } else {
          known = write[0] <= 7 || (0x40...0x4d).contains(write[0]) || write[0] == 0x4f
        }
      } else {
        known = write[0] <= (variant.portCount > 1 ? 7 : 3)
      }
      guard known else {
        state.findings.append("command byte \(write[0]) names no register")
        return .failure(.deviceNotResponding)
      }
      let register = write[0]
      if write.count > 1 {
        // A write. A sixteen-line chip's registers are pairs: after one
        // register's byte the next byte goes to the other register of
        // the pair, and the alternation continues for however many
        // bytes the controller sends. A one-port chip has no paired
        // register, so a repeated byte is another write of the same one.
        // Neither shape is a wrong length; the datasheets put no limit
        // on the data bytes in the transmission.
        if readLength != 0 {
          state.findings.append("a write transaction that also reads")
        }
        func target(after index: Int) -> UInt8 {
          guard index % 2 == 1, let paired = pairedRegister(register) else { return register }
          return paired
        }
        for (index, value) in write.dropFirst().enumerated() {
          writeByte(target(after: index), value, state: &state)
        }
        Self.noteContention(&state, variant: variant)
        return .success([])
      }
      guard readLength > 0 else {
        state.findings.append("read of zero bytes")
        return .failure(.deviceNotResponding)
      }
      var bytes: [UInt8] = []
      bytes.reserveCapacity(readLength)
      for index in 0..<readLength {
        let currentRegister =
          index % 2 == 1 && pairedRegister(register) != nil ? pairedRegister(register)! : register
        let levels = Self.inputLevels(state, lines: variant.lineCount, variant: variant)
        let byte = readByte(currentRegister, levels: levels, state: state)
        bytes.append(byte)
        // Reading an input port is what clears its interrupt evidence.
        // In a register-pair read each byte clears the port it came
        // from, in the order it came.
        if registerKind(currentRegister) == .input {
          let port = registerPort(currentRegister)
          if port == 0 {
            state.reference = state.reference & 0xff00 | levels & 0x00ff
          } else {
            state.reference = state.reference & 0x00ff | levels & 0xff00
          }
        }
      }
      return .success(bytes)
    }
  }
}
