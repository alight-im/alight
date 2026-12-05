import TarwinHVNested

// §23.6 nested-control discovery. Architecture ports read the raw CPU
// evidence; these classifiers decide whether that evidence is one control
// architecture the nested engine can implement. They intentionally return no
// architecture for ambiguous or partial evidence: a machine-wide capability is
// composed only from facts every processor proves, never from a hopeful
// default.
public enum NestedControlArchitectureEvidence {
  /// FEAT_NV2 is the complete aarch64 nested-control fact Tarwin uses. The
  /// architecture port supplies it after normalizing the original NV/NV2
  /// encoding and the later NV2-only encoding.
  public static func aarch64(nv2: Bool) -> NestedArchitecture? {
    nv2 ? .aarch64 : nil
  }

  private static func allowedOne(_ msr: UInt64, controlBit: UInt64) -> Bool {
    msr & (UInt64(1) << (32 + controlBit)) != 0
  }

  /// Classify VMX evidence for VMCS shadowing. `featureControl` is
  /// IA32_FEATURE_CONTROL, `basic` IA32_VMX_BASIC, and the two control values
  /// are the architectural true-capability MSRs. Bit 14 of the secondary
  /// processor-based controls is VMCS shadowing; it is usable only when VMX is
  /// enabled outside SMX, true controls exist and secondary controls may be
  /// activated.
  public static func x64VMX(
    vmx: Bool, featureControl: UInt64, basic: UInt64,
    primaryControls: UInt64, secondaryControls: UInt64
  ) -> NestedArchitecture? {
    guard vmx,
      featureControl & 5 == 5,
      basic & (UInt64(1) << 55) != 0,
      allowedOne(primaryControls, controlBit: 31),
      allowedOne(secondaryControls, controlBit: 14)
    else { return nil }
    return .x64VMX
  }

  /// Classify SVM evidence for nested SVM. Trap-and-redirect needs the same
  /// architectural SVM closure as Tarwin's AMD host mode: SVM not disabled by
  /// firmware, at least one guest ASID beside the host's, nested paging and
  /// the exact exit/decode/interrupt features of the §5.1 profile. CPUID leaf
  /// 0x8000000A has no separate "nested" bit; nested SVM is the use of those
  /// architectural interception facts for a guest hypervisor.
  public static func x64SVM(
    svm: Bool, vmCR: UInt64, asidCount: UInt32, featuresEDX: UInt64
  ) -> NestedArchitecture? {
    let required = UInt64(SVMControls.requiredFeatures)
    guard svm,
      vmCR & (UInt64(1) << 4) == 0,
      asidCount >= 2,
      featuresEDX & required == required
    else { return nil }
    return .x64SVM
  }

  /// The one x64 control architecture of this processor. Contradictory
  /// evidence for both VMX nesting and SVM nesting is unclassified rather
  /// than an arbitrary preference; so is evidence for neither.
  public static func x64(
    vmx: Bool, featureControl: UInt64, basic: UInt64,
    primaryControls: UInt64, secondaryControls: UInt64,
    svm: Bool, vmCR: UInt64, asidCount: UInt32, svmFeaturesEDX: UInt64
  ) -> NestedArchitecture? {
    let vmxArchitecture = x64VMX(
      vmx: vmx, featureControl: featureControl, basic: basic,
      primaryControls: primaryControls, secondaryControls: secondaryControls)
    let svmArchitecture = x64SVM(
      svm: svm, vmCR: vmCR, asidCount: asidCount, featuresEDX: svmFeaturesEDX)
    guard (vmxArchitecture == nil) != (svmArchitecture == nil) else { return nil }
    if let vmxArchitecture { return vmxArchitecture }
    return svmArchitecture
  }

  /// The augmented hypervisor-extension facts Tarwin requires before nested H
  /// is exposed. The field names are the RISC-V extension names exactly as the
  /// architecture port discovers them; they are evidence bits, not a claim
  /// that RISC-V assigns those extensions architectural numbers.
  public struct RV64NestedHFactSet: Equatable, Sendable {
    public let hypervisor: Bool
    public let shcounterenw: Bool
    public let shvstvala: Bool
    public let shtvala: Bool
    public let shvstvecd: Bool
    public let shvsatpa: Bool
    public let shgatpa: Bool

    public init(
      hypervisor: Bool, shcounterenw: Bool, shvstvala: Bool, shtvala: Bool,
      shvstvecd: Bool, shvsatpa: Bool, shgatpa: Bool
    ) {
      self.hypervisor = hypervisor
      self.shcounterenw = shcounterenw
      self.shvstvala = shvstvala
      self.shtvala = shtvala
      self.shvstvecd = shvstvecd
      self.shvsatpa = shvsatpa
      self.shgatpa = shgatpa
    }
  }

  /// Classify rv64 nested-H evidence. The complete Sha augmentation is
  /// required because the nested engine must preserve exact counter, trap,
  /// vectoring and two-stage translation behavior across the outer/inner
  /// boundary; a partial H implementation is reported as no nested capability.
  public static func rv64(_ facts: RV64NestedHFactSet) -> NestedArchitecture? {
    facts.hypervisor && facts.shcounterenw && facts.shvstvala && facts.shtvala
      && facts.shvstvecd && facts.shvsatpa && facts.shgatpa ? .rv64 : nil
  }
}
