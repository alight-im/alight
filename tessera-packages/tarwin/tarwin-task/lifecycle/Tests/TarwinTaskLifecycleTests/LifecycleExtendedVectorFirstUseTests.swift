import TarwinArchAarch64
import TarwinArchX64
import TarwinSched
import TarwinTaskCore
import XCTest

@testable import TarwinTaskLifecycle

/// Minimal real `SchedulerMachine` used to prove the lifecycle bridge against
/// `SchedulerHeart` rather than a scripted scheduler outcome. Only lazy-vector
/// machine edges are observed; ordinary frame and accounting hooks are empty
/// because this test never switches or enters kernel floating-point state.
private final class ExtendedVectorSchedulerMachine: SchedulerMachine {
  var enableCalls: [(TarwinSched.ExtendedVectorUnit, UInt64, UInt8)] = []
  var saveMasks: [(UInt64, UInt8)] = []
  var restoreMasks: [(UInt64, UInt8)] = []
  var releasedThreads: [UInt64] = []
  var admits = true

  func save(thread: UInt64) {}
  func restore(thread: UInt64) {}
  func saveUserFPForKernel(thread: UInt64, depth: Int) {}
  func restoreUserFPForKernel(thread: UInt64, depth: Int) {}
  func enterIdle() {}
  func endCPUAccounting(executing: UInt64, charging: UInt64) {}
  func beginCPUAccounting(executing: UInt64, charging: UInt64) {}
  func saveExtendedVectors(thread: UInt64, mask: UInt8) {
    saveMasks.append((thread, mask))
  }
  func restoreExtendedVectors(thread: UInt64, mask: UInt8) {
    restoreMasks.append((thread, mask))
  }
  func enableExtendedVector(
    _ unit: TarwinSched.ExtendedVectorUnit, thread: UInt64, mask: UInt8
  ) -> Bool {
    enableCalls.append((unit, thread, mask))
    return admits
  }
  func releaseExtendedVectors(thread: UInt64) {
    releasedThreads.append(thread)
  }
}

private enum ExtendedVectorFixtureFailure: Error {
  case construction
}

private func extendedVectorKey(_ low: UInt64) -> ProcessKey128 {
  ProcessKey128(low: low, high: low + 1)
}

private func extendedVectorPolicy() -> JobPolicy {
  JobPolicy(
    memoryLimit: .max, jetsamBand: 0, qosCeiling: 5,
    cpuLimitPpb: 1_000_000_000, cpuWindowNS: 1_000_000,
    ioCeiling: .max, maximumProcesses: 64,
    maximumThreadsPerProcess: 64, maximumHandlesPerProcess: 1_024,
    entitlementCeiling: .max, killOnClose: false)!
}

private func extendedVectorLaunch(isa: TaskISA) -> ProcessLaunchContract {
  ProcessLaunchContract(
    isa: isa,
    identity: ProcessIdentity(
      application: 3, process: 44, team: 5, signingSource: .tessera, developerMode: false,
      isMain: false),
    entitlements: 0, entitlementCeiling: 0,
    keys: ProcessKeySet(
      ia: extendedVectorKey(101), ib: extendedVectorKey(201), da: extendedVectorKey(301),
      db: extendedVectorKey(401), ga: extendedVectorKey(501)),
    memoryTagging: .disabled,
    machineMemoryTaggingPresent: false, memoryTaggingSubject: .application, vscale: 0,
    shadowStackConfiguration: ProcessShadowStackConfiguration(
      isa: isa, hardwareShadowStackPresent: true)!,
    syscallRange: SyscallRange(lowerBound: 0x1000, upperBound: 0x2000)!,
    bootstrapChannel: 9, startupHandles: 0, launchResource: 10,
    addressSpace: 11, handleTable: 12, processHandle: 13, launcherChannel: 14)!
}

