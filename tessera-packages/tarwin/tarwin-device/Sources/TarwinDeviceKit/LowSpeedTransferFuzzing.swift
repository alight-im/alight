// Low-speed transfer family-protocol fuzz adapters (DeviceKit.md section
// 20.4). These adapters give deterministic meaning to campaign bytes for the
// stateless I2C, I3C, SPI, UART and SDIO admission decisions of section 10.3.
// Every input is a sequence of fixed-size client-operation records; a short
// final record is zero padded. Hardware evidence is fixture state, never
// decoded from client bytes.
//
// The numeric encodings are hostile-client oracle inputs, not wire formats.
// Fields use little-endian byte order where they carry integers. Rather than
// waiting for random bytes to land exactly on admission boundaries, integer
// fields use the low four bits as an edge selector: zero, one, just below the
// range, the range endpoints, just above them, doubled upper bounds and the
// integer maximum are all directly representable, while other selectors use
// the integer modulo a range slightly wider than the valid one. Mutation of
// one byte therefore moves across both ordinary values and exact boundaries.

private enum LowSpeedTransferFuzzCoding {
  static func byte(_ input: [UInt8], at index: Int) -> UInt8 {
    index < input.count ? input[index] : 0
  }

  static func uint16(_ input: [UInt8], at index: Int) -> UInt16 {
    UInt16(byte(input, at: index)) | UInt16(byte(input, at: index + 1)) << 8
  }

  static func uint32(_ input: [UInt8], at index: Int) -> UInt32 {
    UInt32(byte(input, at: index))
      | UInt32(byte(input, at: index + 1)) << 8
      | UInt32(byte(input, at: index + 2)) << 16
      | UInt32(byte(input, at: index + 3)) << 24
  }

  /// Map one raw integer into exact boundary evidence and ordinary values.
  /// The selector is the raw integer's low nibble; selectors ten through
  /// fifteen keep the raw value modulo a range two wider than the valid
  /// range. The bounds used here are small fixture bounds, so the doubling
  /// and widening arithmetic cannot overflow.
  static func ranged32(_ raw: UInt32, minimum: UInt32, maximum: UInt32) -> UInt32 {
    return switch raw & 0x0f {
    case 0: 0
    case 1: 1
    case 2: minimum == 0 ? 0 : minimum - 1
    case 3: minimum
    case 4: minimum + 1
    case 5: maximum == 0 ? 0 : maximum - 1
    case 6: maximum
    case 7: maximum + 1
    case 8: UInt32.max
    case 9: maximum * 2
    default: raw % (maximum + 2)
    }
  }

  static func ranged8(_ raw: UInt8, minimum: UInt8, maximum: UInt8) -> UInt8 {
    UInt8(truncatingIfNeeded: ranged32(
      UInt32(raw), minimum: UInt32(minimum), maximum: UInt32(maximum)))
  }

  static func violation(_ invariant: UInt64) -> DeviceKitFuzzOutcome {
    .violation(.invariant(invariant))
  }
}

// MARK: - I2C

/// Fuzz oracle for I2C address/segment decoding and transfer admission. The
/// fixed controller implements standard, fast and fast-plus modes with a
/// 512-byte segment capacity; high-speed mode is therefore a valid client
/// encoding that admission must refuse.
public struct DeviceKitI2cFuzzTarget: Sendable {
  private typealias Coding = LowSpeedTransferFuzzCoding

  private enum Invariant {
    static let outcomeMismatch: UInt64 = 1
    static let addressShapeMismatch: UInt64 = 2
    static let segmentShapeMismatch: UInt64 = 3
  }

  private static let recordBytes = 17
  private static let segmentByteLimit: UInt32 = 512
  private static let controllerModes: Set<I2cSpeedMode> = [.standard, .fast, .fastPlus]

  public init() {}

  private static func mode(_ byte: UInt8) -> I2cSpeedMode {
    return switch byte % 4 {
    case 0: .standard
    case 1: .fast
    case 2: .fastPlus
    default: .highSpeed
    }
  }

