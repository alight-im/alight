// A device-level model of the PCF8574/PCF8574A/PCF8575 (DeviceKit.md
// section 20.3): the one latch image, the pins' other side, the INT
// output, power loss and removal, and an oracle. The model speaks the
// `I2CDeviceEndpoint` contract directly; arbitration, acknowledgement
// and clocking belong to the I2C controller's own model.

import I2CBus
import PCF857xGPIO
import Synchronization
import TarwinDeviceKit

/// The simulated chip. Pins are numbered zero upward as the driver
/// numbers them. A written-zero pin is pulled low strongly; a written-one
/// pin is held high only by the weak current source, so the board can
/// pull it low and a read answers the pin rather than the latch. The
/// short accelerator pull-up that sharpens a rising edge is a sub-clock
/// transient and is outside this steady-state model.
///
/// The PCF8575's write data is byte pairs, low byte first: each complete
/// pair overwrites the whole sixteen-line latch. A trailing byte without
/// its pair never reaches the pins and is an oracle finding. Reads are
/// answered low byte first as well; each whole-width group samples the
/// pins and refreshes the interrupt reference. The PCF8574's one-byte
/// width makes every byte such a group. A write also refreshes the
/// reference, because the datasheet's interrupt reset names reads and
/// writes alike. At power-on the reference is the all-high reset image,
/// not whatever the board then drives: a pin already held low asserts INT,
/// exactly as the datasheet writes.
public final class SimulatedPCF857x: I2CDeviceEndpoint, @unchecked Sendable {
  private struct State: Sendable {
    /// What drives each pin from the board's side. A written-one pin reads
    /// this when driven; a written-zero pin is strong enough that driving
    /// high against it is both invisible on the pin and an oracle finding.
    var boardLevels: UInt16 = 0
    var boardDriving: UInt16 = 0
    /// The output latch: one bit per line, set for the weak-high/input
    /// state and clear for the strong-low output state.
    var latch: UInt16 = 0
    /// The pin states when interrupt evidence was last cleared. INT is
    /// low exactly while a pin differs from this reference.
    var reference: UInt16 = 0
    /// Lines currently driven high by the board against a low output.
    /// Tracking the mask keeps one continuing fight from filling the
    /// oracle with a finding for every transaction.
    var contention: UInt16 = 0
    var removed = false
    var powered = true
    var findings: [String] = []
    var transactions: UInt64 = 0
  }
  private let state: Mutex<State>
  /// The chip width being simulated.
  public let variant: PCF857xVariant

  public init(variant: PCF857xVariant = .eight) {
    self.variant = variant
    var initial = State()
    initial.latch = variant.powerOnLatch
    // Power-on interrupt evidence is measured from the all-high reset
    // image even when the board is already pulling a pin low.
    initial.reference = variant.lineMask
    state = Mutex(initial)
  }

  // MARK: The test's side

  public var findings: [String] { state.withLock { $0.findings } }
  public var transactions: UInt64 { state.withLock { $0.transactions } }

  private static func inputLevels(_ state: State, lines: Int) -> UInt16 {
    var levels: UInt16 = 0
    for line in 0..<lines {
      let bit = UInt16(1) << UInt16(line)
      let level: Bool
      if state.latch & bit == 0 {
        // The strong pull-down wins the pin. Driving high against it is
        // contention, not a high input.
        level = false
      } else if state.boardDriving & bit != 0 {
        level = state.boardLevels & bit != 0
      } else {
        // The written-one state is weakly high even when nothing drives
        // the pin; there is no floating-low input on these parts.
        level = true
      }
      if level { levels |= bit }
    }
    return levels
  }

  /// Records new high-against-low fights and forgets them when either
  /// side stops fighting, so a later recurrence is evidence again.
  private static func noteContention(_ state: inout State, variant: PCF857xVariant) {
    let conflict = ~state.latch & variant.lineMask & state.boardDriving & state.boardLevels
    let new = conflict & ~state.contention
    for line in 0..<variant.lineCount where new & UInt16(1) << UInt16(line) != 0 {
      state.findings.append("line \(line) driven high against the expander's low output")
    }
    state.contention = conflict
  }

