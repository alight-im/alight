/// Guest CPUID policy and instruction-set group admission on x64.
///
/// CPUID is architectural machine evidence filtered through the exact guest
/// contract. A guest sees the host processor's identity and instruction set
/// with every facility the hypervisor does not virtualize removed, the
/// machine's one-thread-per-vCPU topology substituted for host topology, and
/// Tarwin's paravirtual leaves in their architectural hypervisor range. The
/// answer is a pure function of host CPUID evidence, machine shape, the
/// admitted instruction-set groups and the guest's current CR4/XCR0.
///
/// The instruction-set groups are deliberately coarse. A group is everything
/// CPUID reports for one generation of the instruction set together with the
/// processor state it requires. Omitting a group removes every CPUID bit and
/// every extended-state component belonging to it; individual instruction
/// bits are never a second, independent feature policy.

/// Four architectural CPUID output registers.
public struct X64CpuidResult: Equatable, Sendable {
  public var eax: UInt32
  public var ebx: UInt32
  public var ecx: UInt32
  public var edx: UInt32

  @_semantics("tarwin.context.any")
  public init(_ eax: UInt32, _ ebx: UInt32, _ ecx: UInt32, _ edx: UInt32) {
    self.eax = eax
    self.ebx = ebx
    self.ecx = ecx
    self.edx = edx
  }

  public static let zero = X64CpuidResult(0, 0, 0, 0)
}

/// Instruction-set groups a machine creation word can offer to an x64
/// guest. Bits outside this mask do not name a group.
public struct X64GuestFeatures: OptionSet, Equatable, Sendable {
  public let rawValue: UInt64

  @_semantics("tarwin.context.any")
  public init(rawValue: UInt64) { self.rawValue = rawValue }

  /// SSE3, SSSE3, SSE4.1, SSE4.2, POPCNT, CMPXCHG16B and LAHF in long mode.
  public static let sse4 = X64GuestFeatures(rawValue: 1 << 0)
  /// AES and carry-less multiplication.
  public static let aes = X64GuestFeatures(rawValue: 1 << 1)
  /// AVX, FMA and F16C, with the AVX register state.
  public static let avx = X64GuestFeatures(rawValue: 1 << 2)
  /// AVX2, BMI1, BMI2, LZCNT and MOVBE. This group requires `avx`.
  public static let avx2 = X64GuestFeatures(rawValue: 1 << 3)
  /// AVX-512 and coherent AVX10 instruction evidence, with the opmask and
  /// ZMM register-state closure. This group requires `avx2`.
  public static let avx512 = X64GuestFeatures(rawValue: 1 << 4)
  /// The SHA extensions.
  public static let sha = X64GuestFeatures(rawValue: 1 << 5)

  // Spelled as raw values: an option set written as an array literal
  // allocates, which the kernel profile forbids.
  public static let all = X64GuestFeatures(
    rawValue: sse4.rawValue | aes.rawValue | avx.rawValue | avx2.rawValue
      | avx512.rawValue | sha.rawValue)

  /// The features named by one machine creation word. Nil means the word
  /// names a nonexistent group or a dependent group without its dependency.
  @_semantics("tarwin.context.any")
  public init?(word: UInt64) {
    let value = X64GuestFeatures(rawValue: word)
    guard Self.all.contains(value), !value.contains(.avx2) || value.contains(.avx),
      !value.contains(.avx512) || value.contains(.avx2)
    else { return nil }
    self = value
  }

  /// XCR0 components a guest may not enable because it lacks their group.
  @_semantics("tarwin.context.any")
  public var withheldExtendedState: UInt64 {
    (contains(.avx) ? 0 : UInt64(1) << 2) | (contains(.avx512) ? 0 : UInt64(0xe0))
  }

