import TarwinBoot

// Admission of normalized facts discovered by firmware. Missing discovery
// results must not be reported as a supported version or capability.
public struct PlatformFacts {
  public var mobile: Bool
  public var uefi: Bool
  public var verified: Bool
  public var firmwareMajor: UInt16
  public var firmwareMinor: UInt16
  public var tableMajor: UInt16
  public var tableMinor: UInt16
  public var iommuCoversAll: Bool
  public var protectedRoot: Bool
  public var monotonicCounter: Bool
  public var sealedStorage: Bool
  public var entropySource: Bool
  public var memoryBytes: UInt64
  public var storageBytes: UInt64
  public var nvme: Bool
  public var storageMajor: UInt16
  public var storageMinor: UInt16

  public init(
    mobile: Bool, uefi: Bool, verified: Bool, firmwareMajor: UInt16, firmwareMinor: UInt16,
    tableMajor: UInt16, tableMinor: UInt16, iommuCoversAll: Bool, protectedRoot: Bool,
    monotonicCounter: Bool, sealedStorage: Bool, entropySource: Bool, memoryBytes: UInt64,
    storageBytes: UInt64, nvme: Bool, storageMajor: UInt16, storageMinor: UInt16
  ) {
    self.mobile = mobile
    self.uefi = uefi
    self.verified = verified
    self.firmwareMajor = firmwareMajor
    self.firmwareMinor = firmwareMinor
    self.tableMajor = tableMajor
    self.tableMinor = tableMinor
    self.iommuCoversAll = iommuCoversAll
    self.protectedRoot = protectedRoot
    self.monotonicCounter = monotonicCounter
    self.sealedStorage = sealedStorage
    self.entropySource = entropySource
    self.memoryBytes = memoryBytes
    self.storageBytes = storageBytes
    self.nvme = nvme
    self.storageMajor = storageMajor
    self.storageMinor = storageMinor
  }
}

func atLeast(_ major: UInt16, minor: UInt16, needMajor: UInt16, needMinor: UInt16) -> Bool {
  return major > needMajor || (major == needMajor && minor >= needMinor)
}

/// The first section 5.2 platform requirement whose evidence is missing or
/// too weak. The cases are evidence, not user copy: both boot chains turn one
/// into the TARWIN-B0004 reason they print, while composition code can test
/// the exact cause without duplicating the admission rules.
public enum PlatformRequirementRefusal: Equatable, Sendable {
  /// Firmware or the verified boot chain did not authenticate this boot.
  case verifiedBootMissing
  /// UEFI firmware is below 2.9.
  case uefiTooOld
  /// ACPI on a UEFI machine is below 6.4.
  case acpiTooOld
  /// The device-tree specification level on a SoC machine is below 0.4.
  case deviceTreeTooOld
  /// A raw device-tree payload was started for a non-mobile machine. Raw
  /// payload admission is scoped to phones and tablets; other machines use
  /// the UEFI application.
  case unsupportedSoCFormFactor
  /// Firmware did not prove that every DMA-capable device is behind an IOMMU.
  case iommuCoverageMissing
  /// No TPM 2.0 or DICE secure element root of trust was observed.
  case protectedRootMissing
  /// The root of trust has no usable monotonic rollback counter.
  case monotonicCounterMissing
  /// The root of trust has no usable sealed protected-slot storage.
  case sealedStorageMissing
  /// No hardware entropy source produced boot seed evidence.
  case entropySourceMissing
  /// Installed memory is below the machine form factor's floor.
  case insufficientMemory
  /// Boot storage is absent or below 256 GB.
  case bootStorageTooSmall
  /// Boot storage is below NVMe 1.4 or UFS 4.0.
  case bootStorageTooOld
}

