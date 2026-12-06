/// Hardware evidence for exposing nested virtualization to an x64 guest
/// (Tarwin §23.6). These types preserve the exact CPUID and MSR facts of one
/// processor and of a machine-wide intersection. They do not implement nested
/// virtualization: tarwin-hv owns the nested engine and decides whether one
/// control architecture can be exposed, while composition owns processor
/// membership, activation and confinement.
///
/// The distinction matters because x64 has two mutually exclusive control
/// architectures. Intel acceleration uses VMCS shadowing; AMD uses SVM's
/// architectural interception of the guest hypervisor's own SVM operations.
/// Neither fact may be invented from a vendor string, and evidence for both
/// families is contradictory machine evidence rather than license to choose
/// one arbitrarily.

/// CPUID bits from which nested-virtualization evidence is discovered.
public enum X64NestedVirtualizationCPUID {
  /// CPUID.1:ECX[5], the VMX instruction family.
  public static let vmxBit: UInt64 = 1 << 5
  /// CPUID.80000001:ECX[2], the SVM instruction family.
  public static let svmBit: UInt64 = 1 << 2
}

/// The VMX capability MSRs used for nested-control discovery. Primary
/// processor-based controls have a TRUE form at 0x48e when IA32_VMX_BASIC bit
/// 55 is set. There is no separate TRUE secondary-control MSR: architectural
/// secondary capability is read at 0x48b, while 0x48f is the TRUE exit-control
/// MSR and must never be substituted for it.
public enum X64VMXNestedControlMSR {
  public static let truePrimaryControls: UInt32 = 0x48e
  public static let secondaryControls: UInt32 = 0x48b
}

/// VMX control bits relevant to VMCS-shadowing evidence. The numbers are
/// control numbers inside the capability MSR, not bit numbers of the low or
/// high half of the raw value.
public enum X64VMXNestedControl {
  /// Primary processor-based control 31 activates secondary controls.
  public static let secondaryActivation: UInt64 = 31
  /// Secondary processor-based control 14 enables VMCS shadowing.
  public static let vmcsShadowing: UInt64 = 14

  @_semantics("tarwin.context.any")
  public static func allowedOne(_ msr: UInt64, control: UInt64) -> Bool {
    control < 32 && msr & (UInt64(1) << (32 + control)) != 0
  }
}

/// AMD SVM machine evidence used for nested interception. VM_CR is present
/// when SVM is present; bit 4 is firmware's SVMDIS lockout.
public enum X64SVMNestedMachine {
  public static let vmCR: UInt32 = 0xc001_0114
  public static let svmDisableBit: UInt64 = 1 << 4
}

/// CPUID.8000000A:EDX feature bits required for exact nested-SVM
/// interception. These are the same architectural facts Tarwin's AMD host
/// mode requires: nested paging, next-RIP save, flush-by-ASID, decode assists
/// and AVIC. CPUID has no separate nested-SVM bit; nesting is the hypervisor
/// composition's use of these interception facts for a guest hypervisor.
public enum X64SVMNestedFeature {
  public static let nestedPaging: UInt64 = 1
  public static let nextRIPSave: UInt64 = 1 << 3
  public static let flushByASID: UInt64 = 1 << 6
  public static let decodeAssists: UInt64 = 1 << 7
  public static let avic: UInt64 = 1 << 13
  public static let tarwinRequired = nestedPaging | nextRIPSave | flushByASID
    | decodeAssists | avic
}

