// The NXP PCA9555 and its register-compatible family: general-purpose
// lines in ports of eight behind one I2C device address. The chips are
// the simplest of the I2C expanders: byte registers in the one order —
// input, output, polarity inversion, configuration — and one open-drain
// interrupt output. The sixteen-line PCA9555 and PCA9535 carry two ports
// in register pairs; the eight-line PCA9554, PCA9534 and PCA9538 carry
// one. The input port registers are read-only answers, the output port
// registers drive the pins configured as outputs, the polarity-inversion
// registers flip what an input reads as, and the configuration registers
// choose input or output per pin. There is no per-pin interrupt enable
// and no edge selection: any change of an input pin asserts INT, and INT
// clears when the input port is read or the pin returns to what it was.
//
// What the GPIO family asks of a line — edges of one direction, levels,
// masking until a driver completes — is therefore software evidence here:
// the driver keeps a snapshot of the input ports and diffs every new
// sample against it. Two hardware truths follow and are documented rather
// than hidden. An edge that rises and falls inside the interval between
// two samples is invisible, because the chip latches nothing per pin. And
// every read of an input port is part of the interrupt machine, because
// the read is what clears INT: a consumer asking a line's level is served
// from the same sample the interrupt diffing sees, never from a private
// read that would clear evidence the diffing has not taken.

import GPIOBus
import I2CBus
import TarwinDeviceKit

/// The register geometries of the PCA953x/PCA955x expander family as far
/// as this driver serves them. The sixteen-line chips (PCA9555, PCA9535)
/// carry two ports of eight in register pairs: input at 0/1, output at
/// 2/3, polarity inversion at 4/5 and configuration at 6/7. The
/// eight-line chips (PCA9554, PCA9534, PCA9538) carry one port of eight
/// in the same order at registers 0 through 3. Both geometries have the
/// same pin semantics, the same power-on state (all pins inputs, output
/// latches high, no inversion) and the same change-only interrupt output
/// with no per-pin enable and no edge selection; what differs is only
/// which command bytes exist, so a transaction naming a register the
/// chip does not have is never a guess the driver may make.
public enum PCA9555Variant: Equatable, Sendable {
  /// Sixteen lines in two ports: PCA9555 and PCA9535.
  case sixteen
  /// Eight lines in one port: PCA9554, PCA9534 and PCA9538.
  case eight

  public var lineCount: Int {
    switch self {
    case .sixteen: return 16
    case .eight: return 8
    }
  }

  public var portCount: Int {
    switch self {
    case .sixteen: return 2
    case .eight: return 1
    }
  }

  /// The command byte of `port`'s input register.
  public func inputRegister(_ port: Int) -> UInt8 {
    switch self {
    case .sixteen: return UInt8(port)
    case .eight: return 0
    }
  }

  /// The command byte of `port`'s output register.
  public func outputRegister(_ port: Int) -> UInt8 {
    switch self {
    case .sixteen: return UInt8(2 + port)
    case .eight: return 1
    }
  }

  /// The command byte of `port`'s polarity-inversion register.
  public func polarityRegister(_ port: Int) -> UInt8 {
    switch self {
    case .sixteen: return UInt8(4 + port)
    case .eight: return 2
    }
  }

  /// The command byte of `port`'s configuration register.
  public func configurationRegister(_ port: Int) -> UInt8 {
    switch self {
    case .sixteen: return UInt8(6 + port)
    case .eight: return 3
    }
  }

  /// The compatible strings firmware describes each chip with.
  public var compatibleNames: [String] {
    switch self {
    case .sixteen: return ["nxp,pca9555", "nxp,pca9535"]
    case .eight: return ["nxp,pca9554", "nxp,pca9534", "nxp,pca9538"]
    }
  }
}

/// A notification owed to the driver of a device on a line.
public struct PCA9555Notification: Equatable, Sendable {
  public let line: Int
  public let port: UInt64
  public let key: UInt64
}

public struct PCA9555Counters: Equatable, Sendable {
  /// Input-port samples taken. A sample is one bus transaction per port
  /// the chip has.
  public var samples: UInt64 = 0
  /// Notifications owed to lines' drivers.
  public var notifications: UInt64 = 0
  /// Lines that interrupted with nobody bound to them.
  public var strays: UInt64 = 0
  /// Samples whose diff named no claimed line. The chip fires INT for any
  /// input whether or not a driver asked, so floating firmware inputs land
  /// here rather than in a driver.
  public var unclaimed: UInt64 = 0
}