private func extendedVectorThread(isa: TaskISA, id: UInt64 = 1) -> ThreadCreateContract {
  let page = isa.pageSize
  let base = page * (48 + id * 16)
  let stackBytes = page * 8
  let top = base + stackBytes
  let shadow = ThreadCreateContract.requiredShadowStackBytes(forStack: stackBytes, isa: isa)!
  // x64 enters exactly eight bytes below its aligned top; aarch64 enters on
  // its architectural grid. Both forms are part of the creation contract.
  let entryStackPointer = isa == .x64 ? top - 8 : top
  return ThreadCreateContract(
    isa: isa, entry: 0x1100, argument: 0, stackPointer: entryStackPointer,
    tcb: 0x40_0000 + id * 0x1000,
    userStackBase: base, userStackBytes: stackBytes, userGuardBytes: 64 * 1024,
    userGuardBelow: true, shadowStackBytes: shadow, shadowGuardBelow: true,
    shadowGuardAbove: true, userShadowStackPrivate: true,
    kernelStackBytes: ThreadCreateContract.requiredKernelStackBytes(for: isa),
    kernelGuardBelow: true, kernelShadowStackBytes: page)!
}


private func extendedVectorTrapResources() -> ProcessResourceSummary {
  ProcessResourceSummary(
    handlesToClose: 3, memoryBytesToRelease: 128 * 1024,
    observersToNotify: 2, job: 2)!
}

private func withExtendedVectorTrapFrame<T>(
  byteCount: Int,
  alignment: Int,
  _ body: (UnsafeMutableRawBufferPointer) throws -> T
) rethrows -> T {
  let storage = UnsafeMutableRawPointer.allocate(byteCount: byteCount, alignment: alignment)
  defer { storage.deallocate() }
  storage.initializeMemory(as: UInt8.self, repeating: 0, count: byteCount)
  return try body(UnsafeMutableRawBufferPointer(start: storage, count: byteCount))
}

private func storeExtendedVectorTrapWord(
  _ frame: UnsafeMutableRawBufferPointer,
  byteOffset: Int,
  value: UInt64
) {
  frame.storeBytes(of: value, toByteOffset: byteOffset, as: UInt64.self)
}

private func withExtendedVectorLifecycle<T>(
  isa: TaskISA,
  availableUnits: ExtendedVectorUnits? = nil,
  _ body: (inout ProcessExecutionLifecycle, inout JobTable) throws -> T
) throws -> T {
  var threadStorage = [ThreadExecutionSlot](repeating: ThreadExecutionSlot(), count: 4)
  var jobStorage = [TarwinTaskCore.JobSlot](repeating: TarwinTaskCore.JobSlot(), count: 4)
  return try jobStorage.withUnsafeMutableBufferPointer { jobBuffer in
    var jobs = JobTable(storage: jobBuffer)
    guard jobs.createRoot(id: 1, policy: extendedVectorPolicy()),
      jobs.createJob(parent: 1, id: 2, policy: extendedVectorPolicy())
    else { throw ExtendedVectorFixtureFailure.construction }
    return try threadStorage.withUnsafeMutableBufferPointer { threadBuffer in
      guard var lifecycle = ProcessExecutionLifecycle(
        threadStorage: threadBuffer,
        launch: extendedVectorLaunch(isa: isa),
        job: 2,
        processObjectKoid: 44,
        jobs: jobs,
        startTime: 0,
        initialResidentBytes: 0,
        initialMappedBytes: 0,
        mainThreadID: 1,
        mainThreadContract: extendedVectorThread(isa: isa),
        mainThreadRuntime: ThreadRuntimeState(
          isa: isa, tcb: extendedVectorThread(isa: isa).tcb,
          availableUnits: availableUnits ?? .architecturallyPossible(for: isa))!)
      else { throw ExtendedVectorFixtureFailure.construction }
      return try body(&lifecycle, &jobs)
    }
  }
}

final class LifecycleExtendedVectorFirstUseTests: XCTestCase {
  private func startMainThread(
    _ lifecycle: inout ProcessExecutionLifecycle,
    file: StaticString = #filePath,
    line: UInt = #line
  ) {
    guard case .started = lifecycle.startThread(lifecycle.mainThread) else {
      XCTFail("main thread did not start", file: file, line: line)
      return
    }
  }

