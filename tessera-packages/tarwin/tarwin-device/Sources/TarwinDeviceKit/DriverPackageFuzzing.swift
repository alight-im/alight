// Driver-package family-protocol fuzz oracle (DeviceKit.md sections 7, 8.6
// and 20.4). Deterministic records describe typed package facts, signing
// evidence and installation evidence; the target compares every decision
// with an independent transcription of manifest validation and admission.

/// The deterministic driver-package oracle. Package archives, signatures,
/// catalogs, installer transport and user interaction are composition
/// evidence; this target owns the exact pure decisions after those layers
/// have supplied typed facts.
public struct DeviceKitDriverPackageFuzzTarget: Sendable {
  private static let recordBytes = 96
  private static let driverBase = 8
  private static let driverStride = 10
  private static let maximumDrivers = 4
  private static let firmwareBase = 56
  private static let firmwareStride = 4
  private static let maximumFirmware = 3

  public init() {}

  private enum Invariant {
    static let validationMismatch: UInt64 = 1
    static let signatureMismatch: UInt64 = 2
    static let consentMismatch: UInt64 = 3
  }

  private enum Coverage {
    static let validationOperation: UInt64 = 0x10_0000
    static let admissionOperation: UInt64 = 0x20_0000
    static let validManifest: UInt64 = 0x1_0000
    static let rejectedManifest: UInt64 = 0x2_0000
  }

  private struct DriverFacts {
    let name: String
    let executable: String
    let hasMatchDictionary: Bool
    let offered: [String]
    let used: [String]
    let sharedProcess: Bool
  }

  private enum Coding {
    static func byte(_ input: [UInt8], at index: Int) -> UInt8 {
      guard index >= 0, index < input.count else { return 0 }
      return input[index]
    }

    static func violation(_ invariant: UInt64) -> DeviceKitFuzzOutcome {
      .violation(.invariant(invariant))
    }

  }

  // MARK: Input decoding

  private static func decodeName(selector: UInt8, index: Int) -> String {
    switch selector % 8 {
    case 0: return "driver-\(index)"
    case 1: return ""
    case 2: return "shared-name"
    case 3: return "video"
    case 4: return "input"
    case 5: return "network"
    case 6: return "driver-alternate"
    default: return "driver-\(index)-ordinary"
    }
  }

  private static func decodeExecutable(selector: UInt8, index: Int) -> String {
    switch selector % 5 {
    case 0: return "Executables/driver-\(index)"
    case 1: return ""
    case 2: return "Executables/shared"
    case 3: return "Executables/ordinary"
    default: return "Executables/driver-\(index)-alternate"
    }
  }

  private static func decodeFamily(selector: UInt8, existing: [String]) -> String? {
    switch selector % 13 {
    case 0: return "I2C"
    case 1: return "GPIO"
    case 2: return "UsbDevice"
    case 3: return "Gpu"
    case 4: return "Display"
    case 5: return "Block"
    case 6: return "Audio"
    case 7: return "UnknownFamily"
    case 8: return ""
    case 9: return existing.first ?? "I2C"
    case 10: return "i2c"
    case 11: return "Virtio"
    default: return nil
    }
  }

  private static func decodeFamilies(input: [UInt8], base: Int) -> [String] {
    var families: [String] = []
    for slot in 0..<3 {
      guard let family = decodeFamily(
        selector: Coding.byte(input, at: base + slot), existing: families)
      else { continue }
      families.append(family)
    }
    return families
  }

  private static func decodeDriver(input: [UInt8], recordBase: Int, index: Int) -> DriverFacts {
    let base = recordBase + driverBase + index * driverStride
    return DriverFacts(
      name: decodeName(selector: Coding.byte(input, at: base), index: index),
      executable: decodeExecutable(selector: Coding.byte(input, at: base + 1), index: index),
      hasMatchDictionary: Coding.byte(input, at: base + 2) % 4 != 1,
      offered: decodeFamilies(input: input, base: base + 3),
      used: decodeFamilies(input: input, base: base + 6),
      sharedProcess: Coding.byte(input, at: base + 9) & 1 != 0)
  }

  private static func decodeFirmwarePath(selector: UInt8, index: Int, existing: [String]) -> String? {
    switch selector % 8 {
    case 0: return "Firmware/resource-\(index).bin"
    case 1: return ""
    case 2: return existing.first ?? "Firmware/shared.bin"
    case 3: return "Firmware/shared.bin"
    default: return nil
    }
  }

