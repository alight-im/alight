import TarwinArchAarch64
import TarwinArchRv64
import TarwinArchX64
import TarwinTaskCore
import XCTest

@testable import TarwinTaskLifecycle

private func withFrame<T>(
  byteCount: Int,
  _ body: (UnsafeMutableRawBufferPointer) throws -> T
) rethrows -> T {
  let storage = UnsafeMutableRawPointer.allocate(byteCount: byteCount, alignment: 64)
  defer { storage.deallocate() }
  storage.initializeMemory(as: UInt8.self, repeating: 0, count: byteCount)
  return try body(UnsafeMutableRawBufferPointer(start: storage, count: byteCount))
}

private func store(_ frame: UnsafeMutableRawBufferPointer, byteOffset: Int, value: UInt64) {
  frame.storeBytes(of: value, toByteOffset: byteOffset, as: UInt64.self)
}

private enum ProjectionLifecycleFixtureFailure: Error {
  case construction
}

private func projectionKey(_ low: UInt64) -> ProcessKey128 {
  ProcessKey128(low: low, high: low + 1)
}

private func projectionLaunch() -> ProcessLaunchContract {
  ProcessLaunchContract(
    isa: .aarch64,
    identity: ProcessIdentity(
      application: 3, process: 44, team: 5, signingSource: .tessera, developerMode: false,
      isMain: false),
    entitlements: 0, entitlementCeiling: 0,
    keys: ProcessKeySet(
      ia: projectionKey(101), ib: projectionKey(201), da: projectionKey(301),
      db: projectionKey(401), ga: projectionKey(501)),
    memoryTagging: .disabled,
    machineMemoryTaggingPresent: false, memoryTaggingSubject: .application, vscale: 0,
    shadowStackConfiguration: ProcessShadowStackConfiguration(
      isa: .aarch64, hardwareShadowStackPresent: true)!,
    syscallRange: SyscallRange(lowerBound: 0x1000, upperBound: 0x2000)!,
    bootstrapChannel: 9, startupHandles: 0, launchResource: 10,
    addressSpace: 11, handleTable: 12, processHandle: 13, launcherChannel: 14)!
}

func projectionThread() -> ThreadCreateContract {
  let isa = TaskISA.aarch64
  let page = isa.pageSize
  let base = page * 48
  let stackBytes = page * 8
  let top = base + stackBytes
  let shadow = ThreadCreateContract.requiredShadowStackBytes(forStack: stackBytes, isa: isa)!
  return ThreadCreateContract(
    isa: isa, entry: 0x1100, argument: 0, stackPointer: top,
    tcb: 0x40_0000,
    userStackBase: base, userStackBytes: stackBytes, userGuardBytes: 64 * 1024,
    userGuardBelow: true, shadowStackBytes: shadow, shadowGuardBelow: true,
    shadowGuardAbove: true, userShadowStackPrivate: true,
    kernelStackBytes: ThreadCreateContract.requiredKernelStackBytes(for: isa),
    kernelGuardBelow: true, kernelShadowStackBytes: page)!
}

private func projectionPolicy() -> JobPolicy {
  JobPolicy(
    memoryLimit: .max, jetsamBand: 0, qosCeiling: 5,
    cpuLimitPpb: 1_000_000_000, cpuWindowNS: 1_000_000,
    ioCeiling: .max, maximumProcesses: 64,
    maximumThreadsPerProcess: 64, maximumHandlesPerProcess: 1_024,
    entitlementCeiling: .max, killOnClose: false)!
}

private func projectionResources() -> ProcessResourceSummary {
  ProcessResourceSummary(
    handlesToClose: 3, memoryBytesToRelease: 128 * 1024,
    observersToNotify: 2, job: 2)!
}

