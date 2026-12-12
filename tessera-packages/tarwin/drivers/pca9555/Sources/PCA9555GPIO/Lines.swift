// The NXP PCA9555 and its register-compatible family: general-purpose
// lines in ports of eight behind one I2C device address. The chips are
// the simplest of the I2C expanders: byte registers in the one order —
// input, output, polarity inversion, configuration — and, on the chips
// that have one, one open-drain interrupt output. The sixteen-line
// PCA9555, PCA9535 and PCA9539 carry two ports in register pairs; the
// eight-line PCA9554, PCA9534, PCA9538, PCA9556 and PCA9557 carry one.
// The input port registers are read-only answers, the output port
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
/// as this driver serves them. The sixteen-line chips (PCA9555, PCA9535
/// and PCA9539) carry two ports of eight in register pairs: input at 0/1,
/// output at 2/3, polarity inversion at 4/5 and configuration at 6/7. The
/// eight-line chips (PCA9554, PCA9534, PCA9538, PCA9556 and PCA9557)
/// carry one port of eight in the same order at registers 0 through 3.
/// The four-line PCA9536 and PCA9537 carry the low half of that one
/// port: the same four
/// command bytes, lines four and up absent, and the unused upper bits
/// reading their datasheet defaults. All of those geometries have the
/// same pin semantics and no per-pin interrupt enable or edge selection;
/// what differs is which command bytes exist, whether the chip has an INT
/// output at all (the PCA9536, PCA9556 and PCA9557 do not), the power-on
/// register state, and whether an undriven input floats or is held up by
/// the chip. Almost the whole family powers up output latches high and
/// uninverted; the PCA9556/9557 power the latches low and invert pins
/// four through seven. The PCA9555/9554 have the family's original weak
/// pull-ups; their low-power PCA953x counterparts remove them, except
/// the PCA9536 whose fixed weak pull-ups are part of the chip. IO0 of
/// the PCA9556/9557 is open-drain, so a logic-one output latch releases
/// the pin rather than driving it high. A transaction naming a register
/// the chip does not have is never a guess the driver may make.
///
/// The PCAL9555A, PCAL6416A, PCAL9535A and PCAL6408A are the family's
/// agile chips: the same base registers with the same meanings, and a
/// second register map at 40h through 4Fh — output drive strength, input
/// latch, pull-up/pull-down enable and selection, interrupt mask,
/// interrupt status and output port configuration. The sixteen-line
/// PCAL9555A, PCAL6416A and PCAL9535A have the same extended addresses;
/// the eight-line PCAL6408A packs the same per-port features at 42h
/// through 46h because it has one port. PCAL9535A has the PCAL6416A's
/// sixteen-line addresses without the voltage translation. Two of the
/// agile differences matter to every transfer the driver makes. The
/// interrupt mask powers up with every pin masked, so a chip served as a
/// plain PCA9555 would never interrupt at all: the mask is the driver's
/// own machine here, programmed exactly from its claims. And the
/// PCAL9555A powers up with a weak pull-up resistor enabled on every pin,
/// so an undriven input reads high rather than floating low; the
/// translating PCAL6408A/6416A and the low-power PCAL9535A power up with
/// those resistors disconnected. The input latch is left at its power-on
/// disabled state: a latched input register answers the value that initiated an interrupt
/// rather than the pin, and the family's level triggers and `read` are
/// the pin as it is now, so the diff machine's documented truths are the
/// unlatched machine's on every variant alike.
public enum PCA9555Variant: Equatable, Sendable {
  /// Sixteen lines in two ports with the family's fixed weak pull-ups:
  /// PCA9555.
  case sixteen
  /// Sixteen lines in two ports whose inputs float: the low-power
  /// PCA9535 and PCA9539.
  case sixteenFloating
  /// Eight lines in one port with the family's fixed weak pull-ups:
  /// PCA9554.
  case eight
  /// Eight lines in one port whose inputs float: the low-power PCA9534
  /// and PCA9538.
  case eightFloating
  /// Eight lines in one port with no interrupt output and an open-drain
  /// first output: PCA9556 and PCA9557. These chips also power up with
  /// their output latches low and inversion set on pins four through
  /// seven, unlike the rest of the one-port geometry.
  case eightOpenDrain
  /// Four floating inputs in the low half of one port: PCA9537.
  case four
  /// Four inputs with fixed weak pull-ups in the low half of one port:
  /// PCA9536. This chip has no interrupt output.
  case fourPulledUp
  /// Sixteen lines in two ports with the agile register map and power-on
  /// pull-ups: PCAL9555A.
  case pcalSixteen
  /// Sixteen lines in two ports with the translating agile register map:
  /// PCAL6416A. Its programmable pulls power up disconnected.
  case pcalTranslatingSixteen
  /// Sixteen lines in two ports with the low-power agile register map:
  /// PCAL9535A. Its programmable pulls power up disconnected.
  case pcal9535
  /// Eight lines in one port with the translating agile register map:
  /// PCAL6408A. Its programmable pulls power up disconnected.
  case pcalTranslatingEight

