import TarwinArchAarch64
import TarwinArchRv64
import TarwinArchX64
import TarwinCallKernel
import TarwinMM
import TarwinSched
import TarwinSync
import TarwinTaskCore
import XCTest

@testable import TarwinLoader
@testable import TarwinTaskLifecycle

/// A two-segment x64 image whose executable segment holds trap instructions
/// and whose `.tirtrap` table names them, in the same shape the image-table
/// tests use. The trap-entry tests need only the registration shape; loader
/// tests own the byte-format validation itself.
private func entryTrapFixture(sites: Int, firstCode: UInt16 = 0x100) -> (file: [UInt8], table: Range<Int>) {
  let textBytes = 0x10 + sites * 8
  let tableFile = (0x1000 + textBytes + 0xfff) & ~0xfff
  let tableBytes = 4 + sites * 8
  var file = [UInt8](repeating: 0, count: tableFile + tableBytes)
  func put(_ value: UInt64, _ at: Int, _ bytes: Int) {
    for i in 0..<bytes { file[at + i] = UInt8(truncatingIfNeeded: value >> (8 * i)) }
  }
  put(0x464c_457f, 0, 4)
  file[4...6] = [2, 1, 1]
  put(3, 16, 2)
  put(UInt64(ElfMachine.x64), 18, 2)
  put(64, 32, 8)
  put(64, 52, 2)
  put(56, 54, 2)
  put(2, 56, 2)
  func program(_ index: Int, _ flags: UInt64, _ offset: Int, _ address: Int, _ bytes: Int) {
    let at = 64 + index * 56
    put(1, at, 4)
    put(flags, at + 4, 4)
    put(UInt64(offset), at + 8, 8)
    put(UInt64(address), at + 16, 8)
    put(UInt64(bytes), at + 32, 8)
    put(UInt64(bytes), at + 40, 8)
    put(0x1000, at + 48, 8)
  }
  program(0, 5, 0x1000, 0, textBytes)
  program(1, 4, tableFile, tableFile - 0x1000, tableBytes)
  put(UInt64(sites), tableFile, 4)
  for site in 0..<sites {
    let offset = 0x10 + site * 8
    let code = (UInt64(firstCode) + UInt64(site)) & 0xffff
    file[0x1000 + offset] = 0x0f
    file[0x1000 + offset + 1] = 0xb9
    file[0x1000 + offset + 2] = 0x80
    put(code, 0x1000 + offset + 3, 4)
    put(UInt64(offset), tableFile + 4 + site * 8, 4)
    put(code, tableFile + 8 + site * 8, 2)
  }
  return (file, tableFile..<tableFile + tableBytes)
}

private func entryImageRegistration(
  file: UnsafeRawBufferPointer,
  table: Range<Int>
) -> ImageLoadRegistration? {
  let image = InspectedImage(
    entry: 0x10, notes: ImageNotes(), programHeaders: 64..<176, loaderRecords: nil)
  guard
    let trap = ImageTrapCursor(section: table, image: image, file: file, machine: ElfMachine.x64),
    let initializers = inspectImageInitializers(
      image, file: file, machine: ElfMachine.x64, context: .processMainThread)
  else { return nil }
  let tables = ImageExceptionTables(
    trap: trap,
    unwindIndex: ImageSectionExtent(fileRange: 0x40..<0x60, imageAddress: 0x40),
    unwindFrame: ImageSectionExtent(fileRange: 0x60..<0xa0, imageAddress: 0x60),
    lsda: nil)
  return ImageLoadRegistration(
    exceptionTables: tables, initializers: initializers,
    systemCallRange: nil, gpuEntryCount: 0)
}

/// Pinned backing for one process-owned table, kept alive by the test exactly
/// as the launch/memory composition must keep it alive in production.
private final class EntryImageTableBacking {
  let backing: UnsafeMutableRawBufferPointer
  let tables: UnsafeMutablePointer<ProcessImageTables>
  let exclusion: UnsafePointer<KernelSpinLock>

  init(imageCapacity: Int) {
    guard let layout = LifecycleImageTableBackingLayout(imageCapacity: imageCapacity)
    else { preconditionFailure("test backing capacity must be representable") }
    let alignment = max(
      MemoryLayout<ProcessImageTables>.alignment,
      max(MemoryLayout<KernelSpinLock>.alignment, MemoryLayout<ProcessImageRecord>.alignment))
    let backing = UnsafeMutableRawBufferPointer.allocate(
      byteCount: Int(layout.bytes), alignment: alignment)
    guard let initialized = TaskLifecycleRegistry<AdmissionLock>.initializeImageTablesBacking(
      backing, imageCapacity: imageCapacity)
    else { preconditionFailure("exactly laid-out backing must initialize") }
    self.backing = backing
    self.tables = initialized.tables
    self.exclusion = initialized.exclusion
  }

  deinit {
    backing.deallocate()
  }
}

private func entryTrapResources() -> ProcessResourceSummary {
  ProcessResourceSummary(
    handlesToClose: 3, memoryBytesToRelease: 128 * 1024,
    observersToNotify: 2, job: 2)!
}

private func withEntryTrapFrame<T>(
  byteCount: Int,
  alignment: Int = 64,
  _ body: (UnsafeMutableRawBufferPointer) throws -> T
) rethrows -> T {
  let storage = UnsafeMutableRawPointer.allocate(byteCount: byteCount, alignment: alignment)
  defer { storage.deallocate() }
  storage.initializeMemory(as: UInt8.self, repeating: 0, count: byteCount)
  return try body(UnsafeMutableRawBufferPointer(start: storage, count: byteCount))
}

private func storeEntryTrapWord(
  _ frame: UnsafeMutableRawBufferPointer,
  byteOffset: Int,
  value: UInt64
) {
  frame.storeBytes(of: value, toByteOffset: byteOffset, as: UInt64.self)
}

private func entryAarch64Syndrome(exceptionClass: UInt8, iss: UInt64 = 0) -> ArmExceptionSyndrome {
  ArmExceptionSyndrome(rawValue: UInt64(exceptionClass) << 26 | iss)
}

private enum EntryLifecycleFixtureFailure: Error {
  case construction
}

private func entryKey(_ low: UInt64) -> ProcessKey128 {
  ProcessKey128(low: low, high: low + 1)
}

private func entryPolicy() -> JobPolicy {
  JobPolicy(
    memoryLimit: .max, jetsamBand: 0, qosCeiling: 5,
    cpuLimitPpb: 1_000_000_000, cpuWindowNS: 1_000_000,
    ioCeiling: .max, maximumProcesses: 64,
    maximumThreadsPerProcess: 64, maximumHandlesPerProcess: 1_024,
    entitlementCeiling: .max, killOnClose: false)!
}

private func entryLaunch(isa: TaskISA) -> ProcessLaunchContract {
  ProcessLaunchContract(
    isa: isa,
    identity: ProcessIdentity(
      application: 3, process: 44, team: 5, signingSource: .tessera, developerMode: false,
      isMain: false),
    entitlements: 0, entitlementCeiling: 0,
    keys: ProcessKeySet(
      ia: entryKey(101), ib: entryKey(201), da: entryKey(301),
      db: entryKey(401), ga: entryKey(501)),
    memoryTagging: .disabled,
    machineMemoryTaggingPresent: false, memoryTaggingSubject: .application, vscale: 0,
    shadowStackConfiguration: ProcessShadowStackConfiguration(
      isa: isa, hardwareShadowStackPresent: true)!,
    syscallRange: SyscallRange(lowerBound: 0x1000, upperBound: 0x2000)!,
    bootstrapChannel: 9, startupHandles: 0, launchResource: 10,
    addressSpace: 11, handleTable: 12, processHandle: 13, launcherChannel: 14)!
}

private func entryThread(isa: TaskISA) -> ThreadCreateContract {
  let page = isa.pageSize
  let base = page * 48
  let stackBytes = page * 8
  let top = base + stackBytes
  let shadow = ThreadCreateContract.requiredShadowStackBytes(forStack: stackBytes, isa: isa)!
  // The x64 ABI enters a thread with the stack pointer eight bytes off the
  // 16-byte grid; aarch64 and rv64 enter exactly on it.
  let entryStackPointer = isa == .x64 ? top - 8 : top
  return ThreadCreateContract(
    isa: isa, entry: 0x1100, argument: 0, stackPointer: entryStackPointer,
    tcb: 0x40_0000,
    userStackBase: base, userStackBytes: stackBytes, userGuardBytes: 64 * 1024,
    userGuardBelow: true, shadowStackBytes: shadow, shadowGuardBelow: true,
    shadowGuardAbove: true, userShadowStackPrivate: true,
    kernelStackBytes: ThreadCreateContract.requiredKernelStackBytes(for: isa),
    kernelGuardBelow: true, kernelShadowStackBytes: page)!
}

