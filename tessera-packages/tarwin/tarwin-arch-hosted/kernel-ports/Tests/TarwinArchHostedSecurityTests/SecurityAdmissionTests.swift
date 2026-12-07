import TarwinArchHostedMachine
import TarwinSecurity
import XCTest

@testable import TarwinArchHostedSecurity

/// The hosted security-admission port: tarwin-security's production boot
/// admission consumes evidence derived from the hosted CPU's real execution
/// controls and speculation admission, while machine-observed bits cannot be
/// asserted as out-of-band platform evidence.
final class SecurityAdmissionTests: XCTestCase {
  private let train: UInt32 = 26
  private let armIdentity = CpuModelIdentifier.aarch64(
    implementer: 0, part: 0x51, variant: 0, revision: 0)

  private func armFeatures() -> CpuFeatures {
    [
      .aarch64Base, .aarch64VHE, .aarch64PAN, .aarch64PAN2, .aarch64TGran16,
      .gicv3, .genericTimer, .psci11,
    ]
  }

  private func x64Features() -> CpuFeatures {
    [
      .x64v3, .cetUser, .cetSupervisor, .smep, .smap, .umip, .x2apic,
      .invariantTsc, .tscDeadline, .vmxEptUnrestrictedPosted,
    ]
  }

  private func armProfile(
    platformHardening: KernelHardening = [
      .readOnlyAfterInitialization, .protectedDataGating, .heapTypeIsolation,
      .heapZeroInitialization, .stackProtector, .addressRandomization,
    ],
    platformMitigations: SpeculativeMitigations = [
      .returnStackFill, .userIndexMasking, .coreScheduling,
    ]
  ) -> HostedSecurityCPUProfile {
    HostedSecurityCPUProfile(
      features: armFeatures(), speculationIdentifier: armIdentity,
      platformHardening: platformHardening, platformMitigations: platformMitigations)
  }

  private func prepareAdmittedArmCPU(_ machine: HostedMachine) {
    var keys = HostedPointerKeys()
    keys[.instructionA] = HostedPointerKeyValue(low: 0x9d64_3d2b_15f1_9a37, high: 0x64f7_91c2_3ab5_7d19)
    keys[.instructionB] = HostedPointerKeyValue(low: 0x27c1_a439_8d6b_51e7, high: 0xb731_5d29_af43_196d)
    keys[.dataA] = HostedPointerKeyValue(low: 0x4b19_7d35_a1c9_62e7, high: 0x1f53_9b27_6d41_83a5)
    keys[.dataB] = HostedPointerKeyValue(low: 0x71a3_5b49_c2d7_193f, high: 0x3961_b4d7_25af_8c13)
    XCTAssertTrue(machine.installPointerKeys(keys))
    XCTAssertTrue(
      machine.setExecutionControls([
        .neverExecuteUser, .neverAccessUser, .branchTargets, .pointerSigning,
      ]))
    XCTAssertEqual(machine.admitSpeculation(), .mitigated(.none))
  }

  /// Zeroed keyring storage, with the sentinel slot outside the capacity the
  /// production composition receives left zero as a write-nothing witness.
  private final class KeyringStorage {
    let storage: UnsafeMutableBufferPointer<KeyringSlot>
    init(capacity: Int = 4) {
      storage = .allocate(capacity: capacity + 1)
      let raw = UnsafeMutableRawBufferPointer(storage)
      for index in raw.indices { raw[index] = 0 }
    }
    deinit { storage.deallocate() }
    var capacityBuffer: UnsafeMutableBufferPointer<KeyringSlot> {
      UnsafeMutableBufferPointer(rebasing: storage.dropLast())
    }
    var untouched: Bool { UnsafeRawBufferPointer(storage).allSatisfy { $0 == 0 } }
  }

  private struct BootSummary {
    var admitted = false
    var processBarrier = false
    var branchHistoryClear = false
    var returnStackFill = false
    var guestEntryFlush = false
    var guestExitFlush = false
    var coreScheduling = false
    var keyringCapacity = -1
  }