/// VMX facts needed before VMCS shadowing can be exposed to a guest
/// hypervisor. `featureControlAdmission` is kept as a three-state value
/// because an unlocked register and a register locked with VMX disabled are
/// not interchangeable: the former can be cold-start enabled once by
/// activation, while the latter is terminal firmware refusal evidence.
public struct X64VMXNestedEvidence: Equatable, Sendable {
  /// CPUID evidence for the VMX instruction family.
  public let vmxCPUID: Bool
  /// Firmware/activation state of IA32_FEATURE_CONTROL on this CPU.
  public let featureControlAdmission: X64VMXFeatureControlAdmission
  /// IA32_VMX_BASIC bit 55: true capability MSRs exist.
  public let trueControlCapability: Bool
  /// IA32_VMX_BASIC bit 31: the hardware has a shadow-VMCS model.
  public let hardwareVMCSShadowing: Bool
  /// TRUE primary controls allow activation of secondary controls.
  public let secondaryActivationAllowed: Bool
  /// TRUE secondary controls allow VMCS shadowing.
  public let vmcsShadowingAllowed: Bool

  @_semantics("tarwin.context.any")
  public init(
    vmxCPUID: Bool,
    featureControl: UInt64,
    basic: UInt64,
    truePrimaryControls: UInt64,
    secondaryControls: UInt64
  ) {
    self.vmxCPUID = vmxCPUID
    guard vmxCPUID else {
      featureControlAdmission = .lockedOff
      trueControlCapability = false
      hardwareVMCSShadowing = false
      secondaryActivationAllowed = false
      vmcsShadowingAllowed = false
      return
    }
    featureControlAdmission = x64VMXFeatureControlAdmission(featureControl)
    trueControlCapability = basic & (UInt64(1) << 55) != 0
    hardwareVMCSShadowing = basic & (UInt64(1) << 31) != 0
    secondaryActivationAllowed = X64VMXNestedControl.allowedOne(
      truePrimaryControls, control: X64VMXNestedControl.secondaryActivation)
    vmcsShadowingAllowed = X64VMXNestedControl.allowedOne(
      secondaryControls, control: X64VMXNestedControl.vmcsShadowing)
  }

  /// The hardware capability closure independent of IA32_FEATURE_CONTROL.
  /// VMCS shadowing needs both the shadow-VMCS model bit and permission to
  /// enable the secondary control through the true capability controls.
  @_semantics("tarwin.context.any")
  public var hardwareClosure: Bool {
    vmxCPUID && trueControlCapability && hardwareVMCSShadowing
      && secondaryActivationAllowed && vmcsShadowingAllowed
  }

  /// Whether the hardware closure can be reached by Tarwin's cold-start VMX
  /// activation. A locked-off CPU is permanently excluded; an unlocked CPU is
  /// admissible because activation itself atomically publishes lock plus
  /// outside-SMX enable before any VMX instruction executes.
  @_semantics("tarwin.context.any")
  public var reachableThroughColdActivation: Bool {
    hardwareClosure && featureControlAdmission != .lockedOff
  }

  /// Whether the closure is usable in the machine's current feature-control
  /// state. The hypervisor's strict admission uses this form after activation;
  /// it does not treat an unlocked CPU as already enabled.
  @_semantics("tarwin.context.any")
  public var usableInCurrentMachineState: Bool {
    hardwareClosure && featureControlAdmission == .admitted
  }