/// The trap-entry equivalent of `withProjectionLifecycle` parameterized by
/// the thread's runtime ISA. Capture evidence is architecture-exact: an x64
/// or rv64 trap frame can only project through a thread whose execution
/// runtime is the same architecture, so cross-ISA trap-entry proof needs a
/// process of that ISA rather than the shared aarch64 fixture.
private func withEntryLifecycle<T>(
  isa: TaskISA,
  processObjectKoid: UInt64,
  _ body: (inout ProcessExecutionLifecycle, inout JobTable) throws -> T
) throws -> T {
  var threadStorage = [ThreadExecutionSlot](repeating: ThreadExecutionSlot(), count: 4)
  var jobStorage = [TarwinTaskCore.JobSlot](repeating: TarwinTaskCore.JobSlot(), count: 4)
  return try jobStorage.withUnsafeMutableBufferPointer { jobBuffer in
    var jobs = JobTable(storage: jobBuffer)
    guard jobs.createRoot(id: 1, policy: entryPolicy()),
      jobs.createJob(parent: 1, id: 2, policy: entryPolicy())
    else { throw EntryLifecycleFixtureFailure.construction }
    return try threadStorage.withUnsafeMutableBufferPointer { threadBuffer in
      guard var lifecycle = ProcessExecutionLifecycle(
        threadStorage: threadBuffer,
        launch: entryLaunch(isa: isa),
        job: 2,
        processObjectKoid: processObjectKoid,
        jobs: jobs,
        startTime: 0,
        initialResidentBytes: 0,
        initialMappedBytes: 0,
        mainThreadID: 1,
        mainThreadContract: entryThread(isa: isa),
        mainThreadRuntime: ThreadRuntimeState(
          isa: isa, tcb: 0x40_0000,
          availableUnits: .architecturallyPossible(for: isa))!)
      else { throw EntryLifecycleFixtureFailure.construction }
      return try body(&lifecycle, &jobs)
    }
  }
}

final class LifecycleImageBoundTrapEntryTests: XCTestCase {
  private func admitEntryProcess(
    _ fixture: AdmissionFixture,
    registry: inout TaskLifecycleRegistry<AdmissionLock>
  ) -> (token: LifecycleProcessToken, koid: UInt64)? {
    let process = fixture.makeProcess()
    let koid = process.pointee.koid
    switch registry.admitCreated(process: process, tasks: fixture.tasks) {
    case .success(let token): return (token, koid)
    case .failure(let failure):
      XCTFail("admission failed: \(failure)")
      return nil
    }
  }

  /// Bind one registered trap image to the admitted process. Returns the
  /// process token and koid and the image base whose first trap site is at
  /// `base + 0x10` with code `0x100`.
  private func bindEntryImage(
    fixture: AdmissionFixture,
    registry: inout TaskLifecycleRegistry<AdmissionLock>
  ) -> (token: LifecycleProcessToken, koid: UInt64, base: UInt64, backing: EntryImageTableBacking, file: [UInt8])? {
    guard let admitted = admitEntryProcess(fixture, registry: &registry) else { return nil }
    let backing = EntryImageTableBacking(imageCapacity: 2)
    let image = entryTrapFixture(sites: 3)
    let base: UInt64 = 0x1_2340_0000
    let registered: Bool = image.file.withUnsafeBytes { file in
      guard let registration = entryImageRegistration(file: file, table: image.table)
      else { return false }
      guard case .registered = backing.tables.pointee.register(
        registration,
        placement: ImagePlacementReservation(
          range: base..<base + 0x10000, machine: ElfMachine.x64, span: 0x10000, alignment: 0x1000))
      else { return false }
      return true
    }
    guard registered else {
      XCTFail("pre-admission registration failed")
      return nil
    }
    guard registry.bindImageTables(
      backing.tables, exclusion: backing.exclusion, imageCapacity: 2, to: admitted.token
    ) == .bound
    else {
      XCTFail("image-table binding failed")
      return nil
    }
    return (admitted.token, admitted.koid, base, backing, image.file)
  }

  func testAarch64VectorFirstUseIsConsumedInsideTheTrapEntry() throws {
    let fixture = AdmissionFixture(footprintLimit: 1 << 20, pressureCapacity: 2)
    try fixture.withRegistry { registry in
      guard let admitted = admitEntryProcess(fixture, registry: &registry) else { return }
      try withEntryLifecycle(isa: .aarch64, processObjectKoid: admitted.koid) { lifecycle, jobs in
        guard case .started = lifecycle.startThread(lifecycle.mainThread) else {
          XCTFail("main thread did not start")
          return
        }
        let syndrome = ArmExceptionSyndrome(
          rawValue: UInt64(ArmExceptionClass.sveAccess.rawValue) << 26)
        withEntryTrapFrame(byteCount: ArmTrapLayout.allocationSize) { frame in
          storeEntryTrapWord(
            frame, byteOffset: ArmTrapLayout.vectorSlotKind,
            value: UInt64(ArmExceptionVectorSlot.lowerA64Sync.rawValue))
          storeEntryTrapWord(frame, byteOffset: ArmTrapLayout.faultAddress, value: 0)
          storeEntryTrapWord(frame, byteOffset: ArmTrapLayout.esr, value: syndrome.rawValue)
          storeEntryTrapWord(frame, byteOffset: ArmTrapLayout.elr, value: 0x1100)
          var registers = [UInt64](repeating: 0xa5, count: 1)
          var backtrace = [UInt64](repeating: 0, count: 1)
          var schedulerCalls: [(TarwinSched.ExtendedVectorUnit, UInt64)] = []
          var deliveryEntered = false
          let outcome = registers.withUnsafeMutableBufferPointer { registerStorage in
            backtrace.withUnsafeMutableBufferPointer { backtraceStorage in
              registry.deliverAarch64Trap(
                slot: .lowerA64Sync,
                syndrome: syndrome,
                faultAddress: 0,
                exceptionLink: 0x1100,
                copyFaults: .empty,
                translationControl: 0,
                directFaultingAddress: 0x1100,
                lifecycle: &lifecycle,
                faulting: lifecycle.mainThread,
                frame: UnsafeRawBufferPointer(frame),
                registerStorage: registerStorage,
                backtraceStorage: backtraceStorage,
                jobs: &jobs,
                systemCrashHandler: nil,
                threadKoid: 1,
                processKoid: admitted.koid,
                resources: entryTrapResources(),
                readWord: { _ in nil },
                handlePageFault: { _ in .waitForMemory },
                deliver: { _, _, _ in
                  deliveryEntered = true
                  return .resumeThread
                },
                recordExceptionCrashReport: { _ in false },
                extendedVectorScheduler: { unit, thread in
                  schedulerCalls.append((unit, thread))
                  return .enabled
                },
                recordBackingCrashReport: { _ in false })
            }
          }
          XCTAssertEqual(outcome, .extendedVectorFirstUse(.enabled(.trapOnceAndEnable)))
          XCTAssertEqual(schedulerCalls.count, 1)
          XCTAssertEqual(schedulerCalls.first?.0, .sve)
          XCTAssertEqual(schedulerCalls.first?.1, 1)
          XCTAssertEqual(lifecycle.usesExtendedVector(.sve, of: lifecycle.mainThread), true)
          XCTAssertFalse(deliveryEntered)
          XCTAssertEqual(registers, [0xa5])
        }
      }
    }
  }