func withProjectionLifecycle<T>(
  _ body: (inout ProcessExecutionLifecycle, inout JobTable) throws -> T
) throws -> T {
  var threadStorage = [ThreadExecutionSlot](repeating: ThreadExecutionSlot(), count: 4)
  var jobStorage = [JobSlot](repeating: JobSlot(), count: 4)
  return try jobStorage.withUnsafeMutableBufferPointer { jobBuffer in
    var jobs = JobTable(storage: jobBuffer)
    guard jobs.createRoot(id: 1, policy: projectionPolicy()),
      jobs.createJob(parent: 1, id: 2, policy: projectionPolicy())
    else { throw ProjectionLifecycleFixtureFailure.construction }
    return try threadStorage.withUnsafeMutableBufferPointer { threadBuffer in
      guard var lifecycle = ProcessExecutionLifecycle(
        threadStorage: threadBuffer,
        launch: projectionLaunch(),
        job: 2,
        processObjectKoid: 0x2222,
        jobs: jobs,
        startTime: 0,
        initialResidentBytes: 0,
        initialMappedBytes: 0,
        mainThreadID: 1,
        mainThreadContract: projectionThread(),
        mainThreadRuntime: ThreadRuntimeState(
          isa: .aarch64, tcb: 0x40_0000,
          availableUnits: .architecturallyPossible(for: .aarch64))!)
      else { throw ProjectionLifecycleFixtureFailure.construction }
      return try body(&lifecycle, &jobs)
    }
  }
}

final class LifecycleExceptionRegisterProjectionTests: XCTestCase {
  func testAarch64ProjectionCopiesExactUserControlWords() throws {
    try withFrame(byteCount: ArmTrapLayout.allocationSize) { frame in
      for index in 0..<31 { store(frame, byteOffset: index * 8, value: 0x1000 + UInt64(index)) }
      store(frame, byteOffset: ArmTrapLayout.sp, value: 0x5a)
      store(frame, byteOffset: ArmTrapLayout.elr, value: 0xe1c)
      store(frame, byteOffset: ArmTrapLayout.spsr, value: 0x5958)
      store(frame, byteOffset: ArmTrapLayout.esr, value: 0xe58)
      store(frame, byteOffset: ArmTrapLayout.tpidr, value: 0x71d)
      store(frame, byteOffset: ArmTrapLayout.fpcr, value: 0xf9c)
      store(frame, byteOffset: ArmTrapLayout.fpsr, value: 0xf58)
      store(frame, byteOffset: ArmTrapLayout.userGCSPointer, value: 0x9c5)
      store(frame, byteOffset: ArmTrapLayout.kernelGCSPointer, value: 0xbad)
      store(frame, byteOffset: ArmTrapLayout.userPermissionOverlay, value: 0x902)

      var output = [UInt64](repeating: 0xa5, count: ExceptionRegisterSnapshotShape.wordCount(for: .aarch64))
      let copied = output.withUnsafeMutableBufferPointer { registers in
        frame.baseAddress.map { _ in
          LifecycleExceptionRegisterProjection.project(
            isa: .aarch64, frame: UnsafeRawBufferPointer(frame), into: registers)
        } ?? false
      }
      XCTAssertTrue(copied)
      XCTAssertEqual(output[0], 0x1000)
      XCTAssertEqual(output[29], 0x1000 + 29)
      XCTAssertEqual(output[30], 0x1000 + 30)
      XCTAssertEqual(output[31], 0x5a)
      XCTAssertEqual(output[32], 0xe1c)
      XCTAssertEqual(output[33], 0x5958)
      XCTAssertEqual(output[34], 0xe58)
      XCTAssertEqual(output[35], 0x71d)
      XCTAssertEqual(output[36], 0xf9c)
      XCTAssertEqual(output[37], 0xf58)
      XCTAssertEqual(output[38], 0x9c5)
      XCTAssertEqual(output[39], 0x902)
      XCTAssertFalse(output.contains(0xbad))
    }
  }