  /// The machine-offerable extended-state components after this feature
  /// contract's policy is applied. Nil means the value was constructed
  /// outside the coherent create-word dependency closure. Only the vector
  /// instruction groups have XCR0 state; all other machine components pass
  /// through exactly because they are outside this feature policy.
  @_semantics("tarwin.context.any")
  public func extendedStateComponents(offerable machineComponents: UInt64) -> UInt64? {
    guard X64GuestFeatures(word: rawValue) != nil else { return nil }
    return machineComponents & ~withheldExtendedState
  }

  /// System-state validation capabilities for a virtual machine whose create
  /// word admitted exactly this feature contract. Physical width, CR4 policy
  /// and RDTSCP exposure are independent machine-contract facts; the feature
  /// word contributes exactly the extended-state component policy and does
  /// not invent those facts. Malformed feature closure or malformed machine
  /// input is nil rather than normalized state.
  @_semantics("tarwin.context.any")
  public func systemCapabilities(
    guestPhysicalBits: UInt8, cr4Allowed: UInt64,
    machineExtendedStateComponents: UInt64, rdtscp: Bool
  ) -> X64GuestSystemCapabilities? {
    guard let components = extendedStateComponents(offerable: machineExtendedStateComponents)
    else { return nil }
    return X64GuestSystemCapabilities(
      guestPhysicalBits: guestPhysicalBits, cr4Allowed: cr4Allowed,
      extendedStateComponents: components, rdtscp: rdtscp)
  }

  /// CPUID bits of one leaf and subleaf that a guest does not see because it
  /// lacks their group. Only feature-flag leaves have any; the extended
  /// state leaf derives its mask from `withheldExtendedState` instead.
  @_semantics("tarwin.context.any")
  public func withheld(leaf: UInt32, subleaf: UInt32) -> X64CpuidResult {
    var result = X64CpuidResult.zero
    let sse4 = !contains(.sse4), aes = !contains(.aes), avx = !contains(.avx)
    let avx2 = !contains(.avx2), avx512 = !contains(.avx512), sha = !contains(.sha)
    switch (leaf, subleaf) {
    case (1, _):
      if sse4 { result.ecx |= 1 << 0 | 1 << 9 | 1 << 13 | 1 << 19 | 1 << 20 | 1 << 23 }
      if aes { result.ecx |= 1 << 1 | 1 << 25 }
      if avx { result.ecx |= 1 << 12 | 1 << 28 | 1 << 29 }
      if avx2 { result.ecx |= 1 << 22 }
    case (7, 0):
      if avx2 { result.ebx |= 1 << 3 | 1 << 5 | 1 << 8 }
      if avx512 {
        result.ebx |= 1 << 16 | 1 << 17 | 1 << 21 | 0xdc00_0000
        result.ecx |= 1 << 1 | 1 << 6 | 1 << 11 | 1 << 12 | 1 << 14
        result.edx |= 1 << 2 | 1 << 3 | 1 << 8 | 1 << 23
      }
      if sha { result.ebx |= 1 << 29 }
      // The vector forms of AES and carry-less multiplication.
      if aes || avx { result.ecx |= 1 << 9 | 1 << 10 }
    case (7, 1):
      // AVX-VNNI, AVX-IFMA; AVX-VNNI-INT8, AVX-NE-CONVERT,
      // AVX-VNNI-INT16.
      if avx2 {
        result.eax |= 1 << 4 | 1 << 23
        result.edx |= 1 << 4 | 1 << 5 | 1 << 10
      }
      // AVX512-BF16; AVX10.
      if avx512 {
        result.eax |= 1 << 5
        result.edx |= 1 << 19
      }
    case (0x24, 0):
      // AVX10's version and vector-length evidence. EAX is structural leaf
      // shape rather than group evidence, and subleaf one is not published.
      if avx512 { result.ebx |= 0xff | 7 << 16 }
    case (0x8000_0001, _):
      if sse4 { result.ecx |= 1 }
      if avx2 { result.ecx |= 1 << 5 }
    default: break
    }
    return result
  }
}

