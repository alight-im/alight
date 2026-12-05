// Low-speed bus decision logic (DeviceKit.md section 10.3). Controller
// drivers implement the I2C, I3C, SPI, UART, GPIO and SDIO families; device
// drivers connect through the node's provider. This portable core owns the
// fail-closed admission decisions those families share: exact GPIO line
// ownership, and transfer and configuration validation for each bus. The
// controller driver still owns the wire, the clocking, the asynchronous
// transfer engine and completion transport through ports.
//
// Everything a client driver submits is untrusted input. No validation
// failure is repaired into a partial transfer: a transfer that cannot run
// exactly as submitted is refused before it reaches the controller queue.

// MARK: - GPIO

/// What one GPIO line of a controller can do. The controller driver supplies
/// this evidence once per line at registration; it is hardware fact, never
/// client input.
public struct GpioLineCapabilities: Equatable, Sendable {
  public let input: Bool
  public let output: Bool
  public let openDrain: Bool
  public let interrupts: Set<GpioInterruptTrigger>

  public init(
    input: Bool, output: Bool, openDrain: Bool, interrupts: Set<GpioInterruptTrigger>
  ) {
    self.input = input
    self.output = output
    self.openDrain = openDrain
    self.interrupts = interrupts
  }

  /// A line that cannot be used at all is hardware nonsense; controllers
  /// omit such lines from their count rather than describing them.
  public var isUsable: Bool { input || output }
}

public enum GpioInterruptTrigger: UInt8, Equatable, Sendable, CaseIterable {
  case risingEdge = 1
  case fallingEdge = 2
  case bothEdges = 3
  case levelHigh = 4
  case levelLow = 5
}

public enum GpioDirection: UInt8, Equatable, Sendable {
  case input = 1
  case outputPushPull = 2
  case outputOpenDrain = 3
}

/// The exact configuration one consumer holds on one line. A grant starts
/// unconfigured: the consumer must commit a direction before the line
/// reports or drives anything, so a half-configured line can never leak a
/// reset-default level into a consumer that did not ask for it.
public struct GpioLineGrant: Equatable, Sendable {
  public let line: UInt32
  public internal(set) var direction: GpioDirection?
  public internal(set) var trigger: GpioInterruptTrigger?

  init(line: UInt32) {
    self.line = line
    self.direction = nil
    self.trigger = nil
  }
}

public enum GpioRefusal: String, Equatable, Sendable, Error {
  /// The line number is outside the controller's count.
  case outOfRange = "outOfRange"
  /// The line is owned, by this consumer or another; ownership is exclusive
  /// because a level driven or sampled for two consumers is meaningless to
  /// both.
  case alreadyOwned = "alreadyOwned"
  /// The consumer does not hold the line, or holds it under a different
  /// epoch: a replaced driver's stale handle can never reconfigure, release
  /// or sample the replacement's line.
  case notOwner = "notOwner"
  /// The direction the consumer asked for is not in the line's hardware
  /// capabilities.
  case directionUnsupported = "directionUnsupported"
  /// The interrupt trigger is not in the line's hardware capabilities.
  case interruptUnsupported = "interruptUnsupported"
  /// An interrupt trigger was armed on a line not configured as an input.
  case interruptOnOutput = "interruptOnOutput"
}

/// The GPIO family's ownership decision core for one controller. Every
/// lookup is indexed by line and by consumer node, so acquisition,
/// reconfiguration and hot-unplug revocation cost the lines involved rather
/// than the controller's population.
public struct GpioLineBroker: Sendable {
  /// One consumer identity: the registry node and the exact binding epoch,
  /// matching the slot-lease discipline of section 18.1. A replacement
  /// instance never satisfies the old lease's epoch.
  public struct Consumer: Equatable, Hashable, Sendable {
    public let node: UInt64
    public let epoch: UInt64

    public init(node: UInt64, epoch: UInt64) {
      self.node = node
      self.epoch = epoch
    }
  }

  private struct LineState {
    var capabilities: GpioLineCapabilities
    var owner: Consumer?
    var grant: GpioLineGrant
  }

  private var lines: [LineState]
  /// Reverse index of exactly the lines each consumer holds, so revoking a
  /// removed node never scans the controller.
  private var owned: [Consumer: [UInt32]] = [:]

