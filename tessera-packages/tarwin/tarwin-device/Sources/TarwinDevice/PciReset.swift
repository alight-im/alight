// The reset primitives of a PCI function: `DeviceSlot.reset(kind)` and the
// reset that ends a failed driver instance's teardown (Tarwin.md §19.2 and
// §19.6 step 1: function-level reset where available, otherwise bus reset).
//
// A reset is a sequence with mandatory waits, so it is a state machine the
// caller polls rather than a call that blocks: `startReset` quiesces the
// function and begins, `pollReset` advances as far as the clock allows and
// answers `uncertain` until the function has come back and its configuration
// header has been written again. Nothing here sleeps, allocates or holds a
// lock; the caller serializes the function's configuration space with the
// hotplug/configuration lock, exactly as for the MSI sequences.

/// Which configuration space an access of a reset sequence addresses.
public enum PciResetTarget: UInt8, Equatable, Sendable {
  /// The function being reset.
  case function
  /// The bridge whose secondary bus the function is on.
  case bridge
}

/// Mediated configuration access and the clock for one function's resets.
/// Accesses are synchronous, little endian and naturally aligned.
public protocol PciResetBus: ~Copyable {
  /// Monotonic nanoseconds.
  func now() -> UInt64
  /// One dword, nil when the target did not answer (no completion, or a
  /// configuration-request-retry answer).
  mutating func read32(_ target: PciResetTarget, _ offset: UInt32) -> UInt32?
  mutating func write32(_ target: PciResetTarget, _ offset: UInt32, _ value: UInt32)
  mutating func write16(_ target: PciResetTarget, _ offset: UInt32, _ value: UInt16)
}

/// What enumeration learned about the ways one function can be reset.
public struct PciResetRoutes: Equatable, Sendable {
  /// Offset of the PCI Express capability when it advertises function-level
  /// reset, else 0.
  public let express: UInt8
  /// Offset of the Advanced Features capability when it advertises
  /// function-level reset and transactions pending, else 0.
  public let advanced: UInt8
  /// The function has a bridge above it and every function on that bridge's
  /// secondary bus, and below, belongs to this function's isolation group: a
  /// secondary bus reset then disturbs nothing outside the group.
  public let exclusiveBus: Bool

  public init(express: UInt8, advanced: UInt8, exclusiveBus: Bool) {
    self.express = express
    self.advanced = advanced
    self.exclusiveBus = exclusiveBus
  }

  public var functionLevel: Bool { express != 0 || advanced != 0 }

  /// Read the function's capability list. `read` is a mediated read of an
  /// aligned dword of the function, nil when it did not answer. Nil when the
  /// function is absent or its list is malformed (a loop, a pointer into the
  /// header): such a function gets no function-level route rather than a
  /// guessed one.
  public static func discover(
    exclusiveBus: Bool, read: (UInt32) -> UInt32?
  ) -> PciResetRoutes? {
    guard let identity = read(0), identity & 0xffff != 0xffff, let status = read(4) else {
      return nil
    }
    var express: UInt8 = 0
    var advanced: UInt8 = 0
    if status & 0x0010_0000 != 0 {
      guard let first = read(0x34) else { return nil }
      var at = first & 0xfc
      // 48 capabilities fit between 0x40 and 0x100; a longer walk is a loop.
      var budget = 48
      while at != 0 {
        guard at >= 0x40, budget > 0, let head = read(at) else { return nil }
        budget -= 1
        switch head & 0xff {
        case 0x10 where express == 0:
          guard let capabilities = read(at &+ 4) else { return nil }
          if capabilities & (1 << 28) != 0 { express = UInt8(at) }
        case 0x13 where advanced == 0:
          // Byte 3 of the head: bit 0 transactions pending, bit 1 FLR.
          if head >> 24 & 3 == 3 { advanced = UInt8(at) }
        default: break
        }
        at = head >> 8 & 0xfc
      }
    }
    return PciResetRoutes(express: express, advanced: advanced, exclusiveBus: exclusiveBus)
  }
}