/// Evaluate the section 5.2 platform rows and return the first exact refusal.
///
/// The order is the user-facing diagnostic order historically used by the
/// UEFI application: proof of boot authority first, then firmware interface
/// versions, machine isolation and root-of-truth capabilities, entropy and
/// finally capacity. `nil` means the normalized facts describe a supported
/// platform. This function performs no I/O and never treats absent discovery
/// as a supported zero version.
public func platformRequirementRefusal(_ facts: PlatformFacts) -> PlatformRequirementRefusal? {
  if !facts.verified { return .verifiedBootMissing }
  if facts.uefi {
    if !atLeast(facts.firmwareMajor, minor: facts.firmwareMinor, needMajor: 2, needMinor: 9) {
      return .uefiTooOld
    }
    if !atLeast(facts.tableMajor, minor: facts.tableMinor, needMajor: 6, needMinor: 4) {
      return .acpiTooOld
    }
  } else {
    if !atLeast(facts.tableMajor, minor: facts.tableMinor, needMajor: 0, needMinor: 4) {
      return .deviceTreeTooOld
    }
    if !facts.mobile { return .unsupportedSoCFormFactor }
  }
  if !facts.iommuCoversAll { return .iommuCoverageMissing }
  if !facts.protectedRoot { return .protectedRootMissing }
  if !facts.monotonicCounter { return .monotonicCounterMissing }
  if !facts.sealedStorage { return .sealedStorageMissing }
  if !facts.entropySource { return .entropySourceMissing }
  let minimum: UInt64 = facts.mobile ? 8_589_934_592 : 17_179_869_184
  if facts.memoryBytes < minimum { return .insufficientMemory }
  if facts.storageBytes < 256_000_000_000 { return .bootStorageTooSmall }
  if facts.nvme {
    if !atLeast(facts.storageMajor, minor: facts.storageMinor, needMajor: 1, needMinor: 4) {
      return .bootStorageTooOld
    }
  } else if !atLeast(facts.storageMajor, minor: facts.storageMinor, needMajor: 4, needMinor: 0) {
    return .bootStorageTooOld
  }
  return nil
}

/// Whether the normalized platform facts meet every section 5.2 row.
///
/// This compatibility predicate is exactly `platformRequirementRefusal` with
/// its evidence erased. New composition code should keep the refusal instead
/// of rediscovering it with a second copy of the rules.
public func admitsPlatform(_ facts: PlatformFacts) -> Bool {
  platformRequirementRefusal(facts) == nil
}

public struct CpuIntersection {
  public var count: UInt32
  public var common: UInt64
  public var refused: Bool

  public init(count: UInt32, common: UInt64, refused: Bool) {
    self.count = count
    self.common = common
    self.refused = refused
  }
}

public func addProcessor(_ state: inout CpuIntersection, mandatory: Bool, optional: UInt64) -> Bool
{
  if !mandatory || state.count >= UInt32(FirmwareProcessor.maximumCount) || state.refused {
    state.refused = true
    return false
  }
  state.common = state.count == 0 ? optional : state.common & optional
  state.count += 1
  return true
}

/// The result of binding the processor that executed tarboot to firmware's
/// enabled-processor inventory.
///
/// Firmware inventory discovery establishes which processors exist; the
/// architecture probe establishes what the boot processor is. Section 5.1
/// admission is complete only when those two evidence sets name the same
/// machine. This checked binding is intentionally separate from the feature
/// intersection: a boot processor missing from the inventory is malformed
/// machine evidence even when its own registers satisfy every feature.
public enum BootProcessorInventoryAdmission: Equatable, Sendable {
  /// The boot processor occurs exactly once, at this inventory position.
  case admitted(index: Int)
  /// The inventory contains no processor at all.
  case emptyInventory
  /// No inventory entry carries the boot processor's hardware identity.
  case bootProcessorAbsent
  /// More than one entry carries the boot processor's hardware identity.
  /// Normal discovery parsers already reject duplicate identities; retaining
  /// the evidence here keeps a manually staged or future inventory source
  /// fail-closed as well.
  case duplicateBootProcessor
  /// The input exceeds Tarwin's normative physical-processor bound. The
  /// bound is machine evidence, not a truncation permission.
  case inventoryExceedsSupportedBound
}

/// Bind `bootHardwareID` to exactly one entry of firmware's immutable
/// processor inventory.
///
/// The scan is total, bounded by `FirmwareProcessor.maximumCount` and uses no
/// allocation or firmware re-reads. It does not prove that any entry has the
/// architecture's mandatory features; callers still admit every entry's own
/// evidence into `CpuIntersection`. Success means only that the processor
/// which read its own boot evidence is one of the processors firmware
/// enabled, so skipping it while enumerating secondaries cannot drop it out
/// of the machine-wide inventory.
public func admitBootProcessorInventory(
  _ inventory: UnsafeBufferPointer<FirmwareProcessor>, bootHardwareID: UInt64
) -> BootProcessorInventoryAdmission {
  guard !inventory.isEmpty else { return .emptyInventory }
  guard inventory.count <= FirmwareProcessor.maximumCount else {
    return .inventoryExceedsSupportedBound
  }
  var bootIndex: Int?
  for index in inventory.indices where inventory[index].hardwareID == bootHardwareID {
    guard bootIndex == nil else { return .duplicateBootProcessor }
    bootIndex = index
  }
  guard let bootIndex else { return .bootProcessorAbsent }
  return .admitted(index: bootIndex)
}

