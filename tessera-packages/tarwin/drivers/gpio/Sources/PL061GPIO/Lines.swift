// The ARM PrimeCell PL061: eight lines, each an input or an output, each
// input able to interrupt on an edge or a level. The driver keeps what it
// programmed, so no operation reads a register to change one bit of it and
// everything can be written again after the controller lost power.

import GPIOBus
import TarwinDeviceKit

enum Register {
  /// The data register is addressed through a mask in bits 9:2 of the
  /// offset: only the lines whose bit is in the address are read or
  /// written.
  static func data(_ mask: UInt8) -> UInt64 { UInt64(mask) << 2 }
  static let direction: UInt64 = 0x400
  static let sense: UInt64 = 0x404
  static let bothEdges: UInt64 = 0x408
  static let event: UInt64 = 0x40c
  static let enable: UInt64 = 0x410
  static let masked: UInt64 = 0x418
  static let clear: UInt64 = 0x41c
  static let peripheralID: UInt64 = 0xfe0
  static let cellID: UInt64 = 0xff0
  static let byteCount: UInt64 = 0x1000
}

/// A notification owed to the driver of a device on a line.
public struct PL061Notification: Equatable, Sendable {
  public let line: Int
  public let port: UInt64
  public let key: UInt64
}

public struct PL061Counters: Equatable, Sendable {
  /// Deliveries of the controller's interrupt that were served.
  public var services: UInt64 = 0
  /// Notifications owed to lines' drivers.
  public var notifications: UInt64 = 0
  /// Lines that interrupted with nobody bound to them.
  public var strays: UInt64 = 0
}

public struct PL061Lines: Sendable {
  public static let lineCount = 8

  struct Claim: Equatable, Sendable {
    let generation: UInt64
    var binding: (port: UInt64, key: UInt64)?
    /// Notified and not completed: the line is masked.
    var pending = false

    static func == (left: Claim, right: Claim) -> Bool {
      left.generation == right.generation && left.pending == right.pending
        && left.binding?.port == right.binding?.port && left.binding?.key == right.binding?.key
    }
  }

  private let backend: any MmioRegisterBackend
  /// Whether the controller's own interrupt reaches the driver.
  private let interrupts: Bool
  private var direction: UInt8 = 0
  private var outputs: UInt8 = 0
  private var sense: UInt8 = 0
  private var both: UInt8 = 0
  private var event: UInt8 = 0
  private var enabled: UInt8 = 0
  private var claims = [Claim?](repeating: nil, count: PL061Lines.lineCount)
  private var generation: UInt64 = 0
  public private(set) var counters = PL061Counters()

  /// Identifies the controller and silences its interrupts. Directions and
  /// output levels are taken as firmware left them: a line firmware drives
  /// may be holding something up.
  public init(backend: any MmioRegisterBackend, interrupts: Bool) throws(DriverError) {
    guard backend.byteCount >= Register.byteCount else {
      throw .invalidRequest("register range is shorter than the controller's block")
    }
    self.backend = backend
    self.interrupts = interrupts
    var identity: [UInt32] = []
    for index in 0..<8 {
      identity.append(try read(Register.peripheralID + UInt64(index) * 4) & 0xff)
    }
    // Part 0x061 of a PrimeCell.
    guard identity[0] == 0x61, identity[1] & 0x0f == 0x0,
      Array(identity[4...]) == [0x0d, 0xf0, 0x05, 0xb1]
    else { throw .deviceNotResponding }
    try write(Register.enable, 0)
    try write(Register.clear, 0xff)
    direction = UInt8(truncatingIfNeeded: try read(Register.direction))
    outputs = UInt8(truncatingIfNeeded: try read(Register.data(0xff))) & direction
  }

  private func read(_ offset: UInt64) throws(DriverError) -> UInt32 {
    UInt32(truncatingIfNeeded: try backend.load(offset: offset, width: .u32, ordering: .ordered).get())
  }

  private func write(_ offset: UInt64, _ value: UInt8) throws(DriverError) {
    try backend.store(offset: offset, width: .u32, value: UInt64(value), ordering: .ordered).get()
  }

  private func bit(_ line: Int) throws(DriverError) -> UInt8 {
    guard line >= 0, line < Self.lineCount else {
      throw .invalidRequest("controller has no line \(line)")
    }
    return 1 << UInt8(line)
  }

  // MARK: Lines

  public mutating func configure(line: Int, _ wanted: GPIODirection) throws(DriverError) {
    let bit = try bit(line)
    switch wanted {
    case .input:
      guard direction & bit != 0 else { return }
      try write(Register.direction, direction & ~bit)
      direction &= ~bit
      outputs &= ~bit
    case .output(let high):
      guard claims[line] == nil else {
        throw .invalidRequest("line \(line) has an interrupt and stays an input")
      }
      // The controller drops a level written to an input, so the level
      // can only follow the direction: the line shows whatever level it
      // last drove for the time between the two writes.
      try write(Register.direction, direction | bit)
      direction |= bit
      try write(Register.data(bit), high ? bit : 0)
      outputs = high ? outputs | bit : outputs & ~bit
    }
  }

