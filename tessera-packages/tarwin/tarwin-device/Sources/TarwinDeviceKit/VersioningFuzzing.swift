// Driver API versioning and catalog fuzz oracle (DeviceKit.md sections 19
// and 20.4). Deterministic records boundary-encode version shape, train
// windows, required-driver populations, sunset lifecycle evidence and family
// spellings; every decision is compared with an independent transcription.

/// The deterministic Driver API versioning oracle. Train installation,
/// package transport, persistent update metadata, notification delivery and
/// the release pipeline are composition evidence; this target owns the exact
/// pure version, sunset and catalog decisions.
public struct DeviceKitVersioningFuzzTarget: Sendable {
  private static let recordBytes = 64
  private static let requiredDriverBase = 8
  private static let requiredDriverStride = 4
  private static let maximumRequiredDrivers = 4

  public init() {}

  private enum Invariant {
    static let versionShapeMismatch: UInt64 = 1
    static let admissionMismatch: UInt64 = 2
    static let trainUpdateMismatch: UInt64 = 3
    static let sunsetShapeMismatch: UInt64 = 4
    static let sunsetPhaseMismatch: UInt64 = 5
    static let catalogMismatch: UInt64 = 6
    static let catalogFormationMismatch: UInt64 = 7
  }

  private enum Coverage {
    static let admissionOperation: UInt64 = 0x10_0000
    static let trainOperation: UInt64 = 0x20_0000
    static let sunsetOperation: UInt64 = 0x30_0000
    static let catalogOperation: UInt64 = 0x40_0000
    static let invalidVersion: UInt64 = 0x1_0000
    static let absentSchedule: UInt64 = 0x2_0000
  }

  private enum Coding {
    static func byte(_ input: [UInt8], at index: Int) -> UInt8 {
      guard index >= 0, index < input.count else { return 0 }
      return input[index]
    }

    static func violation(_ invariant: UInt64) -> DeviceKitFuzzOutcome {
      .violation(.invariant(invariant))
    }

    static func linearMonth(_ version: DriverAPIVersion) -> Int {
      Int(version.year) * 12 + Int(version.month)
    }

    static func zeroBasedMonth(year: UInt16, month: UInt16) -> Int {
      Int(year) * 12 + Int(month) - 1
    }
  }

  private struct VersionEvidence {
    let year: UInt16
    let month: UInt16
    let version: DriverAPIVersion?
  }

  // MARK: Input decoding

  private static func decodeYear(_ selector: UInt8) -> UInt16 {
    switch selector % 8 {
    case 0: return 25
    case 1: return 26
    case 2: return 27
    case 3: return 28
    case 4: return 99
    case 5: return 100
    case 6: return 30
    default: return 42
    }
  }

  private static func decodeMonth(_ selector: UInt8) -> UInt16 {
    switch selector % 16 {
    case 0: return 0
    case 1: return 1
    case 2: return 10
    case 3: return 11
    case 4: return 12
    case 5: return 13
    case 6: return 2
    case 7: return 3
    case 8: return 4
    case 9: return 5
    case 10: return 6
    case 11: return 7
    case 12: return 8
    case 13: return 9
    case 14: return 10
    default: return 11
    }
  }

  private static func oracleValidVersion(year: UInt16, month: UInt16) -> Bool {
    (26...99).contains(year) && (1...12).contains(month) && (year != 26 || month >= 11)
  }

  private static func decodeVersion(
    input: [UInt8], base: Int, at offset: Int
  ) -> (evidence: VersionEvidence, outcome: DeviceKitFuzzOutcome?) {
    let year = decodeYear(Coding.byte(input, at: base + offset))
    let month = decodeMonth(Coding.byte(input, at: base + offset + 1))
    let version = DriverAPIVersion(year: year, month: month)
    guard (version != nil) == oracleValidVersion(year: year, month: month) else {
      return (
        VersionEvidence(year: year, month: month, version: version),
        Coding.violation(Invariant.versionShapeMismatch))
    }
    return (VersionEvidence(year: year, month: month, version: version), nil)
  }