  func testX64VectorFirstUseIsConsumedInsideTheTrapEntry() throws {
    let fixture = AdmissionFixture(footprintLimit: 1 << 20, pressureCapacity: 2)
    try fixture.withRegistry { registry in
      guard let admitted = admitEntryProcess(fixture, registry: &registry) else { return }
      try withEntryLifecycle(isa: .x64, processObjectKoid: admitted.koid) { lifecycle, jobs in
        guard case .started = lifecycle.startThread(lifecycle.mainThread) else {
          XCTFail("main thread did not start")
          return
        }
        let vector = UInt64(X64ExceptionVector.deviceNotAvailable.rawValue)
        withEntryTrapFrame(
          byteCount: X64TrapLayout.allocationSize, alignment: X64TrapLayout.alignment
        ) { frame in
          storeEntryTrapWord(frame, byteOffset: X64TrapLayout.vector, value: vector)
          storeEntryTrapWord(frame, byteOffset: X64TrapLayout.error, value: 0)
          storeEntryTrapWord(frame, byteOffset: X64TrapLayout.cr2, value: 0)
          storeEntryTrapWord(frame, byteOffset: X64TrapLayout.rip, value: 0x1100)
          storeEntryTrapWord(frame, byteOffset: X64TrapLayout.fromUser, value: 1)
          storeEntryTrapWord(
            frame, byteOffset: X64TrapLayout.xfdError, value: x64XFDAMXDataComponentMask)
          var registers = [UInt64](repeating: 0xa5, count: 1)
          var backtrace = [UInt64](repeating: 0, count: 1)
          var schedulerCalls: [(TarwinSched.ExtendedVectorUnit, UInt64)] = []
          var deliveryEntered = false
          let outcome = registers.withUnsafeMutableBufferPointer { registerStorage in
            backtrace.withUnsafeMutableBufferPointer { backtraceStorage in
              registry.deliverX64Trap(
                vector: vector,
                errorCode: 0,
                faultAddress: 0,
                instructionPointer: 0x1100,
                fromUser: true,
                xfdError: x64XFDAMXDataComponentMask,
                copyFaults: .empty,
                directFaultingAddress: 0x1100,
                lifecycle: &lifecycle,
                faulting: lifecycle.mainThread,
                frame: UnsafeRawBufferPointer(frame),
                x64FSBase: entryThread(isa: .x64).tcb,
                registerStorage: registerStorage,
                backtraceStorage: backtraceStorage,
                jobs: &jobs,
                systemCrashHandler: nil,
                threadKoid: 1,
                processKoid: admitted.koid,
                resources: entryTrapResources(),
                readWord: { _ in nil },
                handlePageFault: { _ in .waitForMemory },
                deliver: { _, _, _ in
                  deliveryEntered = true
                  return .resumeThread
                },
                recordExceptionCrashReport: { _ in false },
                extendedVectorScheduler: { unit, thread in
                  schedulerCalls.append((unit, thread))
                  return .enabled
                },
                recordBackingCrashReport: { _ in false })
            }
          }
          XCTAssertEqual(outcome, .extendedVectorFirstUse(.enabled(.trapOnceAndEnableXFD)))
          XCTAssertEqual(schedulerCalls.count, 1)
          XCTAssertEqual(schedulerCalls.first?.0, .amx)
          XCTAssertEqual(schedulerCalls.first?.1, 1)
          XCTAssertEqual(lifecycle.usesExtendedVector(.amx, of: lifecycle.mainThread), true)
          XCTAssertFalse(deliveryEntered)
          XCTAssertEqual(registers, [0xa5])
        }
      }
    }
  }

  func testVectorTrapWithWrongSchedulerIdentityNeverEntersTheSchedulerEdge() throws {
    let fixture = AdmissionFixture(footprintLimit: 1 << 20, pressureCapacity: 2)
    try fixture.withRegistry { registry in
      guard let admitted = admitEntryProcess(fixture, registry: &registry) else { return }
      try withEntryLifecycle(isa: .aarch64, processObjectKoid: admitted.koid) { lifecycle, jobs in
        guard case .started = lifecycle.startThread(lifecycle.mainThread) else {
          XCTFail("main thread did not start")
          return
        }
        let syndrome = ArmExceptionSyndrome(
          rawValue: UInt64(ArmExceptionClass.sveAccess.rawValue) << 26)
        withEntryTrapFrame(byteCount: ArmTrapLayout.allocationSize) { frame in
          storeEntryTrapWord(
            frame, byteOffset: ArmTrapLayout.vectorSlotKind,
            value: UInt64(ArmExceptionVectorSlot.lowerA64Sync.rawValue))
          storeEntryTrapWord(frame, byteOffset: ArmTrapLayout.faultAddress, value: 0)
          storeEntryTrapWord(frame, byteOffset: ArmTrapLayout.esr, value: syndrome.rawValue)
          storeEntryTrapWord(frame, byteOffset: ArmTrapLayout.elr, value: 0x1100)
          var registers = [UInt64](repeating: 0, count: 1)
          var backtrace = [UInt64](repeating: 0, count: 1)
          var schedulerEntered = false
          let outcome = registers.withUnsafeMutableBufferPointer { registerStorage in
            backtrace.withUnsafeMutableBufferPointer { backtraceStorage in
              registry.deliverAarch64Trap(
                slot: .lowerA64Sync,
                syndrome: syndrome,
                faultAddress: 0,
                exceptionLink: 0x1100,
                copyFaults: .empty,
                translationControl: 0,
                directFaultingAddress: 0x1100,
                lifecycle: &lifecycle,
                faulting: lifecycle.mainThread,
                frame: UnsafeRawBufferPointer(frame),
                registerStorage: registerStorage,
                backtraceStorage: backtraceStorage,
                jobs: &jobs,
                systemCrashHandler: nil,
                threadKoid: 42,
                processKoid: admitted.koid,
                resources: entryTrapResources(),
                readWord: { _ in nil },
                handlePageFault: { _ in .waitForMemory },
                deliver: { _, _, _ in .resumeThread },
                recordExceptionCrashReport: { _ in false },
                extendedVectorScheduler: { _, _ in
                  schedulerEntered = true
                  return .enabled
                },
                recordBackingCrashReport: { _ in false })
            }
          }
          XCTAssertEqual(outcome, .extendedVectorFirstUse(.invalidExecutionEvidence))
          XCTAssertFalse(schedulerEntered)
          XCTAssertEqual(lifecycle.usesExtendedVector(.sve, of: lifecycle.mainThread), false)
        }
      }
    }
  }

  func testAarch64TrapSiteRoutesTIRThroughLiveImageAssociation() throws {
    let fixture = AdmissionFixture(footprintLimit: 1 << 20, pressureCapacity: 2)
    try fixture.withRegistry { registry in
      guard let bound = bindEntryImage(fixture: fixture, registry: &registry) else { return }
      try withProjectionLifecycle { lifecycle, jobs in
        guard case .started = lifecycle.startThread(lifecycle.mainThread) else {
          XCTFail("main thread did not start")
          return
        }
        XCTAssertTrue(lifecycle.setThreadExceptionChannel(of: lifecycle.mainThread, to: 10))
        withEntryTrapFrame(byteCount: ArmTrapLayout.allocationSize) { frame in
          let interrupted = bound.base + 0x10
          storeEntryTrapWord(frame, byteOffset: 29 * 8, value: 0x8000)
          storeEntryTrapWord(frame, byteOffset: ArmTrapLayout.elr, value: interrupted)
          storeEntryTrapWord(frame, byteOffset: ArmTrapLayout.tpidr, value: 0x40_0000)
          storeEntryTrapWord(
            frame, byteOffset: ArmTrapLayout.vectorSlotKind,
            value: UInt64(ArmExceptionVectorSlot.lowerA64Sync.rawValue))
          storeEntryTrapWord(frame, byteOffset: ArmTrapLayout.faultAddress, value: 0)
          storeEntryTrapWord(
            frame, byteOffset: ArmTrapLayout.esr,
            value: entryAarch64Syndrome(exceptionClass: 0x3c).rawValue)
          var registers = [UInt64](repeating: 0, count: ExceptionRegisterSnapshotShape.wordCount(for: .aarch64))
          var backtrace = [UInt64](repeating: 0, count: 4)
          let memory: [UInt64: UInt64] = [0x8000: 0, 0x8008: 0x1abc]
          var deliveredKind: SynchronousFaultKind?
          let outcome = registers.withUnsafeMutableBufferPointer { registerStorage in
            backtrace.withUnsafeMutableBufferPointer { backtraceStorage in
              registry.deliverAarch64Trap(
                slot: .lowerA64Sync,
                syndrome: entryAarch64Syndrome(exceptionClass: 0x3c),
                faultAddress: 0,
                exceptionLink: interrupted,
                copyFaults: .empty,
                translationControl: 0,
                directFaultingAddress: interrupted,
                lifecycle: &lifecycle,
                faulting: lifecycle.mainThread,
                frame: UnsafeRawBufferPointer(frame),
                registerStorage: registerStorage,
                backtraceStorage: backtraceStorage,
                jobs: &jobs,
                systemCrashHandler: nil,
                threadKoid: 42,
                processKoid: bound.koid,
                resources: entryTrapResources(),
                readWord: { memory[$0] },
                handlePageFault: { _ in .waitForMemory },
                deliver: { channel, lane, message in
                  deliveredKind = message.kind
                  return .resumeThread
                },
                recordExceptionCrashReport: { _ in false },
                extendedVectorScheduler: { _, _ in .refused },
                recordBackingCrashReport: { _ in false })
            }
          }
          guard case .entered(.userFault(.synchronousFault)) = outcome else {
            XCTFail("aarch64 TIR trap did not become direct exception delivery: \(outcome)")
            return
          }
          XCTAssertEqual(deliveredKind, .tirTrap(code: 0x100))
        }
      }
    }
  }

