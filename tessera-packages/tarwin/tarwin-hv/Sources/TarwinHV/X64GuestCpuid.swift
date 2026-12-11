// §23.2 "virtual processor state": what CPUID says inside an x64 guest.
//
// The guest sees the host processor's identity and instruction set with
// everything removed that the hypervisor does not virtualize, the topology
// the machine was created with, and the paravirtual leaves of HV-019. One
// policy serves VMX and SVM: the caller supplies the host's CPUID, and the
// answer depends on nothing but that, the machine's shape and the two guest
// control registers CPUID reflects (decision HV-025).

public struct X64CpuidResult: Equatable, Sendable {
  public var eax, ebx, ecx, edx: UInt32
  public init(_ eax: UInt32, _ ebx: UInt32, _ ecx: UInt32, _ edx: UInt32) {
    self.eax = eax
    self.ebx = ebx
    self.ecx = ecx
    self.edx = edx
  }
  public static let zero = X64CpuidResult(0, 0, 0, 0)
}

public struct X64GuestCpuid: Sendable {
  /// XCR0 components a guest may enable: x87, SSE, AVX and the three
  /// AVX-512 components. MPX, PKRU and AMX state are not presented.
  public static let extendedStateOffered: UInt64 = 0xe7

  public let cpuCount: UInt32
  public let apicIdentifier: UInt32
  public let physicalBits: UInt8
  /// The machine's CR4 bits (X64SystemRegisters.cr4Allowed): a feature
  /// whose enable bit the guest may not set is not reported.
  public let cr4Allowed: UInt64
  /// RDTSCP/RDPID and INVPCID execute in the guest only when the
  /// virtualization controls enable them.
  public let rdtscp: Bool
  public let invpcid: Bool
  /// The instruction-set groups the machine was created with (HV-030).
  public let features: X64GuestFeatures

  public init(
    cpuCount: UInt32, apicIdentifier: UInt32, physicalBits: UInt8, cr4Allowed: UInt64,
    rdtscp: Bool, invpcid: Bool, features: X64GuestFeatures = .all
  ) {
    self.features = features
    self.cpuCount = cpuCount
    self.apicIdentifier = apicIdentifier
    self.physicalBits = physicalBits
    self.cr4Allowed = cr4Allowed
    self.rdtscp = rdtscp
    self.invpcid = invpcid
  }

  private func allowed(_ cr4Bit: UInt64) -> Bool { cr4Allowed >> cr4Bit & 1 != 0 }

  /// XCR0 values this guest may load.
  public func extendedState(host: (UInt32, UInt32) -> X64CpuidResult) -> UInt64 {
    guard allowed(18) else { return 0 }
    let leaf = host(0xd, 0)
    return (UInt64(leaf.edx) << 32 | UInt64(leaf.eax)) & Self.extendedStateOffered
      & ~features.withheldExtendedState
  }

  /// True when `value` is an XCR0 the processor would accept from this guest.
  public func validExtendedControl(_ value: UInt64, host: (UInt32, UInt32) -> X64CpuidResult)
    -> Bool
  {
    X64ExtendedRegisters.validExtendedControl(value, components: extendedState(host: host))
  }

