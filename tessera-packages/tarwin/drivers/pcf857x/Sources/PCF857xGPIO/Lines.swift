// The NXP PCF8574, PCF8574A and PCF8575: quasi-bidirectional
// general-purpose lines behind one I2C device address. There is no
// command byte and no direction register. Writing zero turns a pin's
// strong pull-down on; writing one turns it off and leaves the pin held
// high only by the weak current source, which is also the state an input
// must be left in. A read answers the pins as they are, never the latch.
//
// The interrupt machine is equally spare: any edge of a written-one pin
// asserts the open-drain INT output, and the pin returning to its earlier
// level, a read, or a write clears it. What the GPIO family asks of a
// line — edges of one direction, levels, masking until a driver completes
// — is therefore software evidence over snapshots. Because a write clears
// interrupt evidence too, every latch write here is bracketed by samples:
// one before it, so evidence cannot vanish untaken, and one after a
// repeated start, so the snapshot is the pins the write actually produced.

import GPIOBus
import I2CBus
import TarwinDeviceKit

/// The two widths of the PCF857x family as this driver serves them. The
/// PCF8574 and PCF8574A have eight lines; the A part's different slave
/// addresses are outside the driver because the bus endpoint is already
/// scoped to the one device. The PCF8575 has sixteen lines in two byte
/// lanes, low byte first.
public enum PCF857xVariant: Equatable, Sendable {
  /// Eight quasi-bidirectional lines: PCF8574 and PCF8574A.
  case eight
  /// Sixteen quasi-bidirectional lines: PCF8575.
  case sixteen

  /// Every geometry the driver serves, for matching and evidence.
  public static let served: [PCF857xVariant] = [.eight, .sixteen]

  public var lineCount: Int {
    switch self {
    case .eight: return 8
    case .sixteen: return 16
    }
  }

  /// The width of one whole-port transfer in data bytes.
  public var byteCount: Int { lineCount / 8 }

  /// The lines the chip has, as a bit mask.
  public var lineMask: UInt16 {
    lineCount == 8 ? 0x00ff : 0xffff
  }

  /// The latch after power-on reset: every pin written one, so every
  /// pin is weakly high and can be used as an input.
  public var powerOnLatch: UInt16 { lineMask }

  /// The compatible strings firmware describes each chip with.
  public var compatibleNames: [String] {
    switch self {
    case .eight: return ["nxp,pcf8574", "nxp,pcf8574a"]
    case .sixteen: return ["nxp,pcf8575"]
    }
  }
}

/// A notification owed to the driver of a device on a line.
public struct PCF857xNotification: Equatable, Sendable {
  public let line: Int
  public let port: UInt64
  public let key: UInt64
}

public struct PCF857xCounters: Equatable, Sendable {
  /// Pin samples taken. A sample is one whole-port read, whether it is
  /// a read-only transfer or the read half of a write's repeated start.
  public var samples: UInt64 = 0
  /// Notifications owed to lines' drivers.
  public var notifications: UInt64 = 0
  /// Lines that interrupted with nobody bound to them.
  public var strays: UInt64 = 0
  /// Samples whose diff named no claimed line. The chip fires INT for any
  /// written-one pin whether or not a driver asked, so board inputs that
  /// are not GPIO interrupts land here rather than in a driver.
  public var unclaimed: UInt64 = 0
}

/// The chip's lines: the shadow latch, logical directions and the
/// snapshot-diff interrupt machine. Bits above the variant's width never
/// exist in any image.
public struct PCF857xLines: Sendable {
  /// The chip's width and compatible geometry.
  public let variant: PCF857xVariant
  /// The lines this chip has.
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
  /// The whole output latch as this driver has written it. A set bit is
  /// the written-one state: weakly high and able to be an input. The
  /// power-on image is all set. The chip cannot answer the latch, so a
  /// predecessor's writes are unknowable; start-up writes nothing and the
  /// shadow is exact once this driver has written or restored it.
  private var latch: UInt16
  /// Logical directions, one bit per line. A set bit is a GPIO input.
  /// The hardware has no such register: this is the driver's ownership
  /// evidence over the same written-one state, never a separately
  /// programmable electrical stage.
  private var directions: UInt16
  /// The last input sample, one bit per line, bit zero line zero.
  private var snapshot: UInt16 = 0
  private var claims: [Claim?]
  private var generation: UInt64 = 0
  /// Notifications taken out of samples but not yet delivered by the bus.
  private var outbox: [PCF857xNotification] = []
  public private(set) var counters = PCF857xCounters()