  func testX64ProjectionJoinsFrameAndExactFSBaseEvidence() throws {
    try withFrame(byteCount: X64TrapLayout.allocationSize) { frame in
      for index in 0..<16 { store(frame, byteOffset: index * 8, value: 0x2000 + UInt64(index)) }
      store(frame, byteOffset: X64TrapLayout.rip, value: 0x219)
      store(frame, byteOffset: X64TrapLayout.rflags, value: 0x202)
      store(frame, byteOffset: X64TrapLayout.cs, value: 0x33)
      store(frame, byteOffset: X64TrapLayout.ss, value: 0x2b)
      store(frame, byteOffset: X64TrapLayout.error, value: 0xe)
      store(frame, byteOffset: X64TrapLayout.vector, value: 14)
      store(frame, byteOffset: X64TrapLayout.cr2, value: 0xc2)
      store(frame, byteOffset: X64TrapLayout.userCET, value: 0xce7)
      store(frame, byteOffset: X64TrapLayout.userSSP, value: 0x5550)
      store(frame, byteOffset: X64TrapLayout.xfdError, value: 0xafd)

      var output = [UInt64](repeating: 0, count: ExceptionRegisterSnapshotShape.wordCount(for: .x64))
      let copied = output.withUnsafeMutableBufferPointer { registers in
        LifecycleExceptionRegisterProjection.project(
          isa: .x64, frame: UnsafeRawBufferPointer(frame), x64FSBase: 0xf5babe,
          into: registers)
      }
      XCTAssertTrue(copied)
      XCTAssertEqual(output[6], 0x2006)
      XCTAssertEqual(output[16], 0x219)
      XCTAssertEqual(output[17], 0x202)
      XCTAssertEqual(output[18], 0x33)
      XCTAssertEqual(output[19], 0x2b)
      XCTAssertEqual(output[20], 0xe)
      XCTAssertEqual(output[21], 14)
      XCTAssertEqual(output[22], 0xc2)
      XCTAssertEqual(output[23], 0xce7)
      XCTAssertEqual(output[24], 0x5550)
      XCTAssertEqual(output[25], 0xafd)
      XCTAssertEqual(output[26], 0xf5babe)

      let snapshot = output.withUnsafeMutableBufferPointer { registers in
        LifecycleExceptionRegisterProjection.snapshot(
          isa: .x64, frame: UnsafeRawBufferPointer(frame), x64FSBase: 0xf5babe,
          using: registers)
      }
      XCTAssertEqual(snapshot?.framePointer, 0x2006)
      XCTAssertEqual(snapshot?.interruptedPC, 0x219)
      XCTAssertEqual(snapshot?.threadPointer, 0xf5babe)
      XCTAssertEqual(snapshot?.userShadowStackPointer, 0x5550)
    }
  }

  func testRv64ProjectionCopiesIntegerAndControlWordsWithoutFloatingPointGap() throws {
    try withFrame(byteCount: Rv64TrapLayout.allocationSize) { frame in
      for index in 0..<31 { store(frame, byteOffset: index * 8, value: 0x3000 + UInt64(index)) }
      store(frame, byteOffset: Rv64TrapLayout.sepc, value: 0x3e9c)
      store(frame, byteOffset: Rv64TrapLayout.sstatus, value: 0x57a7)
      store(frame, byteOffset: Rv64TrapLayout.scause, value: 0x5ca)
      store(frame, byteOffset: Rv64TrapLayout.stval, value: 0x57af)
      store(frame, byteOffset: Rv64TrapLayout.fcsr, value: 0xfc5)
      store(frame, byteOffset: Rv64TrapLayout.userSSP, value: 0x555)

      var output = [UInt64](repeating: 0, count: ExceptionRegisterSnapshotShape.wordCount(for: .rv64))
      let copied = output.withUnsafeMutableBufferPointer { registers in
        LifecycleExceptionRegisterProjection.project(
          isa: .rv64, frame: UnsafeRawBufferPointer(frame), into: registers)
      }
      XCTAssertTrue(copied)
      XCTAssertEqual(output[3], 0x3003) // x4/tp; x1 is word zero
      XCTAssertEqual(output[7], 0x3007) // x8/s0
      XCTAssertEqual(output[30], 0x3000 + 30)
      XCTAssertEqual(output[31], 0x3e9c)
      XCTAssertEqual(output[32], 0x57a7)
      XCTAssertEqual(output[33], 0x5ca)
      XCTAssertEqual(output[34], 0x57af)
      XCTAssertEqual(output[35], 0xfc5)
      XCTAssertEqual(output[36], 0x555)
    }
  }