  func testAarch64NonTrapSiteKeepsArchitecturalEvidence() throws {
    let fixture = AdmissionFixture(footprintLimit: 1 << 20, pressureCapacity: 2)
    try fixture.withRegistry { registry in
      guard let bound = bindEntryImage(fixture: fixture, registry: &registry) else { return }
      try withProjectionLifecycle { lifecycle, jobs in
        guard case .started = lifecycle.startThread(lifecycle.mainThread) else {
          XCTFail("main thread did not start")
          return
        }
        XCTAssertTrue(lifecycle.setThreadExceptionChannel(of: lifecycle.mainThread, to: 10))
        withEntryTrapFrame(byteCount: ArmTrapLayout.allocationSize) { frame in
          // One byte past the first registered site is exact non-site evidence:
          // the table answers for the precise instruction address only.
          let interrupted = bound.base + 0x11
          storeEntryTrapWord(frame, byteOffset: 29 * 8, value: 0x8000)
          storeEntryTrapWord(frame, byteOffset: ArmTrapLayout.elr, value: interrupted)
          storeEntryTrapWord(frame, byteOffset: ArmTrapLayout.tpidr, value: 0x40_0000)
          storeEntryTrapWord(
            frame, byteOffset: ArmTrapLayout.vectorSlotKind,
            value: UInt64(ArmExceptionVectorSlot.lowerA64Sync.rawValue))
          storeEntryTrapWord(frame, byteOffset: ArmTrapLayout.faultAddress, value: 0)
          storeEntryTrapWord(
            frame, byteOffset: ArmTrapLayout.esr,
            value: entryAarch64Syndrome(exceptionClass: 0x3c).rawValue)
          var registers = [UInt64](repeating: 0, count: ExceptionRegisterSnapshotShape.wordCount(for: .aarch64))
          var backtrace = [UInt64](repeating: 0, count: 4)
          let memory: [UInt64: UInt64] = [0x8000: 0, 0x8008: 0x1abc]
          var deliveredKind: SynchronousFaultKind?
          let outcome = registers.withUnsafeMutableBufferPointer { registerStorage in
            backtrace.withUnsafeMutableBufferPointer { backtraceStorage in
              registry.deliverAarch64Trap(
                slot: .lowerA64Sync,
                syndrome: entryAarch64Syndrome(exceptionClass: 0x3c),
                faultAddress: 0,
                exceptionLink: interrupted,
                copyFaults: .empty,
                translationControl: 0,
                directFaultingAddress: interrupted,
                lifecycle: &lifecycle,
                faulting: lifecycle.mainThread,
                frame: UnsafeRawBufferPointer(frame),
                registerStorage: registerStorage,
                backtraceStorage: backtraceStorage,
                jobs: &jobs,
                systemCrashHandler: nil,
                threadKoid: 42,
                processKoid: bound.koid,
                resources: entryTrapResources(),
                readWord: { memory[$0] },
                handlePageFault: { _ in .waitForMemory },
                deliver: { channel, lane, message in
                  deliveredKind = message.kind
                  return .resumeThread
                },
                recordExceptionCrashReport: { _ in false },
                extendedVectorScheduler: { _, _ in .refused },
                recordBackingCrashReport: { _ in false })
            }
          }
          guard case .entered(.userFault(.synchronousFault)) = outcome else {
            XCTFail("aarch64 breakpoint did not become direct exception delivery: \(outcome)")
            return
          }
          XCTAssertEqual(deliveredKind, .breakpoint)
        }
      }
    }
  }

  func testUnboundImageAssociationFailsClosedAsCompositionEvidence() throws {
    let fixture = AdmissionFixture(footprintLimit: 1 << 20, pressureCapacity: 2)
    try fixture.withRegistry { registry in
      guard let admitted = admitEntryProcess(fixture, registry: &registry) else { return }
      try withProjectionLifecycle { lifecycle, jobs in
        guard case .started = lifecycle.startThread(lifecycle.mainThread) else {
          XCTFail("main thread did not start")
          return
        }
        XCTAssertTrue(lifecycle.setThreadExceptionChannel(of: lifecycle.mainThread, to: 10))
        withEntryTrapFrame(byteCount: ArmTrapLayout.allocationSize) { frame in
          let interrupted: UInt64 = 0x1_2340_0010
          storeEntryTrapWord(frame, byteOffset: 29 * 8, value: 0x8000)
          storeEntryTrapWord(frame, byteOffset: ArmTrapLayout.elr, value: interrupted)
          storeEntryTrapWord(frame, byteOffset: ArmTrapLayout.tpidr, value: 0x40_0000)
          storeEntryTrapWord(
            frame, byteOffset: ArmTrapLayout.vectorSlotKind,
            value: UInt64(ArmExceptionVectorSlot.lowerA64Sync.rawValue))
          storeEntryTrapWord(frame, byteOffset: ArmTrapLayout.faultAddress, value: 0)
          storeEntryTrapWord(
            frame, byteOffset: ArmTrapLayout.esr,
            value: entryAarch64Syndrome(exceptionClass: 0x3c).rawValue)
          var registers = [UInt64](repeating: 0, count: ExceptionRegisterSnapshotShape.wordCount(for: .aarch64))
          var backtrace = [UInt64](repeating: 0, count: 4)
          let outcome = registers.withUnsafeMutableBufferPointer { registerStorage in
            backtrace.withUnsafeMutableBufferPointer { backtraceStorage in
              registry.deliverAarch64Trap(
                slot: .lowerA64Sync,
                syndrome: entryAarch64Syndrome(exceptionClass: 0x3c),
                faultAddress: 0,
                exceptionLink: interrupted,
                copyFaults: .empty,
                translationControl: 0,
                directFaultingAddress: interrupted,
                lifecycle: &lifecycle,
                faulting: lifecycle.mainThread,
                frame: UnsafeRawBufferPointer(frame),
                registerStorage: registerStorage,
                backtraceStorage: backtraceStorage,
                jobs: &jobs,
                systemCrashHandler: nil,
                threadKoid: 42,
                processKoid: admitted.koid,
                resources: entryTrapResources(),
                readWord: { _ in nil },
                handlePageFault: { _ in .waitForMemory },
                deliver: { _, _, _ in .resumeThread },
                recordExceptionCrashReport: { _ in false },
                extendedVectorScheduler: { _, _ in .refused },
                recordBackingCrashReport: { _ in false })
            }
          }
          // The process never bound image tables, so the eligible instruction
          // trap's TIR evidence is unanswerable. The entry must report that
          // composition evidence rather than trust the projection's answer.
          XCTAssertEqual(outcome, .imageAssociationUnavailable)
        }
      }
    }
  }

  func testSystemCallEntryNeverTouchesTheImageAssociation() throws {
    let fixture = AdmissionFixture(footprintLimit: 1 << 20, pressureCapacity: 2)
    try fixture.withRegistry { registry in
      guard let admitted = admitEntryProcess(fixture, registry: &registry) else { return }
      try withProjectionLifecycle { lifecycle, jobs in
        withEntryTrapFrame(byteCount: ArmTrapLayout.allocationSize) { frame in
          storeEntryTrapWord(
            frame, byteOffset: ArmTrapLayout.vectorSlotKind,
            value: UInt64(ArmExceptionVectorSlot.lowerA64Sync.rawValue))
          storeEntryTrapWord(frame, byteOffset: ArmTrapLayout.faultAddress, value: 0)
          storeEntryTrapWord(
            frame, byteOffset: ArmTrapLayout.esr,
            value: entryAarch64Syndrome(exceptionClass: 0x15).rawValue)
          storeEntryTrapWord(frame, byteOffset: ArmTrapLayout.elr, value: 0x1100)
          var registers = [UInt64](repeating: 0xa5, count: ExceptionRegisterSnapshotShape.wordCount(for: .aarch64))
          var backtrace = [UInt64](repeating: 0, count: 2)
          var schedulerEntered = false
          let outcome = registers.withUnsafeMutableBufferPointer { registerStorage in
            backtrace.withUnsafeMutableBufferPointer { backtraceStorage in
              registry.deliverAarch64Trap(
                slot: .lowerA64Sync,
                syndrome: entryAarch64Syndrome(exceptionClass: 0x15),
                faultAddress: 0,
                exceptionLink: 0x1100,
                copyFaults: .empty,
                translationControl: 0,
                directFaultingAddress: 0,
                lifecycle: &lifecycle,
                faulting: lifecycle.mainThread,
                frame: UnsafeRawBufferPointer(frame),
                registerStorage: registerStorage,
                backtraceStorage: backtraceStorage,
                jobs: &jobs,
                systemCrashHandler: nil,
                threadKoid: 42,
                processKoid: admitted.koid,
                resources: entryTrapResources(),
                readWord: { _ in nil },
                handlePageFault: { _ in .waitForMemory },
                deliver: { _, _, _ in .resumeThread },
                recordExceptionCrashReport: { _ in false },
                extendedVectorScheduler: { _, _ in
                  schedulerEntered = true
                  return .refused
                },
                recordBackingCrashReport: { _ in false })
            }
          }
          // The process has no bound association at all. A system-call entry
          // must still pass through untouched: TIR evidence is consumed only
          // by the user-fault projection of an eligible instruction trap, and
          // lazy-vector ownership is entered only for proved vector traps.
          XCTAssertEqual(outcome, .entered(.systemCall))
          XCTAssertFalse(schedulerEntered)
          XCTAssertTrue(registers.allSatisfy { $0 == 0xa5 })
        }
      }
    }
  }