  /// Samples the pins as they are and starts from the power-on latch
  /// image. Nothing is written: merely starting the driver must not
  /// glitch a pin, and the chip cannot answer what a predecessor latched.
  public init(
    device: any I2CDeviceEndpoint, interrupts: Bool, variant: PCF857xVariant = .eight
  ) throws(DriverError) {
    self.device = device
    self.interrupts = interrupts
    self.variant = variant
    latch = variant.powerOnLatch
    directions = variant.lineMask
    claims = [Claim?](repeating: nil, count: variant.lineCount)
    snapshot = try sample()
  }

  // MARK: Bus transactions

  private func bit(_ line: Int) throws(DriverError) -> UInt16 {
    guard line >= 0, line < lineCount else {
      throw .invalidRequest("controller has no line \(line)")
    }
    return UInt16(1) << UInt16(line)
  }

  private func bytes(of image: UInt16) -> [UInt8] {
    variant.byteCount == 1
      ? [UInt8(truncatingIfNeeded: image)]
      : [UInt8(truncatingIfNeeded: image), UInt8(truncatingIfNeeded: image >> 8)]
  }

  private func image(of bytes: [UInt8]) -> UInt16 {
    var image = UInt16(bytes[0])
    if variant.byteCount == 2 { image |= UInt16(bytes[1]) << 8 }
    return image & variant.lineMask
  }

  /// Reads the whole port. This is the only pin read anywhere in the
  /// driver, so interrupt evidence is never cleared outside the diffing.
  private mutating func sample() throws(DriverError) -> UInt16 {
    counters.samples &+= 1
    let answer = device.transfer(write: [], readLength: variant.byteCount)
    switch answer {
    case .failure(let error): throw error
    case .success(let bytes):
      guard bytes.count == variant.byteCount else {
        throw .hardware(UInt32(bytes.count), "the expander's answer is short")
      }
      return image(of: bytes)
    }
  }

  /// Writes the whole latch, then reads the whole port after the repeated
  /// start the chip's write timing explicitly permits. The write half
  /// clears interrupt evidence; the pre-write sample in `writeLatch` has
  /// already taken it, and this post-write sample re-bases the snapshot
  /// on the pins the new latch produces.
  private mutating func writeAndSample(_ image: UInt16) throws(DriverError) -> UInt16 {
    counters.samples &+= 1
    let answer = device.transfer(write: bytes(of: image), readLength: variant.byteCount)
    switch answer {
    case .failure(let error): throw error
    case .success(let bytes):
      guard bytes.count == variant.byteCount else {
        throw .hardware(UInt32(bytes.count), "the expander's write answer is short")
      }
      return self.image(of: bytes)
    }
  }