  func testCaptureCompositionDerivesTrapScalarsFromProjectedRegisters() throws {
    try withFrame(byteCount: ArmTrapLayout.allocationSize) { frame in
      store(frame, byteOffset: 29 * 8, value: 0x8000)
      store(frame, byteOffset: ArmTrapLayout.elr, value: 0x1100)
      store(frame, byteOffset: ArmTrapLayout.tpidr, value: 0x9000)
      var registers = [UInt64](repeating: 0, count: ExceptionRegisterSnapshotShape.wordCount(for: .aarch64))
      var backtrace = [UInt64](repeating: 0, count: 4)
      let memory: [UInt64: UInt64] = [0x8000: 0, 0x8008: 0x1abc]
      let result = registers.withUnsafeMutableBufferPointer { registerStorage in
        backtrace.withUnsafeMutableBufferPointer { backtraceStorage in
          LifecycleExceptionRegisterProjection.capture(
            isa: .aarch64,
            kind: .tagCheck,
            faultingAddress: 0xdead,
            frame: UnsafeRawBufferPointer(frame),
            admittedThreadPointer: 0x9000,
            registerStorage: registerStorage,
            backtraceStorage: backtraceStorage,
            readWord: { memory[$0] })
        }
      }
      XCTAssertEqual(result?.backtraceCapture.frameCount, 2)
      XCTAssertEqual(result?.backtraceCapture.termination, .zeroFramePointer)
      if let message = result?.message {
        XCTAssertEqual(Array(message.backtrace), [0x1100, 0x1abc])
        XCTAssertEqual(Array(message.registers)[29], 0x8000)
      } else {
        XCTFail("projected exception evidence did not produce a message")
      }
    }
  }

  func testCaptureAndDeliverRoutesProjectedEvidenceThroughOwningLifecycle() throws {
    try withProjectionLifecycle { lifecycle, jobs in
      guard case .started = lifecycle.startThread(lifecycle.mainThread) else {
        XCTFail("main thread did not start")
        return
      }
      XCTAssertTrue(lifecycle.setThreadExceptionChannel(of: lifecycle.mainThread, to: 10))
      try withFrame(byteCount: ArmTrapLayout.allocationSize) { frame in
        store(frame, byteOffset: 29 * 8, value: 0x8000)
        store(frame, byteOffset: ArmTrapLayout.elr, value: 0x1100)
        store(frame, byteOffset: ArmTrapLayout.tpidr, value: 0x40_0000)
        var registers = [UInt64](repeating: 0, count: ExceptionRegisterSnapshotShape.wordCount(for: .aarch64))
        var backtrace = [UInt64](repeating: 0, count: 4)
        let memory: [UInt64: UInt64] = [0x8000: 0, 0x8008: 0x1abc]
        var delivered = 0
        let result = registers.withUnsafeMutableBufferPointer { registerStorage in
          backtrace.withUnsafeMutableBufferPointer { backtraceStorage in
            LifecycleExceptionRegisterProjection.captureAndDeliver(
              lifecycle: &lifecycle,
              faulting: lifecycle.mainThread,
              kind: .tagCheck,
              faultingAddress: 0xdead,
              frame: UnsafeRawBufferPointer(frame),
              registerStorage: registerStorage,
              backtraceStorage: backtraceStorage,
              jobs: &jobs,
              systemCrashHandler: nil,
              resources: projectionResources(),
              readWord: { memory[$0] },
              deliver: { channel, message in
                delivered += 1
                XCTAssertEqual(channel, 10)
                XCTAssertEqual(message.registers[32], 0x1100)
                XCTAssertEqual(Array(message.backtrace), [0x1100, 0x1abc])
                return .resumeThread
              },
              recordCrashReport: { _ in false })
          }
        }
        XCTAssertEqual(result.outcome, .threadResumed(channel: 10))
        XCTAssertEqual(result.backtraceCapture.frameCount, 2)
        XCTAssertEqual(delivered, 1)
      }
    }
  }

  func testCaptureAndDeliverDoesNotProjectEvidenceForAnInvalidToken() throws {
    try withProjectionLifecycle { lifecycle, jobs in
      try withFrame(byteCount: X64TrapLayout.allocationSize) { frame in
        var registers = [UInt64](repeating: 0xa5, count: ExceptionRegisterSnapshotShape.wordCount(for: .x64))
        var backtrace = [UInt64](repeating: 0, count: 2)
        var reads = 0
        let bogus = try XCTUnwrap(ThreadExecutionToken(id: 999, generation: 1))
        let result = registers.withUnsafeMutableBufferPointer { registerStorage in
          backtrace.withUnsafeMutableBufferPointer { backtraceStorage in
            LifecycleExceptionRegisterProjection.captureAndDeliver(
              lifecycle: &lifecycle,
              faulting: bogus,
              kind: .breakpoint,
              faultingAddress: 0,
              frame: UnsafeRawBufferPointer(frame),
              x64FSBase: 0,
              registerStorage: registerStorage,
              backtraceStorage: backtraceStorage,
              jobs: &jobs,
              systemCrashHandler: nil,
              resources: projectionResources(),
              readWord: { _ in
                reads += 1
                return nil
              },
              deliver: { _, _ in .resumeThread },
              recordCrashReport: { _ in false })
          }
        }
        XCTAssertEqual(result.outcome, .invalidToken)
        XCTAssertEqual(result.backtraceCapture.termination, .captureNotAttempted)
        XCTAssertEqual(reads, 0)
        XCTAssertTrue(registers.allSatisfy { $0 == 0xa5 })
      }
    }
  }