  /// `capabilities` is the per-line hardware evidence, indexed by line
  /// number. A controller with an unusable line or a line count outside one
  /// to four thousand ninety-six is malformed and admits nothing.
  public init?(capabilities: [GpioLineCapabilities]) {
    guard (1...4096).contains(capabilities.count),
      capabilities.allSatisfy(\.isUsable)
    else { return nil }
    self.lines = capabilities.map {
      LineState(capabilities: $0, owner: nil, grant: GpioLineGrant(line: 0))
    }
    for index in lines.indices { lines[index].grant = GpioLineGrant(line: UInt32(index)) }
  }

  public var lineCount: Int { lines.count }

  /// Acquire exclusive ownership of `line` for `consumer`. Re-acquiring a
  /// line the same consumer already holds is refused, not silently
  /// idempotent: a duplicate acquisition would hide a leaked grant the
  /// consumer forgot it owned.
  public mutating func acquire(line: UInt32, consumer: Consumer) -> Result<Void, GpioRefusal> {
    guard line < lines.count else { return .failure(.outOfRange) }
    guard lines[Int(line)].owner == nil else { return .failure(.alreadyOwned) }
    lines[Int(line)].owner = consumer
    lines[Int(line)].grant = GpioLineGrant(line: line)
    owned[consumer, default: []].append(line)
    return .success(())
  }

  /// The grant of `line` when `consumer` exactly owns it.
  public func grant(line: UInt32, consumer: Consumer) -> Result<GpioLineGrant, GpioRefusal> {
    guard line < lines.count else { return .failure(.outOfRange) }
    guard lines[Int(line)].owner == consumer else { return .failure(.notOwner) }
    return .success(lines[Int(line)].grant)
  }

  /// Commit the direction of an owned line. Direction changes are exact:
  /// switching direction disarms any armed interrupt, because the edge or
  /// level evidence of the old direction never survives the pin's
  /// reconfiguration window.
  public mutating func configure(
    line: UInt32, consumer: Consumer, direction: GpioDirection
  ) -> Result<Void, GpioRefusal> {
    guard line < lines.count else { return .failure(.outOfRange) }
    let index = Int(line)
    guard lines[index].owner == consumer else { return .failure(.notOwner) }
    let capabilities = lines[index].capabilities
    let supported: Bool
    switch direction {
    case .input: supported = capabilities.input
    case .outputPushPull: supported = capabilities.output
    case .outputOpenDrain: supported = capabilities.output && capabilities.openDrain
    }
    guard supported else { return .failure(.directionUnsupported) }
    lines[index].grant.direction = direction
    lines[index].grant.trigger = nil
    return .success(())
  }

  /// Arm or disarm the interrupt trigger of an owned input line. `nil`
  /// disarms. Arming requires the line to be a configured input, because an
  /// interrupt on an output line samples the consumer's own driving, which
  /// no consumer can usefully distinguish from external evidence.
  public mutating func armInterrupt(
    line: UInt32, consumer: Consumer, trigger: GpioInterruptTrigger?
  ) -> Result<Void, GpioRefusal> {
    guard line < lines.count else { return .failure(.outOfRange) }
    let index = Int(line)
    guard lines[index].owner == consumer else { return .failure(.notOwner) }
    guard let trigger else {
      lines[index].grant.trigger = nil
      return .success(())
    }
    guard lines[index].grant.direction == .input else { return .failure(.interruptOnOutput) }
    guard lines[index].capabilities.interrupts.contains(trigger)
    else { return .failure(.interruptUnsupported) }
    lines[index].grant.trigger = trigger
    return .success(())
  }

  /// Release one owned line. Releasing disarms everything; the line returns
  /// to the unconfigured pool.
  public mutating func release(line: UInt32, consumer: Consumer) -> Result<Void, GpioRefusal> {
    guard line < lines.count else { return .failure(.outOfRange) }
    let index = Int(line)
    guard lines[index].owner == consumer else { return .failure(.notOwner) }
    lines[index].owner = nil
    lines[index].grant = GpioLineGrant(line: line)
    if var list = owned[consumer] {
      list.removeAll { $0 == line }
      if list.isEmpty { owned.removeValue(forKey: consumer) } else { owned[consumer] = list }
    }
    return .success(())
  }

  /// Revoke every line of one consumer, in ascending line order. This is the
  /// hot-unplug and binding-loss path: it costs exactly the lines the
  /// consumer held. A stale epoch of a replaced driver is simply not the
  /// consumer any more and frees nothing of the replacement's.
  @discardableResult
  public mutating func revoke(consumer: Consumer) -> [UInt32] {
    guard let list = owned.removeValue(forKey: consumer) else { return [] }
    for line in list.sorted() {
      let index = Int(line)
      if lines[index].owner == consumer {
        lines[index].owner = nil
        lines[index].grant = GpioLineGrant(line: line)
      }
    }
    return list.sorted()
  }
}

