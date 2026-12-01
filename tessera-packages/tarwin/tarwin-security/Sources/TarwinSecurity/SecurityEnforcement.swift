// Boot-time enforcement of Tarwin.md sections 25.1 and 25.2. The
// architecture packages measure and enable the individual mechanisms; this
// package owns the security decision of which mechanisms must already be
// active before the first user instruction runs. There is no per-process
// disable path.

/// Architecture-independent hardening outcomes. A bit names an enforced
/// property, not a vendor-specific control bit; the architecture packages
/// supply the mechanism that establishes it.
public struct KernelHardening: OptionSet, Equatable, Sendable {
  public let rawValue: UInt64
  public init(rawValue: UInt64) { self.rawValue = rawValue }

  /// PXN/SMEP or the rv64 supervisor-and-page-permission equivalent.
  public static let userExecutionPrevention = Self(rawValue: 1 << 0)
  /// PAN/SMAP or SUM remaining clear outside copy routines.
  public static let userAccessPrevention = Self(rawValue: 1 << 1)
  /// BTI/IBT/Zicfilp together with the TVISA type-tag discipline.
  public static let forwardEdgeIntegrity = Self(rawValue: 1 << 2)
  /// PAC return protection or the architecture's supervisor shadow stack.
  public static let backwardEdgeIntegrity = Self(rawValue: 1 << 3)
  /// AArch64 kernel-key, address-diverse signing of code pointers in memory.
  public static let codePointerAuthentication = Self(rawValue: 1 << 4)
  /// Hardware allocation tagging of the kernel heap and tagged stack slots.
  public static let memoryTagging = Self(rawValue: 1 << 5)
  /// Kernel text, read-only data, vectors, system-call table and code page
  /// tables are read-only after initialization.
  public static let readOnlyAfterInitialization = Self(rawValue: 1 << 6)
  /// Page tables, signing state, entitlement records and resource rights are
  /// read-only except through the gated writer.
  public static let protectedDataGating = Self(rawValue: 1 << 7)
  /// Kernel heap allocations never reuse memory across types.
  public static let heapTypeIsolation = Self(rawValue: 1 << 8)
  /// Every kernel heap allocation starts zeroed before its owner receives it.
  public static let heapZeroInitialization = Self(rawValue: 1 << 9)
  /// Kernel stack frames carry the architecture's stack-protector discipline.
  public static let stackProtector = Self(rawValue: 1 << 10)
  /// Freed kernel heap memory is quarantined before reuse. This is a required
  /// software outcome on x64 and rv64; AArch64 uses MTE where the hardware is
  /// present, and may additionally use quarantine.
  public static let heapQuarantine = Self(rawValue: 1 << 11)
  /// The kernel virtual base, physical placement, direct map, allocator
  /// regions and per-CPU areas were placed through the section 7.6 random
  /// layout discipline before user code ran.
  public static let addressRandomization = Self(rawValue: 1 << 12)
}

/// The independently randomized surfaces of section 7.6. Kernel image and
/// physical placement are separate draws, and the direct map, allocator
/// regions and per-CPU areas are randomized separately at startup. Partial
/// randomization is not a degraded mode: a missing surface means the boot is
/// not hardened and user code must not run.
public struct KernelRandomizationSurfaces: OptionSet, Equatable, Sendable {
  public let rawValue: UInt8
  public init(rawValue: UInt8) { self.rawValue = rawValue }

  public static let kernelVirtualBase = Self(rawValue: 1 << 0)
  public static let kernelPhysicalPlacement = Self(rawValue: 1 << 1)
  public static let directMap = Self(rawValue: 1 << 2)
  public static let allocatorRegions = Self(rawValue: 1 << 3)
  public static let perCpuAreas = Self(rawValue: 1 << 4)

  public static let complete: Self = [
    .kernelVirtualBase, .kernelPhysicalPlacement, .directMap,
    .allocatorRegions, .perCpuAreas,
  ]
}

public func kernelAddressRandomizationComplete(
  _ surfaces: KernelRandomizationSurfaces
) -> Bool {
  surfaces.isSuperset(of: .complete)
}

private func architectureCpuSupported(_ architecture: CpuArchitecture, _ features: CpuFeatures) -> Bool {
  cpuSetSupported(architecture, cpus: [features])
}

/// The hardening section 25.2 requires on one CPU. Optional hardware is
/// mandatory once present: on AArch64 an MTE-capable kernel heap must use
/// allocation tagging, because section 25.1 permits no security feature to be
/// offered in a weakened form. Missing mandatory CPU support returns nil.
public func requiredKernelHardening(
  _ architecture: CpuArchitecture, features: CpuFeatures
) -> KernelHardening? {
  guard architectureCpuSupported(architecture, features) else { return nil }
  var required: KernelHardening = [
    .userExecutionPrevention, .userAccessPrevention, .forwardEdgeIntegrity,
    .backwardEdgeIntegrity, .readOnlyAfterInitialization, .protectedDataGating,
    .heapTypeIsolation, .heapZeroInitialization, .stackProtector, .addressRandomization,
  ]
  switch architecture {
  case .aarch64:
    required.insert(.codePointerAuthentication)
    if features.contains(.mte) { required.insert(.memoryTagging) }
  case .x64, .rv64:
    required.insert(.heapQuarantine)
  }
  return required
}

/// One CPU's measured features and the hardening outcomes already active on
/// it. `active` is evidence from the architecture initialization path, not a
/// request flags word.
public struct CpuHardeningState: Equatable {
  public let features: CpuFeatures
  public let active: KernelHardening

  public init(features: CpuFeatures, active: KernelHardening) {
    self.features = features
    self.active = active
  }
}

/// Section 25.1 item 3: every mandatory hardware security feature is enabled
/// on every CPU before user code runs. A single unsupported or incompletely
/// initialized CPU makes the whole boot ineligible to run user code; there is
/// no mixed-security SMP state.
public func bootHardeningComplete(
  _ architecture: CpuArchitecture, cpus: [CpuHardeningState]
) -> Bool {
  guard !cpus.isEmpty else { return false }
  for cpu in cpus {
    guard let required = requiredKernelHardening(architecture, features: cpu.features),
      cpu.active.isSuperset(of: required)
    else { return false }
  }
  return true
}

/// Security mechanisms are never disabled for a process. This predicate is
/// the single policy decision point used when a process-attribute or image
/// flag asks for a hardening exception: no such exception exists.
public func processHardeningExceptionPermitted() -> Bool {
  false
}

/// The device-grant security boundary of sections 5.2 and 25.1. Interrupt
/// remapping is mandatory for every granted device. A DMA-capable device must
/// additionally be covered by its own IOMMU translation domain before any
/// driver receives it; a device truly incapable of DMA does not need DMA
/// translation, but still receives interrupts only through remapping.
public func deviceDriverGrantSecurityPermitted(
  dmaCapable: Bool, iommuCovered: Bool, interruptRemapped: Bool
) -> Bool {
  guard interruptRemapped else { return false }
  return !dmaCapable || iommuCovered
}