  func testAarch64SVETrapEnablesSchedulerBeforeRecordingExactGeneration() throws {
    try withExtendedVectorLifecycle(isa: .aarch64) { lifecycle, _ in
      startMainThread(&lifecycle)
      var schedulerCalls: [(TarwinSched.ExtendedVectorUnit, UInt64)] = []
      let outcome = lifecycle.aarch64ExtendedVectorFirstUse(
        .sve,
        of: lifecycle.mainThread,
        threadKoid: 1
      ) { unit, thread in
        schedulerCalls.append((unit, thread))
        return .enabled
      }
      XCTAssertEqual(outcome, .enabled(.trapOnceAndEnable))
      XCTAssertEqual(schedulerCalls.count, 1)
      XCTAssertEqual(schedulerCalls.first?.0, .sve)
      XCTAssertEqual(schedulerCalls.first?.1, 1)
      XCTAssertEqual(lifecycle.usesExtendedVector(.sve, of: lifecycle.mainThread), true)
      XCTAssertEqual(lifecycle.restoreContract(for: lifecycle.mainThread)?.saveMask.sve, true)
    }
  }

  func testAarch64FrameTrapEvidenceComposesIntoFirstUseOwnership() throws {
    try withExtendedVectorLifecycle(isa: .aarch64) { lifecycle, jobs in
      startMainThread(&lifecycle)
      let syndrome = ArmExceptionSyndrome(rawValue: UInt64(ArmExceptionClass.sveAccess.rawValue) << 26)
      withExtendedVectorTrapFrame(byteCount: ArmTrapLayout.allocationSize, alignment: 64) { frame in
        storeExtendedVectorTrapWord(
          frame, byteOffset: ArmTrapLayout.vectorSlotKind,
          value: UInt64(ArmExceptionVectorSlot.lowerA64Sync.rawValue))
        storeExtendedVectorTrapWord(frame, byteOffset: ArmTrapLayout.faultAddress, value: 0)
        storeExtendedVectorTrapWord(frame, byteOffset: ArmTrapLayout.esr, value: syndrome.rawValue)
        storeExtendedVectorTrapWord(frame, byteOffset: ArmTrapLayout.elr, value: 0x1100)

        var registers = [UInt64](repeating: 0, count: 1)
        var backtrace = [UInt64](repeating: 0, count: 1)
        let classified = registers.withUnsafeMutableBufferPointer { registerStorage in
          backtrace.withUnsafeMutableBufferPointer { backtraceStorage in
            LifecycleArchitectureTrapComposition.deliverAarch64(
              slot: .lowerA64Sync,
              syndrome: syndrome,
              faultAddress: 0,
              exceptionLink: 0x1100,
              copyFaults: .empty,
              translationControl: 0,
              directFaultingAddress: 0x1100,
              trapCodeAt: { _ in nil },
              lifecycle: &lifecycle,
              faulting: lifecycle.mainThread,
              frame: UnsafeRawBufferPointer(frame),
              registerStorage: registerStorage,
              backtraceStorage: backtraceStorage,
              jobs: &jobs,
              systemCrashHandler: nil,
              threadKoid: 1,
              processKoid: 44,
              resources: extendedVectorTrapResources(),
              readWord: { _ in nil },
              handlePageFault: { _ in .waitForMemory },
              deliver: { _, _, _ in .resumeThread },
              recordExceptionCrashReport: { _ in false },
              recordBackingCrashReport: { _ in false })
          }
        }
        XCTAssertEqual(classified, .enableExtendedVector(.sve))

        var schedulerCalls: [(TarwinSched.ExtendedVectorUnit, UInt64)] = []
        let outcome = lifecycle.aarch64ExtendedVectorFirstUse(
          classified: classified,
          of: lifecycle.mainThread,
          threadKoid: 1
        ) { unit, thread in
          schedulerCalls.append((unit, thread))
          return .enabled
        }
        XCTAssertEqual(outcome, .enabled(.trapOnceAndEnable))
        XCTAssertEqual(schedulerCalls.count, 1)
        XCTAssertEqual(lifecycle.usesExtendedVector(.sve, of: lifecycle.mainThread), true)
      }
    }
  }

