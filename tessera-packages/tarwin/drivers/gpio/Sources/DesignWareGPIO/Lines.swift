// The Synopsys DesignWare APB GPIO: up to four ports of up to 32 lines
// each. Every line is an input or an output; the lines of port A can
// interrupt on an edge or a level. The driver keeps what it programmed, so
// no operation reads a register to change one bit of it and everything can
// be written again after the controller lost power.

import GPIOBus
import TarwinDeviceKit

/// Where the interrupt registers are. The block was shipped in two
/// arrangements; the port registers are the same in both.
public enum DesignWareGPIORegisterLayout: Equatable, Sendable {
  /// Synopsys' own (`snps,dw-apb-gpio`).
  case standard
  /// Applied Micro's (`apm,dw-apb-gpio`, ACPI `APMC0D81`).
  case relocated
}

struct Registers: Sendable {
  static let portStride: UInt64 = 0x0c
  static func data(_ port: Int) -> UInt64 { UInt64(port) * portStride }
  static func direction(_ port: Int) -> UInt64 { 0x04 + UInt64(port) * portStride }
  static func pins(_ port: Int) -> UInt64 { 0x50 + UInt64(port) * 4 }
  static let enable: UInt64 = 0x30
  static let debounce: UInt64 = 0x48
  static let bothEdges: UInt64 = 0x68
  static let configuration: UInt64 = 0x74
  /// The block up to and including the configuration registers.
  static let byteCount: UInt64 = 0x78
  /// The block of a controller whose layout has no configuration registers.
  static let relocatedByteCount: UInt64 = 0x60

  let mask: UInt64
  let edge: UInt64
  let polarity: UInt64
  let status: UInt64
  let clear: UInt64

  init(_ layout: DesignWareGPIORegisterLayout) {
    switch layout {
    case .standard:
      (mask, edge, polarity, status, clear) = (0x34, 0x38, 0x3c, 0x40, 0x4c)
    case .relocated:
      (mask, edge, polarity, status, clear) = (0x44, 0x34, 0x38, 0x3c, 0x40)
    }
  }
}

/// What firmware says about one controller: its ports. The registers do
/// not say, on most parts, how many lines were built.
public struct DesignWareGPIODescription: Equatable, Sendable {
  public static let portCount = 4
  public static let linesPerPort = 32

  /// The lines of ports A to D; zero for a port the controller lacks.
  public var widths: [Int]
  public var layout: DesignWareGPIORegisterLayout

  /// Nil unless there are one to four ports of at most 32 lines each, at
  /// least one of them with a line.
  public init?(widths: [Int], layout: DesignWareGPIORegisterLayout = .standard) {
    guard !widths.isEmpty, widths.count <= Self.portCount,
      widths.allSatisfy({ $0 >= 0 && $0 <= Self.linesPerPort }), widths.contains(where: { $0 > 0 })
    else { return nil }
    self.widths = widths + [Int](repeating: 0, count: Self.portCount - widths.count)
    self.layout = layout
  }

  /// The family's number of a port's pin. A port's lines start at a
  /// multiple of 32 whatever the other ports' widths, so a number means
  /// the same line on every build of the controller.
  public static func line(port: Int, pin: Int) -> Int { port * linesPerPort + pin }

  /// One past the highest line.
  public var lineCount: Int {
    let last = widths.lastIndex { $0 > 0 }!
    return last * Self.linesPerPort + widths[last]
  }
}

/// A notification owed to the driver of a device on a line.
public struct DesignWareGPIONotification: Equatable, Sendable {
  public let line: Int
  public let port: UInt64
  public let key: UInt64
}

public struct DesignWareGPIOCounters: Equatable, Sendable {
  /// Deliveries of the controller's interrupt that were served.
  public var services: UInt64 = 0
  /// Notifications owed to lines' drivers.
  public var notifications: UInt64 = 0
  /// Lines that interrupted with nobody bound to them.
  public var strays: UInt64 = 0
  /// Times a line watched on both edges had moved again before the
  /// controller was pointed at its next edge.
  public var retargets: UInt64 = 0
}

public struct DesignWareGPIOLines: Sendable {
  struct Claim: Sendable {
    let generation: UInt64
    var binding: (port: UInt64, key: UInt64)?
    /// Notified and not completed: the line is masked.
    var pending = false
  }