/// The exact machine-creation admission answer for one feature word.
public enum X64GuestFeatureAdmission: Equatable, Sendable {
  /// The word is coherent and every requested group exists on the host.
  case admitted(X64GuestFeatures)
  /// The word names a nonexistent group or misses a dependency.
  case invalid
  /// The word is coherent but asks for a group the host does not have.
  case featureUnavailable
}

@_semantics("tarwin.context.any")
private func x64CpuidHas(_ word: UInt32, _ bits: UInt32) -> Bool {
  word & bits == bits
}

extension X64GuestFeatures {
  /// Admit one machine creation word against the host intersection. The
  /// distinction between malformed input and unavailable machine evidence is
  /// architectural admission behavior, not a diagnostic string.
  @_semantics("tarwin.context.any")
  public static func admit(word: UInt64, host: X64GuestFeatures) -> X64GuestFeatureAdmission {
    guard let features = X64GuestFeatures(word: word) else { return .invalid }
    return host.contains(features) ? .admitted(features) : .featureUnavailable
  }

  /// Whether CPUID supplies coherent usable AVX10 instruction evidence.
  /// CPUID.7.1:EDX[19] is only the architecture enumeration: the version in
  /// CPUID.24.0:EBX[7:0] and at least one vector length in EBX[18:16] must
  /// also be present. Malformed or unreachable evidence is absence of the
  /// feature, never a version-one guess.
  @_semantics("tarwin.context.any")
  public static func coherentAVX10Evidence(
    host cpuid: (UInt32, UInt32) -> X64CpuidResult
  ) -> Bool {
    guard cpuid(0, 0).eax >= 0x24 else { return false }
    let leaf70 = cpuid(7, 0)
    guard leaf70.eax >= 1 else { return false }
    guard cpuid(7, 1).edx & (1 << 19) != 0 else { return false }
    let row = cpuid(0x24, 0).ebx
    return row & 0xff != 0 && row & (7 << 16) != 0
  }

  /// The instruction-set groups one processor has, from its CPUID. A
  /// machine's host set is the intersection of this result over every
  /// processor the machine may run on.
  @_semantics("tarwin.context.any")
  public static func host(_ cpuid: (UInt32, UInt32) -> X64CpuidResult) -> X64GuestFeatures {
    var features = X64GuestFeatures(rawValue: 0)
    let limit = cpuid(0, 0).eax
    let leaf1 = limit >= 1 ? cpuid(1, 0) : .zero
    let leaf7 = limit >= 7 ? cpuid(7, 0) : .zero
    // XCR0 components exist only with XSAVE.
    let state = limit >= 0xd && leaf1.ecx >> 26 & 1 != 0 ? cpuid(0xd, 0).eax : 0
    if x64CpuidHas(leaf1.ecx, 1 << 0 | 1 << 9 | 1 << 13 | 1 << 19 | 1 << 20 | 1 << 23) {
      features.insert(.sse4)
    }
    if x64CpuidHas(leaf1.ecx, 1 << 1 | 1 << 25) { features.insert(.aes) }
    if x64CpuidHas(leaf1.ecx, 1 << 28), x64CpuidHas(state, 1 << 2) {
      features.insert(.avx)
    }
    if features.contains(.avx), x64CpuidHas(leaf7.ebx, 1 << 3 | 1 << 5 | 1 << 8) {
      features.insert(.avx2)
    }
    // Legacy AVX-512 and coherent AVX10 are alternative instruction
    // enumerations over the same opmask/ZMM state closure.
    if features.contains(.avx2), x64CpuidHas(state, 0xe0),
      x64CpuidHas(leaf7.ebx, 1 << 16) || coherentAVX10Evidence(host: cpuid)
    {
      features.insert(.avx512)
    }
    if x64CpuidHas(leaf7.ebx, 1 << 29) { features.insert(.sha) }
    return features
  }
}