  func testX64FrameTrapEvidenceComposesIntoFirstUseOwnership() throws {
    try withExtendedVectorLifecycle(isa: .x64) { lifecycle, jobs in
      startMainThread(&lifecycle)
      let vector = UInt64(X64ExceptionVector.deviceNotAvailable.rawValue)
      withExtendedVectorTrapFrame(byteCount: X64TrapLayout.allocationSize, alignment: 64) { frame in
        storeExtendedVectorTrapWord(frame, byteOffset: X64TrapLayout.vector, value: vector)
        storeExtendedVectorTrapWord(frame, byteOffset: X64TrapLayout.error, value: 0)
        storeExtendedVectorTrapWord(frame, byteOffset: X64TrapLayout.cr2, value: 0)
        storeExtendedVectorTrapWord(frame, byteOffset: X64TrapLayout.rip, value: 0x1100)
        storeExtendedVectorTrapWord(frame, byteOffset: X64TrapLayout.fromUser, value: 1)
        storeExtendedVectorTrapWord(
          frame, byteOffset: X64TrapLayout.xfdError, value: x64XFDAMXDataComponentMask)

        var registers = [UInt64](repeating: 0, count: 1)
        var backtrace = [UInt64](repeating: 0, count: 1)
        let classified = registers.withUnsafeMutableBufferPointer { registerStorage in
          backtrace.withUnsafeMutableBufferPointer { backtraceStorage in
            LifecycleArchitectureTrapComposition.deliverX64(
              vector: vector,
              errorCode: 0,
              faultAddress: 0,
              instructionPointer: 0x1100,
              fromUser: true,
              xfdError: x64XFDAMXDataComponentMask,
              copyFaults: .empty,
              directFaultingAddress: 0x1100,
              trapCodeAt: { _ in nil },
              lifecycle: &lifecycle,
              faulting: lifecycle.mainThread,
              frame: UnsafeRawBufferPointer(frame),
              x64FSBase: extendedVectorThread(isa: .x64).tcb,
              registerStorage: registerStorage,
              backtraceStorage: backtraceStorage,
              jobs: &jobs,
              systemCrashHandler: nil,
              threadKoid: 1,
              processKoid: 44,
              resources: extendedVectorTrapResources(),
              readWord: { _ in nil },
              handlePageFault: { _ in .waitForMemory },
              deliver: { _, _, _ in .resumeThread },
              recordExceptionCrashReport: { _ in false },
              recordBackingCrashReport: { _ in false })
          }
        }
        XCTAssertEqual(classified, .enableExtendedVector(.amx))

        var schedulerCalls: [(TarwinSched.ExtendedVectorUnit, UInt64)] = []
        let outcome = lifecycle.x64ExtendedVectorFirstUse(
          classified: classified,
          of: lifecycle.mainThread,
          threadKoid: 1
        ) { unit, thread in
          schedulerCalls.append((unit, thread))
          return .enabled
        }
        XCTAssertEqual(outcome, .enabled(.trapOnceAndEnableXFD))
        XCTAssertEqual(schedulerCalls.count, 1)
        XCTAssertEqual(lifecycle.usesExtendedVector(.amx, of: lifecycle.mainThread), true)
      }
    }
  }