  /// Whether the chip's open-drain INT output holds the line low: a pin
  /// differs from the reference the last read or write left. The chip
  /// knows no logical direction register; written-one output highs and
  /// inputs are the same electrical state to its interrupt logic.
  public var interruptAsserted: Bool {
    state.withLock { state in
      guard state.powered, !state.removed else { return false }
      let levels = Self.inputLevels(state, lines: variant.lineCount)
      return (levels ^ state.reference) & variant.lineMask != 0
    }
  }

  /// What the chip drives onto a pin, for the board model. False is the
  /// strong pull-down. True is only the weak written-one current source,
  /// not a push-pull high; the board can still pull the pin low.
  public func drivenLevel(line: Int) -> Bool? {
    state.withLock { state in
      guard line >= 0, line < variant.lineCount else { return nil }
      return state.latch & UInt16(1) << UInt16(line) != 0
    }
  }

  /// The board drives or releases a pin. `driving` false leaves a
  /// written-one pin to the chip's weak pull-up.
  public func driveBoard(line: Int, high: Bool, driving: Bool = true) {
    state.withLock { state in
      guard line >= 0, line < variant.lineCount else { return }
      let bit = UInt16(1) << UInt16(line)
      state.boardLevels = high ? state.boardLevels | bit : state.boardLevels & ~bit
      state.boardDriving = driving ? state.boardDriving | bit : state.boardDriving & ~bit
      Self.noteContention(&state, variant: variant)
    }
  }

  /// Power loss: the latch and interrupt reference return to all ones.
  /// What the board drives is still driven, so a low input asserts INT
  /// when power returns exactly as it does at power-on.
  public func losePower() {
    state.withLock { state in
      state.powered = false
      state.latch = variant.powerOnLatch
      state.reference = variant.lineMask
      Self.noteContention(&state, variant: variant)
    }
  }

  public func restorePower() {
    state.withLock { $0.powered = true }
  }

  /// The chip is gone: transactions fail as the bus reports a device
  /// that does not answer.
  public func remove() { state.withLock { $0.removed = true } }

  private func applyWrite(_ bytes: [UInt8], state: inout State) {
    switch variant {
    case .eight:
      // Every acknowledged byte overwrites the one byte-wide latch; the
      // final byte of a multi-byte write is the image that remains.
      if let last = bytes.last { state.latch = UInt16(last) & variant.lineMask }
    case .sixteen:
      // Complete pairs overwrite the sixteen-line latch low byte first.
      // A trailing unpaired byte is acknowledged but never presented.
      var index = 0
      while index + 1 < bytes.count {
        state.latch = UInt16(bytes[index]) | UInt16(bytes[index + 1]) << 8
        index += 2
      }
      if index != bytes.count {
        state.findings.append("a sixteen-line write ended after an unpaired byte")
      }
    }
    // A write resets interrupt evidence at the pins it leaves. This is
    // what makes an unbracketed write able to lose a pin change.
    state.reference = Self.inputLevels(state, lines: variant.lineCount)
    Self.noteContention(&state, variant: variant)
  }

  // MARK: The driver's side

  public func transfer(write: [UInt8], readLength: Int) -> Result<[UInt8], DriverError> {
    state.withLock { state in
      state.transactions &+= 1
      guard !state.removed else { return .failure(.deviceRemoved) }
      guard state.powered else { return .failure(.deviceNotResponding) }
      guard !write.isEmpty || readLength > 0 else {
        state.findings.append("a transaction with no data")
        return .failure(.deviceNotResponding)
      }
      if !write.isEmpty { applyWrite(write, state: &state) }
      guard readLength > 0 else { return .success([]) }

      var bytes: [UInt8] = []
      bytes.reserveCapacity(readLength)
      var index = 0
      while index < readLength {
        // Each whole-width read group samples the pins once. The read
        // pulse is also the interrupt reset, so the reference becomes
        // exactly the levels that group answers.
        let levels = Self.inputLevels(state, lines: variant.lineCount)
        for lane in 0..<variant.byteCount {
          guard index < readLength else { break }
          bytes.append(UInt8(truncatingIfNeeded: levels >> UInt16(lane * 8)))
          index += 1
        }
        state.reference = levels
      }
      return .success(bytes)
    }
  }
}