// MARK: - I2C

/// The I2C speed modes a controller may run. The numeric maximum bit rate is
/// the specification's for each mode; a controller clocking above it is not
/// running the mode.
public enum I2cSpeedMode: String, Equatable, Sendable, CaseIterable {
  case standard = "standard"
  case fast = "fast"
  case fastPlus = "fastPlus"
  case highSpeed = "highSpeed"

  public var maximumBitsPerSecond: UInt32 {
    switch self {
    case .standard: return 100_000
    case .fast: return 400_000
    case .fastPlus: return 1_000_000
    case .highSpeed: return 3_400_000
    }
  }
}

/// One target address on the bus. Ten-bit addresses occupy 0x000...0x3FF;
/// seven-bit addresses exclude the reserved group 0x00...0x07 (general call,
/// start byte, CBUS, high-speed master codes) and 0x78...0x7F (ten-bit
/// prefix leading bytes and the device-ID group), because no device driver
/// may ever address them through a data transfer.
public enum I2cAddress: Equatable, Sendable {
  case sevenBit(UInt16)
  case tenBit(UInt16)

  public init?(sevenBit value: UInt16) {
    guard (0x08...0x77).contains(value) else { return nil }
    self = .sevenBit(value)
  }

  public init?(tenBit value: UInt16) {
    guard value <= 0x3ff else { return nil }
    self = .tenBit(value)
  }
}

/// One segment of an I2C transfer. Segment byte counts are exact transfer
/// lengths on the wire; zero-length reads do not exist, while a zero-length
/// write is the bus's probe form.
public struct I2cSegment: Equatable, Sendable {
  public enum Kind: UInt8, Equatable, Sendable {
    case write = 1
    case read = 2
  }

  public let kind: Kind
  public let byteCount: UInt32

  public init?(kind: Kind, byteCount: UInt32) {
    guard byteCount <= 65535 else { return nil }
    if kind == .read, byteCount == 0 { return nil }
    self.kind = kind
    self.byteCount = byteCount
  }
}

public enum I2cRefusal: String, Equatable, Sendable, Error {
  /// The transfer has no segments.
  case empty = "empty"
  /// The controller does not implement the mode the transfer is clocked in.
  case modeUnsupported = "modeUnsupported"
  /// A segment exceeds the controller's per-segment byte capacity.
  case segmentTooLong = "segmentTooLong"
  /// The transfer interleaves more than one target; every segment of one
  /// transfer addresses exactly one device.
  case mixedTargets = "mixedTargets"
  /// A zero-length write appears anywhere but as the transfer's only
  /// segment: the probe form never combines, because a repeated start after
  /// a probe has no defined meaning for the target.
  case misplacedProbe = "misplacedProbe"
  /// More than 64 segments: no legitimate device protocol composes longer
  /// repeated-start chains, and the bound keeps admission linear.
  case tooManySegments = "tooManySegments"
}

/// The validated composition of one I2C transfer: every segment targets one
/// address in one mode. The controller driver owns the wire execution and
/// the repeated-start sequencing this composition describes.
public struct I2cTransferPlan: Equatable, Sendable {
  public let target: I2cAddress
  public let mode: I2cSpeedMode
  public let segments: [I2cSegment]

  public init?(
    target: I2cAddress, mode: I2cSpeedMode, segments: [I2cSegment],
    controllerModes: Set<I2cSpeedMode>, segmentByteLimit: UInt32
  ) {
    guard !segments.isEmpty, segments.count <= 64 else { return nil }
    guard controllerModes.contains(mode) else { return nil }
    guard segmentByteLimit != 0 else { return nil }
    for segment in segments where segment.byteCount > segmentByteLimit { return nil }
    let probes = segments.filter { $0.kind == .write && $0.byteCount == 0 }
    guard probes.isEmpty || (probes.count == 1 && segments.count == 1) else { return nil }
    self.target = target
    self.mode = mode
    self.segments = segments
  }