/// One processor's x64 guest-feature discovery evidence. `word` must already
/// be a coherent dependency-closed group encoding; machine composition then
/// uses conjunction, which preserves every dependency closure exactly.
public struct X64GuestProcessorFeatureEvidence: Equatable, Sendable {
  public let features: X64GuestFeatures

  @_semantics("tarwin.context.any")
  public init?(word: UInt64) {
    guard let features = X64GuestFeatures(word: word) else { return nil }
    self.features = features
  }
}

extension X64GuestFeatures {
  /// Compose the machine-wide x64 feature intersection of every processor a
  /// vCPU may run on. Empty evidence has no machine answer; a nonempty
  /// intersection is exact because every group is a closed unit and no
  /// weaker partial group may be exposed.
  @_semantics("tarwin.context.any")
  public static func composeMachineWide(
    processors: UnsafeBufferPointer<X64GuestProcessorFeatureEvidence>
  ) -> X64GuestFeatures? {
    guard processors.count != 0 else { return nil }
    var bits = unsafe processors[0].features.rawValue
    var index = 1
    while index < processors.count {
      bits &= unsafe processors[index].features.rawValue
      index += 1
    }
    return X64GuestFeatures(rawValue: bits)
  }
}

/// Tarwin's x64 hypervisor CPUID leaves. The native signature sits at
/// 0x4000_0000 and the KVM-compatible feature leaves at 0x4000_0100, the
/// stacking existing guests already scan for.
public enum X64GuestHypervisorLeaves {
  public static let base: UInt32 = 0x4000_0000
  public static let compatibleBase: UInt32 = 0x4000_0100
  /// Clock (bit 3), steal time (5), kick (7), yield (13), stable clock (24).
  public static let features: UInt32 = 1 << 3 | 1 << 5 | 1 << 7 | 1 << 13 | 1 << 24

  // "TarwinTarwin" as the first three little-endian CPUID identity words.
  public static let identity0: UInt32 = 0x7772_6154
  public static let identity1: UInt32 = 0x6154_6e69
  public static let identity2: UInt32 = 0x6e69_7772

  /// `(eax, ebx, ecx, edx)` for a hypervisor leaf; nil outside the range.
  /// Leaf one's hypervisor-present bit is the caller's normal leaf-one bit,
  /// not part of this hypervisor-range answer.
  @_semantics("tarwin.context.any")
  public static func cpuid(leaf: UInt32) -> (UInt32, UInt32, UInt32, UInt32)? {
    switch leaf {
    case base:
      return (compatibleBase + 1, identity0, identity1, identity2)
    case compatibleBase:
      // "KVMKVMKVM\0\0\0".
      return (compatibleBase + 1, 0x4b4d_564b, 0x564b_4d56, 0x0000_004d)
    case compatibleBase + 1:
      return (features, 0, 0, 0)
    default:
      return leaf > base && leaf <= compatibleBase + 0xff ? (0, 0, 0, 0) : nil
    }
  }
}

/// The exact CPUID policy of one x64 machine shape. `cr4Allowed` is the
/// machine's admitted CR4 control closure: a feature whose enable bit the
/// guest may not set is not reported. RDTSCP/RDPID and INVPCID also require
/// their virtualization-control execution evidence.
public struct X64GuestCpuid: Sendable {
  /// XCR0 components a guest may enable: x87, SSE, AVX and the three
  /// AVX-512 user components. MPX, protection-key, AMX, APX and supervisor
  /// components are outside the contract.
  public static let extendedStateOffered: UInt64 = 0xe7

  public let cpuCount: UInt32
  public let apicIdentifier: UInt32
  public let physicalBits: UInt8
  public let cr4Allowed: UInt64
  public let rdtscp: Bool
  public let invpcid: Bool
  public let features: X64GuestFeatures