  /// Intersect two processors for a machine-wide decision. Capability facts
  /// survive only when both processors prove them. Feature-control state uses
  /// the conservative cold-start ordering: one locked-off CPU poisons the
  /// machine-wide fact, otherwise an unlocked remainder still requires the
  /// activation transition before strict use.
  @_semantics("tarwin.context.any")
  public func intersected(with other: Self) -> Self {
    let admission: X64VMXFeatureControlAdmission
    if featureControlAdmission == .lockedOff || other.featureControlAdmission == .lockedOff {
      admission = .lockedOff
    } else if featureControlAdmission == .requiresLockAndEnable
      || other.featureControlAdmission == .requiresLockAndEnable {
      admission = .requiresLockAndEnable
    } else {
      admission = .admitted
    }

    var featureControl: UInt64 = 0
    switch admission {
    case .lockedOff:
      featureControl = X64VMXFeatureControl.locked
    case .requiresLockAndEnable:
      featureControl = 0
    case .admitted:
      featureControl = X64VMXFeatureControl.locked
        | X64VMXFeatureControl.enabledOutsideSMX
    }

    var basic: UInt64 = 0
    if trueControlCapability, other.trueControlCapability { basic |= UInt64(1) << 55 }
    if hardwareVMCSShadowing, other.hardwareVMCSShadowing { basic |= UInt64(1) << 31 }
    var primary: UInt64 = 0
    var secondary: UInt64 = 0
    if secondaryActivationAllowed, other.secondaryActivationAllowed {
      primary |= UInt64(1) << (32 + X64VMXNestedControl.secondaryActivation)
    }
    if vmcsShadowingAllowed, other.vmcsShadowingAllowed {
      secondary |= UInt64(1) << (32 + X64VMXNestedControl.vmcsShadowing)
    }
    return Self(
      vmxCPUID: vmxCPUID && other.vmxCPUID,
      featureControl: featureControl,
      basic: basic,
      truePrimaryControls: primary,
      secondaryControls: secondary)
  }
}

/// AMD facts needed before SVM interception can be exposed to a guest
/// hypervisor. The absence of a distinct nested bit is architectural: a CPU
/// either supplies the SVM host-mode facts needed to intercept and complete a
/// guest hypervisor's operations exactly, or nested SVM is unavailable.
public struct X64SVMNestedEvidence: Equatable, Sendable {
  /// CPUID evidence for the SVM instruction family.
  public let svmCPUID: Bool
  /// VM_CR.SVMDIS, firmware's terminal SVM disable.
  public let svmDisabledByFirmware: Bool
  /// CPUID.8000000A:EBX, the number of implemented guest ASIDs.
  public let asidCount: UInt32
  public let nestedPaging: Bool
  public let nextRIPSave: Bool
  public let flushByASID: Bool
  public let decodeAssists: Bool
  public let avic: Bool

  @_semantics("tarwin.context.any")
  public init(
    svmCPUID: Bool,
    vmCR: UInt64,
    asidCount: UInt32,
    featuresEDX: UInt64
  ) {
    self.svmCPUID = svmCPUID
    guard svmCPUID else {
      svmDisabledByFirmware = true
      self.asidCount = 0
      nestedPaging = false
      nextRIPSave = false
      flushByASID = false
      decodeAssists = false
      avic = false
      return
    }
    svmDisabledByFirmware = vmCR & X64SVMNestedMachine.svmDisableBit != 0
    self.asidCount = asidCount
    nestedPaging = featuresEDX & X64SVMNestedFeature.nestedPaging != 0
    nextRIPSave = featuresEDX & X64SVMNestedFeature.nextRIPSave != 0
    flushByASID = featuresEDX & X64SVMNestedFeature.flushByASID != 0
    decodeAssists = featuresEDX & X64SVMNestedFeature.decodeAssists != 0
    avic = featuresEDX & X64SVMNestedFeature.avic != 0
  }

  /// Whether this CPU has the exact architectural closure needed for nested
  /// SVM interception. At least two ASIDs are required because the host itself
  /// consumes ASID zero beside at least one guest address-space identifier.
  @_semantics("tarwin.context.any")
  public var usableNestedInterception: Bool {
    svmCPUID && !svmDisabledByFirmware && asidCount >= 2 && nestedPaging
      && nextRIPSave && flushByASID && decodeAssists && avic
  }