  /// Validate or refuse with the exact reason.
  public static func validate(
    target: I2cAddress, mode: I2cSpeedMode, segments: [I2cSegment],
    controllerModes: Set<I2cSpeedMode>, segmentByteLimit: UInt32
  ) -> Result<I2cTransferPlan, I2cRefusal> {
    guard !segments.isEmpty else { return .failure(.empty) }
    guard segments.count <= 64 else { return .failure(.tooManySegments) }
    guard controllerModes.contains(mode) else { return .failure(.modeUnsupported) }
    guard segmentByteLimit != 0 else { return .failure(.modeUnsupported) }
    for segment in segments where segment.byteCount > segmentByteLimit {
      return .failure(.segmentTooLong)
    }
    let probes = segments.filter { $0.kind == .write && $0.byteCount == 0 }
    guard probes.isEmpty || (probes.count == 1 && segments.count == 1)
    else { return .failure(.misplacedProbe) }
    guard let plan = I2cTransferPlan(
      target: target, mode: mode, segments: segments,
      controllerModes: controllerModes, segmentByteLimit: segmentByteLimit)
    else { return .failure(.empty) }
    return .success(plan)
  }
}

// MARK: - I3C

/// I3C target addressing for private transfers. Dynamic addresses are seven
/// bits. The low group 0x00...0x07 is reserved, 0x7E is the broadcast
/// address and is never a target of a private transfer, and every address
/// one bit away from broadcast is excluded as well: a single-bit addressing
/// error must never deliver a private transfer to the wrong device.
public struct I3cAddress: Equatable, Sendable {
  public let dynamic: UInt8

  public init?(dynamic: UInt8) {
    guard dynamic <= 0x7f, dynamic > 0x07 else { return nil }
    let broadcastDifference = dynamic ^ 0x7e
    guard broadcastDifference != 0 else { return nil }
    guard (broadcastDifference & (broadcastDifference - 1)) != 0 else { return nil }
    self.dynamic = dynamic
  }
}

public enum I3cRefusal: String, Equatable, Sendable, Error {
  case empty = "empty"
  /// The payload exceeds the controller's bounded transfer capacity.
  case payloadTooLong = "payloadTooLong"
}

/// One validated I3C private transfer. I3C private reads and writes carry
/// their byte count in neither direction's framing, so exact submission
/// length is the whole contract; the controller owns the bus timing, the
/// dynamic-address assignment procedure and common-command-code traffic,
/// which never passes through this family admission.
public struct I3cTransferPlan: Equatable, Sendable {
  public enum Kind: UInt8, Equatable, Sendable {
    case write = 1
    case read = 2
  }

  public let target: I3cAddress
  public let kind: Kind
  public let byteCount: UInt32

  public static func validate(
    target: I3cAddress, kind: Kind, byteCount: UInt32, payloadByteLimit: UInt32
  ) -> Result<I3cTransferPlan, I3cRefusal> {
    guard byteCount != 0 else { return .failure(.empty) }
    guard byteCount <= payloadByteLimit else { return .failure(.payloadTooLong) }
    return .success(I3cTransferPlan(target: target, kind: kind, byteCount: byteCount))
  }
}

// MARK: - SPI

/// The SPI clock polarity/phase pair, exactly the mode number the wire
/// protocol names.
public enum SpiMode: UInt8, Equatable, Sendable, CaseIterable {
  case mode0 = 0
  case mode1 = 1
  case mode2 = 2
  case mode3 = 3
}

/// What one SPI controller implements: chip-select count, word-length range
/// and clock range. Zero in any bound is malformed hardware evidence and
/// refuses construction.
public struct SpiControllerShape: Equatable, Sendable {
  public let chipSelects: UInt8
  public let minimumBitsPerWord: UInt8
  public let maximumBitsPerWord: UInt8
  public let minimumClockHz: UInt32
  public let maximumClockHz: UInt32
  public let transferByteLimit: UInt32

  public init?(
    chipSelects: UInt8, minimumBitsPerWord: UInt8, maximumBitsPerWord: UInt8,
    minimumClockHz: UInt32, maximumClockHz: UInt32, transferByteLimit: UInt32
  ) {
    guard chipSelects != 0,
      (4...32).contains(minimumBitsPerWord), minimumBitsPerWord <= maximumBitsPerWord,
      maximumBitsPerWord <= 32,
      minimumClockHz != 0, minimumClockHz <= maximumClockHz,
      transferByteLimit != 0
    else { return nil }
    self.chipSelects = chipSelects
    self.minimumBitsPerWord = minimumBitsPerWord
    self.maximumBitsPerWord = maximumBitsPerWord
    self.minimumClockHz = minimumClockHz
    self.maximumClockHz = maximumClockHz
    self.transferByteLimit = transferByteLimit
  }
}

