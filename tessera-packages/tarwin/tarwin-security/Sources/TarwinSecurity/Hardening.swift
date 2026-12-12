public enum CpuArchitecture: Equatable, Sendable {
  case aarch64
  case x64
  case rv64
}

public struct CpuFeatures: OptionSet, Equatable, Sendable {
  public let rawValue: UInt64
  public init(rawValue: UInt64) { self.rawValue = rawValue }

  public static let aarch64Base = Self(rawValue: 1 << 0)
  public static let aarch64VHE = Self(rawValue: 1 << 1)
  public static let aarch64PAN = Self(rawValue: 1 << 2)
  public static let aarch64PAN2 = Self(rawValue: 1 << 3)
  public static let aarch64TGran16 = Self(rawValue: 1 << 4)
  public static let gicv3 = Self(rawValue: 1 << 5)
  public static let genericTimer = Self(rawValue: 1 << 6)
  public static let psci11 = Self(rawValue: 1 << 7)

  public static let x64v3 = Self(rawValue: 1 << 8)
  public static let cetUser = Self(rawValue: 1 << 9)
  public static let cetSupervisor = Self(rawValue: 1 << 10)
  public static let smep = Self(rawValue: 1 << 11)
  public static let smap = Self(rawValue: 1 << 12)
  public static let umip = Self(rawValue: 1 << 13)
  public static let x2apic = Self(rawValue: 1 << 14)
  public static let invariantTsc = Self(rawValue: 1 << 15)
  public static let tscDeadline = Self(rawValue: 1 << 16)
  public static let vmxEptUnrestrictedPosted = Self(rawValue: 1 << 17)
  public static let svmNptAvic = Self(rawValue: 1 << 18)

  public static let rv64Base = Self(rawValue: 1 << 19)
  public static let riscvH = Self(rawValue: 1 << 20)
  public static let sstc = Self(rawValue: 1 << 21)
  public static let svpbmt = Self(rawValue: 1 << 22)
  public static let svinval = Self(rawValue: 1 << 23)
  public static let svnapot = Self(rawValue: 1 << 24)
  public static let sv48 = Self(rawValue: 1 << 25)
  public static let zicfiss = Self(rawValue: 1 << 26)
  public static let zicfilp = Self(rawValue: 1 << 27)
  public static let aia = Self(rawValue: 1 << 28)
  public static let sbi2 = Self(rawValue: 1 << 29)

  public static let mte = Self(rawValue: 1 << 30)
  public static let gcs = Self(rawValue: 1 << 31)
  public static let pks = Self(rawValue: 1 << 32)
  public static let s1poe = Self(rawValue: 1 << 33)
  public static let fpac = Self(rawValue: 1 << 34)
  public static let aarch64EPAN = Self(rawValue: 1 << 35)
  public static let lass = Self(rawValue: 1 << 36)
}

/// Section 5.1 admission of one CPU. The scalar check is allocation-free;
/// boot admission uses it for every core rather than wrapping each feature
/// word in a temporary array.
public func cpuSupported(_ architecture: CpuArchitecture, features: CpuFeatures) -> Bool {
  switch architecture {
  case .aarch64:
    let required = CpuFeatures(
      rawValue: CpuFeatures.aarch64Base.rawValue | CpuFeatures.aarch64VHE.rawValue
        | CpuFeatures.aarch64PAN.rawValue | CpuFeatures.aarch64PAN2.rawValue
        | CpuFeatures.aarch64TGran16.rawValue | CpuFeatures.gicv3.rawValue
        | CpuFeatures.genericTimer.rawValue | CpuFeatures.psci11.rawValue)
    return features.isSuperset(of: required)
  case .x64:
    let required = CpuFeatures(
      rawValue: CpuFeatures.x64v3.rawValue | CpuFeatures.cetUser.rawValue
        | CpuFeatures.cetSupervisor.rawValue | CpuFeatures.smep.rawValue
        | CpuFeatures.smap.rawValue | CpuFeatures.umip.rawValue | CpuFeatures.x2apic.rawValue
        | CpuFeatures.invariantTsc.rawValue | CpuFeatures.tscDeadline.rawValue)
    return features.isSuperset(of: required)
      && (features.contains(.vmxEptUnrestrictedPosted) || features.contains(.svmNptAvic))
  case .rv64:
    let required = CpuFeatures(
      rawValue: CpuFeatures.rv64Base.rawValue | CpuFeatures.riscvH.rawValue
        | CpuFeatures.sstc.rawValue | CpuFeatures.svpbmt.rawValue | CpuFeatures.svinval.rawValue
        | CpuFeatures.svnapot.rawValue | CpuFeatures.sv48.rawValue | CpuFeatures.zicfiss.rawValue
        | CpuFeatures.zicfilp.rawValue | CpuFeatures.aia.rawValue | CpuFeatures.sbi2.rawValue)
    return features.isSuperset(of: required)
  }
}

