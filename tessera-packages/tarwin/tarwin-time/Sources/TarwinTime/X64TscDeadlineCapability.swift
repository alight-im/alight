/// Proof that one x64 CPU's local-APIC TSC-deadline comparator is
/// architecturally available for the kernel clock epoch. CPUID feature words
/// are exact architectural evidence only for the CPU that executed the CPUID
/// instruction, and the TSC-deadline MSR is usable only while that CPU's
/// local APIC is enabled in x2APIC mode. Firmware tables, hypervisor
/// advertising and bootstrapping on another CPU are admission input, never
/// this token.
///
/// The privileged CPUID and APIC-base reads remain architecture-port work
/// and are supplied as closures. This composition owns the evidence rule:
/// prove execution on the named CPU before any architectural state is read,
/// require CPUID's x2APIC and TSC-deadline support bits, require the
/// invariant-TSC bit so the counter can be one machine clock through power
/// states, and require exact APIC-base state showing both APIC enable and
/// x2APIC mode active. Invariance does not by itself prove cross-CPU
/// synchronization; that remains the counter rendezvous's separate evidence.
///
/// The proof is a clock-epoch boot operation. It mutates nothing, but the
/// caller performs it with migration excluded and keeps the x2APIC mode
/// invariant for the lifetime of every token. A failure yields no token; the
/// platform either uses a different admitted timer architecture or refuses
/// the CPU, never constructs a lane whose comparator may be absent.
public struct X64TscDeadlineCapabilityProof: Equatable, Sendable {
  /// Scheduler/architecture CPU identity whose capability was proven.
  public let cpu: UInt64

  fileprivate init(cpu: UInt64) { self.cpu = cpu }
}

/// Why x64 TSC-deadline capability could not be proven.
public enum X64TscDeadlineCapabilityFailure: Error, Equatable, Sendable {
  /// The port could not establish which CPU executed the proof.
  case cpuUnavailable
  /// The proof ran on a CPU other than the one the token would name.
  case wrongCPU(expected: UInt64, actual: UInt64)
  /// CPUID leaf 1 does not advertise x2APIC support.
  case x2APICUnsupported
  /// CPUID leaf 1 does not advertise TSC-deadline support.
  case tscDeadlineUnsupported
  /// The processor has no CPUID leaf 8000_0007H or that leaf does not
  /// advertise an invariant time-stamp counter.
  case invariantTSCUnsupported
  /// The APIC-base MSR could not be read on this CPU.
  case apicBaseUnavailable
  /// The local APIC itself is disabled. The carried word is the exact
  /// APIC-base state observed.
  case apicDisabled(state: UInt64)
  /// The local APIC is enabled but not in x2APIC mode. The carried word is
  /// the exact APIC-base state observed.
  case x2APICInactive(state: UInt64)
}

/// Prove the live x64 TSC-deadline capability on `cpu`. `cpuid` must execute
/// CPUID on the current CPU and return eax/ebx/ecx/edx exactly as the
/// architecture reports them; `readAPICBase` must read the IA32_APIC_BASE
/// MSR on the same CPU. Both closures include any architecture-required
/// serialization in the port boundary.
///
/// No write is made. CPUID absence is represented by zero leaves exactly as
/// architectural CPUID reports an unsupported leaf, so unsupported capability
/// is distinct from an unreadable APIC-base MSR. A token exists only when
/// every required piece of evidence is present on the named CPU.
@_semantics("tarwin.context.any")
public func proveX64TscDeadlineCapability(
  cpu: UInt64, currentCPU: () -> UInt64?,
  cpuid: (UInt32) -> X64CpuidLeaf,
  readAPICBase: () -> UInt64?
) -> Result<X64TscDeadlineCapabilityProof, X64TscDeadlineCapabilityFailure> {
  guard let actual = currentCPU() else { return .failure(.cpuUnavailable) }
  guard actual == cpu else {
    return .failure(.wrongCPU(expected: cpu, actual: actual))
  }

  let leaf1 = cpuid(1)
  guard leaf1.ecx & (1 << 21) != 0 else { return .failure(.x2APICUnsupported) }
  guard leaf1.ecx & (1 << 24) != 0 else { return .failure(.tscDeadlineUnsupported) }

  let maximumExtended = cpuid(0x8000_0000).eax
  guard maximumExtended >= 0x8000_0007,
    cpuid(0x8000_0007).edx & (1 << 8) != 0
  else { return .failure(.invariantTSCUnsupported) }

  guard let apicBase = readAPICBase() else { return .failure(.apicBaseUnavailable) }
  guard apicBase & (1 << 11) != 0 else { return .failure(.apicDisabled(state: apicBase)) }
  guard apicBase & (1 << 10) != 0 else { return .failure(.x2APICInactive(state: apicBase)) }

  return .success(X64TscDeadlineCapabilityProof(cpu: cpu))
}