  func testX64SystemCallEntryNeverTouchesTheImageAssociation() throws {
    let fixture = AdmissionFixture(footprintLimit: 1 << 20, pressureCapacity: 2)
    try fixture.withRegistry { registry in
      guard let admitted = admitEntryProcess(fixture, registry: &registry) else { return }
      try withProjectionLifecycle { lifecycle, jobs in
        withEntryTrapFrame(
          byteCount: X64TrapLayout.allocationSize, alignment: X64TrapLayout.alignment
        ) { frame in
          storeEntryTrapWord(
            frame, byteOffset: X64TrapLayout.vector, value: X64TrapLayout.syscallVector)
          storeEntryTrapWord(frame, byteOffset: X64TrapLayout.rip, value: 0x1100)
          storeEntryTrapWord(frame, byteOffset: X64TrapLayout.fromUser, value: 1)
          var registers = [UInt64](repeating: 0xa5, count: ExceptionRegisterSnapshotShape.wordCount(for: .x64))
          var backtrace = [UInt64](repeating: 0, count: 2)
          let outcome = registers.withUnsafeMutableBufferPointer { registerStorage in
            backtrace.withUnsafeMutableBufferPointer { backtraceStorage in
              registry.deliverX64Trap(
                vector: X64TrapLayout.syscallVector,
                errorCode: 0,
                faultAddress: 0,
                instructionPointer: 0x1100,
                fromUser: true,
                copyFaults: .empty,
                directFaultingAddress: 0,
                lifecycle: &lifecycle,
                faulting: lifecycle.mainThread,
                frame: UnsafeRawBufferPointer(frame),
                x64FSBase: 0x40_0000,
                registerStorage: registerStorage,
                backtraceStorage: backtraceStorage,
                jobs: &jobs,
                systemCrashHandler: nil,
                threadKoid: 42,
                processKoid: admitted.koid,
                resources: entryTrapResources(),
                readWord: { _ in nil },
                handlePageFault: { _ in .waitForMemory },
                deliver: { _, _, _ in .resumeThread },
                recordExceptionCrashReport: { _ in false },
                extendedVectorScheduler: { _, _ in .refused },
                recordBackingCrashReport: { _ in false })
            }
          }
          // The process has no bound association at all. A system-call entry
          // must still pass through untouched: taking the lifecycle gate on
          // the hottest entry in the kernel for evidence it never consumes
          // would be pure cost.
          XCTAssertEqual(outcome, .entered(.systemCall))
          XCTAssertTrue(registers.allSatisfy { $0 == 0xa5 })
        }
      }
    }
  }

  func testRv64SystemCallEntryNeverTouchesTheImageAssociation() throws {
    let fixture = AdmissionFixture(footprintLimit: 1 << 20, pressureCapacity: 2)
    try fixture.withRegistry { registry in
      guard let admitted = admitEntryProcess(fixture, registry: &registry) else { return }
      try withProjectionLifecycle { lifecycle, jobs in
        withEntryTrapFrame(
          byteCount: Rv64TrapLayout.allocationSize, alignment: Rv64TrapLayout.alignment
        ) { frame in
          storeEntryTrapWord(
            frame, byteOffset: Rv64TrapLayout.scause,
            value: RvTrapCause.environmentCallFromU.rawValue)
          storeEntryTrapWord(frame, byteOffset: Rv64TrapLayout.sepc, value: 0x1100)
          storeEntryTrapWord(frame, byteOffset: Rv64TrapLayout.fromUser, value: 1)
          var registers = [UInt64](repeating: 0xa5, count: ExceptionRegisterSnapshotShape.wordCount(for: .rv64))
          var backtrace = [UInt64](repeating: 0, count: 2)
          let outcome = registers.withUnsafeMutableBufferPointer { registerStorage in
            backtrace.withUnsafeMutableBufferPointer { backtraceStorage in
              registry.deliverRv64Trap(
                cause: .environmentCallFromU,
                trapValue: 0,
                exceptionPC: 0x1100,
                fromUser: true,
                copyFaults: .empty,
                leaf: nil,
                directFaultingAddress: 0,
                lifecycle: &lifecycle,
                faulting: lifecycle.mainThread,
                frame: UnsafeRawBufferPointer(frame),
                registerStorage: registerStorage,
                backtraceStorage: backtraceStorage,
                jobs: &jobs,
                systemCrashHandler: nil,
                threadKoid: 42,
                processKoid: admitted.koid,
                resources: entryTrapResources(),
                readWord: { _ in nil },
                handlePageFault: { _ in .waitForMemory },
                deliver: { _, _, _ in .resumeThread },
                recordExceptionCrashReport: { _ in false },
                recordBackingCrashReport: { _ in false })
            }
          }
          XCTAssertEqual(outcome, .entered(.systemCall))
          XCTAssertTrue(registers.allSatisfy { $0 == 0xa5 })
        }
      }
    }
  }

  func testX64TrapSiteResolvesThroughLiveImageAssociation() throws {
    let fixture = AdmissionFixture(footprintLimit: 1 << 20, pressureCapacity: 2)
    try fixture.withRegistry { registry in
      guard let bound = bindEntryImage(fixture: fixture, registry: &registry) else { return }
      try withEntryLifecycle(isa: .x64, processObjectKoid: bound.koid) { lifecycle, jobs in
        guard case .started = lifecycle.startThread(lifecycle.mainThread) else {
          XCTFail("main thread did not start")
          return
        }
        XCTAssertTrue(lifecycle.setThreadExceptionChannel(of: lifecycle.mainThread, to: 10))
        withEntryTrapFrame(
          byteCount: X64TrapLayout.allocationSize, alignment: X64TrapLayout.alignment
        ) { frame in
          let interrupted = bound.base + 0x10
          storeEntryTrapWord(frame, byteOffset: X64TrapLayout.rbp, value: 0x8000)
          storeEntryTrapWord(
            frame, byteOffset: X64TrapLayout.vector,
            value: UInt64(X64ExceptionVector.invalidOpcode.rawValue))
          storeEntryTrapWord(frame, byteOffset: X64TrapLayout.error, value: 0)
          storeEntryTrapWord(frame, byteOffset: X64TrapLayout.cr2, value: 0)
          storeEntryTrapWord(frame, byteOffset: X64TrapLayout.rip, value: interrupted)
          storeEntryTrapWord(frame, byteOffset: X64TrapLayout.cs, value: 0x1b)
          storeEntryTrapWord(frame, byteOffset: X64TrapLayout.ss, value: 0x23)
          storeEntryTrapWord(frame, byteOffset: X64TrapLayout.fromUser, value: 1)
          storeEntryTrapWord(frame, byteOffset: X64TrapLayout.xfdError, value: 0)
          var registers = [UInt64](repeating: 0, count: ExceptionRegisterSnapshotShape.wordCount(for: .x64))
          var backtrace = [UInt64](repeating: 0, count: 4)
          let memory: [UInt64: UInt64] = [0x8000: 0, 0x8008: 0x1abc]
          var deliveredKind: SynchronousFaultKind?
          let outcome = registers.withUnsafeMutableBufferPointer { registerStorage in
            backtrace.withUnsafeMutableBufferPointer { backtraceStorage in
              registry.deliverX64Trap(
                vector: UInt64(X64ExceptionVector.invalidOpcode.rawValue),
                errorCode: 0,
                faultAddress: 0,
                instructionPointer: interrupted,
                fromUser: true,
                copyFaults: .empty,
                directFaultingAddress: interrupted,
                lifecycle: &lifecycle,
                faulting: lifecycle.mainThread,
                frame: UnsafeRawBufferPointer(frame),
                x64FSBase: 0x40_0000,
                x64State: X64PublicCrashRegisterState(
                  originalRax: 0, gsBase: 0x6500, ds: 0x2b, es: 0x2c, fs: 0x2d, gs: 0x2e),
                registerStorage: registerStorage,
                backtraceStorage: backtraceStorage,
                jobs: &jobs,
                systemCrashHandler: nil,
                threadKoid: 42,
                processKoid: bound.koid,
                resources: entryTrapResources(),
                readWord: { memory[$0] },
                handlePageFault: { _ in .waitForMemory },
                deliver: { channel, lane, message in
                  deliveredKind = message.kind
                  return .resumeThread
                },
                recordExceptionCrashReport: { _ in false },
                extendedVectorScheduler: { _, _ in .refused },
                recordBackingCrashReport: { _ in false })
            }
          }
          guard case .entered(.userFault(.synchronousFault)) = outcome else {
            XCTFail("x64 TIR trap did not become direct exception delivery: \(outcome)")
            return
          }
          XCTAssertEqual(deliveredKind, .tirTrap(code: 0x100))
        }
      }
    }
  }