public enum SpiRefusal: String, Equatable, Sendable, Error {
  case chipSelectOutOfRange = "chipSelectOutOfRange"
  case wordLengthOutOfRange = "wordLengthOutOfRange"
  case clockOutOfRange = "clockOutOfRange"
  case empty = "empty"
  case transferTooLong = "transferTooLong"
  /// A full-duplex transfer's byte count must match the wire words exactly:
  /// the byte count must be a whole multiple of the word length in bytes,
  /// because a partial final word cannot clock.
  case raggedWordBoundary = "raggedWordBoundary"
}

/// One validated SPI transfer against a controller shape. SPI has no wire
/// addressing beyond the chip select, so admission is the whole contract:
/// mode, word length, clock, select and an exact byte count that ends on a
/// word boundary.
public struct SpiTransferPlan: Equatable, Sendable {
  public let chipSelect: UInt8
  public let mode: SpiMode
  public let bitsPerWord: UInt8
  public let clockHz: UInt32
  public let byteCount: UInt32

  public static func validate(
    chipSelect: UInt8, mode: SpiMode, bitsPerWord: UInt8, clockHz: UInt32, byteCount: UInt32,
    shape: SpiControllerShape
  ) -> Result<SpiTransferPlan, SpiRefusal> {
    guard chipSelect < shape.chipSelects else { return .failure(.chipSelectOutOfRange) }
    guard bitsPerWord >= shape.minimumBitsPerWord, bitsPerWord <= shape.maximumBitsPerWord
    else { return .failure(.wordLengthOutOfRange) }
    guard clockHz >= shape.minimumClockHz, clockHz <= shape.maximumClockHz
    else { return .failure(.clockOutOfRange) }
    guard byteCount != 0 else { return .failure(.empty) }
    guard byteCount <= shape.transferByteLimit else { return .failure(.transferTooLong) }
    let bytesPerWord = UInt32((bitsPerWord + 7) / 8)
    guard byteCount % bytesPerWord == 0 else { return .failure(.raggedWordBoundary) }
    return .success(SpiTransferPlan(
      chipSelect: chipSelect, mode: mode, bitsPerWord: bitsPerWord,
      clockHz: clockHz, byteCount: byteCount))
  }
}

// MARK: - UART

public enum UartParity: UInt8, Equatable, Sendable {
  case none = 0
  case odd = 1
  case even = 2
}

/// The line configuration of one UART, validated against the controller's
/// clocking evidence. The controller owns the baud generator and the wire;
/// this admission decides which configurations are representable at all.
public struct UartLineConfiguration: Equatable, Sendable {
  public let baudRate: UInt32
  public let dataBits: UInt8
  public let parity: UartParity
  public let twoStopBits: Bool

  public enum Refusal: String, Equatable, Sendable, Error {
    case baudOutOfRange = "baudOutOfRange"
    case dataBitsOutOfRange = "dataBitsOutOfRange"
    /// Five data bits with two stop bits is not a representable combination:
    /// the wire encoding for the shortest frame uses one and a half stop
    /// bits, which this family's exact binary configuration does not carry.
    case fiveBitsTwoStops = "fiveBitsTwoStops"
  }

  public static func validate(
    baudRate: UInt32, dataBits: UInt8, parity: UartParity, twoStopBits: Bool,
    minimumBaud: UInt32, maximumBaud: UInt32
  ) -> Result<UartLineConfiguration, Refusal> {
    guard baudRate >= minimumBaud, baudRate <= maximumBaud, minimumBaud != 0
    else { return .failure(.baudOutOfRange) }
    guard (5...8).contains(dataBits) else { return .failure(.dataBitsOutOfRange) }
    if dataBits == 5, twoStopBits { return .failure(.fiveBitsTwoStops) }
    return .success(UartLineConfiguration(
      baudRate: baudRate, dataBits: dataBits, parity: parity, twoStopBits: twoStopBits))
  }
}

// MARK: - SDIO