/// One function's reset sequences over a mediated bus.
///
/// Function reset: the header is copied, the command register is cleared but
/// for INTx disable (no new transaction starts and no interrupt is raised),
/// the function's pending transactions are given `drainNanoseconds` to
/// finish, Initiate Function Level Reset is written, the function is left
/// alone for `settleNanoseconds`, and once it answers with its own identity
/// the header is written back. Bus reset: the same, with the bridge's
/// Secondary Bus Reset held for `assertNanoseconds` in place of the FLR bit.
///
/// After a completed reset the function decodes what it decoded before and
/// bus mastering is off: the instance that drives the device next turns it
/// on, inside whatever domain the kernel has confined the function to by
/// then. Message-signaled interrupts are left as the reset left them,
/// disabled; the vector allocation reprograms them.
public struct PciFunctionReset<Bus: PciResetBus & ~Copyable>: DeviceResetHardware, ~Copyable {
  /// PCIe r6 §6.6.2: software waits for pending transactions before FLR; a
  /// function that never drains is reset regardless once this has passed.
  public static var drainNanoseconds: UInt64 { 1_000_000_000 }
  /// PCIe r6 §6.6.2: the function is given 100 ms after Initiate FLR, and
  /// §6.6.1 the same after a conventional reset, before it is accessed.
  public static var settleNanoseconds: UInt64 { 100_000_000 }
  /// PCI-to-PCI bridge r1.2 §3.2.5.17 with Trst (1 ms) doubled.
  public static var assertNanoseconds: UInt64 { 2_000_000 }
  /// A function that still does not answer this long after the settle time
  /// is reported as a fault.
  public static var readyNanoseconds: UInt64 { 60_000_000_000 }

  private enum Step: Equatable {
    case idle
    case draining(until: UInt64)
    case asserted(until: UInt64)
    case settling(until: UInt64, giveUp: UInt64)
  }

  public var bus: Bus
  public let routes: PciResetRoutes
  private var step = Step.idle
  private var kind = DeviceResetKind.function
  private var header = InlineArray<16, UInt32>(repeating: 0)
  private var control: UInt16 = 0
  private var bridgeControl: UInt16 = 0

  public init(bus: consuming Bus, routes: PciResetRoutes) {
    self.bus = bus
    self.routes = routes
  }

  /// A reset is between its first write and its completion.
  public var inProgress: Bool { step != .idle }

  private func supports(_ kind: DeviceResetKind) -> Bool {
    switch kind {
    case .function: routes.functionLevel
    case .bus: routes.exclusiveBus
    // A platform reset line belongs to the platform driver that owns it.
    case .platform: false
    }
  }

  public mutating func startReset(_ kind: DeviceResetKind) -> DeviceControlCompletion {
    if step != .idle { return self.kind == kind ? pollReset(kind) : .busy }
    guard supports(kind) else { return .unsupported }
    // Nothing has been written yet: a function or bridge that does not
    // answer now is left exactly as it was.
    var copy = InlineArray<16, UInt32>(repeating: 0)
    for index in 0..<16 {
      guard let word = bus.read32(.function, UInt32(index) &* 4) else { return .fault }
      copy[index] = word
    }
    guard copy[0] & 0xffff != 0xffff else { return .fault }
    var control: UInt16 = 0
    if routes.express != 0 {
      guard let word = bus.read32(.function, UInt32(routes.express) &+ 8) else { return .fault }
      control = UInt16(truncatingIfNeeded: word) & ~0x8000
    }
    var bridgeControl: UInt16 = 0
    if kind == .bus {
      guard let word = bus.read32(.bridge, 0x3c) else { return .fault }
      bridgeControl = UInt16(truncatingIfNeeded: word >> 16) & ~0x40
    }
    header = copy
    self.control = control
    self.bridgeControl = bridgeControl
    self.kind = kind
    // Decoding and bus mastering off, INTx disabled.
    bus.write16(.function, 4, 0x0400)
    let now = bus.now()
    switch kind {
    case .function:
      step = .draining(until: now &+ Self.drainNanoseconds)
    case .bus:
      bus.write16(.bridge, 0x3e, bridgeControl | 0x40)
      step = .asserted(until: now &+ Self.assertNanoseconds)
    case .platform:
      return .unsupported
    }
    return pollReset(kind)
  }