  private func summarize(_ boot: consuming KernelSecurityBoot?) -> BootSummary {
    switch boot {
    case .some(let value):
      return BootSummary(
        admitted: true,
        processBarrier: value.speculationPolicy.processPredictorBarrier,
        branchHistoryClear: value.speculationPolicy.branchHistoryClearOnUserEntry,
        returnStackFill: value.speculationPolicy.returnStackFillOnUserEntry,
        guestEntryFlush: value.speculationPolicy.guestEntryFlush,
        guestExitFlush: value.speculationPolicy.guestExitFlush,
        coreScheduling: value.speculationPolicy.coreScheduling,
        keyringCapacity: value.keyring.capacity)
    case .none:
      return BootSummary()
    }
  }

  private func admit(
    evidence: [HostedSecurityCPUEvidence], architecture: CpuArchitecture,
    storage: UnsafeMutableBufferPointer<KeyringSlot>
  ) -> KernelSecurityBoot? {
    // As in tarwin-security's own tests, the noncopyable composition is moved
    // into a local captured by the non-escaping buffer closure.
    var result: KernelSecurityBoot? = nil
    evidence.withUnsafeBufferPointer { buffer in
      result = hostedKernelSecurityBoot(
        securityByte: 0, architecture: architecture, randomization: .complete,
        evidence: buffer, table: seedMitigationTable(train: train), runningTrain: train,
        keyringStorage: storage)
    }
    return result
  }