  func testX64UnboundImageAssociationFailsClosed() throws {
    let fixture = AdmissionFixture(footprintLimit: 1 << 20, pressureCapacity: 2)
    try fixture.withRegistry { registry in
      guard let admitted = admitEntryProcess(fixture, registry: &registry) else { return }
      try withProjectionLifecycle { lifecycle, jobs in
        guard case .started = lifecycle.startThread(lifecycle.mainThread) else {
          XCTFail("main thread did not start")
          return
        }
        XCTAssertTrue(lifecycle.setThreadExceptionChannel(of: lifecycle.mainThread, to: 10))
        withEntryTrapFrame(
          byteCount: X64TrapLayout.allocationSize, alignment: X64TrapLayout.alignment
        ) { frame in
          let interrupted: UInt64 = 0x1_2340_0010
          storeEntryTrapWord(
            frame, byteOffset: X64TrapLayout.vector,
            value: UInt64(X64ExceptionVector.invalidOpcode.rawValue))
          storeEntryTrapWord(frame, byteOffset: X64TrapLayout.error, value: 0)
          storeEntryTrapWord(frame, byteOffset: X64TrapLayout.cr2, value: 0)
          storeEntryTrapWord(frame, byteOffset: X64TrapLayout.rip, value: interrupted)
          storeEntryTrapWord(frame, byteOffset: X64TrapLayout.fromUser, value: 1)
          storeEntryTrapWord(frame, byteOffset: X64TrapLayout.xfdError, value: 0)
          var registers = [UInt64](repeating: 0, count: ExceptionRegisterSnapshotShape.wordCount(for: .x64))
          var backtrace = [UInt64](repeating: 0, count: 4)
          let outcome = registers.withUnsafeMutableBufferPointer { registerStorage in
            backtrace.withUnsafeMutableBufferPointer { backtraceStorage in
              registry.deliverX64Trap(
                vector: UInt64(X64ExceptionVector.invalidOpcode.rawValue),
                errorCode: 0,
                faultAddress: 0,
                instructionPointer: interrupted,
                fromUser: true,
                copyFaults: .empty,
                directFaultingAddress: interrupted,
                lifecycle: &lifecycle,
                faulting: lifecycle.mainThread,
                frame: UnsafeRawBufferPointer(frame),
                x64FSBase: 0x40_0000,
                registerStorage: registerStorage,
                backtraceStorage: backtraceStorage,
                jobs: &jobs,
                systemCrashHandler: nil,
                threadKoid: 42,
                processKoid: admitted.koid,
                resources: entryTrapResources(),
                readWord: { _ in nil },
                handlePageFault: { _ in .waitForMemory },
                deliver: { _, _, _ in .resumeThread },
                recordExceptionCrashReport: { _ in false },
                extendedVectorScheduler: { _, _ in .refused },
                recordBackingCrashReport: { _ in false })
            }
          }
          XCTAssertEqual(outcome, .imageAssociationUnavailable)
        }
      }
    }
  }

  func testRv64UnboundImageAssociationFailsClosed() throws {
    let fixture = AdmissionFixture(footprintLimit: 1 << 20, pressureCapacity: 2)
    try fixture.withRegistry { registry in
      guard let admitted = admitEntryProcess(fixture, registry: &registry) else { return }
      try withProjectionLifecycle { lifecycle, jobs in
        guard case .started = lifecycle.startThread(lifecycle.mainThread) else {
          XCTFail("main thread did not start")
          return
        }
        XCTAssertTrue(lifecycle.setThreadExceptionChannel(of: lifecycle.mainThread, to: 10))
        withEntryTrapFrame(
          byteCount: Rv64TrapLayout.allocationSize, alignment: Rv64TrapLayout.alignment
        ) { frame in
          let interrupted: UInt64 = 0x1_2340_0010
          storeEntryTrapWord(
            frame, byteOffset: Rv64TrapLayout.scause, value: RvTrapCause.breakpoint.rawValue)
          storeEntryTrapWord(frame, byteOffset: Rv64TrapLayout.stval, value: 0)
          storeEntryTrapWord(frame, byteOffset: Rv64TrapLayout.sepc, value: interrupted)
          storeEntryTrapWord(frame, byteOffset: Rv64TrapLayout.fromUser, value: 1)
          var registers = [UInt64](repeating: 0, count: ExceptionRegisterSnapshotShape.wordCount(for: .rv64))
          var backtrace = [UInt64](repeating: 0, count: 4)
          let outcome = registers.withUnsafeMutableBufferPointer { registerStorage in
            backtrace.withUnsafeMutableBufferPointer { backtraceStorage in
              registry.deliverRv64Trap(
                cause: .breakpoint,
                trapValue: 0,
                exceptionPC: interrupted,
                fromUser: true,
                copyFaults: .empty,
                leaf: nil,
                directFaultingAddress: interrupted,
                lifecycle: &lifecycle,
                faulting: lifecycle.mainThread,
                frame: UnsafeRawBufferPointer(frame),
                registerStorage: registerStorage,
                backtraceStorage: backtraceStorage,
                jobs: &jobs,
                systemCrashHandler: nil,
                threadKoid: 42,
                processKoid: admitted.koid,
                resources: entryTrapResources(),
                readWord: { _ in nil },
                handlePageFault: { _ in .waitForMemory },
                deliver: { _, _, _ in .resumeThread },
                recordExceptionCrashReport: { _ in false },
                recordBackingCrashReport: { _ in false })
            }
          }
          XCTAssertEqual(outcome, .imageAssociationUnavailable)
        }
      }
    }
  }

  func testX64NonTrapSiteKeepsArchitecturalEvidence() throws {
    let fixture = AdmissionFixture(footprintLimit: 1 << 20, pressureCapacity: 2)
    try fixture.withRegistry { registry in
      guard let bound = bindEntryImage(fixture: fixture, registry: &registry) else { return }
      try withEntryLifecycle(isa: .x64, processObjectKoid: bound.koid) { lifecycle, jobs in
        guard case .started = lifecycle.startThread(lifecycle.mainThread) else {
          XCTFail("main thread did not start")
          return
        }
        XCTAssertTrue(lifecycle.setThreadExceptionChannel(of: lifecycle.mainThread, to: 10))
        withEntryTrapFrame(
          byteCount: X64TrapLayout.allocationSize, alignment: X64TrapLayout.alignment
        ) { frame in
          // One byte past the first registered site is exact non-site
          // evidence: an invalid opcode there keeps its architectural kind
          // even though the byte before it is a registered trap instruction.
          let interrupted = bound.base + 0x11
          storeEntryTrapWord(frame, byteOffset: X64TrapLayout.rbp, value: 0x8000)
          storeEntryTrapWord(
            frame, byteOffset: X64TrapLayout.vector,
            value: UInt64(X64ExceptionVector.invalidOpcode.rawValue))
          storeEntryTrapWord(frame, byteOffset: X64TrapLayout.error, value: 0)
          storeEntryTrapWord(frame, byteOffset: X64TrapLayout.cr2, value: 0)
          storeEntryTrapWord(frame, byteOffset: X64TrapLayout.rip, value: interrupted)
          storeEntryTrapWord(frame, byteOffset: X64TrapLayout.cs, value: 0x1b)
          storeEntryTrapWord(frame, byteOffset: X64TrapLayout.ss, value: 0x23)
          storeEntryTrapWord(frame, byteOffset: X64TrapLayout.fromUser, value: 1)
          storeEntryTrapWord(frame, byteOffset: X64TrapLayout.xfdError, value: 0)
          var registers = [UInt64](repeating: 0, count: ExceptionRegisterSnapshotShape.wordCount(for: .x64))
          var backtrace = [UInt64](repeating: 0, count: 4)
          let memory: [UInt64: UInt64] = [0x8000: 0, 0x8008: 0x1abc]
          var deliveredKind: SynchronousFaultKind?
          let outcome = registers.withUnsafeMutableBufferPointer { registerStorage in
            backtrace.withUnsafeMutableBufferPointer { backtraceStorage in
              registry.deliverX64Trap(
                vector: UInt64(X64ExceptionVector.invalidOpcode.rawValue),
                errorCode: 0,
                faultAddress: 0,
                instructionPointer: interrupted,
                fromUser: true,
                copyFaults: .empty,
                directFaultingAddress: interrupted,
                lifecycle: &lifecycle,
                faulting: lifecycle.mainThread,
                frame: UnsafeRawBufferPointer(frame),
                x64FSBase: 0x40_0000,
                x64State: X64PublicCrashRegisterState(
                  originalRax: 0, gsBase: 0x6500, ds: 0x2b, es: 0x2c, fs: 0x2d, gs: 0x2e),
                registerStorage: registerStorage,
                backtraceStorage: backtraceStorage,
                jobs: &jobs,
                systemCrashHandler: nil,
                threadKoid: 42,
                processKoid: bound.koid,
                resources: entryTrapResources(),
                readWord: { memory[$0] },
                handlePageFault: { _ in .waitForMemory },
                deliver: { channel, lane, message in
                  deliveredKind = message.kind
                  return .resumeThread
                },
                recordExceptionCrashReport: { _ in false },
                extendedVectorScheduler: { _, _ in .refused },
                recordBackingCrashReport: { _ in false })
            }
          }
          guard case .entered(.userFault(.synchronousFault)) = outcome else {
            XCTFail("x64 invalid opcode did not become direct exception delivery: \(outcome)")
            return
          }
          XCTAssertEqual(deliveredKind, .undefinedInstruction)
        }
      }
    }
  }