  private static func decodeRequiredDriver(
    input: [UInt8], base: Int, index: Int
  ) -> (driver: RequiredDriverAPI?, shapeOutcome: DeviceKitFuzzOutcome?) {
    let descriptor = base + requiredDriverBase + index * requiredDriverStride
    let evidence = decodeVersion(input: input, base: descriptor, at: 0)
    if let outcome = evidence.outcome { return (nil, outcome) }
    guard let version = evidence.evidence.version else { return (nil, nil) }
    let identity = Coding.byte(input, at: descriptor + 2) % 4
    let package: String
    let driver: String
    switch identity {
    case 0:
      package = "com.tarwin.storage"
      driver = "block"
    case 1:
      package = "com.tarwin.network"
      driver = "wireless"
    case 2:
      package = "com.tarwin.input"
      driver = "keyboard"
    default:
      package = "com.tarwin.platform"
      driver = "clock"
    }
    return (RequiredDriverAPI(package: package, driver: driver, version: version), nil)
  }

  // MARK: Independent oracle

  private static func oracleWithinWindow(
    _ version: DriverAPIVersion, endingAt end: DriverAPIVersion
  ) -> Bool {
    let mine = Coding.linearMonth(version)
    let last = Coding.linearMonth(end)
    return mine > last - 12 && mine <= last
  }

  private static func oracleTrainUpdate(
    requiredDrivers: [RequiredDriverAPI], newWindowEnd: DriverAPIVersion
  ) -> TrainUpdateAdmission {
    let blocked = requiredDrivers.filter { !oracleWithinWindow($0.version, endingAt: newWindowEnd) }
    return blocked.isEmpty ? .allow : .blocked(blocked)
  }

  private static func oracleAddingMonths(
    _ count: Int, to version: DriverAPIVersion
  ) -> (year: UInt16, month: UInt16)? {
    let zeroBased = Coding.zeroBasedMonth(year: version.year, month: version.month) + count
    let year = zeroBased / 12
    let month = zeroBased % 12 + 1
    guard year <= 99 else { return nil }
    return (UInt16(year), UInt16(month))
  }

  private static func oracleSunsetPhase(
    target: DriverAPIVersion, train: DriverAPIVersion
  ) -> DriverAPISunsetPhase {
    let targetLinear = Coding.linearMonth(target)
    let trainLinear = Coding.linearMonth(train)
    if trainLinear < targetLinear + 9 { return .beforeNotice }
    if trainLinear == targetLinear + 9 { return .noticeMonth }
    if trainLinear < targetLinear + 12 { return .afterNoticeBeforeExit }
    return .outsideWindow
  }

  /// The independent 26.11 family catalog transcription. All current
  /// families enter at the first Driver API version; later catalog revisions
  /// must extend this table with their exact introduction month.
  private static let oracleFirstCatalogMonth = 26 * 12 + 11
  private static let oracleCatalogIntroductions: [(name: String, introduced: Int)] = [
    "UsbHost", "UsbDevice",
    "I2C", "I3C", "SPI", "UART", "GPIO", "SDIO",
    "Block", "NetworkInterface", "Wifi", "Cellular",
    "Gpu", "Display", "Backlight", "Npu", "VideoEngine",
    "Camera", "CameraSensor", "ImageSignalProcessor",
    "Audio", "Input", "Sensors", "Haptics",
    "Battery", "Charger", "UsbTypeC", "WirelessCharging", "Thermal",
    "Clock", "Regulator", "Reset", "PinControl", "PowerDomain", "Interconnect",
    "Mailbox", "RealTimeClock",
    "Biometric", "SmartCard",
    "Bluetooth", "Nfc", "Gnss", "Uwb", "Serial", "Virtio", "FirmwareUpdate", "Printer",
  ].map { (name: $0, introduced: oracleFirstCatalogMonth) }
  private static let oracleCatalogNames: [String] = oracleCatalogIntroductions.map(\.name)

  private static func oracleCatalogWellFormed() -> Bool {
    var seen = Set<String>()
    for introduction in oracleCatalogIntroductions {
      guard !introduction.name.isEmpty,
        introduction.introduced >= oracleFirstCatalogMonth,
        seen.insert(introduction.name).inserted
      else { return false }
    }
    return true
  }