/// Section 5.1 admission. Every CPU must independently satisfy the mandatory
/// column; an alternative virtualization implementation is sufficient on x64.
/// Boot passes the fixed per-CPU inventory as pinned memory rather than
/// allocating a Swift array in the kernel profile.
public func cpuSetSupported(
  _ architecture: CpuArchitecture, cpus: UnsafeBufferPointer<CpuFeatures>
) -> Bool {
  if cpus.isEmpty { return false }
  for features in cpus where !cpuSupported(architecture, features: features) {
    return false
  }
  return true
}

public struct SpeculativeMitigations: OptionSet, Equatable, Sendable {
  public let rawValue: UInt64
  public init(rawValue: UInt64) { self.rawValue = rawValue }

  public static let branchHistoryClearOnEntry = Self(rawValue: 1 << 0)
  public static let enhancedBranchIsolation = Self(rawValue: 1 << 1)
  public static let returnStackFill = Self(rawValue: 1 << 2)
  public static let processPredictorBarrier = Self(rawValue: 1 << 3)
  public static let guestEntryFlush = Self(rawValue: 1 << 4)
  public static let guestExitFlush = Self(rawValue: 1 << 5)
  public static let userIndexMasking = Self(rawValue: 1 << 6)
  public static let coreScheduling = Self(rawValue: 1 << 7)
}

public struct CpuSecurityModel: Equatable {
  public let architecture: CpuArchitecture
  public let required: SpeculativeMitigations
  public let vulnerableToSiblingLeak: Bool

  public init(
    architecture: CpuArchitecture, required: SpeculativeMitigations,
    vulnerableToSiblingLeak: Bool
  ) {
    self.architecture = architecture
    self.required = required
    self.vulnerableToSiblingLeak = vulnerableToSiblingLeak
  }
}

/// The train-versioned CPU table supplies `required`; unknown or incomplete
/// mitigations mean the CPU is unsupported, never a weaker fallback. User-index
/// masking is mandatory for every model because section 25.8 permits no
/// unmasked user-controlled kernel index.
public func mitigationsComplete(_ model: CpuSecurityModel, active: SpeculativeMitigations) -> Bool {
  var required = model.required.union(.userIndexMasking)
  if model.vulnerableToSiblingLeak { required.insert(.coreScheduling) }
  return active.isSuperset(of: required)
}

public func processSwitchNeedsPredictorBarrier(sameJob: Bool, model: CpuSecurityModel) -> Bool {
  !sameJob && model.required.contains(.processPredictorBarrier)
}

/// Idle is a nil job. On vulnerable siblings at most one side may run a thread;
/// two runnable threads must belong to the same job.
public func siblingPairAllowed(model: CpuSecurityModel, firstJob: UInt64?, secondJob: UInt64?) -> Bool {
  if !model.vulnerableToSiblingLeak { return true }
  if firstJob == nil || secondJob == nil { return true }
  return firstJob == secondJob
}