  public func level(line: Int) throws(DriverError) -> Bool {
    let bit = try bit(line)
    return try read(Register.data(bit)) & UInt32(bit) != 0
  }

  public mutating func drive(line: Int, high: Bool) throws(DriverError) {
    let bit = try bit(line)
    guard direction & bit != 0 else { throw .invalidRequest("line \(line) is an input") }
    try write(Register.data(bit), high ? bit : 0)
    outputs = high ? outputs | bit : outputs & ~bit
  }

  // MARK: Interrupts

  /// Sets the line's trigger and claims its interrupt, masked until it is
  /// bound. The token names this claim in the calls that follow.
  public mutating func claim(line: Int, trigger: GPIOTrigger) throws(DriverError) -> UInt64 {
    let bit = try bit(line)
    guard interrupts else { throw .unsupported("controller has no interrupt") }
    guard direction & bit == 0 else { throw .invalidRequest("line \(line) is an output") }
    guard claims[line] == nil else {
      throw .invalidRequest("line \(line) already has an interrupt")
    }
    let level = trigger == .levelHigh || trigger == .levelLow
    let high = trigger == .levelHigh || trigger == .risingEdge
    let newSense = level ? sense | bit : sense & ~bit
    let newBoth = trigger == .bothEdges ? both | bit : both & ~bit
    let newEvent = high ? event | bit : event & ~bit
    try write(Register.sense, newSense)
    sense = newSense
    try write(Register.bothEdges, newBoth)
    both = newBoth
    try write(Register.event, newEvent)
    event = newEvent
    // Whatever the old trigger latched means nothing under the new one.
    try write(Register.clear, bit)
    generation &+= 1
    claims[line] = Claim(generation: generation)
    return generation
  }

  private func claimed(_ line: Int, _ token: UInt64) throws(DriverError) -> Claim {
    guard let claim = claims[line], claim.generation == token else {
      throw .invalidRequest("line \(line)'s interrupt was released")
    }
    return claim
  }

  public mutating func bind(
    line: Int, token: UInt64, port: UInt64, key: UInt64
  ) throws(DriverError) {
    var claim = try claimed(line, token)
    guard claim.binding == nil else { throw .invalidRequest("interrupt is already bound") }
    let bit = try bit(line)
    try write(Register.enable, enabled | bit)
    enabled |= bit
    claim.binding = (port, key)
    claims[line] = claim
  }

  /// The line's driver has served its device: the line may interrupt again.
  public mutating func complete(line: Int, token: UInt64) throws(DriverError) {
    var claim = try claimed(line, token)
    guard claim.pending else { throw .invalidRequest("interrupt has no pending delivery") }
    let bit = try bit(line)
    // Some implementations keep a level they saw until it is cleared, also
    // after it went away. Clearing loses nothing: a level that still holds
    // shows again at once.
    if sense & bit != 0 { try write(Register.clear, bit) }
    try write(Register.enable, enabled | bit)
    enabled |= bit
    claim.pending = false
    claims[line] = claim
  }

  public mutating func release(line: Int) throws(DriverError) {
    let bit = try bit(line)
    guard claims[line] != nil else { return }
    claims[line] = nil
    enabled &= ~bit
    try write(Register.enable, enabled)
    try write(Register.clear, bit)
  }

  /// The controller interrupted. Every line that asks is masked, so the
  /// controller's interrupt can be completed, and its driver is owed a
  /// notification; the line stays masked until that driver completes.
  public mutating func service() throws(DriverError) -> [PL061Notification] {
    counters.services &+= 1
    let asking = UInt8(truncatingIfNeeded: try read(Register.masked))
    guard asking != 0 else { return [] }
    enabled &= ~asking
    try write(Register.enable, enabled)
    // Edges that came this far are accounted for; one that comes from here
    // on is latched and shows when the line is unmasked.
    try write(Register.clear, asking)
    var owed: [PL061Notification] = []
    for line in 0..<Self.lineCount where asking & 1 << UInt8(line) != 0 {
      guard var claim = claims[line], let binding = claim.binding else {
        counters.strays &+= 1
        continue
      }
      claim.pending = true
      claims[line] = claim
      counters.notifications &+= 1
      owed.append(PL061Notification(line: line, port: binding.port, key: binding.key))
    }
    return owed
  }

  /// No line interrupts until `restore`.
  public mutating func quiesce() throws(DriverError) {
    try write(Register.enable, 0)
  }

  /// Programs the controller again with everything it had, after it may
  /// have lost power.
  public mutating func restore() throws(DriverError) {
    try write(Register.enable, 0)
    try write(Register.direction, direction)
    try write(Register.data(0xff), outputs)
    try write(Register.sense, sense)
    try write(Register.bothEdges, both)
    try write(Register.event, event)
    try write(Register.clear, 0xff)
    try write(Register.enable, enabled)
  }

  public var summary: String {
    func bits(_ value: UInt8) -> String {
      let text = String(value, radix: 2)
      return String(repeating: "0", count: 8 - text.count) + text
    }
    return "outputs \(bits(direction)), interrupts \(bits(enabled))"
      + ", claimed \(claims.count { $0 != nil })"
      + ", services \(counters.services), notifications \(counters.notifications)"
      + ", strays \(counters.strays)"
  }
}