  private let backend: any MmioRegisterBackend
  private let registers: Registers
  public let description: DesignWareGPIODescription
  /// Whether the controller's own interrupt reaches the driver.
  private let interrupts: Bool
  /// The controller detects both edges itself.
  public let detectsBothEdges: Bool
  private var direction = [UInt32](repeating: 0, count: DesignWareGPIODescription.portCount)
  private var outputs = [UInt32](repeating: 0, count: DesignWareGPIODescription.portCount)
  private var enabled: UInt32 = 0
  /// Lines that may raise the controller's interrupt: bound, not pending.
  private var open: UInt32 = 0
  private var edge: UInt32 = 0
  private var polarity: UInt32 = 0
  /// Both edges, by the controller.
  private var both: UInt32 = 0
  /// Both edges, by pointing the controller at the edge that comes next.
  private var followed: UInt32 = 0
  /// Followed lines that moved with nobody told, and nothing latched.
  private var unseen: UInt32 = 0
  private var debounce: UInt32 = 0
  private var claims = [Claim?](repeating: nil, count: DesignWareGPIODescription.linesPerPort)
  private var generation: UInt64 = 0
  public private(set) var counters = DesignWareGPIOCounters()

  /// How often a both-edge line is pointed again at its next edge before
  /// the driver stops chasing a line that will not hold still.
  static let retargetLimit = 8

  /// Silences the controller's interrupts. Directions and output levels
  /// are taken as firmware left them: a line firmware drives may be
  /// holding something up.
  public init(
    backend: any MmioRegisterBackend, description: DesignWareGPIODescription, interrupts: Bool
  ) throws(DriverError) {
    let needed =
      description.layout == .standard ? Registers.byteCount : Registers.relocatedByteCount
    guard backend.byteCount >= needed else {
      throw .invalidRequest("register range is shorter than the controller's block")
    }
    self.backend = backend
    self.description = description
    self.interrupts = interrupts
    registers = Registers(description.layout)
    // Masked before anything else, so nothing an earlier owner enabled is
    // delivered; then off, and what was latched forgotten.
    try Self.write(backend, registers.mask, ~0)
    try Self.write(backend, Registers.enable, 0)
    try Self.write(backend, registers.clear, ~0)
    var hardwareBoth = false
    if description.layout == .standard {
      // Bit 14: the configuration registers say how the part was built.
      // Bit 21: it has the both-edges register.
      let configuration = try Self.read(backend, Registers.configuration)
      hardwareBoth = configuration & 1 << 14 != 0 && configuration & 1 << 21 != 0
      if hardwareBoth { try Self.write(backend, Registers.bothEdges, 0) }
    }
    detectsBothEdges = hardwareBoth
    for port in 0..<DesignWareGPIODescription.portCount where description.widths[port] > 0 {
      let lines = Self.lines(description.widths[port])
      direction[port] = try Self.read(backend, Registers.direction(port)) & lines
      outputs[port] = try Self.read(backend, Registers.data(port)) & lines
    }
    debounce = try Self.read(backend, Registers.debounce) & Self.lines(description.widths[0])
  }

  private static func lines(_ width: Int) -> UInt32 {
    width >= 32 ? ~0 : (1 << UInt32(width)) - 1
  }

  private static func read(
    _ backend: any MmioRegisterBackend, _ offset: UInt64
  ) throws(DriverError) -> UInt32 {
    UInt32(
      truncatingIfNeeded: try backend.load(offset: offset, width: .u32, ordering: .ordered).get())
  }

  private static func write(
    _ backend: any MmioRegisterBackend, _ offset: UInt64, _ value: UInt32
  ) throws(DriverError) {
    try backend.store(offset: offset, width: .u32, value: UInt64(value), ordering: .ordered).get()
  }

  private func read(_ offset: UInt64) throws(DriverError) -> UInt32 {
    try Self.read(backend, offset)
  }

  private func write(_ offset: UInt64, _ value: UInt32) throws(DriverError) {
    try Self.write(backend, offset, value)
  }

  private func place(_ line: Int) throws(DriverError) -> (port: Int, bit: UInt32) {
    let port = line >> 5
    let pin = line & 31
    guard line >= 0, port < DesignWareGPIODescription.portCount, pin < description.widths[port]
    else { throw .invalidRequest("controller has no line \(line)") }
    return (port, 1 << UInt32(pin))
  }

  public var lineCount: Int { description.lineCount }

  // MARK: Lines

  public mutating func configure(line: Int, _ wanted: GPIODirection) throws(DriverError) {
    let (port, bit) = try place(line)
    switch wanted {
    case .input:
      guard direction[port] & bit != 0 else { return }
      try write(Registers.direction(port), direction[port] & ~bit)
      direction[port] &= ~bit
    case .output(let high):
      guard port != 0 || claims[line] == nil else {
        throw .invalidRequest("line \(line) has an interrupt and stays an input")
      }
      // The data register keeps a level written to an input, so the level
      // goes first and the line starts driving at it.
      let level = high ? outputs[port] | bit : outputs[port] & ~bit
      try write(Registers.data(port), level)
      outputs[port] = level
      guard direction[port] & bit == 0 else { return }
      try write(Registers.direction(port), direction[port] | bit)
      direction[port] |= bit
    }
  }