  /// Intersect two processors. ASID capacity is the smaller architectural
  /// count; feature evidence survives only on both; firmware disablement on
  /// either processor remains terminal evidence for that machine-wide mode.
  @_semantics("tarwin.context.any")
  public func intersected(with other: Self) -> Self {
    var features: UInt64 = 0
    if nestedPaging, other.nestedPaging { features |= X64SVMNestedFeature.nestedPaging }
    if nextRIPSave, other.nextRIPSave { features |= X64SVMNestedFeature.nextRIPSave }
    if flushByASID, other.flushByASID { features |= X64SVMNestedFeature.flushByASID }
    if decodeAssists, other.decodeAssists { features |= X64SVMNestedFeature.decodeAssists }
    if avic, other.avic { features |= X64SVMNestedFeature.avic }
    return Self(
      svmCPUID: svmCPUID && other.svmCPUID,
      vmCR: (svmDisabledByFirmware || other.svmDisabledByFirmware)
        ? X64SVMNestedMachine.svmDisableBit : 0,
      asidCount: min(asidCount, other.asidCount),
      featuresEDX: features)
  }
}

/// The control architecture whose nested form one machine may expose. This is
/// hardware evidence only; tarwin-hv still owns the implementation choice and
/// the guest configuration admission.
public enum X64NestedControlArchitecture: UInt8, Equatable, Sendable {
  case vmx = 1
  case svm = 2
}

/// Paired x64 nested-virtualization evidence. Real hardware enumerates at
/// most one virtualization family, but the type deliberately preserves both
/// sides so contradictory virtualized firmware cannot be hidden by an early
/// vendor preference.
public struct X64NestedVirtualizationEvidence: Equatable, Sendable {
  public let vmx: X64VMXNestedEvidence?
  public let svm: X64SVMNestedEvidence?

  @_semantics("tarwin.context.any")
  public init(vmx: X64VMXNestedEvidence?, svm: X64SVMNestedEvidence?) {
    self.vmx = vmx
    self.svm = svm
  }

  /// The single usable control architecture, or nil when neither side is
  /// usable or both sides appear usable. Both-present evidence is
  /// contradictory for real x64 machine admission and must fail closed rather
  /// than be resolved by vendor preference.
  @_semantics("tarwin.context.any")
  public var uniqueUsableControlArchitecture: X64NestedControlArchitecture? {
    let vmxUsable = vmx?.reachableThroughColdActivation == true
    let svmUsable = svm?.usableNestedInterception == true
    guard vmxUsable != svmUsable else { return nil }
    return vmxUsable ? .vmx : .svm
  }
}

/// Fixed-storage cross-CPU accumulator for nested-virtualization evidence.
/// An absent family on one CPU removes that family from machine-wide evidence
/// without inventing support on the others. Count overflow poisons the whole
/// set because an uncounted CPU cannot be represented in the intersection.
public struct X64NestedVirtualizationEvidenceSet: Sendable {
  public private(set) var cpuCount: UInt32 = 0
  private var valid = true
  private var vmxCommon: X64VMXNestedEvidence?
  private var svmCommon: X64SVMNestedEvidence?
  private var vmxMissing = false
  private var svmMissing = false

  @_semantics("tarwin.context.any")
  public init() {}

  /// Fold one online CPU into the machine-wide evidence. CPU identity and
  /// duplicate exclusion belong to the enumerator; this value treats every
  /// insertion as one distinct CPU.
  @_semantics("tarwin.context.any")
  public mutating func insert(_ cpu: X64NestedVirtualizationEvidence) {
    guard valid, cpuCount != UInt32.max else {
      valid = false
      return
    }
    if let cpuVMX = cpu.vmx, !vmxMissing {
      if let common = vmxCommon {
        vmxCommon = common.intersected(with: cpuVMX)
      } else {
        vmxCommon = cpuVMX
      }
    } else {
      vmxMissing = true
      vmxCommon = nil
    }

    if let cpuSVM = cpu.svm, !svmMissing {
      if let common = svmCommon {
        svmCommon = common.intersected(with: cpuSVM)
      } else {
        svmCommon = cpuSVM
      }
    } else {
      svmMissing = true
      svmCommon = nil
    }
    cpuCount += 1
  }