  func testRv64NonTrapSiteKeepsArchitecturalEvidence() throws {
    let fixture = AdmissionFixture(footprintLimit: 1 << 20, pressureCapacity: 2)
    try fixture.withRegistry { registry in
      guard let bound = bindEntryImage(fixture: fixture, registry: &registry) else { return }
      try withEntryLifecycle(isa: .rv64, processObjectKoid: bound.koid) { lifecycle, jobs in
        guard case .started = lifecycle.startThread(lifecycle.mainThread) else {
          XCTFail("main thread did not start")
          return
        }
        XCTAssertTrue(lifecycle.setThreadExceptionChannel(of: lifecycle.mainThread, to: 10))
        withEntryTrapFrame(
          byteCount: Rv64TrapLayout.allocationSize, alignment: Rv64TrapLayout.alignment
        ) { frame in
          // One byte past the first registered site is exact non-site
          // evidence: a breakpoint there keeps its architectural kind.
          let interrupted = bound.base + 0x11
          storeEntryTrapWord(frame, byteOffset: Rv64TrapLayout.s0, value: 0x8000)
          storeEntryTrapWord(frame, byteOffset: Rv64TrapLayout.tp, value: 0x40_0000)
          storeEntryTrapWord(
            frame, byteOffset: Rv64TrapLayout.scause, value: RvTrapCause.breakpoint.rawValue)
          storeEntryTrapWord(frame, byteOffset: Rv64TrapLayout.stval, value: 0)
          storeEntryTrapWord(frame, byteOffset: Rv64TrapLayout.sepc, value: interrupted)
          storeEntryTrapWord(frame, byteOffset: Rv64TrapLayout.fromUser, value: 1)
          var registers = [UInt64](repeating: 0, count: ExceptionRegisterSnapshotShape.wordCount(for: .rv64))
          var backtrace = [UInt64](repeating: 0, count: 4)
          let memory: [UInt64: UInt64] = [0x7ff0: 0, 0x7ff8: 0x1abc]
          var deliveredKind: SynchronousFaultKind?
          let outcome = registers.withUnsafeMutableBufferPointer { registerStorage in
            backtrace.withUnsafeMutableBufferPointer { backtraceStorage in
              registry.deliverRv64Trap(
                cause: .breakpoint,
                trapValue: 0,
                exceptionPC: interrupted,
                fromUser: true,
                copyFaults: .empty,
                leaf: nil,
                directFaultingAddress: interrupted,
                lifecycle: &lifecycle,
                faulting: lifecycle.mainThread,
                frame: UnsafeRawBufferPointer(frame),
                registerStorage: registerStorage,
                backtraceStorage: backtraceStorage,
                jobs: &jobs,
                systemCrashHandler: nil,
                threadKoid: 42,
                processKoid: bound.koid,
                resources: entryTrapResources(),
                readWord: { memory[$0] },
                handlePageFault: { _ in .waitForMemory },
                deliver: { channel, lane, message in
                  deliveredKind = message.kind
                  return .resumeThread
                },
                recordExceptionCrashReport: { _ in false },
                recordBackingCrashReport: { _ in false })
            }
          }
          guard case .entered(.userFault(.synchronousFault)) = outcome else {
            XCTFail("rv64 breakpoint did not become direct exception delivery: \(outcome)")
            return
          }
          XCTAssertEqual(deliveredKind, .breakpoint)
        }
      }
    }
  }

  func testRv64TrapSiteRoutesTIRThroughLiveImageAssociation() throws {
    let fixture = AdmissionFixture(footprintLimit: 1 << 20, pressureCapacity: 2)
    try fixture.withRegistry { registry in
      guard let bound = bindEntryImage(fixture: fixture, registry: &registry) else { return }
      try withEntryLifecycle(isa: .rv64, processObjectKoid: bound.koid) { lifecycle, jobs in
        guard case .started = lifecycle.startThread(lifecycle.mainThread) else {
          XCTFail("main thread did not start")
          return
        }
        XCTAssertTrue(lifecycle.setThreadExceptionChannel(of: lifecycle.mainThread, to: 10))
        withEntryTrapFrame(
          byteCount: Rv64TrapLayout.allocationSize, alignment: Rv64TrapLayout.alignment
        ) { frame in
          let interrupted = bound.base + 0x10
          storeEntryTrapWord(frame, byteOffset: Rv64TrapLayout.s0, value: 0x8000)
          storeEntryTrapWord(frame, byteOffset: Rv64TrapLayout.tp, value: 0x40_0000)
          storeEntryTrapWord(
            frame, byteOffset: Rv64TrapLayout.scause, value: RvTrapCause.breakpoint.rawValue)
          storeEntryTrapWord(frame, byteOffset: Rv64TrapLayout.stval, value: 0)
          storeEntryTrapWord(frame, byteOffset: Rv64TrapLayout.sepc, value: interrupted)
          storeEntryTrapWord(frame, byteOffset: Rv64TrapLayout.fromUser, value: 1)
          var registers = [UInt64](repeating: 0, count: ExceptionRegisterSnapshotShape.wordCount(for: .rv64))
          var backtrace = [UInt64](repeating: 0, count: 4)
          // The RISC-V frame record lies below the frame pointer: the caller
          // frame pointer at fp - 16 and the return address at fp - 8.
          let memory: [UInt64: UInt64] = [0x7ff0: 0, 0x7ff8: 0x1abc]
          var deliveredKind: SynchronousFaultKind?
          let outcome = registers.withUnsafeMutableBufferPointer { registerStorage in
            backtrace.withUnsafeMutableBufferPointer { backtraceStorage in
              registry.deliverRv64Trap(
                cause: .breakpoint,
                trapValue: 0,
                exceptionPC: interrupted,
                fromUser: true,
                copyFaults: .empty,
                leaf: nil,
                directFaultingAddress: interrupted,
                lifecycle: &lifecycle,
                faulting: lifecycle.mainThread,
                frame: UnsafeRawBufferPointer(frame),
                registerStorage: registerStorage,
                backtraceStorage: backtraceStorage,
                jobs: &jobs,
                systemCrashHandler: nil,
                threadKoid: 42,
                processKoid: bound.koid,
                resources: entryTrapResources(),
                readWord: { memory[$0] },
                handlePageFault: { _ in .waitForMemory },
                deliver: { channel, lane, message in
                  deliveredKind = message.kind
                  return .resumeThread
                },
                recordExceptionCrashReport: { _ in false },
                recordBackingCrashReport: { _ in false })
            }
          }
          guard case .entered(.userFault(.synchronousFault)) = outcome else {
            XCTFail("rv64 TIR trap did not become direct exception delivery: \(outcome)")
            return
          }
          XCTAssertEqual(deliveredKind, .tirTrap(code: 0x100))
        }
      }
    }
  }