  func testComposedFirstUseDrivesRealSchedulerMaskAndMachinePublication() throws {
    let machine = ExtendedVectorSchedulerMachine()
    var heart = SchedulerHeart(now: 0, identity: 1, machine: machine)
    XCTAssertTrue(heart.create(id: 1, qos: SchedClass.normal))
    XCTAssertTrue(heart.assignJob(1, job: 2))
    XCTAssertEqual(heart.wake(1, now: 0), .leftIdle(to: 1))
    machine.restoreMasks = []

    try withExtendedVectorLifecycle(isa: .aarch64) { lifecycle, _ in
      startMainThread(&lifecycle)
      let outcome = lifecycle.aarch64ExtendedVectorFirstUse(
        .sve,
        of: lifecycle.mainThread,
        threadKoid: 1
      ) { unit, thread in
        heart.extendedVectorFirstUse(unit, thread: thread, now: 10)
      }
      XCTAssertEqual(outcome, .enabled(.trapOnceAndEnable))
      XCTAssertEqual(machine.enableCalls.count, 1)
      XCTAssertEqual(machine.enableCalls.first?.0, .sve)
      XCTAssertEqual(machine.enableCalls.first?.1, 1)
      XCTAssertEqual(machine.enableCalls.first?.2, TarwinSched.ExtendedVectorUnit.sve.bit)
      XCTAssertEqual(
        heart.extendedVectorSaveMask(of: 1), TarwinSched.ExtendedVectorUnit.sve.bit)
      XCTAssertEqual(
        lifecycle.extendedVectorSwitchMaskAgreement(
          of: lifecycle.mainThread, schedulerMask: heart.extendedVectorSaveMask(of: 1)),
        .consistent)

      machine.enableCalls = []
      let repeated = lifecycle.aarch64ExtendedVectorFirstUse(
        .sve,
        of: lifecycle.mainThread,
        threadKoid: 1
      ) { unit, thread in
        heart.extendedVectorFirstUse(unit, thread: thread, now: 11)
      }
      XCTAssertEqual(repeated, .alreadyEnabled)
      XCTAssertTrue(machine.enableCalls.isEmpty)

      XCTAssertTrue(lifecycle.setThreadBlocked(true, of: lifecycle.mainThread))
      XCTAssertEqual(heart.blockRunning(now: 12), .enteredIdle(from: 1))
      guard let migration = heart.migrationSnapshot(1, now: 13) else {
        XCTFail("the sleeping thread had no migration snapshot")
        return
      }
      XCTAssertEqual(migration.extendedVectorSaveMask, TarwinSched.ExtendedVectorUnit.sve.bit)
      XCTAssertEqual(
        lifecycle.extendedVectorMigrationAgreement(of: lifecycle.mainThread, migration: migration),
        .consistent)
    }
  }

  func testAarch64ClassifiedTrapCompositionOnlyConsumesExtendedVectorEvidence() throws {
    try withExtendedVectorLifecycle(isa: .aarch64) { lifecycle, _ in
      startMainThread(&lifecycle)
      var entered = false
      let nonVector = lifecycle.aarch64ExtendedVectorFirstUse(
        classified: .systemCall,
        of: lifecycle.mainThread,
        threadKoid: 1
      ) { _, _ in
        entered = true
        return .enabled
      }
      XCTAssertNil(nonVector)
      XCTAssertFalse(entered)

      let vector = lifecycle.aarch64ExtendedVectorFirstUse(
        classified: .enableExtendedVector(.sve),
        of: lifecycle.mainThread,
        threadKoid: 1
      ) { _, _ in .enabled }
      XCTAssertEqual(vector, .enabled(.trapOnceAndEnable))
      XCTAssertEqual(lifecycle.usesExtendedVector(.sve, of: lifecycle.mainThread), true)
    }
  }

  func testX64ClassifiedTrapCompositionOnlyConsumesExtendedVectorEvidence() throws {
    try withExtendedVectorLifecycle(isa: .x64) { lifecycle, _ in
      startMainThread(&lifecycle)
      var entered = false
      let nonVector = lifecycle.x64ExtendedVectorFirstUse(
        classified: .interrupt,
        of: lifecycle.mainThread,
        threadKoid: 1
      ) { _, _ in
        entered = true
        return .enabled
      }
      XCTAssertNil(nonVector)
      XCTAssertFalse(entered)

      let vector = lifecycle.x64ExtendedVectorFirstUse(
        classified: .enableExtendedVector(.amx),
        of: lifecycle.mainThread,
        threadKoid: 1
      ) { _, _ in .enabled }
      XCTAssertEqual(vector, .enabled(.trapOnceAndEnableXFD))
      XCTAssertEqual(lifecycle.usesExtendedVector(.amx, of: lifecycle.mainThread), true)
    }
  }

  func testAarch64RepeatedTrapIsAlreadyEnabledOnlyWhenBothMasksAgree() throws {
    try withExtendedVectorLifecycle(isa: .aarch64) { lifecycle, _ in
      startMainThread(&lifecycle)
      _ = lifecycle.aarch64ExtendedVectorFirstUse(
        .sme, of: lifecycle.mainThread, threadKoid: 1
      ) { _, _ in .enabled }
      let outcome = lifecycle.aarch64ExtendedVectorFirstUse(
        .sme,
        of: lifecycle.mainThread,
        threadKoid: 1
      ) { _, _ in .alreadyEnabled }
      XCTAssertEqual(outcome, .alreadyEnabled)
      XCTAssertEqual(lifecycle.usesExtendedVector(.sme, of: lifecycle.mainThread), true)
    }
  }