public struct PCA9555Lines: Sendable {
  /// The chip's register geometry: which command bytes exist and how
  /// many lines the family implementation publishes.
  public let variant: PCA9555Variant
  /// The lines this chip has. Bit positions above this count never
  /// exist in a sample, a direction or an output image.
  public var lineCount: Int { variant.lineCount }

  struct Claim: Equatable, Sendable {
    let generation: UInt64
    let trigger: GPIOTrigger
    var binding: (port: UInt64, key: UInt64)?
    /// Notified and not completed: the line is masked in software.
    var pending = false
    /// An edge of the trigger's kind seen while the line was masked.
    var latchedEdge = false

    static func == (left: Claim, right: Claim) -> Bool {
      left.generation == right.generation && left.trigger == right.trigger
        && left.pending == right.pending && left.latchedEdge == right.latchedEdge
        && left.binding?.port == right.binding?.port && left.binding?.key == right.binding?.key
    }
  }

  private let device: any I2CDeviceEndpoint
  /// Whether the chip's INT output reaches the driver.
  private let interrupts: Bool
  /// Per-port byte images of what the driver programmed or read back:
  /// output levels, inversion and directions. Bit n of each pair is line
  /// 8p+n of port p.
  private var outputs: (UInt8, UInt8) = (0, 0)
  private var polarity: (UInt8, UInt8) = (0, 0)
  /// A set bit is an input; the chip powers up all-input.
  private var directions: (UInt8, UInt8) = (0xff, 0xff)
  /// The last input sample, one bit per line, bit 0 line 0.
  private var snapshot: UInt16 = 0
  private var claims: [Claim?]
  private var generation: UInt64 = 0
  /// Notifications taken out of samples but not yet delivered by the bus.
  private var outbox: [PCA9555Notification] = []
  public private(set) var counters = PCA9555Counters()

  /// Reads the registers firmware or the reset left. Directions, output
  /// levels and inversion are taken as found: a line firmware drives may
  /// be holding something up, and inversion is the board's evidence, not
  /// the driver's. Nothing is written here.
  public init(
    device: any I2CDeviceEndpoint, interrupts: Bool, variant: PCA9555Variant = .sixteen
  ) throws(DriverError) {
    self.device = device
    self.interrupts = interrupts
    self.variant = variant
    claims = [Claim?](repeating: nil, count: variant.lineCount)
    polarity = (try readRegister(variant.polarityRegister(0)), 0)
    outputs = (try readRegister(variant.outputRegister(0)), 0)
    directions = (try readRegister(variant.configurationRegister(0)), 0)
    if variant.portCount > 1 {
      polarity.1 = try readRegister(variant.polarityRegister(1))
      outputs.1 = try readRegister(variant.outputRegister(1))
      directions.1 = try readRegister(variant.configurationRegister(1))
    } else {
      // The absent port stays all-input with the power-on output latch,
      // so the images' meaning is uniform whatever the geometry.
      polarity.1 = 0
      outputs.1 = 0xff
      directions.1 = 0xff
    }
    let sampled = try sample()
    snapshot = sampled
  }

  // MARK: Bus transactions

  /// One register read: the command byte, then one byte in after the
  /// repeated start. The chip answers a longer read with the same register
  /// because it has no auto-increment, so every register is its own
  /// transaction.
  private func readRegister(_ register: UInt8) throws(DriverError) -> UInt8 {
    let answer = device.transfer(write: [register], readLength: 1)
    switch answer {
    case .failure(let error): throw error
    case .success(let bytes):
      guard bytes.count == 1 else {
        throw .hardware(UInt32(bytes.count), "the expander's answer is short")
      }
      return bytes[0]
    }
  }

  private func writeRegister(_ register: UInt8, _ value: UInt8) throws(DriverError) {
    switch device.transfer(write: [register, value], readLength: 0) {
    case .failure(let error): throw error
    case .success: return
    }
  }

  private func bit(_ line: Int) throws(DriverError) -> (port: Int, pin: UInt8) {
    guard line >= 0, line < lineCount else {
      throw .invalidRequest("controller has no line \(line)")
    }
    return (line / 8, 1 << UInt8(line % 8))
  }

  private func direction(_ port: Int) -> UInt8 { port == 0 ? directions.0 : directions.1 }
  private func output(_ port: Int) -> UInt8 { port == 0 ? outputs.0 : outputs.1 }

