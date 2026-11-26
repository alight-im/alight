// Driver-package shape, signing admission, installation consent and process
// model validation (DeviceKit.md sections 7 and 8.6). Pure decision logic:
// the package manager, installer and manager shell own archives, signatures,
// catalogs, processes and user interaction.

/// The process model declared by one driver (section 8.6). The manifest
/// spelling is `perDevice` for the default and `shared` for one process
/// serving every bound node.
public enum DriverProcessModel: String, Equatable, Sendable {
  case perDevice = "perDevice"
  case shared = "shared"
}

/// The power capabilities field of a driver manifest entry. The manager does
/// not interpret family-specific wake events here; it carries them verbatim
/// to the power service after validating the bounded shape.
public struct DriverPowerCapabilities: Equatable, Sendable {
  public let runtimeIdleMilliseconds: UInt64
  public let wakeEvents: [String]

  public init(runtimeIdleMilliseconds: UInt64, wakeEvents: [String] = []) {
    self.runtimeIdleMilliseconds = runtimeIdleMilliseconds
    self.wakeEvents = wakeEvents
  }
}

/// One driver entry in a driver package manifest (section 7.1).
public struct DriverManifestEntry: Equatable, Sendable {
  public let name: String
  public let executable: String
  public let matchDictionaries: [MatchDictionary]
  public let familiesOffered: [String]
  public let familiesUsed: [String]
  public let power: DriverPowerCapabilities
  public let processModel: DriverProcessModel

  public init(
    name: String, executable: String, matchDictionaries: [MatchDictionary],
    familiesOffered: [String], familiesUsed: [String],
    power: DriverPowerCapabilities, processModel: DriverProcessModel = .perDevice
  ) {
    self.name = name
    self.executable = executable
    self.matchDictionaries = matchDictionaries
    self.familiesOffered = familiesOffered
    self.familiesUsed = familiesUsed
    self.power = power
    self.processModel = processModel
  }
}

/// A firmware resource declaration (section 7.1). Resources of other kinds
/// are outside DeviceKit's validation boundary; this type is only the
/// firmware entries the manager may later hand to a driver.
public struct DriverFirmwareResource: Equatable, Sendable {
  public let path: String

  public init(path: String) {
    self.path = path
  }
}

/// The parts of the package manifest DeviceKit is required to enforce. TIR
/// package parsing, module validation and reproducibility rebuilding are
/// owned by the package pipeline; this validator receives their typed facts.
public struct DriverPackageManifest: Equatable, Sendable {
  public let isDriverKind: Bool
  public let modulesAreDriverProfile: Bool
  public let hasSourceReproducibilityRecord: Bool
  public let deviceKit: DriverAPIVersion
  public let license: String
  public let drivers: [DriverManifestEntry]
  public let firmware: [DriverFirmwareResource]

  public init(
    isDriverKind: Bool, modulesAreDriverProfile: Bool,
    hasSourceReproducibilityRecord: Bool, deviceKit: DriverAPIVersion,
    license: String, drivers: [DriverManifestEntry], firmware: [DriverFirmwareResource] = []
  ) {
    self.isDriverKind = isDriverKind
    self.modulesAreDriverProfile = modulesAreDriverProfile
    self.hasSourceReproducibilityRecord = hasSourceReproducibilityRecord
    self.deviceKit = deviceKit
    self.license = license
    self.drivers = drivers
    self.firmware = firmware
  }
}

public enum DriverPackageRejection: Equatable, Sendable {
  case notDriverKind
  case moduleOutsideDriverProfile
  case missingSourceReproducibilityRecord
  case licenseNotGPLv3
  case noDrivers
  case emptyDriverName
  case duplicateDriverName
  case emptyExecutable
  case noMatchDictionaries
  case duplicateOfferedFamily
  case duplicateUsedFamily
  case emptyOfferedFamily
  case emptyUsedFamily
  case unknownOfferedFamily
  case unknownUsedFamily
  /// The named family exists but section 18.4 gives drivers no authority to
  /// consume it. A manifest cannot use `uses` to reach a system-service,
  /// KMetal, kernel-only or application-only family.
  case familyNotDriverUsable
  case sharedModelForbiddenByFamily
  case emptyFirmwarePath
  case duplicateFirmwarePath
}

/// Validate the normative package shape. This is deliberately fail-closed:
/// malformed duplication and empty identity fields are packaging errors even
/// though a permissive caller could sometimes ignore them.
public func validateDriverPackage(_ manifest: DriverPackageManifest) -> [DriverPackageRejection] {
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

    let catalog = DriverAPICatalog.families(in: manifest.deviceKit)
    var offered = Set<String>()
    for family in driver.familiesOffered {
      if family.isEmpty {
        rejections.append(.emptyOfferedFamily)
      } else if !catalog.contains(family) {
        rejections.append(.unknownOfferedFamily)
      }
      if !offered.insert(family).inserted { rejections.append(.duplicateOfferedFamily) }
    }
    var used = Set<String>()
    for family in driver.familiesUsed {
      if family.isEmpty {
        rejections.append(.emptyUsedFamily)
      } else if !catalog.contains(family) {
        rejections.append(.unknownUsedFamily)
      } else if !FamilyAuthority.admitsDriverUse(family) {
        rejections.append(.familyNotDriverUsable)
      }
      if !used.insert(family).inserted { rejections.append(.duplicateUsedFamily) }
    }

    // Section 8.6: GPU and display families forbid the shared model. A
    // driver offering either one may never serve other nodes in one process.
    if driver.processModel == .shared
      && (offered.contains("Gpu") || offered.contains("Display"))
    {
      rejections.append(.sharedModelForbiddenByFamily)
    }
  }

  var firmwarePaths = Set<String>()
  for resource in manifest.firmware {
    if resource.path.isEmpty { rejections.append(.emptyFirmwarePath) }
    if !firmwarePaths.insert(resource.path).inserted { rejections.append(.duplicateFirmwarePath) }
  }
  return rejections
}

/// The signing evidence the pipeline presents for a package. Certified
/// devices accept pipeline signatures, including a maker driver signed by the
/// pipeline on the maker's behalf. Development signatures are meaningful only
/// in developer mode and only for devices the developer selected.
public enum DriverPackageSignature: Equatable, Sendable {
  case pipeline
  case makerPipeline
  case development
}

public enum DriverSignatureAdmission: Equatable, Sendable {
  case accept
  case refuseDevelopmentNotSelected
  case refuseDevelopmentOnCertifiedDevice
}

public func admitDriverSignature(
  _ signature: DriverPackageSignature,
  developerMode: Bool,
  deviceSelectedForDevelopment: Bool
) -> DriverSignatureAdmission {
  switch signature {
  case .pipeline, .makerPipeline:
    return .accept
  case .development:
    guard developerMode else { return .refuseDevelopmentOnCertifiedDevice }
    return deviceSelectedForDevelopment ? .accept : .refuseDevelopmentNotSelected
  }
}

/// Section 7.3: a peripheral that needs a non-generic driver requires the
/// user's consent before on-demand installation. Built-in-hardware drivers
/// shipped in the system image, and generic class drivers from the
/// distribution catalog, do not use that consent prompt.
public func peripheralInstallRequiresUserConsent(isGenericClassDriver: Bool) -> Bool {
  !isGenericClassDriver
}