  func testAarch64SchedulerRefusalLeavesExecutionOwnershipUnchanged() throws {
    try withExtendedVectorLifecycle(isa: .aarch64) { lifecycle, _ in
      startMainThread(&lifecycle)
      let outcome = lifecycle.aarch64ExtendedVectorFirstUse(
        .sve,
        of: lifecycle.mainThread,
        threadKoid: 1
      ) { _, _ in .refused }
      XCTAssertEqual(outcome, .refused)
      XCTAssertEqual(lifecycle.usesExtendedVector(.sve, of: lifecycle.mainThread), false)
      XCTAssertEqual(lifecycle.restoreContract(for: lifecycle.mainThread)?.saveMask.sve, false)
    }
  }

  func testAarch64WrongThreadIdentityNeverEntersScheduler() throws {
    try withExtendedVectorLifecycle(isa: .aarch64) { lifecycle, _ in
      startMainThread(&lifecycle)
      var entered = false
      let outcome = lifecycle.aarch64ExtendedVectorFirstUse(
        .sve,
        of: lifecycle.mainThread,
        threadKoid: 2
      ) { _, _ in
        entered = true
        return .enabled
      }
      XCTAssertEqual(outcome, .invalidExecutionEvidence)
      XCTAssertFalse(entered)
      XCTAssertEqual(lifecycle.usesExtendedVector(.sve, of: lifecycle.mainThread), false)
    }
  }

  func testX64AMXTrapPreservesXFDOwnershipEvidence() throws {
    try withExtendedVectorLifecycle(isa: .x64) { lifecycle, _ in
      startMainThread(&lifecycle)
      var schedulerUnits: [TarwinSched.ExtendedVectorUnit] = []
      let outcome = lifecycle.x64ExtendedVectorFirstUse(
        .amx,
        of: lifecycle.mainThread,
        threadKoid: 1
      ) { unit, _ in
        schedulerUnits.append(unit)
        return .enabled
      }
      XCTAssertEqual(outcome, .enabled(.trapOnceAndEnableXFD))
      XCTAssertEqual(schedulerUnits, [.amx])
      XCTAssertEqual(lifecycle.usesExtendedVector(.amx, of: lifecycle.mainThread), true)
      XCTAssertEqual(lifecycle.restoreContract(for: lifecycle.mainThread)?.saveMask.amx, true)
      XCTAssertEqual(
        lifecycle.extendedVectorSwitchMaskAgreement(
          of: lifecycle.mainThread, schedulerMask: TarwinSched.ExtendedVectorUnit.amx.bit),
        .consistent)
    }
  }

  func testSchedulerEnableWithoutTaskMachineSupportIsCompositionCorruption() throws {
    try withExtendedVectorLifecycle(isa: .x64, availableUnits: []) { lifecycle, _ in
      startMainThread(&lifecycle)
      let outcome = lifecycle.x64ExtendedVectorFirstUse(
        .amx,
        of: lifecycle.mainThread,
        threadKoid: 1
      ) { _, _ in .enabled }
      XCTAssertEqual(outcome, .inconsistentMachineState)
      XCTAssertEqual(lifecycle.usesExtendedVector(.amx, of: lifecycle.mainThread), false)
    }
  }

  func testSchedulerAlreadyEnabledWithoutTaskOwnershipIsCompositionCorruption() throws {
    try withExtendedVectorLifecycle(isa: .aarch64) { lifecycle, _ in
      startMainThread(&lifecycle)
      let outcome = lifecycle.aarch64ExtendedVectorFirstUse(
        .sve,
        of: lifecycle.mainThread,
        threadKoid: 1
      ) { _, _ in .alreadyEnabled }
      XCTAssertEqual(outcome, .inconsistentMachineState)
      XCTAssertEqual(lifecycle.usesExtendedVector(.sve, of: lifecycle.mainThread), false)
    }
  }