  func testAarch64DeadGenerationFailsClosedAsCompositionEvidence() throws {
    let fixture = AdmissionFixture(footprintLimit: 1 << 20, pressureCapacity: 2)
    try fixture.withRegistry { registry in
      guard let bound = bindEntryImage(fixture: fixture, registry: &registry) else { return }
      // The death claimant ends the image association before memory teardown.
      // A trap entry that resolves its interrupted program counter after that
      // edge can never treat the missing answer as a negative trap-site
      // answer, because a dead generation's answer was never evidence about
      // the program counter at all.
      XCTAssertTrue(registry.terminated(bound.token))
      try withProjectionLifecycle { lifecycle, jobs in
        guard case .started = lifecycle.startThread(lifecycle.mainThread) else {
          XCTFail("main thread did not start")
          return
        }
        XCTAssertTrue(lifecycle.setThreadExceptionChannel(of: lifecycle.mainThread, to: 10))
        withEntryTrapFrame(byteCount: ArmTrapLayout.allocationSize) { frame in
          let interrupted = bound.base + 0x10
          storeEntryTrapWord(frame, byteOffset: 29 * 8, value: 0x8000)
          storeEntryTrapWord(frame, byteOffset: ArmTrapLayout.elr, value: interrupted)
          storeEntryTrapWord(frame, byteOffset: ArmTrapLayout.tpidr, value: 0x40_0000)
          storeEntryTrapWord(
            frame, byteOffset: ArmTrapLayout.vectorSlotKind,
            value: UInt64(ArmExceptionVectorSlot.lowerA64Sync.rawValue))
          storeEntryTrapWord(frame, byteOffset: ArmTrapLayout.faultAddress, value: 0)
          storeEntryTrapWord(
            frame, byteOffset: ArmTrapLayout.esr,
            value: entryAarch64Syndrome(exceptionClass: 0x3c).rawValue)
          var registers = [UInt64](repeating: 0, count: ExceptionRegisterSnapshotShape.wordCount(for: .aarch64))
          var backtrace = [UInt64](repeating: 0, count: 4)
          let memory: [UInt64: UInt64] = [0x8000: 0, 0x8008: 0x1abc]
          let outcome = registers.withUnsafeMutableBufferPointer { registerStorage in
            backtrace.withUnsafeMutableBufferPointer { backtraceStorage in
              registry.deliverAarch64Trap(
                slot: .lowerA64Sync,
                syndrome: entryAarch64Syndrome(exceptionClass: 0x3c),
                faultAddress: 0,
                exceptionLink: interrupted,
                copyFaults: .empty,
                translationControl: 0,
                directFaultingAddress: interrupted,
                lifecycle: &lifecycle,
                faulting: lifecycle.mainThread,
                frame: UnsafeRawBufferPointer(frame),
                registerStorage: registerStorage,
                backtraceStorage: backtraceStorage,
                jobs: &jobs,
                systemCrashHandler: nil,
                threadKoid: 42,
                processKoid: bound.koid,
                resources: entryTrapResources(),
                readWord: { memory[$0] },
                handlePageFault: { _ in .waitForMemory },
                deliver: { _, _, _ in .resumeThread },
                recordExceptionCrashReport: { _ in false },
                extendedVectorScheduler: { _, _ in .refused },
                recordBackingCrashReport: { _ in false })
            }
          }
          // The interrupted address is a registered trap site of the dead
          // process's image; only the generation end decides the outcome,
          // never the bytes the table still pins.
          XCTAssertEqual(outcome, .imageAssociationUnavailable)
        }
      }
    }
  }

  func testX64DeadGenerationFailsClosedAsCompositionEvidence() throws {
    let fixture = AdmissionFixture(footprintLimit: 1 << 20, pressureCapacity: 2)
    try fixture.withRegistry { registry in
      guard let bound = bindEntryImage(fixture: fixture, registry: &registry) else { return }
      XCTAssertTrue(registry.terminated(bound.token))
      try withProjectionLifecycle { lifecycle, jobs in
        guard case .started = lifecycle.startThread(lifecycle.mainThread) else {
          XCTFail("main thread did not start")
          return
        }
        XCTAssertTrue(lifecycle.setThreadExceptionChannel(of: lifecycle.mainThread, to: 10))
        withEntryTrapFrame(
          byteCount: X64TrapLayout.allocationSize, alignment: X64TrapLayout.alignment
        ) { frame in
          let interrupted = bound.base + 0x10
          storeEntryTrapWord(
            frame, byteOffset: X64TrapLayout.vector,
            value: UInt64(X64ExceptionVector.invalidOpcode.rawValue))
          storeEntryTrapWord(frame, byteOffset: X64TrapLayout.error, value: 0)
          storeEntryTrapWord(frame, byteOffset: X64TrapLayout.cr2, value: 0)
          storeEntryTrapWord(frame, byteOffset: X64TrapLayout.rip, value: interrupted)
          storeEntryTrapWord(frame, byteOffset: X64TrapLayout.fromUser, value: 1)
          storeEntryTrapWord(frame, byteOffset: X64TrapLayout.xfdError, value: 0)
          var registers = [UInt64](repeating: 0, count: ExceptionRegisterSnapshotShape.wordCount(for: .x64))
          var backtrace = [UInt64](repeating: 0, count: 4)
          let outcome = registers.withUnsafeMutableBufferPointer { registerStorage in
            backtrace.withUnsafeMutableBufferPointer { backtraceStorage in
              registry.deliverX64Trap(
                vector: UInt64(X64ExceptionVector.invalidOpcode.rawValue),
                errorCode: 0,
                faultAddress: 0,
                instructionPointer: interrupted,
                fromUser: true,
                copyFaults: .empty,
                directFaultingAddress: interrupted,
                lifecycle: &lifecycle,
                faulting: lifecycle.mainThread,
                frame: UnsafeRawBufferPointer(frame),
                x64FSBase: 0x40_0000,
                registerStorage: registerStorage,
                backtraceStorage: backtraceStorage,
                jobs: &jobs,
                systemCrashHandler: nil,
                threadKoid: 42,
                processKoid: bound.koid,
                resources: entryTrapResources(),
                readWord: { _ in nil },
                handlePageFault: { _ in .waitForMemory },
                deliver: { _, _, _ in .resumeThread },
                recordExceptionCrashReport: { _ in false },
                extendedVectorScheduler: { _, _ in .refused },
                recordBackingCrashReport: { _ in false })
            }
          }
          XCTAssertEqual(outcome, .imageAssociationUnavailable)
        }
      }
    }
  }

  func testRv64DeadGenerationFailsClosedAsCompositionEvidence() throws {
    let fixture = AdmissionFixture(footprintLimit: 1 << 20, pressureCapacity: 2)
    try fixture.withRegistry { registry in
      guard let bound = bindEntryImage(fixture: fixture, registry: &registry) else { return }
      XCTAssertTrue(registry.terminated(bound.token))
      try withProjectionLifecycle { lifecycle, jobs in
        guard case .started = lifecycle.startThread(lifecycle.mainThread) else {
          XCTFail("main thread did not start")
          return
        }
        XCTAssertTrue(lifecycle.setThreadExceptionChannel(of: lifecycle.mainThread, to: 10))
        withEntryTrapFrame(
          byteCount: Rv64TrapLayout.allocationSize, alignment: Rv64TrapLayout.alignment
        ) { frame in
          let interrupted = bound.base + 0x10
          storeEntryTrapWord(
            frame, byteOffset: Rv64TrapLayout.scause, value: RvTrapCause.breakpoint.rawValue)
          storeEntryTrapWord(frame, byteOffset: Rv64TrapLayout.stval, value: 0)
          storeEntryTrapWord(frame, byteOffset: Rv64TrapLayout.sepc, value: interrupted)
          storeEntryTrapWord(frame, byteOffset: Rv64TrapLayout.fromUser, value: 1)
          var registers = [UInt64](repeating: 0, count: ExceptionRegisterSnapshotShape.wordCount(for: .rv64))
          var backtrace = [UInt64](repeating: 0, count: 4)
          let outcome = registers.withUnsafeMutableBufferPointer { registerStorage in
            backtrace.withUnsafeMutableBufferPointer { backtraceStorage in
              registry.deliverRv64Trap(
                cause: .breakpoint,
                trapValue: 0,
                exceptionPC: interrupted,
                fromUser: true,
                copyFaults: .empty,
                leaf: nil,
                directFaultingAddress: interrupted,
                lifecycle: &lifecycle,
                faulting: lifecycle.mainThread,
                frame: UnsafeRawBufferPointer(frame),
                registerStorage: registerStorage,
                backtraceStorage: backtraceStorage,
                jobs: &jobs,
                systemCrashHandler: nil,
                threadKoid: 42,
                processKoid: bound.koid,
                resources: entryTrapResources(),
                readWord: { _ in nil },
                handlePageFault: { _ in .waitForMemory },
                deliver: { _, _, _ in .resumeThread },
                recordExceptionCrashReport: { _ in false },
                recordBackingCrashReport: { _ in false })
            }
          }
          XCTAssertEqual(outcome, .imageAssociationUnavailable)
        }
      }
    }
  }
}