  /// Every geometry the driver serves, for matching and evidence.
  public static let served: [PCA9555Variant] = [
    .sixteen, .sixteenFloating, .eight, .eightFloating, .eightOpenDrain, .four, .fourPulledUp,
    .pcalSixteen, .pcalTranslatingSixteen, .pcal9535, .pcalTranslatingEight,
  ]

  public var lineCount: Int {
    switch self {
    case .sixteen, .sixteenFloating: return 16
    case .eight, .eightFloating, .eightOpenDrain, .pcalTranslatingEight: return 8
    case .four, .fourPulledUp: return 4
    case .pcalSixteen, .pcalTranslatingSixteen, .pcal9535: return 16
    }
  }

  public var portCount: Int {
    switch self {
    case .sixteen, .sixteenFloating: return 2
    case .eight, .eightFloating, .eightOpenDrain, .four, .fourPulledUp, .pcalTranslatingEight:
      return 1
    case .pcalSixteen, .pcalTranslatingSixteen, .pcal9535: return 2
    }
  }

  /// The command byte of `port`'s input register.
  public func inputRegister(_ port: Int) -> UInt8 {
    switch self {
    case .sixteen, .sixteenFloating, .pcalSixteen, .pcalTranslatingSixteen, .pcal9535:
      return UInt8(port)
    case .eight, .eightFloating, .eightOpenDrain, .four, .fourPulledUp, .pcalTranslatingEight:
      return 0
    }
  }

  /// The command byte of `port`'s output register.
  public func outputRegister(_ port: Int) -> UInt8 {
    switch self {
    case .sixteen, .sixteenFloating, .pcalSixteen, .pcalTranslatingSixteen, .pcal9535:
      return UInt8(2 + port)
    case .eight, .eightFloating, .eightOpenDrain, .four, .fourPulledUp, .pcalTranslatingEight:
      return 1
    }
  }

  /// The command byte of `port`'s polarity-inversion register.
  public func polarityRegister(_ port: Int) -> UInt8 {
    switch self {
    case .sixteen, .sixteenFloating, .pcalSixteen, .pcalTranslatingSixteen, .pcal9535:
      return UInt8(4 + port)
    case .eight, .eightFloating, .eightOpenDrain, .four, .fourPulledUp, .pcalTranslatingEight:
      return 2
    }
  }

  /// The command byte of `port`'s configuration register.
  public func configurationRegister(_ port: Int) -> UInt8 {
    switch self {
    case .sixteen, .sixteenFloating, .pcalSixteen, .pcalTranslatingSixteen, .pcal9535:
      return UInt8(6 + port)
    case .eight, .eightFloating, .eightOpenDrain, .four, .fourPulledUp, .pcalTranslatingEight:
      return 3
    }
  }

  /// Whether the chip has the agile register map: input latch, pulls,
  /// interrupt mask and status, drive strength and output configuration.
  /// The three PCAL geometries do, and the mask is the part the driver
  /// programs.
  public var hasInterruptMask: Bool {
    switch self {
    case .sixteen, .sixteenFloating, .eight, .eightFloating, .eightOpenDrain, .four,
      .fourPulledUp:
      return false
    case .pcalSixteen, .pcalTranslatingSixteen, .pcal9535, .pcalTranslatingEight: return true
    }
  }