  private static func decodeManifest(input: [UInt8], base: Int) -> DriverPackageManifest {
    let bits = Coding.byte(input, at: base + 1)
    let license: String
    if bits & 0x08 != 0 {
      license = bits & 0x20 != 0 ? "" : "MIT"
    } else {
      license = bits & 0x40 != 0 ? "GPL-3.0-or-later" : "GPL-3.0-only"
    }

    let driverCount: Int
    if bits & 0x10 != 0 {
      driverCount = 0
    } else {
      driverCount = 1 + Int(Coding.byte(input, at: base + 2) % UInt8(maximumDrivers))
    }

    let versionMonth: UInt16 = Coding.byte(input, at: base + 3) & 1 == 0 ? 11 : 12
    let deviceKit = DriverAPIVersion(year: 26, month: versionMonth)!
    let validMatch = MatchDictionary(forms: [(key: "pci.vendor", form: .present)], score: 100)!

    var drivers: [DriverManifestEntry] = []
    for index in 0..<driverCount {
      let facts = decodeDriver(input: input, recordBase: base, index: index)
      drivers.append(
        DriverManifestEntry(
          name: facts.name,
          executable: facts.executable,
          matchDictionaries: facts.hasMatchDictionary ? [validMatch] : [],
          familiesOffered: facts.offered,
          familiesUsed: facts.used,
          power: DriverPowerCapabilities(runtimeIdleMilliseconds: 0, wakeEvents: []),
          processModel: facts.sharedProcess ? .shared : .perDevice))
    }

    var firmware: [DriverFirmwareResource] = []
    for index in 0..<maximumFirmware {
      let resourceBase = base + firmwareBase + index * firmwareStride
      guard let path = decodeFirmwarePath(
        selector: Coding.byte(input, at: resourceBase), index: index,
        existing: firmware.map(\.path))
      else { continue }
      firmware.append(DriverFirmwareResource(path: path))
    }

    return DriverPackageManifest(
      isDriverKind: bits & 0x01 == 0,
      modulesAreDriverProfile: bits & 0x02 == 0,
      hasSourceReproducibilityRecord: bits & 0x04 == 0,
      deviceKit: deviceKit,
      license: license,
      drivers: drivers,
      firmware: firmware)
  }

  // MARK: Independent oracle

  /// The independent 26.11 catalog transcription. Keeping this table in the
  /// oracle makes an accidental production-table omission visible rather than
  /// validating the table against itself.
  private static let oracleCatalogNames: [String] = [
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
  ]

  private static func oracleCatalogContains(_ family: String) -> Bool {
    oracleCatalogNames.contains(family)
  }

  private static func oracleAdmitsDriverUse(_ family: String) -> Bool {
    switch family {
    case "I2C", "I3C", "SPI", "UART", "GPIO", "SDIO",
      "Clock", "Regulator", "Reset", "PinControl", "PowerDomain", "Interconnect",
      "Mailbox", "RealTimeClock", "UsbDevice":
      return true
    default:
      return false
    }
  }

  /// Exact independent transcription of the validation accumulation order:
  /// package facts first, then each driver in input order, then firmware in
  /// input order. Duplicate checks still occur for empty or unknown names
  /// because the set insertion is part of the malformed-shape evidence.
  private static func oracleValidateDriverPackage(
    _ manifest: DriverPackageManifest
  ) -> [DriverPackageRejection] {
    var rejections: [DriverPackageRejection] = []
    if !manifest.isDriverKind { rejections.append(.notDriverKind) }
    if !manifest.modulesAreDriverProfile { rejections.append(.moduleOutsideDriverProfile) }
    if !manifest.hasSourceReproducibilityRecord {
      rejections.append(.missingSourceReproducibilityRecord)
    }
    if manifest.license != "GPL-3.0-only" && manifest.license != "GPL-3.0-or-later" {
      rejections.append(.licenseNotGPLv3)
    }
    if manifest.drivers.isEmpty { rejections.append(.noDrivers) }

    var driverNames = Set<String>()
    for driver in manifest.drivers {
      if driver.name.isEmpty { rejections.append(.emptyDriverName) }
      if !driverNames.insert(driver.name).inserted { rejections.append(.duplicateDriverName) }
      if driver.executable.isEmpty { rejections.append(.emptyExecutable) }
      if driver.matchDictionaries.isEmpty { rejections.append(.noMatchDictionaries) }

      var offered = Set<String>()
      for family in driver.familiesOffered {
        if family.isEmpty {
          rejections.append(.emptyOfferedFamily)
        } else if !oracleCatalogContains(family) {
          rejections.append(.unknownOfferedFamily)
        }
        if !offered.insert(family).inserted { rejections.append(.duplicateOfferedFamily) }
      }

      var used = Set<String>()
      for family in driver.familiesUsed {
        if family.isEmpty {
          rejections.append(.emptyUsedFamily)
        } else if !oracleCatalogContains(family) {
          rejections.append(.unknownUsedFamily)
        } else if !oracleAdmitsDriverUse(family) {
          rejections.append(.familyNotDriverUsable)
        }
        if !used.insert(family).inserted { rejections.append(.duplicateUsedFamily) }
      }

      if driver.processModel == .shared
        && (offered.contains("Gpu") || offered.contains("Display"))
      {
        rejections.append(.sharedModelForbiddenByFamily)
      }
    }

    var firmwarePaths = Set<String>()
    for resource in manifest.firmware {
      if resource.path.isEmpty { rejections.append(.emptyFirmwarePath) }
      if !firmwarePaths.insert(resource.path).inserted {
        rejections.append(.duplicateFirmwarePath)
      }
    }
    return rejections
  }