  func testMalformedCaptureProjectionDoesNotReadUserMemory() throws {
    try withFrame(byteCount: X64TrapLayout.allocationSize) { frame in
      var registers = [UInt64](repeating: 0, count: ExceptionRegisterSnapshotShape.wordCount(for: .x64))
      var backtrace = [UInt64](repeating: 0, count: 2)
      var reads = 0
      let result = registers.withUnsafeMutableBufferPointer { registerStorage in
        backtrace.withUnsafeMutableBufferPointer { backtraceStorage in
          LifecycleExceptionRegisterProjection.capture(
            isa: .x64,
            kind: .breakpoint,
            faultingAddress: 0,
            frame: UnsafeRawBufferPointer(frame),
            x64FSBase: 0,
            admittedThreadPointer: 1,
            registerStorage: registerStorage,
            backtraceStorage: backtraceStorage,
            readWord: { address in
              reads += 1
              return nil
            })
        }
      }
      XCTAssertNil(result)
      XCTAssertEqual(reads, 0)
    }
  }

  func testCaptureRejectsMismatchedThreadEvidenceWithoutOutputOrReads() throws {
    try withFrame(byteCount: ArmTrapLayout.allocationSize) { frame in
      store(frame, byteOffset: ArmTrapLayout.tpidr, value: 0x9000)
      var registers = [UInt64](repeating: 0xa5, count: ExceptionRegisterSnapshotShape.wordCount(for: .aarch64))
      var backtrace = [UInt64](repeating: 0, count: 2)
      var reads = 0
      let result = registers.withUnsafeMutableBufferPointer { registerStorage in
        backtrace.withUnsafeMutableBufferPointer { backtraceStorage in
          LifecycleExceptionRegisterProjection.capture(
            isa: .aarch64,
            kind: .tagCheck,
            faultingAddress: 0,
            frame: UnsafeRawBufferPointer(frame),
            admittedThreadPointer: 0x9001,
            registerStorage: registerStorage,
            backtraceStorage: backtraceStorage,
            readWord: { _ in
              reads += 1
              return nil
            })
        }
      }
      XCTAssertNil(result)
      XCTAssertEqual(reads, 0)
      XCTAssertTrue(registers.allSatisfy { $0 == 0xa5 })
    }
  }

  func testProjectionCostStaysFixedAtMaximumCanonicalShape() throws {
    try withFrame(byteCount: ArmTrapLayout.allocationSize) { frame in
      for index in 0..<ArmTrapLayout.allocationSize / 8 {
        store(frame, byteOffset: index * 8, value: UInt64(index) ^ 0x5a5a)
      }
      var output = [UInt64](repeating: 0, count: ExceptionRegisterSnapshotShape.wordCount(for: .aarch64))
      measureKernelOperations {
        for iteration in 0..<2_048 {
          let copied = output.withUnsafeMutableBufferPointer { registers in
            LifecycleExceptionRegisterProjection.project(
              isa: .aarch64, frame: UnsafeRawBufferPointer(frame), into: registers)
          }
          XCTAssertTrue(copied)
          XCTAssertEqual(output[0], UInt64(0) ^ 0x5a5a)
          XCTAssertEqual(output[39], UInt64(ArmTrapLayout.userPermissionOverlay / 8) ^ 0x5a5a)
          if iteration == 2_047 { XCTAssertEqual(output.count, 40) }
        }
      }
    }
  }