  private static func refusalEdge(_ refusal: I2cRefusal) -> UInt64 {
    return switch refusal {
    case .empty: 1
    case .modeUnsupported: 2
    case .segmentTooLong: 3
    case .mixedTargets: 4
    case .misplacedProbe: 5
    case .tooManySegments: 6
    }
  }

  /// Independent transcription of the admission ordering in LowSpeed.swift.
  /// A nil result is acceptance; the production plan equality check then
  /// proves the accepted value carries exactly the submitted composition.
  private static func expectedRefusal(
    mode: I2cSpeedMode, segments: [I2cSegment]
  ) -> I2cRefusal? {
    guard !segments.isEmpty else { return .empty }
    guard segments.count <= 64 else { return .tooManySegments }
    guard controllerModes.contains(mode) else { return .modeUnsupported }
    for segment in segments where segment.byteCount > segmentByteLimit {
      return .segmentTooLong
    }
    let probes = segments.filter { $0.kind == .write && $0.byteCount == 0 }
    guard probes.isEmpty || (probes.count == 1 && segments.count == 1) else {
      return .misplacedProbe
    }
    return nil
  }

  /// Execute the input as seventeen-byte I2C operation records: mode,
  /// address form, address integer, segment population and four repeating
  /// segment descriptors. Segment admission itself consumes one budget unit
  /// because both decoding and validation are linear in the chain length.
  public func execute(
    input: [UInt8], budget: inout DeviceKitFuzzBudget
  ) -> DeviceKitFuzzOutcome {
    var coverage = Set<UInt64>()
    let baseCoverage: UInt64 = 0x10_0000
    let recordCount = max(1, (input.count + Self.recordBytes - 1) / Self.recordBytes)

    for record in 0..<recordCount {
      guard budget.consume() else { return .incomplete }
      let base = record * Self.recordBytes
      let mode = Self.mode(Coding.byte(input, at: base))
      let tenBit = Coding.byte(input, at: base + 1) % 2 == 1
      let addressBoundary: UInt32 = tenBit ? 0x3ff : 0x77
      let addressMinimum: UInt32 = tenBit ? 0 : 0x08
      let addressValue = UInt16(truncatingIfNeeded: Coding.ranged32(
        UInt32(Coding.uint16(input, at: base + 2)),
        minimum: addressMinimum, maximum: addressBoundary))
      let expectedValid = tenBit ? addressValue <= 0x3ff : (0x08...0x77).contains(addressValue)
      let actualAddress = tenBit
        ? I2cAddress(tenBit: addressValue)
        : I2cAddress(sevenBit: addressValue)
      guard (actualAddress != nil) == expectedValid else {
        return Coding.violation(Invariant.addressShapeMismatch)
      }
      if let actualAddress {
        let expectedAddress: I2cAddress = tenBit ? .tenBit(addressValue) : .sevenBit(addressValue)
        guard actualAddress == expectedAddress else {
          return Coding.violation(Invariant.addressShapeMismatch)
        }
      }
      coverage.insert(baseCoverage | (expectedValid ? 1 : 2))
      guard let target = actualAddress else { continue }

      let segmentCount = Int(Coding.byte(input, at: base + 4) % 70)
      var segments: [I2cSegment] = []
      var segmentEncodingValid = true
      for index in 0..<segmentCount {
        guard budget.consume() else { return .incomplete }
        let descriptor = base + 5 + (index % 4) * 3
        let kind: I2cSegment.Kind = Coding.byte(input, at: descriptor) % 2 == 0 ? .write : .read
        let byteCount = Coding.ranged32(
          UInt32(Coding.uint16(input, at: descriptor + 1)),
          minimum: 0, maximum: Self.segmentByteLimit)
        let expectedSegmentValid = byteCount <= 65_535 && !(kind == .read && byteCount == 0)
        let segment = I2cSegment(kind: kind, byteCount: byteCount)
        guard (segment != nil) == expectedSegmentValid else {
          return Coding.violation(Invariant.segmentShapeMismatch)
        }
        if let segment {
          guard segment.kind == kind, segment.byteCount == byteCount else {
            return Coding.violation(Invariant.segmentShapeMismatch)
          }
          segments.append(segment)
        } else {
          segmentEncodingValid = false
        }
      }
      coverage.insert(baseCoverage | (segmentEncodingValid ? 4 : 8))
      guard segmentEncodingValid else { continue }

      let actual = I2cTransferPlan.validate(
        target: target, mode: mode, segments: segments,
        controllerModes: Self.controllerModes, segmentByteLimit: Self.segmentByteLimit)
      if let expectedRefusal = Self.expectedRefusal(mode: mode, segments: segments) {
        guard case .failure(let refusal) = actual, refusal == expectedRefusal else {
          return Coding.violation(Invariant.outcomeMismatch)
        }
        coverage.insert(baseCoverage | 0x100 | Self.refusalEdge(refusal))
      } else {
        guard case .success(let plan) = actual,
          plan.target == target, plan.mode == mode, plan.segments == segments
        else {
          return Coding.violation(Invariant.outcomeMismatch)
        }
        coverage.insert(baseCoverage | 0x10)
      }
    }
    return .completed(coverage: coverage.sorted())
  }
}