  /// The evidence common to every inserted CPU, or nil for an empty or
  /// poisoned machine. A family missing on any CPU is absent here even when
  /// all other CPUs share it.
  @_semantics("tarwin.context.any")
  public var machineWideEvidence: X64NestedVirtualizationEvidence? {
    guard valid, cpuCount != 0 else { return nil }
    return X64NestedVirtualizationEvidence(vmx: vmxCommon, svm: svmCommon)
  }

  /// The one control architecture usable on every inserted CPU, nil for an
  /// empty/poisoned machine, no architecture or contradictory evidence.
  @_semantics("tarwin.context.any")
  public var uniqueUsableControlArchitecture: X64NestedControlArchitecture? {
    machineWideEvidence?.uniqueUsableControlArchitecture
  }
}

#if arch(x86_64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
  /// Read the executing CPU's nested-virtualization evidence. Missing CPUID
  /// rows decode as absence. VMX true-capability MSRs are read only after
  /// IA32_VMX_BASIC bit 55 proves they exist; legacy capability MSRs are not
  /// substituted because they cannot represent the exact true-control
  /// admission contract. The caller serializes processor discovery and never
  /// invokes this on a CPU whose mandatory virtualization admission is still
  /// unknown.
  // Invariant: `row` is one local four-word InlineArray alive for the whole
  // closure; every x64ReadCPUID call writes exactly those four aligned words,
  // values are copied before the row is reused, and no pointer escapes.
  @_semantics("tarwin.context.any")
  public func x64ReadNestedVirtualizationEvidence() -> X64NestedVirtualizationEvidence? {
    var row = InlineArray<4, UInt32>(repeating: 0)
    return withUnsafeMutableBytes(of: &row) { rawBytes in
      let words = unsafe rawBytes.bindMemory(to: UInt32.self)
      guard unsafe x64ReadCPUID(leaf: 1, subleaf: 0, into: words) else { return nil }
      let leaf1ECX = UInt64(unsafe words[2])
      guard unsafe x64ReadCPUID(leaf: 0x8000_0000, subleaf: 0, into: words) else { return nil }
      let maximumExtendedLeaf = UInt64(unsafe words[0])

      var vmx: X64VMXNestedEvidence?
      if leaf1ECX & X64NestedVirtualizationCPUID.vmxBit != 0 {
        let featureControl = x64MSR(X64VMXFeatureControl.msr)
        let basic = x64MSR(X64VirtualizationMSR.vmxBasic)
        var truePrimary: UInt64 = 0
        if basic & (UInt64(1) << 55) != 0 {
          truePrimary = x64MSR(X64VMXNestedControlMSR.truePrimaryControls)
        }
        let secondary = x64MSR(X64VMXNestedControlMSR.secondaryControls)
        vmx = X64VMXNestedEvidence(
          vmxCPUID: true,
          featureControl: featureControl,
          basic: basic,
          truePrimaryControls: truePrimary,
          secondaryControls: secondary)
      }

      var svm: X64SVMNestedEvidence?
      var svmCPUID = false
      if maximumExtendedLeaf >= 0x8000_0001 {
        guard unsafe x64ReadCPUID(leaf: 0x8000_0001, subleaf: 0, into: words) else { return nil }
        svmCPUID = UInt64(unsafe words[2]) & X64NestedVirtualizationCPUID.svmBit != 0
      }
      if svmCPUID {
        var asidCount: UInt32 = 0
        var featuresEDX: UInt64 = 0
        if maximumExtendedLeaf >= 0x8000_000a {
          guard unsafe x64ReadCPUID(leaf: 0x8000_000a, subleaf: 0, into: words) else { return nil }
          asidCount = unsafe words[1]
          featuresEDX = UInt64(unsafe words[3])
        }
        svm = X64SVMNestedEvidence(
          svmCPUID: true,
          vmCR: x64MSR(X64SVMNestedMachine.vmCR),
          asidCount: asidCount,
          featuresEDX: featuresEDX)
      }

      return X64NestedVirtualizationEvidence(vmx: vmx, svm: svm)
    }
  }
#endif