/// Proof that the platform and its complete processor inventory passed the
/// section 5 admission checks. Construction is limited to
/// `admitTarwinPlatform`; boot preparation requires this token so hardware
/// admission is part of the composition rather than caller discipline.
public struct PlatformAdmission: Equatable, Sendable {
  /// Number of firmware-enabled processors that individually presented the
  /// architecture's mandatory feature evidence.
  public let processorCount: UInt32
  /// Optional feature bits common to every admitted processor. Zero is a
  /// valid intersection; the mandatory evidence is represented by admission
  /// itself and is not re-encoded here.
  public let commonOptionalFeatures: UInt64

  fileprivate init(processorCount: UInt32, commonOptionalFeatures: UInt64) {
    self.processorCount = processorCount
    self.commonOptionalFeatures = commonOptionalFeatures
  }
}

/// Exact reason `admitTarwinPlatform` refuses a machine.
public enum TarwinPlatformAdmissionRefusal: Equatable, Sendable {
  /// A normalized section 5.2 platform row is missing or too weak.
  case platform(PlatformRequirementRefusal)
  /// Firmware enabled no processor whose own evidence was admitted.
  case processorInventoryEmpty
  /// At least one firmware-enabled processor missed mandatory evidence, the
  /// inventory exceeded the supported bound, or the inventory was poisoned by
  /// a repeated admission attempt.
  case processorInventoryRefused
}

/// Evaluate platform and complete-processor evidence with exact refusal
/// evidence. This is the checked form of `admitTarwinPlatform`; it performs
/// no I/O and consumes no one-shot machine state.
public func tarwinPlatformAdmissionRefusal(
  facts: PlatformFacts, processors: CpuIntersection
) -> TarwinPlatformAdmissionRefusal? {
  if let requirement = platformRequirementRefusal(facts) { return .platform(requirement) }
  if processors.refused { return .processorInventoryRefused }
  if processors.count == 0 { return .processorInventoryEmpty }
  return nil
}

/// Admit the normalized platform evidence required by section 5.
///
/// `facts` is the firmware/platform discovery boundary and `processors` must
/// have been built by calling `addProcessor` once for every firmware-enabled
/// CPU with fresh per-CPU evidence. A zero-count or refused inventory is not
/// a supported machine. The returned token carries only the admission result
/// and feature intersection; it does not make the underlying evidence mutable
/// boot authority.
public func admitTarwinPlatform(
  facts: PlatformFacts, processors: CpuIntersection
) -> PlatformAdmission? {
  guard tarwinPlatformAdmissionRefusal(facts: facts, processors: processors) == nil
  else { return nil }
  return PlatformAdmission(
    processorCount: processors.count, commonOptionalFeatures: processors.common)
}

/// Concise TARWIN-B0004 reason text for an exact admission refusal.
///
/// The diagnostic code remains the machine-readable contract; this text is
/// the operator explanation printed beside it by both loader forms. Keeping
/// the mapping here prevents the UEFI application and raw payload from
/// drifting into different interpretations of the same admission rules.
public func platformAdmissionRefusalReason(
  _ refusal: TarwinPlatformAdmissionRefusal
) -> StaticString {
  switch refusal {
  case .platform(.verifiedBootMissing): return "Secure Boot or chain verification is not enforcing"
  case .platform(.uefiTooOld): return "firmware is older than UEFI 2.9"
  case .platform(.acpiTooOld): return "ACPI is older than 6.4"
  case .platform(.deviceTreeTooOld): return "the device-tree specification is older than 0.4"
  case .platform(.unsupportedSoCFormFactor): return "the raw payload does not support this machine form"
  case .platform(.iommuCoverageMissing): return "no IOMMU covers every DMA-capable device"
  case .platform(.protectedRootMissing): return "no TPM 2.0 or DICE secure element root of trust"
  case .platform(.monotonicCounterMissing): return "the root of trust has no monotonic rollback counter"
  case .platform(.sealedStorageMissing): return "the root of trust has no sealed protected-slot storage"
  case .platform(.entropySourceMissing): return "no hardware entropy source"
  case .platform(.insufficientMemory): return "installed memory is below the section 5.2 floor"
  case .platform(.bootStorageTooSmall): return "boot storage is absent or smaller than 256 GB"
  case .platform(.bootStorageTooOld): return "boot storage is older than NVMe 1.4 or UFS 4.0"
  case .processorInventoryEmpty: return "firmware enabled no admissible processor"
  case .processorInventoryRefused: return "a processor is missing mandatory section 5.1 evidence"
  }
}