/// Convenience target binding for one I2C campaign closure.
public func executeDeviceKitI2cFuzzInput(
  _ input: [UInt8], budget: inout DeviceKitFuzzBudget
) -> DeviceKitFuzzOutcome {
  DeviceKitI2cFuzzTarget().execute(input: input, budget: &budget)
}

// MARK: - I3C

/// Fuzz oracle for I3C dynamic-address decoding and bounded private-transfer
/// admission. The fixed controller payload capacity is 256 bytes.
public struct DeviceKitI3cFuzzTarget: Sendable {
  private typealias Coding = LowSpeedTransferFuzzCoding

  private enum Invariant {
    static let outcomeMismatch: UInt64 = 1
    static let addressShapeMismatch: UInt64 = 2
  }

  private static let recordBytes = 6
  private static let payloadByteLimit: UInt32 = 256

  public init() {}

  private static func refusalEdge(_ refusal: I3cRefusal) -> UInt64 {
    return switch refusal {
    case .empty: 1
    case .payloadTooLong: 2
    }
  }

  private static func addressIsValid(_ dynamic: UInt8) -> Bool {
    guard dynamic <= 0x7f, dynamic > 0x07 else { return false }
    let broadcastDifference = dynamic ^ 0x7e
    guard broadcastDifference != 0 else { return false }
    return (broadcastDifference & (broadcastDifference - 1)) != 0
  }

  private static func expectedRefusal(byteCount: UInt32) -> I3cRefusal? {
    guard byteCount != 0 else { return .empty }
    guard byteCount <= payloadByteLimit else { return .payloadTooLong }
    return nil
  }

  /// Execute six-byte I3C records: direction, dynamic address and a
  /// thirty-two-bit boundary-mapped payload length.
  public func execute(
    input: [UInt8], budget: inout DeviceKitFuzzBudget
  ) -> DeviceKitFuzzOutcome {
    var coverage = Set<UInt64>()
    let baseCoverage: UInt64 = 0x20_0000
    let recordCount = max(1, (input.count + Self.recordBytes - 1) / Self.recordBytes)

    for record in 0..<recordCount {
      guard budget.consume() else { return .incomplete }
      let base = record * Self.recordBytes
      let kind: I3cTransferPlan.Kind = Coding.byte(input, at: base) % 2 == 0 ? .write : .read
      let dynamic = Coding.byte(input, at: base + 1)
      let expectedValid = Self.addressIsValid(dynamic)
      let actualAddress = I3cAddress(dynamic: dynamic)
      guard (actualAddress != nil) == expectedValid else {
        return Coding.violation(Invariant.addressShapeMismatch)
      }
      if let actualAddress {
        guard actualAddress.dynamic == dynamic else {
          return Coding.violation(Invariant.addressShapeMismatch)
        }
      }
      coverage.insert(baseCoverage | (expectedValid ? 1 : 2))
      guard let target = actualAddress else { continue }

      let byteCount = Coding.ranged32(
        Coding.uint32(input, at: base + 2), minimum: 0, maximum: Self.payloadByteLimit)
      let actual = I3cTransferPlan.validate(
        target: target, kind: kind, byteCount: byteCount,
        payloadByteLimit: Self.payloadByteLimit)
      if let expectedRefusal = Self.expectedRefusal(byteCount: byteCount) {
        guard case .failure(let refusal) = actual, refusal == expectedRefusal else {
          return Coding.violation(Invariant.outcomeMismatch)
        }
        coverage.insert(baseCoverage | 0x100 | Self.refusalEdge(refusal))
      } else {
        guard case .success(let plan) = actual,
          plan.target == target, plan.kind == kind, plan.byteCount == byteCount
        else {
          return Coding.violation(Invariant.outcomeMismatch)
        }
        coverage.insert(baseCoverage | 0x10)
      }
    }
    return .completed(coverage: coverage.sorted())
  }
}

