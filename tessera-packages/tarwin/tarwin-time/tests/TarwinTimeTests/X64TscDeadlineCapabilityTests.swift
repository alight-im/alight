import TarwinTime
import XCTest

private final class X64CapabilityCPUID {
  var leaf1ECX: UInt32
  var maximumExtended: UInt32
  var invariantEDX: UInt32
  var leaves: [UInt32] = []

  init(
    leaf1ECX: UInt32 = (1 << 21) | (1 << 24),
    maximumExtended: UInt32 = 0x8000_0007,
    invariantEDX: UInt32 = 1 << 8
  ) {
    self.leaf1ECX = leaf1ECX
    self.maximumExtended = maximumExtended
    self.invariantEDX = invariantEDX
  }

  func leaf(_ leaf: UInt32) -> X64CpuidLeaf {
    leaves.append(leaf)
    switch leaf {
    case 1: return (0, 0, leaf1ECX, 0)
    case 0x8000_0000: return (maximumExtended, 0, 0, 0)
    case 0x8000_0007: return (0, 0, 0, invariantEDX)
    default: return (0, 0, 0, 0)
    }
  }
}

private func x64CapableLeaf(_ leaf: UInt32) -> X64CpuidLeaf {
  switch leaf {
  case 1: return (0, 0, (1 << 21) | (1 << 24), 0)
  case 0x8000_0000: return (0x8000_0007, 0, 0, 0)
  case 0x8000_0007: return (0, 0, 0, 1 << 8)
  default: return (0, 0, 0, 0)
  }
}

final class X64TscDeadlineCapabilityTests: XCTestCase {
  func testProofRequiresArchitecturalSupportAndActiveX2APICOnTheNamedCPU() {
    let cpuid = X64CapabilityCPUID()
    var apicReads = 0
    let proof = proveX64TscDeadlineCapability(
      cpu: 7, currentCPU: { 7 },
      cpuid: cpuid.leaf,
      readAPICBase: {
        apicReads += 1
        return (1 << 10) | (1 << 11) | (1 << 8)
      })
    guard case .success(let capability) = proof else {
      return XCTFail("capable x64 CPU was refused")
    }
    XCTAssertEqual(capability.cpu, 7)
    XCTAssertEqual(cpuid.leaves, [1, 0x8000_0000, 0x8000_0007])
    XCTAssertEqual(apicReads, 1)
  }

  func testProofNeverCrossesCPUsOrReadsArchitecturalStateBeforePlacementEvidence() {
    let cpuid = X64CapabilityCPUID()
    var apicRead = false
    XCTAssertEqual(
      proveX64TscDeadlineCapability(
        cpu: 4, currentCPU: { nil },
        cpuid: cpuid.leaf,
        readAPICBase: { apicRead = true; return UInt64((1 << 10) | (1 << 11)) }),
      .failure(.cpuUnavailable))
    XCTAssertEqual(
      proveX64TscDeadlineCapability(
        cpu: 4, currentCPU: { 5 },
        cpuid: cpuid.leaf,
        readAPICBase: { apicRead = true; return UInt64((1 << 10) | (1 << 11)) }),
      .failure(.wrongCPU(expected: 4, actual: 5)))
    XCTAssertEqual(cpuid.leaves, [])
    XCTAssertFalse(apicRead)
  }

  func testCPUIDFeatureEvidenceGatesTheTokenBeforeAPICStateIsRead() {
    var apicRead = false
    let missingX2 = X64CapabilityCPUID(leaf1ECX: 1 << 24)
    XCTAssertEqual(
      proveX64TscDeadlineCapability(
        cpu: 2, currentCPU: { 2 },
        cpuid: missingX2.leaf,
        readAPICBase: { apicRead = true; return UInt64((1 << 10) | (1 << 11)) }),
      .failure(.x2APICUnsupported))
    XCTAssertFalse(apicRead)

    let missingDeadline = X64CapabilityCPUID(leaf1ECX: 1 << 21)
    XCTAssertEqual(
      proveX64TscDeadlineCapability(
        cpu: 2, currentCPU: { 2 },
        cpuid: missingDeadline.leaf,
        readAPICBase: { apicRead = true; return UInt64((1 << 10) | (1 << 11)) }),
      .failure(.tscDeadlineUnsupported))
    XCTAssertFalse(apicRead)
  }

  func testInvariantCounterEvidenceRequiresTheExtendedLeafAndItsBit() {
    let shortLeaf = X64CapabilityCPUID(maximumExtended: 0x8000_0006)
    XCTAssertEqual(
      proveX64TscDeadlineCapability(
        cpu: 3, currentCPU: { 3 },
        cpuid: shortLeaf.leaf,
        readAPICBase: { UInt64((1 << 10) | (1 << 11)) }),
      .failure(.invariantTSCUnsupported))
    XCTAssertEqual(shortLeaf.leaves, [1, 0x8000_0000])

    let invariantAbsent = X64CapabilityCPUID(invariantEDX: 0)
    XCTAssertEqual(
      proveX64TscDeadlineCapability(
        cpu: 3, currentCPU: { 3 },
        cpuid: invariantAbsent.leaf,
        readAPICBase: { UInt64((1 << 10) | (1 << 11)) }),
      .failure(.invariantTSCUnsupported))
    XCTAssertEqual(invariantAbsent.leaves, [1, 0x8000_0000, 0x8000_0007])
  }

  func testExactAPICBaseStateDistinguishesUnreadableDisabledAndInactiveEvidence() {
    XCTAssertEqual(
      proveX64TscDeadlineCapability(
        cpu: 1, currentCPU: { 1 },
        cpuid: x64CapableLeaf,
        readAPICBase: { nil }),
      .failure(.apicBaseUnavailable))

    XCTAssertEqual(
      proveX64TscDeadlineCapability(
        cpu: 1, currentCPU: { 1 },
        cpuid: x64CapableLeaf,
        readAPICBase: { UInt64(1 << 10) }),
      .failure(.apicDisabled(state: UInt64(1 << 10))))

    XCTAssertEqual(
      proveX64TscDeadlineCapability(
        cpu: 1, currentCPU: { 1 },
        cpuid: x64CapableLeaf,
        readAPICBase: { UInt64(1 << 11) }),
      .failure(.x2APICInactive(state: UInt64(1 << 11))))
  }

  /// Capability proof is fixed per-CPU evidence: a few CPUID leaves and one
  /// MSR read, never a scan over CPUs or machine state. Run it at a large
  /// physical CPU count so hidden growth enters CI's baseline.
  func testProofCompositionBenchmarkAtMachineScale() {
    var failures = 0
    measure {
      failures = 0
      for cpu in UInt64(0)..<4_096 {
        if case .failure = proveX64TscDeadlineCapability(
          cpu: cpu, currentCPU: { cpu },
          cpuid: x64CapableLeaf,
          readAPICBase: { UInt64((1 << 10) | (1 << 11)) })
        {
          failures += 1
        }
      }
    }
    XCTAssertEqual(failures, 0)
  }
}