  func testMalformedProjectionInputsWriteNothing() throws {
    try withFrame(byteCount: X64TrapLayout.allocationSize + 8) { frame in
      store(frame, byteOffset: X64TrapLayout.rip, value: 0x1234)
      var output = [UInt64](repeating: 0xa5, count: ExceptionRegisterSnapshotShape.wordCount(for: .x64))
      let missingFS = output.withUnsafeMutableBufferPointer { registers in
        LifecycleExceptionRegisterProjection.project(
          isa: .x64, frame: UnsafeRawBufferPointer(frame), x64FSBase: 0, into: registers)
      }
      XCTAssertFalse(missingFS)
      XCTAssertTrue(output.allSatisfy { $0 == 0xa5 })

      var shortOutput = [UInt64](repeating: 0xa5, count: output.count - 1)
      let wrongCount = shortOutput.withUnsafeMutableBufferPointer { registers in
        LifecycleExceptionRegisterProjection.project(
          isa: .x64, frame: UnsafeRawBufferPointer(frame), x64FSBase: 1, into: registers)
      }
      XCTAssertFalse(wrongCount)
      XCTAssertTrue(shortOutput.allSatisfy { $0 == 0xa5 })

      let misalignedBase = frame.baseAddress!.advanced(by: 8)
      let misalignedFrame = UnsafeRawBufferPointer(start: misalignedBase, count: frame.count - 8)
      let misaligned = output.withUnsafeMutableBufferPointer { registers in
        LifecycleExceptionRegisterProjection.project(
          isa: .x64, frame: misalignedFrame, x64FSBase: 1, into: registers)
      }
      XCTAssertFalse(misaligned)
      XCTAssertTrue(output.allSatisfy { $0 == 0xa5 })
    }

    try withFrame(byteCount: Rv64TrapLayout.allocationSize) { frame in
      var output = [UInt64](repeating: 0xa5, count: ExceptionRegisterSnapshotShape.wordCount(for: .rv64))
      let shortFrame = UnsafeRawBufferPointer(start: frame.baseAddress, count: frame.count - 8)
      let short = output.withUnsafeMutableBufferPointer { registers in
        LifecycleExceptionRegisterProjection.project(
          isa: .rv64, frame: shortFrame, into: registers)
      }
      XCTAssertFalse(short)
      XCTAssertTrue(output.allSatisfy { $0 == 0xa5 })
    }
  }
}

extension LifecycleExceptionRegisterProjectionTests {
  func testCaptureAndDeliverLanesRoutesProjectedEvidenceWithExactLaneFacts() throws {
    try withProjectionLifecycle { lifecycle, jobs in
      guard case .started = lifecycle.startThread(lifecycle.mainThread) else {
        XCTFail("main thread did not start")
        return
      }
      XCTAssertTrue(lifecycle.setThreadExceptionChannel(of: lifecycle.mainThread, to: 10))
      try withFrame(byteCount: ArmTrapLayout.allocationSize) { frame in
        store(frame, byteOffset: 29 * 8, value: 0x8000)
        store(frame, byteOffset: ArmTrapLayout.elr, value: 0x1100)
        store(frame, byteOffset: ArmTrapLayout.tpidr, value: 0x40_0000)
        var registers = [UInt64](repeating: 0, count: ExceptionRegisterSnapshotShape.wordCount(for: .aarch64))
        var backtrace = [UInt64](repeating: 0, count: 4)
        let memory: [UInt64: UInt64] = [0x8000: 0, 0x8008: 0x1abc]
        var delivered: [(UInt64, ExceptionOfferLane)] = []
        let result = registers.withUnsafeMutableBufferPointer { registerStorage in
          backtrace.withUnsafeMutableBufferPointer { backtraceStorage in
            LifecycleExceptionRegisterProjection.captureAndDeliverLanes(
              lifecycle: &lifecycle,
              faulting: lifecycle.mainThread,
              kind: .tagCheck,
              faultingAddress: 0xdead,
              frame: UnsafeRawBufferPointer(frame),
              registerStorage: registerStorage,
              backtraceStorage: backtraceStorage,
              jobs: &jobs,
              systemCrashHandler: nil,
              threadKoid: 0x1111,
              processKoid: 0x2222,
              resources: projectionResources(),
              readWord: { memory[$0] },
              deliver: { channel, lane, message in
                delivered.append((channel, lane))
                XCTAssertEqual(channel, 10)
                XCTAssertEqual(message.registers[32], 0x1100)
                return .resumeThread
              },
              recordCrashReport: { _ in false })
          }
        }
        XCTAssertEqual(result.outcome, .threadResumed(channel: 10))
        XCTAssertEqual(result.backtraceCapture.frameCount, 2)
        XCTAssertEqual(delivered.count, 1)
        XCTAssertEqual(delivered.first?.0, 10)
        XCTAssertEqual(delivered.first?.1, .thread(threadKoid: 0x1111))
      }
    }
  }
}