  func testSwitchMaskAgreementUsesExplicitSchedulerBitLayoutAcrossMigrationEvidence() throws {
    try withExtendedVectorLifecycle(isa: .aarch64) { lifecycle, jobs in
      startMainThread(&lifecycle)
      XCTAssertEqual(
        lifecycle.extendedVectorSwitchMaskAgreement(of: lifecycle.mainThread, schedulerMask: 0),
        .consistent)
      XCTAssertEqual(
        lifecycle.extendedVectorSwitchMaskAgreement(of: lifecycle.mainThread, schedulerMask: nil),
        .notScheduled)

      _ = lifecycle.aarch64ExtendedVectorFirstUse(
        .sve, of: lifecycle.mainThread, threadKoid: 1
      ) { _, _ in .enabled }
      _ = lifecycle.aarch64ExtendedVectorFirstUse(
        .sme, of: lifecycle.mainThread, threadKoid: 1
      ) { _, _ in .enabled }

      let migratedMask = TarwinSched.ExtendedVectorUnit.sve.bit
        | TarwinSched.ExtendedVectorUnit.sme.bit
      XCTAssertEqual(
        lifecycle.extendedVectorSwitchMaskAgreement(
          of: lifecycle.mainThread, schedulerMask: migratedMask),
        .consistent)
      XCTAssertEqual(
        lifecycle.extendedVectorSwitchMaskAgreement(
          of: lifecycle.mainThread, schedulerMask: TarwinSched.ExtendedVectorUnit.sve.bit),
        .inconsistentMachineState)
      XCTAssertEqual(
        lifecycle.extendedVectorSwitchMaskAgreement(
          of: lifecycle.mainThread, schedulerMask: migratedMask | 0x80),
        .inconsistentMachineState)

      XCTAssertTrue(lifecycle.setThreadBlocked(true, of: lifecycle.mainThread))
      XCTAssertEqual(
        lifecycle.extendedVectorSwitchMaskAgreement(
          of: lifecycle.mainThread, schedulerMask: migratedMask),
        .consistent)
      XCTAssertTrue(lifecycle.setThreadBlocked(false, of: lifecycle.mainThread))

      let resources = ProcessResourceSummary(
        handlesToClose: 0, memoryBytesToRelease: 0, observersToNotify: 0, job: 2)!
      XCTAssertEqual(
        lifecycle.requestThreadStop(
          lifecycle.mainThread, resources: resources, jobs: &jobs),
        .stopRequested)
      XCTAssertEqual(
        lifecycle.extendedVectorSwitchMaskAgreement(
          of: lifecycle.mainThread, schedulerMask: migratedMask),
        .consistent)
    }
  }

  func testSuspendedThreadCarriesAnEmptySwitchMaskBeforeStart() throws {
    try withExtendedVectorLifecycle(isa: .aarch64) { lifecycle, _ in
      XCTAssertEqual(
        lifecycle.extendedVectorSwitchMaskAgreement(of: lifecycle.mainThread, schedulerMask: 0),
        .consistent)
      XCTAssertEqual(
        lifecycle.extendedVectorSwitchMaskAgreement(
          of: lifecycle.mainThread, schedulerMask: TarwinSched.ExtendedVectorUnit.sve.bit),
        .inconsistentMachineState)
    }
  }

  func testMigrationSnapshotFromAnotherSchedulerJobIsInvalidEvidence() throws {
    let machine = ExtendedVectorSchedulerMachine()
    var heart = SchedulerHeart(now: 0, identity: 1, machine: machine)
    XCTAssertTrue(heart.create(id: 1, qos: SchedClass.normal))
    XCTAssertTrue(heart.assignJob(1, job: 99))
    XCTAssertEqual(heart.wake(1, now: 0), .leftIdle(to: 1))

    try withExtendedVectorLifecycle(isa: .aarch64) { lifecycle, _ in
      startMainThread(&lifecycle)
      let outcome = lifecycle.aarch64ExtendedVectorFirstUse(
        .sve,
        of: lifecycle.mainThread,
        threadKoid: 1
      ) { unit, thread in
        heart.extendedVectorFirstUse(unit, thread: thread, now: 10)
      }
      XCTAssertEqual(outcome, .enabled(.trapOnceAndEnable))

      XCTAssertTrue(lifecycle.setThreadBlocked(true, of: lifecycle.mainThread))
      XCTAssertEqual(heart.blockRunning(now: 12), .enteredIdle(from: 1))
      guard let migration = heart.migrationSnapshot(1, now: 13) else {
        XCTFail("the sleeping thread had no migration snapshot")
        return
      }
      XCTAssertEqual(
        lifecycle.extendedVectorMigrationAgreement(of: lifecycle.mainThread, migration: migration),
        .invalidExecutionEvidence)
    }
  }