  @_semantics("tarwin.context.any")
  public init(
    cpuCount: UInt32, apicIdentifier: UInt32, physicalBits: UInt8, cr4Allowed: UInt64,
    rdtscp: Bool, invpcid: Bool, features: X64GuestFeatures = .all
  ) {
    self.cpuCount = cpuCount
    self.apicIdentifier = apicIdentifier
    self.physicalBits = physicalBits
    self.cr4Allowed = cr4Allowed
    self.rdtscp = rdtscp
    self.invpcid = invpcid
    self.features = features
  }

  @_semantics("tarwin.context.any")
  private func allowed(_ cr4Bit: UInt64) -> Bool {
    cr4Allowed >> cr4Bit & 1 != 0
  }

  /// XCR0 components this guest may enable on the host described by
  /// `host`. XSAVE itself exists only when CR4.XSAVE is admitted.
  @_semantics("tarwin.context.any")
  public func extendedState(host: (UInt32, UInt32) -> X64CpuidResult) -> UInt64 {
    guard allowed(18) else { return 0 }
    let leaf = host(0xd, 0)
    return (UInt64(leaf.edx) << 32 | UInt64(leaf.eax)) & Self.extendedStateOffered
      & ~features.withheldExtendedState
  }

  /// True when `value` is an XCR0 the processor would accept from this
  /// guest on this host.
  @_semantics("tarwin.context.any")
  public func validExtendedControl(
    _ value: UInt64, host: (UInt32, UInt32) -> X64CpuidResult
  ) -> Bool {
    x64GuestExtendedControlValid(value, components: extendedState(host: host))
  }

  /// The save-area size for a set of enabled components.
  @_semantics("tarwin.context.any")
  private func extendedArea(
    _ components: UInt64, compacted: Bool,
    host: (UInt32, UInt32) -> X64CpuidResult
  ) -> UInt32 {
    var size: UInt32 = 576
    for component: UInt32 in 2..<63 where components >> UInt64(component) & 1 != 0 {
      let leaf = host(0xd, component)
      if compacted {
        if leaf.ecx & 2 != 0 { size = (size + 63) & ~63 }
        size += leaf.eax
      } else {
        size = max(size, leaf.ebx + leaf.eax)
      }
    }
    return size
  }

  /// Bytes of the standard-format XSAVE area holding `components`.
  @_semantics("tarwin.context.any")
  public func standardArea(
    _ components: UInt64, host: (UInt32, UInt32) -> X64CpuidResult
  ) -> UInt32 {
    extendedArea(components, compacted: false, host: host)
  }

  @_semantics("tarwin.context.any")
  private func topologyBits(_ count: UInt32) -> UInt32 {
    var shift: UInt32 = 0
    while UInt32(1) << shift < count { shift += 1 }
    return shift
  }