/// Convenience target binding for one I3C campaign closure.
public func executeDeviceKitI3cFuzzInput(
  _ input: [UInt8], budget: inout DeviceKitFuzzBudget
) -> DeviceKitFuzzOutcome {
  DeviceKitI3cFuzzTarget().execute(input: input, budget: &budget)
}

// MARK: - SPI

/// Fuzz oracle for SPI transfer admission against one fixed controller:
/// two chip selects, four-to-sixteen-bit words, one-to-fifty megahertz clock
/// and a 4,096-byte transfer capacity.
public struct DeviceKitSpiFuzzTarget: Sendable {
  private typealias Coding = LowSpeedTransferFuzzCoding

  private enum Invariant {
    static let outcomeMismatch: UInt64 = 1
    static let malformedFixture: UInt64 = 2
  }

  private static let recordBytes = 11

  public init() {}

  private static func mode(_ byte: UInt8) -> SpiMode {
    return switch byte % 4 {
    case 0: .mode0
    case 1: .mode1
    case 2: .mode2
    default: .mode3
    }
  }

  private static func refusalEdge(_ refusal: SpiRefusal) -> UInt64 {
    return switch refusal {
    case .chipSelectOutOfRange: 1
    case .wordLengthOutOfRange: 2
    case .clockOutOfRange: 3
    case .empty: 4
    case .transferTooLong: 5
    case .raggedWordBoundary: 6
    }
  }

  private static func expectedRefusal(
    chipSelect: UInt8, bitsPerWord: UInt8, clockHz: UInt32, byteCount: UInt32,
    shape: SpiControllerShape
  ) -> SpiRefusal? {
    guard chipSelect < shape.chipSelects else { return .chipSelectOutOfRange }
    guard bitsPerWord >= shape.minimumBitsPerWord, bitsPerWord <= shape.maximumBitsPerWord
    else { return .wordLengthOutOfRange }
    guard clockHz >= shape.minimumClockHz, clockHz <= shape.maximumClockHz
    else { return .clockOutOfRange }
    guard byteCount != 0 else { return .empty }
    guard byteCount <= shape.transferByteLimit else { return .transferTooLong }
    let bytesPerWord = UInt32((bitsPerWord + 7) / 8)
    guard byteCount % bytesPerWord == 0 else { return .raggedWordBoundary }
    return nil
  }