  private mutating func transactionsPending() -> Bool {
    if routes.express != 0 {
      // Device Status is the upper half of the dword at +8; bit 5.
      guard let word = bus.read32(.function, UInt32(routes.express) &+ 8) else { return true }
      return word & (1 << 21) != 0
    }
    // Advanced Features status is byte 5; bit 0.
    guard let word = bus.read32(.function, UInt32(routes.advanced) &+ 4) else { return true }
    return word & (1 << 8) != 0
  }

  /// Write the copied header back. True when the function then holds it.
  private mutating func restore() -> Bool {
    let bridge = header[3] >> 16 & 0x7f == 1
    // Type 0: BARs, expansion ROM. Type 1: BARs, bus numbers, the windows
    // (without writing 1 to the write-1-to-clear secondary status) and ROM.
    bus.write32(.function, 0x0c, header[3])
    if bridge {
      // Dwords 4...6, 8...12 and 14.
      for index in 4..<15 where 0x5f70 >> index & 1 != 0 {
        bus.write32(.function, UInt32(index) &* 4, header[index])
      }
      bus.write32(.function, 0x1c, header[7] & 0xffff)
    } else {
      for index in 4..<10 { bus.write32(.function, UInt32(index) &* 4, header[index]) }
      bus.write32(.function, 0x30, header[12])
    }
    // Interrupt line (and, for a bridge, its control register).
    bus.write16(.function, 0x3c, UInt16(truncatingIfNeeded: header[15]))
    if bridge { bus.write16(.function, 0x3e, UInt16(truncatingIfNeeded: header[15] >> 16)) }
    if routes.express != 0 {
      bus.write16(.function, UInt32(routes.express) &+ 8, control)
    }
    // What the function decoded before, bus mastering off.
    bus.write16(.function, 4, UInt16(truncatingIfNeeded: header[1]) & ~0x0004)
    let last = bridge ? 6 : 10
    for index in 4..<last {
      guard bus.read32(.function, UInt32(index) &* 4) == header[index] else { return false }
    }
    return true
  }

  public mutating func pollReset(_ kind: DeviceResetKind) -> DeviceControlCompletion {
    guard step != .idle else { return .complete }
    guard self.kind == kind else { return .busy }
    let now = bus.now()
    switch step {
    case .idle:
      return .complete
    case .draining(let until):
      if now < until, transactionsPending() { return .uncertain }
      if routes.express != 0 {
        bus.write16(.function, UInt32(routes.express) &+ 8, control | 0x8000)
      } else {
        bus.write16(.function, UInt32(routes.advanced) &+ 4, 1)
      }
      let settled = bus.now() &+ Self.settleNanoseconds
      step = .settling(until: settled, giveUp: settled &+ Self.readyNanoseconds)
      return .uncertain
    case .asserted(let until):
      guard now >= until else { return .uncertain }
      bus.write16(.bridge, 0x3e, bridgeControl)
      let settled = bus.now() &+ Self.settleNanoseconds
      step = .settling(until: settled, giveUp: settled &+ Self.readyNanoseconds)
      return .uncertain
    case .settling(let until, let giveUp):
      guard now >= until else { return .uncertain }
      guard let identity = bus.read32(.function, 0) else {
        guard now >= giveUp else { return .uncertain }
        step = .idle
        return .fault
      }
      // Something else answering at this address is not the function that
      // was reset; its header is not written over.
      guard identity == header[0], restore() else {
        step = .idle
        return .fault
      }
      step = .idle
      return .complete
    }
  }
}