  private static func oracleFamilies(in version: DriverAPIVersion) -> Set<String> {
    let versionLinear = Coding.linearMonth(version)
    return Set(
      oracleCatalogIntroductions.lazy
        .filter { $0.introduced <= versionLinear }
        .map(\.name))
  }

  private static func decodeFamily(input: [UInt8], base: Int) -> String {
    let selector = Int(Coding.byte(input, at: base + 4) % 64)
    let baseName: String
    switch selector {
    case 0..<oracleCatalogNames.count:
      baseName = oracleCatalogNames[selector]
    case 47: baseName = ""
    case 48: baseName = "UnknownFamily"
    case 49: baseName = "i2c"
    case 50: baseName = "I2C "
    case 51: baseName = "I2"
    default: baseName = oracleCatalogNames[selector % oracleCatalogNames.count]
    }

    switch Coding.byte(input, at: base + 5) % 6 {
    case 1:
      guard let first = baseName.first else { return baseName }
      return String(first).lowercased() + String(baseName.dropFirst())
    case 2: return baseName + " "
    case 3: return ""
    case 4: return String(baseName.dropLast())
    default: return baseName
    }
  }

  // MARK: Operations

  private static func executeAdmission(
    input: [UInt8], base: Int, coverage: inout Set<UInt64>
  ) -> DeviceKitFuzzOutcome? {
    let target = decodeVersion(input: input, base: base, at: 2)
    if let outcome = target.outcome { return outcome }
    let end = decodeVersion(input: input, base: base, at: 4)
    if let outcome = end.outcome { return outcome }
    guard let version = target.evidence.version, let windowEnd = end.evidence.version else {
      coverage.insert(Coverage.admissionOperation | Coverage.invalidVersion)
      return nil
    }
    let actual = admitDriverAPI(version, windowEnd: windowEnd)
    let expected: DriverAPIAdmission = oracleWithinWindow(version, endingAt: windowEnd)
      ? .admit : .refuseOutsideWindow
    guard actual == expected else { return Coding.violation(Invariant.admissionMismatch) }
    coverage.insert(Coverage.admissionOperation | (expected == .admit ? 1 : 2))
    return nil
  }

  private static func executeTrainUpdate(
    input: [UInt8], base: Int, coverage: inout Set<UInt64>, budget: inout DeviceKitFuzzBudget
  ) -> DeviceKitFuzzOutcome? {
    let end = decodeVersion(input: input, base: base, at: 2)
    if let outcome = end.outcome { return outcome }
    guard let windowEnd = end.evidence.version else {
      coverage.insert(Coverage.trainOperation | Coverage.invalidVersion)
      return nil
    }
    let count = Int(Coding.byte(input, at: base + 4) % UInt8(maximumRequiredDrivers + 1))
    var required: [RequiredDriverAPI] = []
    var invalidDrivers = 0
    for index in 0..<count {
      guard budget.consume() else { return .incomplete }
      let decoded = decodeRequiredDriver(input: input, base: base, index: index)
      if let outcome = decoded.shapeOutcome { return outcome }
      if let driver = decoded.driver {
        required.append(driver)
      } else {
        invalidDrivers += 1
      }
    }
    let actual = admitTrainUpdate(requiredDrivers: required, newWindowEnd: windowEnd)
    let expected = oracleTrainUpdate(requiredDrivers: required, newWindowEnd: windowEnd)
    guard actual == expected else { return Coding.violation(Invariant.trainUpdateMismatch) }
    let blockedCount: Int
    switch expected {
    case .allow: blockedCount = 0
    case .blocked(let blocked): blockedCount = blocked.count
    }
    coverage.insert(
      Coverage.trainOperation | UInt64(blockedCount << 4) | UInt64(invalidDrivers)
        | (blockedCount == 0 ? 0x100 : 0x200))
    return nil
  }