  /// Execute eleven-byte SPI records: select, mode, word length, clock and
  /// byte count. The shape is hardware evidence and is not fuzz-controlled.
  public func execute(
    input: [UInt8], budget: inout DeviceKitFuzzBudget
  ) -> DeviceKitFuzzOutcome {
    guard let shape = SpiControllerShape(
      chipSelects: 2, minimumBitsPerWord: 4, maximumBitsPerWord: 16,
      minimumClockHz: 1_000_000, maximumClockHz: 50_000_000,
      transferByteLimit: 4_096)
    else { return Coding.violation(Invariant.malformedFixture) }

    var coverage = Set<UInt64>()
    let baseCoverage: UInt64 = 0x30_0000
    let recordCount = max(1, (input.count + Self.recordBytes - 1) / Self.recordBytes)

    for record in 0..<recordCount {
      guard budget.consume() else { return .incomplete }
      let base = record * Self.recordBytes
      let chipSelect = Coding.byte(input, at: base)
      let mode = Self.mode(Coding.byte(input, at: base + 1))
      let bitsPerWord = Coding.ranged8(
        Coding.byte(input, at: base + 2),
        minimum: shape.minimumBitsPerWord, maximum: shape.maximumBitsPerWord)
      let clockHz = Coding.ranged32(
        Coding.uint32(input, at: base + 3),
        minimum: shape.minimumClockHz, maximum: shape.maximumClockHz)
      let byteCount = Coding.ranged32(
        Coding.uint32(input, at: base + 7), minimum: 0, maximum: shape.transferByteLimit)

      let actual = SpiTransferPlan.validate(
        chipSelect: chipSelect, mode: mode, bitsPerWord: bitsPerWord,
        clockHz: clockHz, byteCount: byteCount, shape: shape)
      if let expectedRefusal = Self.expectedRefusal(
        chipSelect: chipSelect, bitsPerWord: bitsPerWord,
        clockHz: clockHz, byteCount: byteCount, shape: shape)
      {
        guard case .failure(let refusal) = actual, refusal == expectedRefusal else {
          return Coding.violation(Invariant.outcomeMismatch)
        }
        coverage.insert(baseCoverage | 0x100 | Self.refusalEdge(refusal))
      } else {
        guard case .success(let plan) = actual,
          plan.chipSelect == chipSelect, plan.mode == mode,
          plan.bitsPerWord == bitsPerWord, plan.clockHz == clockHz,
          plan.byteCount == byteCount
        else {
          return Coding.violation(Invariant.outcomeMismatch)
        }
        coverage.insert(baseCoverage | 0x10)
      }
    }
    return .completed(coverage: coverage.sorted())
  }
}

/// Convenience target binding for one SPI campaign closure.
public func executeDeviceKitSpiFuzzInput(
  _ input: [UInt8], budget: inout DeviceKitFuzzBudget
) -> DeviceKitFuzzOutcome {
  DeviceKitSpiFuzzTarget().execute(input: input, budget: &budget)
}

// MARK: - UART

/// Fuzz oracle for UART line-configuration admission. The fixed controller
/// evidence is a 300-to-3,000,000 baud clocking range.
public struct DeviceKitUartFuzzTarget: Sendable {
  private typealias Coding = LowSpeedTransferFuzzCoding

  private enum Invariant {
    static let outcomeMismatch: UInt64 = 1
  }

  private static let recordBytes = 7
  private static let minimumBaud: UInt32 = 300
  private static let maximumBaud: UInt32 = 3_000_000

  public init() {}

  private static func parity(_ byte: UInt8) -> UartParity {
    return switch byte % 3 {
    case 0: .none
    case 1: .odd
    default: .even
    }
  }

  private static func refusalEdge(_ refusal: UartLineConfiguration.Refusal) -> UInt64 {
    return switch refusal {
    case .baudOutOfRange: 1
    case .dataBitsOutOfRange: 2
    case .fiveBitsTwoStops: 3
    }
  }

  private static func expectedRefusal(
    baudRate: UInt32, dataBits: UInt8, twoStopBits: Bool
  ) -> UartLineConfiguration.Refusal? {
    guard baudRate >= minimumBaud, baudRate <= maximumBaud else { return .baudOutOfRange }
    guard (5...8).contains(dataBits) else { return .dataBitsOutOfRange }
    if dataBits == 5, twoStopBits { return .fiveBitsTwoStops }
    return nil
  }