  /// The save-area size for a set of enabled components.
  private func extendedArea(
    _ components: UInt64, compacted: Bool, host: (UInt32, UInt32) -> X64CpuidResult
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

  /// Bytes of the standard-format XSAVE area holding `components`, the size
  /// register set 6's image is checked against.
  public func standardArea(_ components: UInt64, host: (UInt32, UInt32) -> X64CpuidResult)
    -> UInt32
  { extendedArea(components, compacted: false, host: host) }

  private func bits(_ count: UInt32) -> UInt32 {
    var shift: UInt32 = 0
    while (1 as UInt32) << shift < count { shift += 1 }
    return shift
  }

  /// CPUID(leaf, subleaf) as the guest sees it. `cr4` and `xcr0` are the
  /// guest's current values; `host` executes CPUID on this processor.
  public func answer(
    leaf: UInt32, subleaf: UInt32, cr4: UInt64, xcr0: UInt64,
    host: (UInt32, UInt32) -> X64CpuidResult
  ) -> X64CpuidResult {
    if let hv = X64HypervisorLeaves.cpuid(leaf: leaf) {
      return X64CpuidResult(hv.0, hv.1, hv.2, hv.3)
    }
    // The hypervisor implements leaf 0x24 for coherent AVX10 evidence and
    // therefore caps the basic leaf there rather than at the older 0x16
    // boundary. Intervening leaves whose facilities are not virtualized read
    // as zero; topology is supplied explicitly at 0x1f below.
    let basicLimit = min(host(0, 0).eax, 0x24)
    let extendedLimit = min(host(0x8000_0000, 0).eax, 0x8000_0008)
    // An out-of-range leaf answers as the highest basic leaf does; every
    // leaf not listed below reads as zero, so that is zero as well.
    guard leaf <= basicLimit || (leaf >= 0x8000_0000 && leaf <= extendedLimit) else {
      return .zero
    }
    var r = host(leaf, subleaf)
    let withheld = features.withheld(leaf: leaf, subleaf: subleaf)
    r.eax &= ~withheld.eax
    r.ebx &= ~withheld.ebx
    r.ecx &= ~withheld.ecx
    r.edx &= ~withheld.edx
    switch leaf {
    case 0:
      r.eax = basicLimit
    case 1:
      // Not presented: DTES64, MONITOR, DS-CPL, VMX, SMX, EIST, TM2, xTPR,
      // PDCM; MCE, MTRR, MCA, DS, ACPI, TM, PBE.
      r.ecx &= ~(1 << 2 | 1 << 3 | 1 << 4 | 1 << 5 | 1 << 6 | 1 << 7 | 1 << 8 | 1 << 14 | 1 << 15)
      r.edx &= ~(1 << 7 | 1 << 12 | 1 << 14 | 1 << 21 | 1 << 22 | 1 << 29 | 1 << 31)
      if !allowed(17) { r.ecx &= ~(1 << 17) }
      if !allowed(18) { r.ecx &= ~(1 << 26 | 1 << 28 | 1 << 12 | 1 << 29) }
      // x2APIC, TSC deadline and the hypervisor mark come from the
      // in-kernel APIC (HV-024), whatever the host has.
      r.ecx |= 1 << 21 | 1 << 24 | 1 << 31
      r.ecx = r.ecx & ~(1 << 27) | (cr4 >> 18 & 1 != 0 ? 1 << 27 : 0)
      r.edx = r.edx & ~(1 << 28) | (cpuCount > 1 ? 1 << 28 : 0) | 1 << 9
      r.ebx = r.ebx & 0xffff | min(cpuCount, 255) << 16 | (apicIdentifier & 0xff) << 24
    case 2: break
    case 4:
      // One core per vCPU; no cache is shared between them.
      if r.eax & 0x1f != 0 { r.eax = r.eax & 0x3ff | min(cpuCount - 1, 63) << 26 }
    case 6:
      // The APIC timer runs in every idle state.
      r = X64CpuidResult(1 << 2, 0, 0, 0)
    case 7:
      switch subleaf {
      case 0:
        // The hypervisor implements subleaf 1 for the AVX/AVX-512 extension
        // enumeration below, and no later subleaf. The host may enumerate
        // more; the guest's implemented maximum is therefore capped rather
        // than passed through.
        r.eax = min(r.eax, 1)
        // Not presented: TSC adjust, SGX, MPX, RDT, processor trace; PKU,
        // WAITPKG, CET, LA57, key locker, bus-lock, SGX-LC, PKS; user
        // interrupts, hybrid, PCONFIG, LBR, CET-IBT, AMX and the
        // speculation-control MSRs.
        r.ebx &= ~(1 << 1 | 1 << 2 | 1 << 12 | 1 << 14 | 1 << 15 | 1 << 25)
        r.ecx &=
          ~(1 << 3 | 1 << 4 | 1 << 5 | 1 << 7 | 1 << 16 | 1 << 23 | 1 << 24 | 1 << 30
          | 1 << 31)
        r.edx &=
          ~(1 << 5 | 1 << 15 | 1 << 18 | 1 << 19 | 1 << 20 | 1 << 22 | 1 << 24 | 1 << 25
          | 0xfc00_0000)
        if !allowed(16) { r.ebx &= ~1 }
        if !allowed(20) { r.ebx &= ~(1 << 7) }
        if !allowed(21) { r.ebx &= ~(1 << 20) }
        if !allowed(11) { r.ecx &= ~(1 << 2) }
        if !invpcid || !allowed(17) { r.ebx &= ~(1 << 10) }
        if !rdtscp { r.ecx &= ~(1 << 22) }
        if !allowed(18) {
          // AVX2, AVX-512 and what else needs the extended state.
          r.ebx &= ~(1 << 5 | 1 << 16 | 1 << 17 | 1 << 21 | 0xdc00_0000)
          r.ecx &= ~(1 << 1 | 1 << 6 | 1 << 9 | 1 << 10 | 1 << 11 | 1 << 12 | 1 << 14)
          r.edx &= ~(1 << 2 | 1 << 3 | 1 << 8 | 1 << 23)
        }
      case 1:
        // Subleaf 1 is implemented only when the host says it exists. Its
        // published bits are exactly the vector extensions Tarwin's feature
        // groups own. LASS, FRED, APX, immediate-MOV MSRs, speculation
        // controls and every reserved or unvirtualized facility remain zero;
        // in particular APX is not hidden merely by group omission here,
        // it is never published without its additional XSAVE state contract.
        guard host(7, 0).eax >= 1 else { return .zero }
        let vectorEAX: UInt32 = 1 << 4 | 1 << 5 | 1 << 23
        let vectorEDX: UInt32 = 1 << 4 | 1 << 5 | 1 << 10 | 1 << 19
        r.eax &= vectorEAX
        r.ebx = 0
        r.ecx = 0
        r.edx &= vectorEDX
        if !allowed(18) {
          r.eax &= ~vectorEAX
          r.edx &= ~vectorEDX
        }
        if !X64GuestFeatures.coherentAVX10Evidence(host: host) {
          r.edx &= ~(1 << 19)
        }
      default:
        return .zero
      }
    case 0xb:
      // Level 0 is the thread (one per core), level 1 the package.
      let shift = bits(cpuCount)
      switch subleaf {
      case 0: r = X64CpuidResult(0, 1, 0x100, apicIdentifier)
      case 1: r = X64CpuidResult(shift, cpuCount, 0x201, apicIdentifier)
      default: r = X64CpuidResult(0, 0, subleaf & 0xff, apicIdentifier)
      }
    case 0xd:
      let offered = extendedState(host: host)
      guard offered != 0 else { return .zero }
      switch subleaf {
      case 0:
        r.eax = UInt32(truncatingIfNeeded: offered)
        r.edx = 0
        r.ebx = extendedArea(xcr0, compacted: false, host: host)
        r.ecx = extendedArea(offered, compacted: false, host: host)
      case 1:
        // XSAVEOPT, XSAVEC and XGETBV(1); no supervisor states.
        r.eax &= 7
        r.ebx = r.eax & 2 != 0 ? extendedArea(xcr0, compacted: true, host: host) : 0
        r.ecx = 0
        r.edx = 0
      default:
        guard subleaf < 63, offered >> UInt64(subleaf) & 1 != 0 else { return .zero }
      }
    case 0x15, 0x16: break
    case 0x1f:
      // V2 topology for the same one-thread-per-vCPU machine shape leaf 0xb
      // publishes. The hypervisor has no module or die level; the first
      // invalid subleaf terminates the architectural enumeration.
      let shift = bits(cpuCount)
      switch subleaf {
      case 0: r = X64CpuidResult(0, 1, 0x100, apicIdentifier)
      case 1: r = X64CpuidResult(shift, cpuCount, 0x201, apicIdentifier)
      default: r = X64CpuidResult(0, 0, subleaf & 0xff, apicIdentifier)
      }
    case 0x24:
      // Only subleaf zero's AVX10 version and vector lengths are published.
      // Subleaf one carries further instruction enumeration whose grouping
      // is not part of HV-030, so the maximum-subleaf answer is deliberately
      // zero rather than the host's larger leaf shape. Publication requires
      // the machine feature group, the guest's extended-state control and
      // coherent host evidence; malformed host evidence cannot leave a
      // feature bit and an empty detail leaf disagreeing with one another.
      guard subleaf == 0, features.contains(.avx512), allowed(18),
        X64GuestFeatures.coherentAVX10Evidence(host: host)
      else { return .zero }
      let row = host(0x24, 0)
      r = X64CpuidResult(0, row.ebx & (0xff | 7 << 16), 0, 0)
    case 0x8000_0000:
      r.eax = extendedLimit
    case 0x8000_0001:
      r.eax = 0
      r.ebx = 0
      r.ecx &= 1 | 1 << 5 | 1 << 8
      r.edx &= 1 << 11 | 1 << 20 | 1 << 26 | 1 << 29 | (rdtscp ? 1 << 27 : 0)
    case 0x8000_0002, 0x8000_0003, 0x8000_0004, 0x8000_0006: break
    case 0x8000_0007:
      // The invariant TSC: the guest's TSC is the host's plus an offset.
      r = X64CpuidResult(0, 0, 0, r.edx & (1 << 8))
    case 0x8000_0008:
      r = X64CpuidResult(48 << 8 | UInt32(physicalBits), 0, 0, 0)
    default:
      return .zero
    }
    return r
  }
}