  // The agile register command bytes below are the three chips'
  // datasheets' command tables. They exist only on a variant whose
  // `hasInterruptMask` holds; the driver never names them on another chip.

  /// The command byte of `port`'s input latch register: 44h and 45h on
  /// a sixteen-line agile chip, 42h on the one-port PCAL6408A.
  public func inputLatchRegister(_ port: Int) -> UInt8 {
    portCount == 1 ? 0x42 : UInt8(0x44 + port)
  }
  /// The command byte of `port`'s pull-up/pull-down enable register:
  /// 46h and 47h on sixteen lines, 43h on the one-port chip.
  public func pullEnableRegister(_ port: Int) -> UInt8 {
    portCount == 1 ? 0x43 : UInt8(0x46 + port)
  }
  /// The command byte of `port`'s pull-up/pull-down selection register:
  /// 48h and 49h on sixteen lines, 44h on the one-port chip.
  public func pullSelectRegister(_ port: Int) -> UInt8 {
    portCount == 1 ? 0x44 : UInt8(0x48 + port)
  }
  /// The command byte of `port`'s interrupt mask register: 4Ah and 4Bh
  /// on sixteen lines, 45h on the one-port chip. A set bit masks the
  /// pin's interrupt; the registers power up all set.
  public func interruptMaskRegister(_ port: Int) -> UInt8 {
    portCount == 1 ? 0x45 : UInt8(0x4a + port)
  }
  /// The command byte of `port`'s interrupt status register: 4Ch and
  /// 4Dh on sixteen lines, 46h on the one-port chip. Read-only.
  public func interruptStatusRegister(_ port: Int) -> UInt8 {
    portCount == 1 ? 0x46 : UInt8(0x4c + port)
  }
  /// The command byte of the output port configuration register (4Fh).
  public var outputConfigurationRegister: UInt8 { 0x4f }
  /// The command byte of output drive strength register `index` at 40h
  /// and onward: four registers on sixteen lines, two on eight.
  public func driveStrengthRegister(_ index: Int) -> UInt8 { UInt8(0x40 + index) }
  /// How many output drive strength registers the agile chip has.
  public var driveStrengthRegisterCount: Int { portCount * 2 }

  /// The output latches a power-on reset leaves. Almost the whole family
  /// powers them high; the PCA9556/9557 power them low.
  public var powerOnOutputs: (UInt8, UInt8) {
    switch self {
    case .eightOpenDrain: return (0, 0)
    case .sixteen, .sixteenFloating, .eight, .eightFloating, .four, .fourPulledUp, .pcalSixteen,
      .pcalTranslatingSixteen, .pcal9535, .pcalTranslatingEight:
      return (0xff, 0xff)
    }
  }

  /// The polarity-inversion image a power-on reset leaves. Almost the
  /// whole family powers up uninverted; the PCA9556/9557 power up with
  /// pins four through seven inverted.
  public var powerOnPolarity: (UInt8, UInt8) {
    switch self {
    case .eightOpenDrain: return (0xf0, 0)
    case .sixteen, .sixteenFloating, .eight, .eightFloating, .four, .fourPulledUp, .pcalSixteen,
      .pcalTranslatingSixteen, .pcal9535, .pcalTranslatingEight:
      return (0, 0)
    }
  }

  /// Whether line zero's output stage is open-drain rather than
  /// push-pull: PCA9556/9557 only. A logic-one latch releases that pin
  /// instead of driving it high.
  public var firstOutputIsOpenDrain: Bool {
    switch self {
    case .eightOpenDrain: return true
    case .sixteen, .sixteenFloating, .eight, .eightFloating, .four, .fourPulledUp, .pcalSixteen,
      .pcalTranslatingSixteen, .pcal9535, .pcalTranslatingEight:
      return false
    }
  }

  /// Whether polarity inversion is gated by the configuration register.
  /// The plain chips invert the Input port data they are handed, whose
  /// pins may be outputs as well as inputs; every supported agile chip's
  /// datasheet instead limits inversion to pins configured as inputs.
  public var polarityInversionIsInputOnly: Bool { hasInterruptMask }