  // MARK: Sampling

  /// Reads the input ports the chip has — one transaction for an
  /// eight-line chip, two for sixteen. This is the only input read
  /// anywhere in the driver, so interrupt evidence is never cleared
  /// outside the diffing.
  private mutating func sample() throws(DriverError) -> UInt16 {
    counters.samples &+= 1
    let low = try readRegister(variant.inputRegister(0))
    guard variant.portCount > 1 else { return UInt16(low) }
    let high = try readRegister(variant.inputRegister(1))
    return UInt16(low) | UInt16(high) << 8
  }

  private static func matches(_ trigger: GPIOTrigger, rose: Bool, fell: Bool, level: Bool) -> Bool
  {
    switch trigger {
    case .risingEdge: return rose
    case .fallingEdge: return fell
    case .bothEdges: return rose || fell
    case .levelHigh: return level
    case .levelLow: return !level
    }
  }

  /// Diffs one fresh sample against the snapshot and accounts every
  /// claimed line: unmasked lines whose evidence holds become pending and
  /// owe a notification, masked lines latch their edges for completion.
  private mutating func diff(_ fresh: UInt16) {
    let changed = snapshot ^ fresh
    snapshot = fresh
    var anyClaimed = false
    for line in 0..<lineCount {
      guard var claim = claims[line] else { continue }
      let bit = UInt16(1) << UInt16(line)
      let rose = changed & bit != 0 && fresh & bit != 0
      let fell = changed & bit != 0 && fresh & bit == 0
      let level = fresh & bit != 0
      guard Self.matches(claim.trigger, rose: rose, fell: fell, level: level) else {
        claims[line] = claim
        continue
      }
      anyClaimed = true
      if claim.pending {
        if rose || fell { claim.latchedEdge = true }
        claims[line] = claim
        continue
      }
      guard let binding = claim.binding else {
        counters.strays &+= 1
        claims[line] = claim
        continue
      }
      claim.pending = true
      claims[line] = claim
      counters.notifications &+= 1
      outbox.append(PCA9555Notification(line: line, port: binding.port, key: binding.key))
    }
    if !anyClaimed { counters.unclaimed &+= 1 }
  }

  /// Samples the input ports and diffs. Every operation that reads the
  /// pins goes through here.
  private mutating func serviceSample() throws(DriverError) {
    let fresh = try sample()
    diff(fresh)
  }

  // MARK: Lines

  public mutating func configure(line: Int, _ wanted: GPIODirection) throws(DriverError) {
    let (port, pin) = try bit(line)
    var config = direction(port)
    switch wanted {
    case .input:
      guard config & pin == 0 else { return }
      config |= pin
      try writeRegister(variant.configurationRegister(port), config)
    case .output(let high):
      guard claims[line] == nil else {
        throw .invalidRequest("line \(line) has an interrupt and stays an input")
      }
      // The level is written before the direction, so the pin never shows
      // the opposite level for the time between two transactions.
      var levels = output(port)
      levels = high ? levels | pin : levels & ~pin
      try writeRegister(variant.outputRegister(port), levels)
      if port == 0 { outputs.0 = levels } else { outputs.1 = levels }
      guard config & pin != 0 else { return }
      config &= ~pin
      try writeRegister(variant.configurationRegister(port), config)
    }
    if port == 0 { directions.0 = config } else { directions.1 = config }
  }

  /// The level on the line. The read samples both ports and diffs them:
  /// on this chip every input read clears interrupt evidence, so the
  /// diffing must see exactly what the read saw.
  public mutating func level(line: Int) throws(DriverError) -> Bool {
    _ = try bit(line)
    try serviceSample()
    return snapshot & UInt16(1) << UInt16(line) != 0
  }

  public mutating func drive(line: Int, high: Bool) throws(DriverError) {
    let (port, pin) = try bit(line)
    guard direction(port) & pin == 0 else { throw .invalidRequest("line \(line) is an input") }
    var levels = output(port)
    levels = high ? levels | pin : levels & ~pin
    try writeRegister(variant.outputRegister(port), levels)
    if port == 0 { outputs.0 = levels } else { outputs.1 = levels }
  }

  // MARK: Interrupts