  /// CPUID(leaf, subleaf) exactly as the guest sees it. `cr4` and `xcr0`
  /// are the guest's current control values and `host` executes CPUID on
  /// the processor the answer is being composed for.
  @_semantics("tarwin.context.any")
  public func answer(
    leaf: UInt32, subleaf: UInt32, cr4: UInt64, xcr0: UInt64,
    host: (UInt32, UInt32) -> X64CpuidResult
  ) -> X64CpuidResult {
    if let hypervisor = X64GuestHypervisorLeaves.cpuid(leaf: leaf) {
      return X64CpuidResult(hypervisor.0, hypervisor.1, hypervisor.2, hypervisor.3)
    }

    // The hypervisor implements leaf 0x24 for coherent AVX10 evidence and
    // therefore caps the basic leaf there. Extended leaves are capped at the
    // architectural address-size leaf.
    let basicLimit = min(host(0, 0).eax, 0x24)
    let extendedLimit = min(host(0x8000_0000, 0).eax, UInt32(0x8000_0008))
    guard leaf <= basicLimit || (leaf >= 0x8000_0000 && leaf <= extendedLimit) else {
      return .zero
    }

    var result = host(leaf, subleaf)
    let withheld = features.withheld(leaf: leaf, subleaf: subleaf)
    result.eax &= ~withheld.eax
    result.ebx &= ~withheld.ebx
    result.ecx &= ~withheld.ecx
    result.edx &= ~withheld.edx

    switch leaf {
    case 0:
      result.eax = basicLimit
    case 1:
      // Not presented: DTES64, MONITOR, DS-CPL, VMX, SMX, EIST, TM2, xTPR,
      // PDCM; MCE, MTRR, MCA, DS, ACPI, TM and PBE.
      result.ecx &= ~(1 << 2 | 1 << 3 | 1 << 4 | 1 << 5 | 1 << 6 | 1 << 7 | 1 << 8
        | 1 << 14 | 1 << 15)
      result.edx &= ~(1 << 7 | 1 << 12 | 1 << 14 | 1 << 21 | 1 << 22 | 1 << 29
        | 1 << 31)
      if !allowed(17) { result.ecx &= ~(1 << 17) }
      if !allowed(18) { result.ecx &= ~(1 << 26 | 1 << 28 | 1 << 12 | 1 << 29) }
      // x2APIC, TSC deadline and the hypervisor mark come from the in-kernel
      // APIC and virtualization contract, whatever the host enumerates.
      result.ecx |= 1 << 21 | 1 << 24 | 1 << 31
      result.ecx = result.ecx & ~(1 << 27) | (cr4 >> 18 & 1 != 0 ? 1 << 27 : 0)
      result.edx = result.edx & ~(1 << 28) | (cpuCount > 1 ? 1 << 28 : 0) | 1 << 9
      result.ebx = result.ebx & 0xffff | min(cpuCount, 255) << 16
        | (apicIdentifier & 0xff) << 24
    case 2:
      break
    case 4:
      // One core per vCPU; no cache is shared between vCPUs.
      if result.eax & 0x1f != 0 {
        result.eax = result.eax & 0x3ff | min(cpuCount - 1, 63) << 26
      }
    case 6:
      // The guest local-APIC timer runs in every idle state.
      result = X64CpuidResult(1 << 2, 0, 0, 0)
    case 7:
      switch subleaf {
      case 0:
        // Subleaf 1 is implemented for vector-extension enumeration and no
        // later subleaf is published.
        result.eax = min(result.eax, 1)
        // Not presented: TSC adjust, SGX, MPX, RDT, processor trace; PKU,
        // WAITPKG, CET, LA57, key locker, bus-lock, SGX-LC, PKS; user
        // interrupts, hybrid, PCONFIG, LBR, CET-IBT, AMX and the
        // speculation-control MSRs.
        result.ebx &= ~(1 << 1 | 1 << 2 | 1 << 12 | 1 << 14 | 1 << 15 | 1 << 25)
        result.ecx &= ~(1 << 3 | 1 << 4 | 1 << 5 | 1 << 7 | 1 << 16 | 1 << 23
          | 1 << 24 | 1 << 30 | 1 << 31)
        result.edx &= ~(1 << 5 | 1 << 15 | 1 << 18 | 1 << 19 | 1 << 20 | 1 << 22
          | 1 << 24 | 1 << 25 | 0xfc00_0000)
        if !allowed(16) { result.ebx &= ~UInt32(1) }
        if !allowed(20) { result.ebx &= ~UInt32(1 << 7) }
        if !allowed(21) { result.ebx &= ~UInt32(1 << 20) }
        if !allowed(11) { result.ecx &= ~UInt32(1 << 2) }
        if !invpcid || !allowed(17) { result.ebx &= ~UInt32(1 << 10) }
        if !rdtscp { result.ecx &= ~UInt32(1 << 22) }
        if !allowed(18) {
          // AVX2, AVX-512 and every facility requiring extended state.
          result.ebx &= ~(1 << 5 | 1 << 16 | 1 << 17 | 1 << 21 | 0xdc00_0000)
          result.ecx &= ~(1 << 1 | 1 << 6 | 1 << 9 | 1 << 10 | 1 << 11 | 1 << 12
            | 1 << 14)
          result.edx &= ~(1 << 2 | 1 << 3 | 1 << 8 | 1 << 23)
        }
      case 1:
        // Subleaf 1 exists only when the host says it exists. Its published
        // bits are exactly the vector extensions the feature groups own.
        guard host(7, 0).eax >= 1 else { return .zero }
        let vectorEAX: UInt32 = 1 << 4 | 1 << 5 | 1 << 23
        let vectorEDX: UInt32 = 1 << 4 | 1 << 5 | 1 << 10 | 1 << 19
        result.eax &= vectorEAX
        result.ebx = 0
        result.ecx = 0
        result.edx &= vectorEDX
        if !allowed(18) {
          result.eax &= ~vectorEAX
          result.edx &= ~vectorEDX
        }
        if !X64GuestFeatures.coherentAVX10Evidence(host: host) {
          result.edx &= ~UInt32(1 << 19)
        }
      default:
        return .zero
      }
    case 0xb:
      // Level zero is the thread (one per core), level one the package.
      let shift = topologyBits(cpuCount)
      switch subleaf {
      case 0:
        result = X64CpuidResult(0, 1, 0x100, apicIdentifier)
      case 1:
        result = X64CpuidResult(shift, cpuCount, 0x201, apicIdentifier)
      default:
        result = X64CpuidResult(0, 0, subleaf & 0xff, apicIdentifier)
      }
    case 0xd:
      let offered = extendedState(host: host)
      guard offered != 0 else { return .zero }
      switch subleaf {
      case 0:
        result.eax = UInt32(truncatingIfNeeded: offered)
        result.edx = 0
        result.ebx = extendedArea(xcr0, compacted: false, host: host)
        result.ecx = extendedArea(offered, compacted: false, host: host)
      case 1:
        // XSAVEOPT, XSAVEC and XGETBV(1); no supervisor states.
        result.eax &= 7
        result.ebx = result.eax & 2 != 0
          ? extendedArea(xcr0, compacted: true, host: host) : 0
        result.ecx = 0
        result.edx = 0
      default:
        guard subleaf < 63, offered >> UInt64(subleaf) & 1 != 0 else { return .zero }
      }
    case 0x15, 0x16:
      break
    case 0x1f:
      // V2 topology for the same one-thread-per-vCPU machine shape.
      let shift = topologyBits(cpuCount)
      switch subleaf {
      case 0:
        result = X64CpuidResult(0, 1, 0x100, apicIdentifier)
      case 1:
        result = X64CpuidResult(shift, cpuCount, 0x201, apicIdentifier)
      default:
        result = X64CpuidResult(0, 0, subleaf & 0xff, apicIdentifier)
      }
    case 0x24:
      // Only subleaf zero's AVX10 version and vector lengths are published.
      // Publication requires the feature group, guest extended-state control
      // and coherent host evidence.
      guard subleaf == 0, features.contains(.avx512), allowed(18),
        X64GuestFeatures.coherentAVX10Evidence(host: host)
      else { return .zero }
      let row = host(0x24, 0)
      result = X64CpuidResult(0, row.ebx & (0xff | 7 << 16), 0, 0)
    case 0x8000_0000:
      result.eax = extendedLimit
    case 0x8000_0001:
      result.eax = 0
      result.ebx = 0
      result.ecx &= 1 | 1 << 5 | 1 << 8
      result.edx &= 1 << 11 | 1 << 20 | 1 << 26 | 1 << 29 | (rdtscp ? 1 << 27 : 0)
    case 0x8000_0002, 0x8000_0003, 0x8000_0004, 0x8000_0006:
      break
    case 0x8000_0007:
      // The invariant TSC bit: the guest TSC is the host's plus an offset.
      result = X64CpuidResult(0, 0, 0, result.edx & (1 << 8))
    case 0x8000_0008:
      result = X64CpuidResult(48 << 8 | UInt32(physicalBits), 0, 0, 0)
    default:
      return .zero
    }
    return result
  }
}
