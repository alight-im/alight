import TarwinIPC

/// The durable self-test outcome a block device most recently reported.
/// `unknown` means the device or driver has supplied no completed-result
/// evidence; it is not a passing result.
public enum BlockSelfTestResult: UInt32 {
  case unknown = 0
  case passed = 1
  case failed = 2
  case aborted = 3
  case running = 4
}

/// One device-health report of the block control plane. Wear is measured in
/// thousandths of percent of rated endurance consumed (100,000 is the rated
/// end of life; larger values are over-endurance evidence), or `UInt32.max`
/// when wear evidence is unavailable. Temperature is
/// millikelvin, with zero meaning unknown rather than absolute zero.
/// `mediaErrors` is the device-reported count of media error events, or
/// `UInt64.max` when the device and driver provide no such counter. The
/// generation belongs to the reporting driver instance and orders reports
/// inside that instance; it is never zero.
public struct BlockDeviceHealth: Equatable {
  public let generation: UInt64
  public let wearMilliPercent: UInt32
  public let temperatureMilliKelvin: UInt32
  public let mediaErrors: UInt64
  public let selfTest: BlockSelfTestResult

  private static let kind: UInt32 = 0xfe

  public init?(
    generation: UInt64, wearMilliPercent: UInt32, temperatureMilliKelvin: UInt32,
    mediaErrors: UInt64, selfTest: BlockSelfTestResult
  ) {
    guard generation != 0 else { return nil }
    self.generation = generation
    self.wearMilliPercent = wearMilliPercent
    self.temperatureMilliKelvin = temperatureMilliKelvin
    self.mediaErrors = mediaErrors
    self.selfTest = selfTest
  }

  /// Encode the report as one 64-byte control record. Word 0 is version 1
  /// plus kind 0xfe, word 1 the self-test result, words 2/3 the generation,
  /// words 4/5 wear and temperature, words 6/7 the media-error count, and
  /// every later word zero.
  public func record() -> RingRecord {
    var r = RingRecord()
    r.words[0] = 1 | Self.kind << 16
    r.words[1] = selfTest.rawValue
    set(&r, 2, generation)
    r.words[4] = wearMilliPercent
    r.words[5] = temperatureMilliKelvin
    set(&r, 6, mediaErrors)
    return r
  }

  /// Strictly decode one health control record. Unknown enumerations,
  /// nonzero reserved words and a zero generation are malformed rather than
  /// silently degraded health evidence.
  public init?(record r: borrowing RingRecord) {
    guard r.words[0] & 0xffff == 1, (r.words[0] >> 16) & 0xff == Self.kind,
      r.words[0] >> 24 == 0,
      let selfTest = BlockSelfTestResult(rawValue: r.words[1])
    else { return nil }
    for i in 8..<32 where r.words[i] != 0 { return nil }
    self.init(
      generation: get(r, 2), wearMilliPercent: r.words[4],
      temperatureMilliKelvin: r.words[5], mediaErrors: get(r, 6), selfTest: selfTest)
  }
}

/// The control-plane record union a block family endpoint accepts. Keeping
/// this decode in one place prevents a registration, a health report and a
/// data-ring operation from being interpreted through the wrong shape.
public enum BlockControlRecord: Equatable {
  case registration(BlockDeviceRegistration)
  case health(BlockDeviceHealth)

  public init?(record: borrowing RingRecord) {
    if let registration = BlockDeviceRegistration(record: record) {
      self = .registration(registration)
    } else if let health = BlockDeviceHealth(record: record) {
      self = .health(health)
    } else {
      return nil
    }
  }

  public func record() -> RingRecord {
    switch self {
    case .registration(let registration): return registration.record()
    case .health(let health): return health.record()
    }
  }
}