  public func level(line: Int) throws(DriverError) -> Bool {
    let (port, bit) = try place(line)
    return try read(Registers.pins(port)) & bit != 0
  }

  public mutating func drive(line: Int, high: Bool) throws(DriverError) {
    let (port, bit) = try place(line)
    guard direction[port] & bit != 0 else { throw .invalidRequest("line \(line) is an input") }
    let level = high ? outputs[port] | bit : outputs[port] & ~bit
    try write(Registers.data(port), level)
    outputs[port] = level
  }

  // MARK: Interrupts

  /// Points the controller at the edge each of `lines` makes next: rising
  /// where the line is low, falling where it is high. A line that moved
  /// between being read and the controller being told is pointed again,
  /// because the edge it made went unseen. Returns the lines that moved.
  private mutating func follow(_ lines: UInt32) throws(DriverError) -> UInt32 {
    var moved: UInt32 = 0
    var levels = try read(Registers.pins(0))
    for _ in 0..<Self.retargetLimit {
      let wanted = polarity & ~lines | ~levels & lines
      if wanted != polarity {
        try write(registers.polarity, wanted)
        polarity = wanted
      }
      let after = try read(Registers.pins(0))
      let changed = (after ^ levels) & lines
      guard changed != 0 else { break }
      moved |= changed
      counters.retargets &+= 1
      levels = after
    }
    return moved
  }

  /// Sets the line's trigger and claims its interrupt, masked until it is
  /// bound. The token names this claim in the calls that follow.
  public mutating func claim(line: Int, trigger: GPIOTrigger) throws(DriverError) -> UInt64 {
    let (port, bit) = try place(line)
    guard interrupts else { throw .unsupported("controller has no interrupt") }
    guard port == 0 else { throw .unsupported("only port A's lines interrupt") }
    guard direction[0] & bit == 0 else { throw .invalidRequest("line \(line) is an output") }
    guard claims[line] == nil else {
      throw .invalidRequest("line \(line) already has an interrupt")
    }
    let isEdge = trigger != .levelHigh && trigger != .levelLow
    let follows = trigger == .bothEdges && !detectsBothEdges
    let newEdge = isEdge ? edge | bit : edge & ~bit
    try write(registers.edge, newEdge)
    edge = newEdge
    if detectsBothEdges {
      let newBoth = trigger == .bothEdges ? both | bit : both & ~bit
      try write(Registers.bothEdges, newBoth)
      both = newBoth
    }
    if !follows {
      let high = trigger == .levelHigh || trigger == .risingEdge
      let newPolarity = high ? polarity | bit : polarity & ~bit
      try write(registers.polarity, newPolarity)
      polarity = newPolarity
    }
    try write(Registers.enable, enabled | bit)
    enabled |= bit
    // Whatever turning the line's detection on latched means nothing.
    try write(registers.clear, bit)
    // Pointed last: once the line is seen where the controller expects it,
    // every edge it makes is latched.
    if follows {
      followed |= bit
      _ = try follow(bit)
    }
    generation &+= 1
    claims[line] = Claim(generation: generation)
    return generation
  }

  private func claimed(_ line: Int, _ token: UInt64) throws(DriverError) -> Claim {
    guard line >= 0, line < claims.count, let claim = claims[line], claim.generation == token
    else { throw .invalidRequest("line \(line)'s interrupt was released") }
    return claim
  }

  /// Opens the line, or, when it moved unseen and its driver has not been
  /// told, answers the notification owed for that and leaves it masked.
  private mutating func unmask(
    _ line: Int, _ claim: inout Claim
  ) throws(DriverError) -> DesignWareGPIONotification? {
    let bit: UInt32 = 1 << UInt32(line)
    if unseen & bit != 0, let binding = claim.binding {
      unseen &= ~bit
      claim.pending = true
      counters.notifications &+= 1
      return DesignWareGPIONotification(line: line, port: binding.port, key: binding.key)
    }
    try write(registers.mask, ~(open | bit))
    open |= bit
    claim.pending = false
    return nil
  }

  /// Names the port and key the line notifies. The result is a
  /// notification owed at once.
  public mutating func bind(
    line: Int, token: UInt64, port: UInt64, key: UInt64
  ) throws(DriverError) -> DesignWareGPIONotification? {
    var claim = try claimed(line, token)
    guard claim.binding == nil else { throw .invalidRequest("interrupt is already bound") }
    claim.binding = (port, key)
    let owed = try unmask(line, &claim)
    claims[line] = claim
    return owed
  }