public enum SdioRefusal: String, Equatable, Sendable, Error {
  /// A direct (single-register) access names function seven or above; the
  /// function field carries three bits and function zero is the common I/O
  /// area, which only the host controller driver itself may use.
  case functionOutOfRange = "functionOutOfRange"
  /// The register address exceeds the 17-bit direct-access space.
  case registerOutOfRange = "registerOutOfRange"
  /// Byte mode was submitted with no payload at all.
  case empty = "empty"
  /// Block mode's zero count is the wire encoding's unbounded form; the
  /// family admits only bounded transfers.
  case unbounded = "unbounded"
  /// The block size exceeds the trusted effective function/host block-size
  /// limit.
  case blockSizeOutOfRange = "blockSizeOutOfRange"
  /// Byte mode carries more than the trusted effective byte-transfer
  /// limit.
  case byteCountOutOfRange = "byteCountOutOfRange"
  /// Block mode carries more than the 511 bounded blocks representable in
  /// the nine-bit count field; zero is already the unbounded encoding.
  case blockCountOutOfRange = "blockCountOutOfRange"
}

/// The trusted effective transfer shape of one SDIO function after
/// intersecting the function's own evidence with the host controller's.
/// SDIO byte mode may reach 512 bytes and block sizes may reach 2,048
/// bytes; smaller host or function limits are hardware evidence, never
/// client input.
public struct SdioTransferShape: Equatable, Sendable {
  public let maximumByteCount: UInt16
  public let maximumBlockSize: UInt16

  public init?(maximumByteCount: UInt16, maximumBlockSize: UInt16) {
    guard (1...512).contains(maximumByteCount),
      (1...2048).contains(maximumBlockSize)
    else { return nil }
    self.maximumByteCount = maximumByteCount
    self.maximumBlockSize = maximumBlockSize
  }
}

/// One validated SDIO transfer admission. The host controller driver owns
/// command sequencing, card initialization and the bus clock; this decides
/// which client-submitted operations are representable exact bounded
/// transfers. Function zero traffic is the host driver's own maintenance
/// channel and never passes through family admission.
public enum SdioTransferPlan: Equatable, Sendable {
  /// IO_RW_DIRECT: one byte at one register of one function.
  case direct(function: UInt8, register: UInt32, write: UInt8?)
  /// IO_RW_EXTENDED in byte mode: 1...512 bytes at a fixed or incrementing
  /// address.
  case extendedBytes(function: UInt8, register: UInt32, byteCount: UInt16, incrementing: Bool, write: Bool)
  /// IO_RW_EXTENDED in block mode: one to 511 exact bounded blocks of an
  /// exact size. Wire encoding of count zero as 512 bytes in byte mode, or
  /// as an unbounded block transfer in block mode, belongs to the controller
  /// driver; this plan carries semantic counts.
  case extendedBlocks(function: UInt8, register: UInt32, blockSize: UInt16, blockCount: UInt16, incrementing: Bool, write: Bool)

  public static func validateDirect(
    function: UInt8, register: UInt32, write: UInt8?
  ) -> Result<SdioTransferPlan, SdioRefusal> {
    guard function != 0, function <= 7 else { return .failure(.functionOutOfRange) }
    guard register < (1 << 17) else { return .failure(.registerOutOfRange) }
    return .success(.direct(function: function, register: register, write: write))
  }

  public static func validateExtendedBytes(
    function: UInt8, register: UInt32, byteCount: UInt16, incrementing: Bool, write: Bool,
    shape: SdioTransferShape
  ) -> Result<SdioTransferPlan, SdioRefusal> {
    guard function != 0, function <= 7 else { return .failure(.functionOutOfRange) }
    guard register < (1 << 17) else { return .failure(.registerOutOfRange) }
    guard byteCount != 0 else { return .failure(.empty) }
    guard byteCount <= shape.maximumByteCount else { return .failure(.byteCountOutOfRange) }
    return .success(.extendedBytes(
      function: function, register: register, byteCount: byteCount,
      incrementing: incrementing, write: write))
  }

  public static func validateExtendedBlocks(
    function: UInt8, register: UInt32, blockSize: UInt16, blockCount: UInt16,
    incrementing: Bool, write: Bool, shape: SdioTransferShape
  ) -> Result<SdioTransferPlan, SdioRefusal> {
    guard function != 0, function <= 7 else { return .failure(.functionOutOfRange) }
    guard register < (1 << 17) else { return .failure(.registerOutOfRange) }
    guard blockSize != 0, blockSize <= shape.maximumBlockSize
    else { return .failure(.blockSizeOutOfRange) }
    guard blockCount != 0 else { return .failure(.unbounded) }
    guard blockCount <= 511 else { return .failure(.blockCountOutOfRange) }
    return .success(.extendedBlocks(
      function: function, register: register, blockSize: blockSize,
      blockCount: blockCount, incrementing: incrementing, write: write))
  }
}