  /// Claims the line's interrupt. Nothing is written to the chip — it has
  /// no per-line interrupt control — so the claim is entirely the driver's
  /// diffing. The token names this claim in the calls that follow.
  public mutating func claim(line: Int, trigger: GPIOTrigger) throws(DriverError) -> UInt64 {
    let (port, pin) = try bit(line)
    guard interrupts else { throw .unsupported("the expander's INT reaches no driver") }
    guard direction(port) & pin != 0 else { throw .invalidRequest("line \(line) is an output") }
    guard claims[line] == nil else {
      throw .invalidRequest("line \(line) already has an interrupt")
    }
    generation &+= 1
    claims[line] = Claim(generation: generation, trigger: trigger)
    return generation
  }

  private func claimed(_ line: Int, _ token: UInt64) throws(DriverError) -> Claim {
    guard line >= 0, line < lineCount, let claim = claims[line],
      claim.generation == token
    else {
      throw .invalidRequest("line \(line)'s interrupt was released")
    }
    return claim
  }

  /// Binds the claim to its port and key. The first diff whose evidence
  /// holds after this owes a notification; a level that already holds is
  /// not a change, so binding does not notify by itself.
  public mutating func bind(
    line: Int, token: UInt64, port: UInt64, key: UInt64
  ) throws(DriverError) {
    var claim = try claimed(line, token)
    guard claim.binding == nil else { throw .invalidRequest("interrupt is already bound") }
    claim.binding = (port, key)
    claims[line] = claim
  }

  /// The line's driver has served its device. A level of the trigger's
  /// polarity that still holds notifies again at once, as the contract
  /// asks; the chip cannot re-latch it, so the line is sampled and diffed
  /// here rather than left to a following interrupt that may never come.
  /// An edge latched while the line was masked notifies the same way.
  public mutating func complete(line: Int, token: UInt64) throws(DriverError) {
    var claim = try claimed(line, token)
    guard claim.pending else { throw .invalidRequest("interrupt has no pending delivery") }
    claim.pending = false
    let latched = claim.latchedEdge
    claim.latchedEdge = false
    claims[line] = claim
    // The sample doubles as the re-evaluation: level evidence is the
    // freshest it can be, and any edge since the last sample diffs out.
    try serviceSample()
    guard let current = claims[line], !current.pending else { return }
    if latched, let binding = current.binding {
      claims[line]?.pending = true
      counters.notifications &+= 1
      outbox.append(PCA9555Notification(line: line, port: binding.port, key: binding.key))
    }
  }

  public mutating func release(line: Int) throws(DriverError) {
    guard line >= 0, line < lineCount else { return }
    claims[line] = nil
  }

  /// The expander's INT was delivered. The input ports are sampled and
  /// diffed, which is also what clears the chip's INT line.
  public mutating func service() throws(DriverError) {
    try serviceSample()
  }

  /// Notifications the samples owe, in the order the evidence came.
  /// The bus drains them after every operation because a consumer's own
  /// read can be the sample a diff was waiting for.
  public mutating func takeNotifications() -> [PCA9555Notification] {
    let owed = outbox
    outbox.removeAll(keepingCapacity: false)
    return owed
  }

  /// Suspend evidence: nothing is written, because the chip has nothing
  /// that silences it. The bus simply stops serving while suspended.
  public mutating func quiesce() throws(DriverError) {}

  /// Programs the registers again after the chip may have lost power,
  /// then samples and diffs: lines whose evidence changed while the
  /// driver was away surface exactly as if the change had just happened.
  public mutating func restore() throws(DriverError) {
    try writeRegister(variant.polarityRegister(0), polarity.0)
    try writeRegister(variant.outputRegister(0), outputs.0)
    try writeRegister(variant.configurationRegister(0), directions.0)
    if variant.portCount > 1 {
      try writeRegister(variant.polarityRegister(1), polarity.1)
      try writeRegister(variant.outputRegister(1), outputs.1)
      try writeRegister(variant.configurationRegister(1), directions.1)
    }
    try serviceSample()
  }

  public var summary: String {
    func bits(_ value: UInt8) -> String {
      let text = String(value, radix: 2)
      return String(repeating: "0", count: 8 - text.count) + text
    }
    return "outputs \(bits(outputs.0)) \(bits(outputs.1))"
      + ", inputs \(bits(directions.0)) \(bits(directions.1))"
      + ", claimed \(claims.count { $0 != nil })"
      + ", samples \(counters.samples), notifications \(counters.notifications)"
      + ", strays \(counters.strays), unclaimed \(counters.unclaimed)"
  }
}