  /// The line's driver has served its device: the line may interrupt
  /// again. The result is a notification owed at once.
  public mutating func complete(
    line: Int, token: UInt64
  ) throws(DriverError) -> DesignWareGPIONotification? {
    var claim = try claimed(line, token)
    guard claim.pending else { throw .invalidRequest("interrupt has no pending delivery") }
    let owed = try unmask(line, &claim)
    claims[line] = claim
    return owed
  }

  public mutating func release(line: Int) throws(DriverError) {
    let (port, bit) = try place(line)
    guard port == 0, claims[line] != nil else { return }
    claims[line] = nil
    open &= ~bit
    followed &= ~bit
    unseen &= ~bit
    try write(registers.mask, ~open)
    enabled &= ~bit
    try write(Registers.enable, enabled)
    try write(registers.clear, bit)
  }

  /// The controller interrupted. Every line that asks is masked, so the
  /// controller's interrupt can be completed, and its driver is owed a
  /// notification; the line stays masked until that driver completes. A
  /// masked line still latches its edges.
  public mutating func service() throws(DriverError) -> [DesignWareGPIONotification] {
    counters.services &+= 1
    let asking = try read(registers.status)
    guard asking != 0 else { return [] }
    open &= ~asking
    try write(registers.mask, ~open)
    // Edges that came this far are accounted for; one that comes from here
    // on is latched and shows when the line is unmasked.
    try write(registers.clear, asking)
    if asking & followed != 0 { _ = try follow(asking & followed) }
    var owed: [DesignWareGPIONotification] = []
    for line in 0..<claims.count where asking & 1 << UInt32(line) != 0 {
      guard var claim = claims[line], let binding = claim.binding else {
        counters.strays &+= 1
        continue
      }
      claim.pending = true
      claims[line] = claim
      counters.notifications &+= 1
      owed.append(DesignWareGPIONotification(line: line, port: binding.port, key: binding.key))
    }
    return owed
  }

  /// No line interrupts until `restore`. Detection stays on, so an edge
  /// meanwhile is latched if the controller keeps its power.
  public mutating func quiesce() throws(DriverError) {
    try write(registers.mask, ~0)
  }

  /// Programs the controller again with everything it had, after it may
  /// have lost power. What the controller latched while the lines were
  /// quiet is delivered. A line watched on both edges that is not where
  /// the controller was last pointed moved meanwhile, latched or not: the
  /// result is the notifications owed for those whose drivers can be told
  /// now, and the others are told when they bind or complete.
  public mutating func restore() throws(DriverError) -> [DesignWareGPIONotification] {
    try write(registers.mask, ~0)
    for port in 0..<DesignWareGPIODescription.portCount where description.widths[port] > 0 {
      try write(Registers.data(port), outputs[port])
      try write(Registers.direction(port), direction[port])
    }
    try write(Registers.debounce, debounce)
    try write(registers.edge, edge)
    try write(registers.polarity, polarity)
    if detectsBothEdges { try write(Registers.bothEdges, both) }
    try write(Registers.enable, enabled)
    var owed: [DesignWareGPIONotification] = []
    if followed != 0 {
      let levels = try read(Registers.pins(0))
      var moved = ~(levels ^ polarity) & followed
      // The latch of such an edge, if the controller kept it, is answered
      // by the notification.
      if moved != 0 { try write(registers.clear, moved) }
      moved |= try follow(followed)
      for line in 0..<claims.count where moved & 1 << UInt32(line) != 0 {
        guard var claim = claims[line] else { continue }
        guard let binding = claim.binding, !claim.pending else {
          unseen |= 1 << UInt32(line)
          continue
        }
        claim.pending = true
        claims[line] = claim
        open &= ~(1 << UInt32(line))
        counters.notifications &+= 1
        owed.append(DesignWareGPIONotification(line: line, port: binding.port, key: binding.key))
      }
    }
    try write(registers.mask, ~open)
    return owed
  }

  public var summary: String {
    let outputCount = direction.reduce(0) { $0 + $1.nonzeroBitCount }
    return "lines \(description.widths), outputs \(outputCount)"
      + ", interrupts \(enabled.nonzeroBitCount), open \(open.nonzeroBitCount)"
      + ", both edges \(detectsBothEdges ? "detected" : "followed")"
      + ", services \(counters.services), notifications \(counters.notifications)"
      + ", strays \(counters.strays), retargets \(counters.retargets)"
  }
}