  /// Whether the chip has an open-drain interrupt output. The PCA9536,
  /// PCA9556 and PCA9557 do not: their pins are still GPIOs, but no input
  /// change can ever assert a line for the driver to serve.
  public var hasInterruptOutput: Bool {
    switch self {
    case .fourPulledUp, .eightOpenDrain: return false
    case .sixteen, .sixteenFloating, .eight, .eightFloating, .four, .pcalSixteen,
      .pcalTranslatingSixteen, .pcal9535, .pcalTranslatingEight:
      return true
    }
  }

  /// Whether an undriven input pin is pulled up by the chip itself. The
  /// PCA9555/9554 keep the family's original fixed weak pull-ups, the
  /// PCA9536 has its own fixed weak pull-ups, and the PCAL9555A powers up
  /// with every pin's programmable weak pull-up enabled. Their low-power
  /// and translating counterparts leave a floating pin to whatever weakly
  /// holds it.
  public var pullsInputsUp: Bool {
    switch self {
    case .sixteenFloating, .eightFloating, .eightOpenDrain, .four, .pcalTranslatingSixteen,
      .pcal9535, .pcalTranslatingEight:
      return false
    case .sixteen, .eight, .fourPulledUp, .pcalSixteen: return true
    }
  }

  /// The compatible strings firmware describes each chip with. Only the
  /// chips whose geometry the maker's datasheet pins down exactly are
  /// served: further register-compatible names are not guessed.
  public var compatibleNames: [String] {
    switch self {
    case .sixteen: return ["nxp,pca9555"]
    case .sixteenFloating: return ["nxp,pca9535", "nxp,pca9539"]
    case .eight: return ["nxp,pca9554"]
    case .eightFloating: return ["nxp,pca9534", "nxp,pca9538"]
    case .eightOpenDrain: return ["nxp,pca9556", "nxp,pca9557"]
    case .four: return ["nxp,pca9537"]
    case .fourPulledUp: return ["nxp,pca9536"]
    case .pcalSixteen: return ["nxp,pcal9555a"]
    case .pcalTranslatingSixteen: return ["nxp,pcal6416"]
    case .pcal9535: return ["nxp,pcal9535"]
    case .pcalTranslatingEight: return ["nxp,pcal6408"]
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
  /// Input-port samples taken. A sample is one bus transaction: a
  /// one-port byte or the sixteen-line input pair.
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
  /// The interrupt mask image of an agile chip: a set bit masks the
  /// pin's interrupt. The registers power up all set, and the driver
  /// keeps a pin's bit clear exactly while the pin has a claim, so the
  /// chip's INT can assert only for a line somebody is listening to.
  /// The image is meaningless on a chip without the agile registers.
  private var interruptMask: (UInt8, UInt8) = (0xff, 0xff)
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
  /// the driver's. Nothing a pin can see is written here; on an agile
  /// chip the interrupt mask, which is the driver's own machine, is
  /// rewritten all-masked so a replaced driver's unmasked pins do not
  /// leak into this one.
  public init(
    device: any I2CDeviceEndpoint, interrupts: Bool, variant: PCA9555Variant = .sixteen
  ) throws(DriverError) {
    self.device = device
    self.interrupts = interrupts
    self.variant = variant
    claims = [Claim?](repeating: nil, count: variant.lineCount)
    if variant.portCount > 1 {
      polarity = try readRegisterPair(variant.polarityRegister(0))
      outputs = try readRegisterPair(variant.outputRegister(0))
      directions = try readRegisterPair(variant.configurationRegister(0))
    } else {
      polarity = (try readRegister(variant.polarityRegister(0)), 0)
      outputs = (try readRegister(variant.outputRegister(0)), 0xff)
      directions = (try readRegister(variant.configurationRegister(0)), 0xff)
    }
    if variant.hasInterruptMask {
      // The mask powers up all set, which is also the all-unclaimed
      // image, so on an untouched chip these writes change nothing.
      // What they are for is restart transparency: the driver this one
      // replaces may have unmasked pins, and the mask is this driver's
      // own machine rather than anything firmware or a pin can see.
      if variant.portCount > 1 {
        try writeRegisterPair(
          variant.interruptMaskRegister(0), interruptMask.0, interruptMask.1)
      } else {
        try writeRegister(variant.interruptMaskRegister(0), interruptMask.0)
      }
    }
    let sampled = try sample()
    snapshot = sampled
  }

  // MARK: Bus transactions

  /// One register read: the command byte, then one byte in after the
  /// repeated start. Sixteen-line chips can answer a whole register pair
  /// in one transaction, but single bytes are what line operations need:
  /// a write names exactly the register being changed, never a neighbor
  /// whose image merely happens to be known.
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

  /// Both bytes of a sixteen-line chip's register pair in one
  /// transaction. The pair alternates after the first byte exactly as
  /// the datasheet writes; starting at the even register serves port
  /// zero first and port one second.
  private func readRegisterPair(_ register: UInt8) throws(DriverError) -> (UInt8, UInt8) {
    let answer = device.transfer(write: [register], readLength: 2)
    switch answer {
    case .failure(let error): throw error
    case .success(let bytes):
      guard bytes.count == 2 else {
        throw .hardware(UInt32(bytes.count), "the expander's pair answer is short")
      }
      return (bytes[0], bytes[1])
    }
  }

  private func writeRegisterPair(
    _ register: UInt8, _ low: UInt8, _ high: UInt8
  ) throws(DriverError) {
    switch device.transfer(write: [register, low, high], readLength: 0) {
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

  /// Reads the input ports the chip has — one transaction either way:
  /// the single byte of a one-port chip or the sixteen-line chip's
  /// input pair. This is the only input read anywhere in the driver, so
  /// interrupt evidence is never cleared outside the diffing.
  private mutating func sample() throws(DriverError) -> UInt16 {
    counters.samples &+= 1
    guard variant.portCount > 1 else { return UInt16(try readRegister(variant.inputRegister(0))) }
    let (low, high) = try readRegisterPair(variant.inputRegister(0))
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

  /// Claims the line's interrupt. On a plain chip nothing is written —
  /// it has no per-line interrupt control — so the claim is entirely
  /// the driver's diffing. On an agile chip the pin's mask bit is
  /// cleared, because the mask powers up all set and a masked pin
  /// cannot assert INT at all; the write is the claim, exactly, and a
  /// pin nobody claims never interrupts. The token names this claim in
  /// the calls that follow.
  public mutating func claim(line: Int, trigger: GPIOTrigger) throws(DriverError) -> UInt64 {
    let (port, pin) = try bit(line)
    guard variant.hasInterruptOutput else {
      throw .unsupported("the expander has no interrupt output")
    }
    guard interrupts else { throw .unsupported("the expander's INT reaches no driver") }
    guard direction(port) & pin != 0 else { throw .invalidRequest("line \(line) is an output") }
    guard claims[line] == nil else {
      throw .invalidRequest("line \(line) already has an interrupt")
    }
    if variant.hasInterruptMask {
      var mask = port == 0 ? interruptMask.0 : interruptMask.1
      mask &= ~pin
      try writeRegister(variant.interruptMaskRegister(port), mask)
      if port == 0 { interruptMask.0 = mask } else { interruptMask.1 = mask }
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
    guard claims[line] != nil else { return }
    if variant.hasInterruptMask {
      let (port, pin) = try bit(line)
      var mask = port == 0 ? interruptMask.0 : interruptMask.1
      mask |= pin
      try writeRegister(variant.interruptMaskRegister(port), mask)
      if port == 0 { interruptMask.0 = mask } else { interruptMask.1 = mask }
    }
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
    if variant.portCount > 1 {
      try writeRegisterPair(variant.polarityRegister(0), polarity.0, polarity.1)
      try writeRegisterPair(variant.outputRegister(0), outputs.0, outputs.1)
      try writeRegisterPair(variant.configurationRegister(0), directions.0, directions.1)
    } else {
      try writeRegister(variant.polarityRegister(0), polarity.0)
      try writeRegister(variant.outputRegister(0), outputs.0)
      try writeRegister(variant.configurationRegister(0), directions.0)
    }
    if variant.hasInterruptMask {
      // Power returns the mask to all set; the claims the driver still
      // holds must be able to interrupt again, exactly as before the
      // loss.
      if variant.portCount > 1 {
        try writeRegisterPair(
          variant.interruptMaskRegister(0), interruptMask.0, interruptMask.1)
      } else {
        try writeRegister(variant.interruptMaskRegister(0), interruptMask.0)
      }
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