  // MARK: Sampling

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
      outbox.append(PCF857xNotification(line: line, port: binding.port, key: binding.key))
    }
    if !anyClaimed { counters.unclaimed &+= 1 }
  }

  /// Samples the pins and diffs. Every operation that reads the pins goes
  /// through here.
  private mutating func serviceSample() throws(DriverError) {
    let fresh = try sample()
    diff(fresh)
  }

  /// Bracket one latch write with samples. Even when the new image equals
  /// the shadow, `force` writes it: power-loss restore cannot use the
  /// shadow as evidence that the chip still holds it.
  private mutating func writeLatch(_ image: UInt16, force: Bool = false) throws(DriverError) {
    if !force, image == latch {
      try serviceSample()
      return
    }
    try serviceSample()
    let fresh = try writeAndSample(image)
    latch = image & variant.lineMask
    diff(fresh)
  }

  // MARK: Lines

  public mutating func configure(line: Int, _ wanted: GPIODirection) throws(DriverError) {
    let pin = try bit(line)
    var image = latch
    var wantedDirections = directions
    switch wanted {
    case .input:
      image |= pin
      wantedDirections |= pin
    case .output(let high):
      guard claims[line] == nil else {
        throw .invalidRequest("line \(line) has an interrupt and stays an input")
      }
      image = high ? image | pin : image & ~pin
      wantedDirections &= ~pin
    }
    guard image != latch || wantedDirections != directions else { return }
    // A direction change with no latch change still re-bases the pins:
    // a written-one output is electrically indistinguishable from an
    // input, so the first interrupt evidence after ownership changes
    // must start from now rather than from whatever the output did.
    try writeLatch(image)
    directions = wantedDirections
  }

  /// The level on the line. The read samples the whole port and diffs it:
  /// on this chip every pin read clears interrupt evidence, so the
  /// diffing must see exactly what the read saw.
  public mutating func level(line: Int) throws(DriverError) -> Bool {
    _ = try bit(line)
    try serviceSample()
    return snapshot & UInt16(1) << UInt16(line) != 0
  }

  public mutating func drive(line: Int, high: Bool) throws(DriverError) {
    let pin = try bit(line)
    guard directions & pin == 0 else { throw .invalidRequest("line \(line) is an input") }
    let image = high ? latch | pin : latch & ~pin
    guard image != latch else { return }
    try writeLatch(image)
  }

  // MARK: Interrupts

  /// Claims the line's interrupt. Nothing is written: the chip has no
  /// per-line interrupt control, so the claim is entirely the driver's
  /// diffing. The token names this claim in the calls that follow.
  public mutating func claim(line: Int, trigger: GPIOTrigger) throws(DriverError) -> UInt64 {
    let pin = try bit(line)
    guard interrupts else { throw .unsupported("the expander's INT reaches no driver") }
    guard directions & pin != 0 else { throw .invalidRequest("line \(line) is an output") }
    guard latch & pin != 0 else { throw .invalidRequest("line \(line) is driven low") }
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
      outbox.append(PCF857xNotification(line: line, port: binding.port, key: binding.key))
    }
  }

  public mutating func release(line: Int) throws(DriverError) {
    guard line >= 0, line < lineCount else { return }
    claims[line] = nil
  }

  /// The expander's INT was delivered. The pins are sampled and diffed,
  /// which is also what clears the chip's INT line.
  public mutating func service() throws(DriverError) {
    try serviceSample()
  }

  /// Notifications the samples owe, in the order the evidence came.
  /// The bus drains them after every operation because a consumer's own
  /// read or write can be the sample a diff was waiting for.
  public mutating func takeNotifications() -> [PCF857xNotification] {
    let owed = outbox
    outbox.removeAll(keepingCapacity: false)
    return owed
  }

  /// Suspend evidence: nothing is written, because the chip has nothing
  /// that silences it. The bus simply stops serving while suspended.
  public mutating func quiesce() throws(DriverError) {}

  /// Writes the whole latch again after the chip may have lost power,
  /// bracketed by samples like any other write, then leaves the pin
  /// snapshot at what the restore produced.
  public mutating func restore() throws(DriverError) {
    try writeLatch(latch, force: true)
  }

  public var summary: String {
    func bits(_ value: UInt16) -> String {
      let text = String(value, radix: 2)
      let width = lineCount
      return String(repeating: "0", count: width - text.count) + text
    }
    return "latch \(bits(latch))"
      + ", inputs \(bits(directions))"
      + ", claimed \(claims.count { $0 != nil })"
      + ", samples \(counters.samples), notifications \(counters.notifications)"
      + ", strays \(counters.strays), unclaimed \(counters.unclaimed)"
  }
}