  /// Execute seven-byte UART records: boundary-mapped baud rate, data-bit
  /// count, parity and the two-stop-bits flag.
  public func execute(
    input: [UInt8], budget: inout DeviceKitFuzzBudget
  ) -> DeviceKitFuzzOutcome {
    var coverage = Set<UInt64>()
    let baseCoverage: UInt64 = 0x40_0000
    let recordCount = max(1, (input.count + Self.recordBytes - 1) / Self.recordBytes)

    for record in 0..<recordCount {
      guard budget.consume() else { return .incomplete }
      let base = record * Self.recordBytes
      let baudRate = Coding.ranged32(
        Coding.uint32(input, at: base),
        minimum: Self.minimumBaud, maximum: Self.maximumBaud)
      let dataBits = Coding.ranged8(Coding.byte(input, at: base + 4), minimum: 5, maximum: 8)
      let parity = Self.parity(Coding.byte(input, at: base + 5))
      let twoStopBits = Coding.byte(input, at: base + 6) % 2 == 1

      let actual = UartLineConfiguration.validate(
        baudRate: baudRate, dataBits: dataBits, parity: parity,
        twoStopBits: twoStopBits,
        minimumBaud: Self.minimumBaud, maximumBaud: Self.maximumBaud)
      if let expectedRefusal = Self.expectedRefusal(
        baudRate: baudRate, dataBits: dataBits, twoStopBits: twoStopBits)
      {
        guard case .failure(let refusal) = actual, refusal == expectedRefusal else {
          return Coding.violation(Invariant.outcomeMismatch)
        }
        coverage.insert(baseCoverage | 0x100 | Self.refusalEdge(refusal))
      } else {
        guard case .success(let configuration) = actual,
          configuration.baudRate == baudRate, configuration.dataBits == dataBits,
          configuration.parity == parity, configuration.twoStopBits == twoStopBits
        else {
          return Coding.violation(Invariant.outcomeMismatch)
        }
        coverage.insert(baseCoverage | 0x10)
      }
    }
    return .completed(coverage: coverage.sorted())
  }
}

/// Convenience target binding for one UART campaign closure.
public func executeDeviceKitUartFuzzInput(
  _ input: [UInt8], budget: inout DeviceKitFuzzBudget
) -> DeviceKitFuzzOutcome {
  DeviceKitUartFuzzTarget().execute(input: input, budget: &budget)
}

// MARK: - SDIO

/// Fuzz oracle for SDIO direct, extended-byte and extended-block admission.
/// The trusted effective shape is 256 bytes in byte mode and 1,024-byte
/// blocks, deliberately smaller than the protocol maxima so client overflow
/// and exact trusted-limit behavior are both exercised.
public struct DeviceKitSdioFuzzTarget: Sendable {
  private typealias Coding = LowSpeedTransferFuzzCoding

  private enum Invariant {
    static let outcomeMismatch: UInt64 = 1
    static let malformedFixture: UInt64 = 2
  }

  private static let recordBytes = 12

  public init() {}

  private static func refusalEdge(_ refusal: SdioRefusal) -> UInt64 {
    return switch refusal {
    case .functionOutOfRange: 1
    case .registerOutOfRange: 2
    case .empty: 3
    case .unbounded: 4
    case .blockSizeOutOfRange: 5
    case .byteCountOutOfRange: 6
    case .blockCountOutOfRange: 7
    }
  }

  private static func expectedDirectRefusal(
    function: UInt8, register: UInt32
  ) -> SdioRefusal? {
    guard function != 0, function <= 7 else { return .functionOutOfRange }
    guard register < (1 << 17) else { return .registerOutOfRange }
    return nil
  }

  private static func expectedBytesRefusal(
    function: UInt8, register: UInt32, byteCount: UInt16, shape: SdioTransferShape
  ) -> SdioRefusal? {
    guard function != 0, function <= 7 else { return .functionOutOfRange }
    guard register < (1 << 17) else { return .registerOutOfRange }
    guard byteCount != 0 else { return .empty }
    guard byteCount <= shape.maximumByteCount else { return .byteCountOutOfRange }
    return nil
  }

  private static func expectedBlocksRefusal(
    function: UInt8, register: UInt32, blockSize: UInt16, blockCount: UInt16,
    shape: SdioTransferShape
  ) -> SdioRefusal? {
    guard function != 0, function <= 7 else { return .functionOutOfRange }
    guard register < (1 << 17) else { return .registerOutOfRange }
    guard blockSize != 0, blockSize <= shape.maximumBlockSize else {
      return .blockSizeOutOfRange
    }
    guard blockCount != 0 else { return .unbounded }
    guard blockCount <= 511 else { return .blockCountOutOfRange }
    return nil
  }