  func testMachineDerivedEvidenceAdmitsProductionKernelSecurityBoot() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 2, counter: .manual(start: 0)))
    var evidence: [HostedSecurityCPUEvidence] = []
    for index in 0..<2 {
      machine.run(cpu: index) {
        prepareAdmittedArmCPU(machine)
        guard let sample = machine.securityEvidence(
          architecture: .aarch64, profile: armProfile())
        else { return XCTFail("an admitted hosted CPU has security evidence") }
        evidence.append(sample)
      }
    }
    XCTAssertEqual(evidence.count, 2)
    let required = try XCTUnwrap(requiredKernelHardening(.aarch64, features: armFeatures()))
    for sample in evidence {
      XCTAssertTrue(sample.hardening.active.isSuperset(of: required))
      XCTAssertTrue(sample.speculation.active.contains(.branchHistoryClearOnEntry))
      XCTAssertTrue(sample.speculation.active.contains(.enhancedBranchIsolation))
      XCTAssertTrue(sample.speculation.active.contains(.processPredictorBarrier))
      XCTAssertTrue(sample.speculation.active.contains(.guestEntryFlush))
      XCTAssertTrue(sample.speculation.active.contains(.guestExitFlush))
      XCTAssertTrue(sample.speculation.active.contains(.returnStackFill))
      XCTAssertTrue(sample.speculation.active.contains(.userIndexMasking))
      XCTAssertTrue(sample.speculation.active.contains(.coreScheduling))
    }

    let slots = KeyringStorage()
    let summary = summarize(admit(evidence: evidence, architecture: .aarch64, storage: slots.capacityBuffer))
    XCTAssertTrue(summary.admitted)
    XCTAssertTrue(summary.processBarrier)
    XCTAssertTrue(summary.branchHistoryClear)
    XCTAssertTrue(summary.returnStackFill)
    XCTAssertTrue(summary.guestEntryFlush)
    XCTAssertTrue(summary.guestExitFlush)
    XCTAssertTrue(summary.coreScheduling, "the QEMU software-model row is conservatively threaded")
    XCTAssertEqual(
      summary.keyringCapacity, slots.capacityBuffer.count - 1,
      "the sacrificial speculation slot is backing storage rather than key capacity")
  }

  func testEvidenceRemainsPerCPUAcrossTheBootPopulation() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 2, counter: .manual(start: 0)))
    var evidence: [HostedSecurityCPUEvidence] = []
    machine.run(cpu: 0) {
      prepareAdmittedArmCPU(machine)
      evidence.append(
        machine.securityEvidence(architecture: .aarch64, profile: armProfile())!)
    }
    machine.run(cpu: 1) {
      XCTAssertEqual(machine.admitSpeculation(), .mitigated(.none))
      evidence.append(
        machine.securityEvidence(architecture: .aarch64, profile: armProfile())!)
    }
    XCTAssertEqual(evidence.count, 2)
    XCTAssertTrue(evidence[0].hardening.active.contains(.userExecutionPrevention))
    XCTAssertFalse(
      evidence[1].hardening.active.contains(.userExecutionPrevention),
      "one CPU's controls must never become another CPU's admission evidence")

    let slots = KeyringStorage()
    let summary = summarize(admit(evidence: evidence, architecture: .aarch64, storage: slots.capacityBuffer))
    XCTAssertFalse(summary.admitted)
    XCTAssertTrue(slots.untouched, "one unhardened CPU refuses the whole boot without keyring writes")
  }

  func testMachineObservedHardeningCannotBeAssertedByTheProfile() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1, counter: .manual(start: 0)))
    let required = try XCTUnwrap(requiredKernelHardening(.aarch64, features: armFeatures()))
    var evidence: HostedSecurityCPUEvidence?
    machine.run(cpu: 0) {
      // Even when the profile claims every required outcome, only outcomes
      // outside the machine model survive. The execution controls are still
      // off here, exactly as a CPU that boot initialization forgot them.
      XCTAssertEqual(machine.admitSpeculation(), .mitigated(.none))
      evidence = machine.securityEvidence(
        architecture: .aarch64,
        profile: armProfile(platformHardening: required))
    }
    let sample = try XCTUnwrap(evidence)
    XCTAssertFalse(sample.hardening.active.contains(.userExecutionPrevention))
    XCTAssertFalse(sample.hardening.active.contains(.userAccessPrevention))
    XCTAssertFalse(sample.hardening.active.contains(.forwardEdgeIntegrity))
    XCTAssertFalse(sample.hardening.active.contains(.backwardEdgeIntegrity))
    XCTAssertFalse(sample.hardening.active.contains(.codePointerAuthentication))

    let slots = KeyringStorage()
    let summary = summarize(admit(evidence: [sample], architecture: .aarch64, storage: slots.capacityBuffer))
    XCTAssertFalse(summary.admitted)
    XCTAssertTrue(slots.untouched, "a refused boot writes no keyring state")
  }

  func testSpeculationEvidenceExistsOnlyAfterSuccessfulAdmission() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1, counter: .manual(start: 0)))
    machine.run(cpu: 0) {
      XCTAssertNil(
        machine.securityEvidence(architecture: .aarch64, profile: armProfile()),
        "a CPU that has not been admitted has no speculation evidence")
    }

    let exposed = HostedProcessorModel(
      identifier: 99, isolatesPrivilege: false, hasHistoryClear: false,
      hasPredictionBarrier: false, historyDepth: 16)
    machine.installProcessorModel(exposed)
    machine.run(cpu: 0) {
      XCTAssertTrue(
        machine.setExecutionControls([
          .neverExecuteUser, .neverAccessUser, .branchTargets, .pointerSigning,
        ]))
      XCTAssertEqual(machine.admitSpeculation(), .unsupported(.noPredictionBarrier))
      XCTAssertNil(
        machine.securityEvidence(architecture: .aarch64, profile: armProfile()),
        "an unsupported speculation CPU cannot be admitted with weaker evidence")
    }
  }

  func testPointerAuthenticationEvidenceRequiresInstalledKeys() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1, counter: .manual(start: 0)))
    machine.run(cpu: 0) {
      XCTAssertTrue(
        machine.setExecutionControls([
          .neverExecuteUser, .neverAccessUser, .branchTargets, .pointerSigning,
        ]))
      XCTAssertEqual(machine.admitSpeculation(), .mitigated(.none))
      let resetKeys = try! XCTUnwrap(
        machine.securityEvidence(architecture: .aarch64, profile: armProfile()))
      XCTAssertFalse(
        resetKeys.hardening.active.contains(.backwardEdgeIntegrity),
        "the predictable online-reset key pattern is not authentication evidence")
      XCTAssertFalse(resetKeys.hardening.active.contains(.codePointerAuthentication))

      var keys = HostedPointerKeys()
      keys[.instructionA] = HostedPointerKeyValue(low: 1, high: 1)
      XCTAssertTrue(machine.installPointerKeys(keys))
      let installed = try! XCTUnwrap(
        machine.securityEvidence(architecture: .aarch64, profile: armProfile()))
      XCTAssertTrue(installed.hardening.active.contains(.backwardEdgeIntegrity))
      XCTAssertTrue(installed.hardening.active.contains(.codePointerAuthentication))
    }
  }

  func testAarch64OptionalHardeningEvidenceFollowsHostedMechanisms() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1, counter: .manual(start: 0)))
    var features = armFeatures()
    features.formUnion([.fpac, .gcs])
    let profile = HostedSecurityCPUProfile(
      features: features, speculationIdentifier: armIdentity,
      platformHardening: [.faultingPointerAuthentication, .hardwareShadowStack],
      platformMitigations: [.returnStackFill, .userIndexMasking, .coreScheduling])
    machine.run(cpu: 0) {
      prepareAdmittedArmCPU(machine)
      let withoutShadow = try! XCTUnwrap(
        machine.securityEvidence(architecture: .aarch64, profile: profile))
      XCTAssertTrue(withoutShadow.hardening.active.contains(.faultingPointerAuthentication))
      XCTAssertFalse(
        withoutShadow.hardening.active.contains(.hardwareShadowStack),
        "the platform profile cannot assert a shadow stack the CPU has not selected")

      let stack = try! XCTUnwrap(HostedShadowStack())
      XCTAssertTrue(machine.selectShadowStack(stack))
      let withShadow = try! XCTUnwrap(
        machine.securityEvidence(architecture: .aarch64, profile: profile))
      XCTAssertTrue(withShadow.hardening.active.contains(.hardwareShadowStack))
      XCTAssertTrue(withShadow.hardening.active.contains(.backwardEdgeIntegrity))

      XCTAssertTrue(
        machine.setExecutionControls([.neverExecuteUser, .neverAccessUser, .branchTargets]))
      let shadowOnly = try! XCTUnwrap(
        machine.securityEvidence(architecture: .aarch64, profile: profile))
      XCTAssertTrue(
        shadowOnly.hardening.active.contains(.backwardEdgeIntegrity),
        "the selected guarded control stack is itself backward-edge evidence")
      XCTAssertFalse(shadowOnly.hardening.active.contains(.codePointerAuthentication))
      XCTAssertTrue(machine.selectShadowStack(nil))
    }
  }

  func testMemoryTaggingEvidenceRequiresCompositionAndKernelChecking() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1, counter: .manual(start: 0)))
    var features = armFeatures()
    features.insert(.mte)
    let profile = HostedSecurityCPUProfile(
      features: features, speculationIdentifier: armIdentity,
      platformHardening: [.memoryTagging],
      platformMitigations: [.returnStackFill, .userIndexMasking, .coreScheduling])
    machine.run(cpu: 0) {
      prepareAdmittedArmCPU(machine)
      let unchecked = try! XCTUnwrap(
        machine.securityEvidence(architecture: .aarch64, profile: profile))
      XCTAssertFalse(
        unchecked.hardening.active.contains(.memoryTagging),
        "the platform profile cannot assert kernel tag checking the CPU has not enabled")

      XCTAssertTrue(machine.setKernelTagChecking(true))
      let checked = try! XCTUnwrap(
        machine.securityEvidence(architecture: .aarch64, profile: profile))
      XCTAssertTrue(checked.hardening.active.contains(.memoryTagging))
      let withoutCompositionEvidence = try! XCTUnwrap(
        machine.securityEvidence(
          architecture: .aarch64,
          profile: HostedSecurityCPUProfile(
            features: features, speculationIdentifier: armIdentity,
            platformHardening: [],
            platformMitigations: [.returnStackFill, .userIndexMasking, .coreScheduling])))
      XCTAssertFalse(
        withoutCompositionEvidence.hardening.active.contains(.memoryTagging),
        "checking alone does not prove the heap tags its allocations")
    }
  }

  func testPermissionOverlayEvidenceRequiresCompositionAndHostedKeys() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1, counter: .manual(start: 0)))
    var features = armFeatures()
    features.insert(.s1poe)
    func profile(_ platformHardening: KernelHardening) -> HostedSecurityCPUProfile {
      HostedSecurityCPUProfile(
        features: features, speculationIdentifier: armIdentity,
        platformHardening: platformHardening,
        platformMitigations: [.returnStackFill, .userIndexMasking, .coreScheduling])
    }
    machine.run(cpu: 0) {
      prepareAdmittedArmCPU(machine)
      let withoutKeys = try! XCTUnwrap(
        machine.securityEvidence(
          architecture: .aarch64, profile: profile([.protectedDataPermissionOverlay])))
      XCTAssertFalse(
        withoutKeys.hardening.active.contains(.protectedDataPermissionOverlay),
        "composition evidence cannot assert overlay hardware the machine does not have")

      XCTAssertTrue(machine.installProtectionKeys(count: 4))
      let withKeys = try! XCTUnwrap(
        machine.securityEvidence(
          architecture: .aarch64, profile: profile([.protectedDataPermissionOverlay])))
      XCTAssertTrue(withKeys.hardening.active.contains(.protectedDataPermissionOverlay))
      let withoutCompositionEvidence = try! XCTUnwrap(
        machine.securityEvidence(architecture: .aarch64, profile: profile([])))
      XCTAssertFalse(
        withoutCompositionEvidence.hardening.active.contains(.protectedDataPermissionOverlay),
        "keys alone do not prove the protected-data writer uses them")
    }
  }

  func testEnhancedAccessSeparationRequiresTheBaselineHostedControl() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1, counter: .manual(start: 0)))
    var features = armFeatures()
    features.insert(.aarch64EPAN)
    let profile = HostedSecurityCPUProfile(
      features: features, speculationIdentifier: armIdentity,
      platformHardening: [.enhancedUserAccessSeparation],
      platformMitigations: [.returnStackFill, .userIndexMasking, .coreScheduling])
    machine.run(cpu: 0) {
      prepareAdmittedArmCPU(machine)
      let separated = try! XCTUnwrap(
        machine.securityEvidence(architecture: .aarch64, profile: profile))
      XCTAssertTrue(separated.hardening.active.contains(.enhancedUserAccessSeparation))

      XCTAssertTrue(
        machine.setExecutionControls([.neverExecuteUser, .branchTargets, .pointerSigning]))
      let baselineOpen = try! XCTUnwrap(
        machine.securityEvidence(architecture: .aarch64, profile: profile))
      XCTAssertFalse(
        baselineOpen.hardening.active.contains(.enhancedUserAccessSeparation),
        "enhanced separation cannot survive when baseline user access is open")
    }
  }

  func testX64BackwardEdgeEvidenceFollowsTheSelectedShadowStack() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1, counter: .manual(start: 0)))
    let identity = CpuModelIdentifier.x64(vendor: x64VendorIntel, family: 6, model: 0x8e, stepping: 2)
    let platform: KernelHardening = [
      .readOnlyAfterInitialization, .protectedDataGating, .heapTypeIsolation,
      .heapZeroInitialization, .stackProtector, .heapQuarantine, .addressRandomization,
      .userModeInstructionPrevention,
    ]
    let profile = HostedSecurityCPUProfile(
      features: x64Features(), speculationIdentifier: identity,
      platformHardening: platform,
      platformMitigations: [.returnStackFill, .userIndexMasking, .coreScheduling])
    machine.run(cpu: 0) {
      XCTAssertTrue(
        machine.setExecutionControls([.neverExecuteUser, .neverAccessUser, .branchTargets]))
      XCTAssertEqual(machine.admitSpeculation(), .mitigated(.none))
      let withoutStack = try! XCTUnwrap(
        machine.securityEvidence(architecture: .x64, profile: profile))
      XCTAssertFalse(withoutStack.hardening.active.contains(.backwardEdgeIntegrity))

      let stack = try! XCTUnwrap(HostedShadowStack())
      XCTAssertTrue(machine.selectShadowStack(stack))
      let withStack = try! XCTUnwrap(
        machine.securityEvidence(architecture: .x64, profile: profile))
      XCTAssertTrue(withStack.hardening.active.contains(.backwardEdgeIntegrity))
      let required = try! XCTUnwrap(requiredKernelHardening(.x64, features: x64Features()))
      XCTAssertTrue(withStack.hardening.active.isSuperset(of: required))
      XCTAssertTrue(machine.selectShadowStack(nil))
    }
  }

  func testEvidenceRejectsAnIdentityOfAnotherArchitecture() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1, counter: .manual(start: 0)))
    machine.run(cpu: 0) {
      prepareAdmittedArmCPU(machine)
      XCTAssertNil(
        machine.securityEvidence(architecture: .x64, profile: armProfile()),
        "an aarch64 model identity is never x64 admission evidence")
    }
  }

  /// Evidence derivation is local to one CPU: its cost must not scan the
  /// machine's processor population. The two widths differ enough that a
  /// population scan would be visible even on a shared host.
  func testEvidenceCostDoesNotGrowWithMachineWidth() throws {
    func measure(width: Int) throws -> Double {
      let machine = try XCTUnwrap(HostedMachine(cpuCount: width))
      var nanos = 0.0
      machine.run(cpu: 0) {
        prepareAdmittedArmCPU(machine)
        let profile = armProfile()
        // Prove once outside the measurement that this CPU produces evidence.
        XCTAssertNotNil(machine.securityEvidence(architecture: .aarch64, profile: profile))
        var best = UInt64.max
        for _ in 0..<5 {
          let start = machine.counter()
          for _ in 0..<2_000 {
            guard machine.securityEvidence(architecture: .aarch64, profile: profile) != nil else {
              XCTFail("evidence disappeared")
              return
            }
          }
          best = min(best, machine.counter() - start)
        }
        nanos = Double(best) / 2_000
      }
      return nanos
    }

    let narrow = try measure(width: 2)
    let wide = try measure(width: 256)
    print("benchmark security-evidence: width2 \(Int(narrow)) ticks/op, width256 \(Int(wide)) ticks/op")
    XCTAssertLessThan(wide, narrow * 4 + 1_000, "evidence derivation scans the CPU population")
  }

  /// Boot composition must inspect every CPU once: evidence splitting,
  /// hardening/speculation admission and keyring initialization are linear in
  /// the admitted population. The 32x population ratio would grow to roughly
  /// 1024x if any of those passes compared CPU pairs.
  func testBootCompositionCostScalesLinearlyWithEvidenceCount() throws {
    func nanoseconds(_ duration: Duration) -> Double {
      Double(duration.components.seconds) * 1e9
        + Double(duration.components.attoseconds) / 1e9
    }
    func measure(count: Int) throws -> Double {
      let features = armFeatures()
      let hardening = try XCTUnwrap(requiredKernelHardening(.aarch64, features: features))
      let speculation: SpeculativeMitigations = [
        .branchHistoryClearOnEntry, .enhancedBranchIsolation, .returnStackFill,
        .processPredictorBarrier, .guestEntryFlush, .guestExitFlush,
        .userIndexMasking, .coreScheduling,
      ]
      let sample = HostedSecurityCPUEvidence(
        hardening: CpuHardeningState(features: features, active: hardening),
        speculation: CpuSpeculationState(identifier: armIdentity, active: speculation))
      let evidence = Array(repeating: sample, count: count)
      let slots = KeyringStorage(capacity: count + 1)
      var best = Double.infinity
      for _ in 0..<7 {
        let start = ContinuousClock.now
        let boot = admit(
          evidence: evidence, architecture: .aarch64, storage: slots.capacityBuffer)
        let elapsed = ContinuousClock.now - start
        let admitted = summarize(boot).admitted
        XCTAssertTrue(admitted)
        best = min(best, nanoseconds(elapsed))
      }
      return best
    }

    let narrow = try measure(count: 64)
    let wide = try measure(count: 2_048)
    print(
      "benchmark security-boot-composition: cpus64 \(Int(narrow)) ns, "
        + "cpus2048 \(Int(wide)) ns")
    XCTAssertLessThan(
      wide / narrow, 128,
      "boot composition is not linear in the CPU evidence population")
  }
}