  private static func executeSunset(
    input: [UInt8], base: Int, coverage: inout Set<UInt64>
  ) -> DeviceKitFuzzOutcome? {
    let targetEvidence = decodeVersion(input: input, base: base, at: 2)
    if let outcome = targetEvidence.outcome { return outcome }
    let trainEvidence = decodeVersion(input: input, base: base, at: 4)
    if let outcome = trainEvidence.outcome { return outcome }
    guard let target = targetEvidence.evidence.version else {
      coverage.insert(Coverage.sunsetOperation | Coverage.invalidVersion)
      return nil
    }
    guard let train = trainEvidence.evidence.version else {
      coverage.insert(Coverage.sunsetOperation | Coverage.invalidVersion | 0x10)
      return nil
    }

    let actual = DriverAPISunsetSchedule(target: target)
    let expectedExists = oracleAddingMonths(9, to: target) != nil
      && oracleAddingMonths(12, to: target) != nil
    guard (actual != nil) == expectedExists else {
      return Coding.violation(Invariant.sunsetShapeMismatch)
    }
    guard let schedule = actual else {
      coverage.insert(Coverage.sunsetOperation | Coverage.absentSchedule)
      return nil
    }
    let targetLinear = Coding.linearMonth(target)
    guard schedule.target == target,
      Coding.linearMonth(schedule.makerNotification) == targetLinear + 9,
      Coding.linearMonth(schedule.leavesWindow) == targetLinear + 12
    else {
      return Coding.violation(Invariant.sunsetShapeMismatch)
    }
    let expectedPhase = oracleSunsetPhase(target: target, train: train)
    guard schedule.phase(at: train) == expectedPhase else {
      return Coding.violation(Invariant.sunsetPhaseMismatch)
    }
    let phaseCoverage: UInt64
    switch expectedPhase {
    case .beforeNotice: phaseCoverage = 1
    case .noticeMonth: phaseCoverage = 2
    case .afterNoticeBeforeExit: phaseCoverage = 3
    case .outsideWindow: phaseCoverage = 4
    }
    coverage.insert(Coverage.sunsetOperation | phaseCoverage)
    return nil
  }

  private static func executeCatalog(
    input: [UInt8], base: Int, coverage: inout Set<UInt64>
  ) -> DeviceKitFuzzOutcome? {
    let evidence = decodeVersion(input: input, base: base, at: 2)
    if let outcome = evidence.outcome { return outcome }
    guard let version = evidence.evidence.version else {
      coverage.insert(Coverage.catalogOperation | Coverage.invalidVersion)
      return nil
    }
    guard DriverAPICatalog.wellFormed == oracleCatalogWellFormed() else {
      return Coding.violation(Invariant.catalogFormationMismatch)
    }
    let family = decodeFamily(input: input, base: base)
    let expectedFamilies = oracleFamilies(in: version)
    guard DriverAPICatalog.families(in: version) == expectedFamilies,
      DriverAPICatalog.contains(family, in: version) == expectedFamilies.contains(family)
    else {
      return Coding.violation(Invariant.catalogMismatch)
    }
    coverage.insert(
      Coverage.catalogOperation
        | (expectedFamilies.contains(family) ? 1 : 2))
    return nil
  }

  /// Execute one input. Every record and required-driver descriptor consumes
  /// cooperative budget before use; incomplete execution is reported rather
  /// than passing partial work.
  public func execute(
    input: [UInt8], budget: inout DeviceKitFuzzBudget
  ) -> DeviceKitFuzzOutcome {
    var coverage = Set<UInt64>()
    let recordCount = max(1, (input.count + Self.recordBytes - 1) / Self.recordBytes)
    for record in 0..<recordCount {
      guard budget.consume() else { return .incomplete }
      let base = record * Self.recordBytes
      let outcome: DeviceKitFuzzOutcome?
      switch Coding.byte(input, at: base) % 4 {
      case 0:
        outcome = Self.executeAdmission(input: input, base: base, coverage: &coverage)
      case 1:
        outcome = Self.executeTrainUpdate(
          input: input, base: base, coverage: &coverage, budget: &budget)
      case 2:
        outcome = Self.executeSunset(input: input, base: base, coverage: &coverage)
      default:
        outcome = Self.executeCatalog(input: input, base: base, coverage: &coverage)
      }
      if let outcome { return outcome }
    }
    return .completed(coverage: coverage.sorted())
  }
}

/// Convenience target binding for one Driver API versioning campaign closure.
public func executeDeviceKitVersioningFuzzInput(
  _ input: [UInt8], budget: inout DeviceKitFuzzBudget
) -> DeviceKitFuzzOutcome {
  DeviceKitVersioningFuzzTarget().execute(input: input, budget: &budget)
}