  func testRetiredGenerationCannotReclaimVectorOwnershipAfterSlotReuse() throws {
    try withExtendedVectorLifecycle(isa: .aarch64) { lifecycle, jobs in
      let secondContract = extendedVectorThread(isa: .aarch64, id: 2)
      guard let secondRuntime = ThreadRuntimeState(
        isa: .aarch64, tcb: secondContract.tcb,
        availableUnits: .architecturallyPossible(for: .aarch64)),
        case .admitted = lifecycle.admitThread(
          id: 2, contract: secondContract, runtime: secondRuntime, jobs: &jobs)
      else {
        XCTFail("second thread was not admitted")
        return
      }
      startMainThread(&lifecycle)
      let retiredToken = lifecycle.mainThread
      _ = lifecycle.aarch64ExtendedVectorFirstUse(
        .sve, of: retiredToken, threadKoid: 1
      ) { _, _ in .enabled }
      XCTAssertEqual(lifecycle.usesExtendedVector(.sve, of: retiredToken), true)

      let resources = ProcessResourceSummary(
        handlesToClose: 0, memoryBytesToRelease: 0, observersToNotify: 0, job: 2)!
      guard case .ended = lifecycle.endThreadAtException(
        retiredToken, resources: resources, jobs: &jobs)
      else {
        XCTFail("main thread did not end at its trap boundary")
        return
      }
      let drain = lifecycle.drainEndedThreadResources(
        maximum: 1,
        releaseKernelResources: { _ in true },
        releaseUserResources: { _ in true })
      XCTAssertEqual(drain.retired, 1)

      let replacementContract = extendedVectorThread(isa: .aarch64, id: 3)
      guard let replacementRuntime = ThreadRuntimeState(
        isa: .aarch64, tcb: replacementContract.tcb,
        availableUnits: .architecturallyPossible(for: .aarch64)),
        case .admitted(let replacement) = lifecycle.admitThread(
          id: 1, contract: replacementContract, runtime: replacementRuntime, jobs: &jobs)
      else {
        XCTFail("replacement generation was not admitted")
        return
      }
      XCTAssertNotEqual(replacement, retiredToken)

      var enteredForRetired = false
      let staleOutcome = lifecycle.aarch64ExtendedVectorFirstUse(
        .sve, of: retiredToken, threadKoid: 1
      ) { _, _ in
        enteredForRetired = true
        return .enabled
      }
      XCTAssertEqual(staleOutcome, .invalidExecutionEvidence)
      XCTAssertFalse(enteredForRetired)

      guard case .started = lifecycle.startThread(replacement) else {
        XCTFail("replacement generation did not start")
        return
      }
      XCTAssertEqual(lifecycle.usesExtendedVector(.sve, of: replacement), false)
      let replacementOutcome = lifecycle.aarch64ExtendedVectorFirstUse(
        .sve, of: replacement, threadKoid: 1
      ) { _, _ in .enabled }
      XCTAssertEqual(replacementOutcome, .enabled(.trapOnceAndEnable))
      XCTAssertEqual(lifecycle.usesExtendedVector(.sve, of: replacement), true)
    }
  }

  func testSuspendedThreadCannotUseATrapAsExecutionEvidence() throws {
    try withExtendedVectorLifecycle(isa: .aarch64) { lifecycle, _ in
      var entered = false
      let outcome = lifecycle.aarch64ExtendedVectorFirstUse(
        .sve,
        of: lifecycle.mainThread,
        threadKoid: 1
      ) { _, _ in
        entered = true
        return .enabled
      }
      XCTAssertEqual(outcome, .invalidExecutionEvidence)
      XCTAssertFalse(entered)
    }
  }
}