  private static func oracleAdmitSignature(
    _ signature: DriverPackageSignature,
    developerMode: Bool,
    deviceSelectedForDevelopment: Bool
  ) -> DriverSignatureAdmission {
    switch signature {
    case .pipeline, .makerPipeline:
      return .accept
    case .development:
      if !developerMode { return .refuseDevelopmentOnCertifiedDevice }
      return deviceSelectedForDevelopment ? .accept : .refuseDevelopmentNotSelected
    }
  }

  // MARK: Operations

  private static func executeValidation(
    input: [UInt8], base: Int, coverage: inout Set<UInt64>, budget: inout DeviceKitFuzzBudget
  ) -> DeviceKitFuzzOutcome? {
    let manifest = decodeManifest(input: input, base: base)
    for driver in manifest.drivers {
      guard budget.consume() else { return .incomplete }
      for _ in driver.familiesOffered + driver.familiesUsed {
        guard budget.consume() else { return .incomplete }
      }
    }
    for _ in manifest.firmware {
      guard budget.consume() else { return .incomplete }
    }

    let actual = validateDriverPackage(manifest)
    let expected = oracleValidateDriverPackage(manifest)
    guard actual == expected else {
      return Coding.violation(Invariant.validationMismatch)
    }
    coverage.insert(
      Coverage.validationOperation
        | (expected.isEmpty ? Coverage.validManifest : Coverage.rejectedManifest)
        | UInt64(min(expected.count, 0xff)))
    return nil
  }

  private static func executeAdmission(
    input: [UInt8], base: Int, coverage: inout Set<UInt64>
  ) -> DeviceKitFuzzOutcome? {
    let signature: DriverPackageSignature
    switch Coding.byte(input, at: base + 1) % 3 {
    case 0: signature = .pipeline
    case 1: signature = .makerPipeline
    default: signature = .development
    }
    let mode = Coding.byte(input, at: base + 2)
    let developerMode = mode & 1 != 0
    let selected = mode & 2 != 0
    let generic = Coding.byte(input, at: base + 3) & 1 != 0

    let actualSignature = admitDriverSignature(
      signature, developerMode: developerMode, deviceSelectedForDevelopment: selected)
    let expectedSignature = oracleAdmitSignature(
      signature, developerMode: developerMode, deviceSelectedForDevelopment: selected)
    guard actualSignature == expectedSignature else {
      return Coding.violation(Invariant.signatureMismatch)
    }

    let actualConsent = peripheralInstallRequiresUserConsent(isGenericClassDriver: generic)
    let expectedConsent = !generic
    guard actualConsent == expectedConsent else {
      return Coding.violation(Invariant.consentMismatch)
    }

    let signatureCoverage: UInt64
    switch signature {
    case .pipeline: signatureCoverage = 0x10
    case .makerPipeline: signatureCoverage = 0x20
    case .development: signatureCoverage = 0x30
    }
    coverage.insert(
      Coverage.admissionOperation | signatureCoverage | UInt64(mode & 3)
        | (generic ? 0x100 : 0))
    return nil
  }

  /// Execute one input. Every record, driver entry, family entry and firmware
  /// resource consumes cooperative budget before use; incomplete execution is
  /// reported rather than passing partial work.
  public func execute(
    input: [UInt8], budget: inout DeviceKitFuzzBudget
  ) -> DeviceKitFuzzOutcome {
    var coverage = Set<UInt64>()
    let recordCount = max(1, (input.count + Self.recordBytes - 1) / Self.recordBytes)
    for record in 0..<recordCount {
      guard budget.consume() else { return .incomplete }
      let base = record * Self.recordBytes
      let outcome: DeviceKitFuzzOutcome?
      if Coding.byte(input, at: base) & 1 == 0 {
        outcome = Self.executeValidation(
          input: input, base: base, coverage: &coverage, budget: &budget)
      } else {
        outcome = Self.executeAdmission(input: input, base: base, coverage: &coverage)
      }
      if let outcome { return outcome }
    }
    return .completed(coverage: coverage.sorted())
  }
}

/// Convenience target binding for one driver-package campaign closure.
public func executeDeviceKitDriverPackageFuzzInput(
  _ input: [UInt8], budget: inout DeviceKitFuzzBudget
) -> DeviceKitFuzzOutcome {
  DeviceKitDriverPackageFuzzTarget().execute(input: input, budget: &budget)
}