  /// Execute twelve-byte SDIO records. Byte zero selects direct,
  /// extended-byte or extended-block form; byte one is the function, bytes
  /// two through five the boundary-mapped register, bytes six and seven the
  /// operation's count or block-size evidence, bytes eight and nine block
  /// count evidence, byte ten the incrementing/write flags and byte eleven
  /// the direct write payload.
  public func execute(
    input: [UInt8], budget: inout DeviceKitFuzzBudget
  ) -> DeviceKitFuzzOutcome {
    guard let shape = SdioTransferShape(maximumByteCount: 256, maximumBlockSize: 1_024)
    else { return Coding.violation(Invariant.malformedFixture) }

    var coverage = Set<UInt64>()
    let baseCoverage: UInt64 = 0x50_0000
    let recordCount = max(1, (input.count + Self.recordBytes - 1) / Self.recordBytes)

    for record in 0..<recordCount {
      guard budget.consume() else { return .incomplete }
      let base = record * Self.recordBytes
      let form = Coding.byte(input, at: base) % 3
      let function = Coding.byte(input, at: base + 1)
      let register = Coding.ranged32(
        Coding.uint32(input, at: base + 2), minimum: 0, maximum: (1 << 17) - 1)
      let quantityRaw = Coding.uint16(input, at: base + 6)
      let blockCount = UInt16(truncatingIfNeeded: Coding.ranged32(
        UInt32(Coding.uint16(input, at: base + 8)), minimum: 0, maximum: 600))
      let incrementing = Coding.byte(input, at: base + 10) & 1 != 0
      let writeFlag = Coding.byte(input, at: base + 10) & 2 != 0
      let writeByte = Coding.byte(input, at: base + 11)

      let actual: Result<SdioTransferPlan, SdioRefusal>
      let expectedRefusal: SdioRefusal?
      let expectedPlan: SdioTransferPlan?
      switch form {
      case 0:
        let write = writeFlag ? writeByte : nil
        actual = SdioTransferPlan.validateDirect(
          function: function, register: register, write: write)
        expectedRefusal = Self.expectedDirectRefusal(function: function, register: register)
        expectedPlan = expectedRefusal == nil
          ? .direct(function: function, register: register, write: write)
          : nil
      case 1:
        let byteCount = UInt16(truncatingIfNeeded: Coding.ranged32(
          UInt32(quantityRaw), minimum: 0, maximum: 256))
        actual = SdioTransferPlan.validateExtendedBytes(
          function: function, register: register, byteCount: byteCount,
          incrementing: incrementing, write: writeFlag, shape: shape)
        expectedRefusal = Self.expectedBytesRefusal(
          function: function, register: register, byteCount: byteCount, shape: shape)
        expectedPlan = expectedRefusal == nil
          ? .extendedBytes(
            function: function, register: register, byteCount: byteCount,
            incrementing: incrementing, write: writeFlag)
          : nil
      default:
        let blockSize = UInt16(truncatingIfNeeded: Coding.ranged32(
          UInt32(quantityRaw), minimum: 0, maximum: 1_024))
        actual = SdioTransferPlan.validateExtendedBlocks(
          function: function, register: register, blockSize: blockSize,
          blockCount: blockCount, incrementing: incrementing, write: writeFlag,
          shape: shape)
        expectedRefusal = Self.expectedBlocksRefusal(
          function: function, register: register, blockSize: blockSize,
          blockCount: blockCount, shape: shape)
        expectedPlan = expectedRefusal == nil
          ? .extendedBlocks(
            function: function, register: register, blockSize: blockSize,
            blockCount: blockCount, incrementing: incrementing, write: writeFlag)
          : nil
      }

      if let expectedRefusal {
        guard case .failure(let refusal) = actual, refusal == expectedRefusal else {
          return Coding.violation(Invariant.outcomeMismatch)
        }
        coverage.insert(baseCoverage | 0x100 | Self.refusalEdge(refusal))
      } else {
        guard case .success(let plan) = actual,
          let expectedPlan,
          plan == expectedPlan
        else {
          return Coding.violation(Invariant.outcomeMismatch)
        }
        coverage.insert(baseCoverage | ((UInt64(form) + 1) << 4))
      }
    }
    return .completed(coverage: coverage.sorted())
  }
}

/// Convenience target binding for one SDIO campaign closure.
public func executeDeviceKitSdioFuzzInput(
  _ input: [UInt8], budget: inout DeviceKitFuzzBudget
) -> DeviceKitFuzzOutcome {
  DeviceKitSdioFuzzTarget().execute(input: input, budget: &budget)
}
