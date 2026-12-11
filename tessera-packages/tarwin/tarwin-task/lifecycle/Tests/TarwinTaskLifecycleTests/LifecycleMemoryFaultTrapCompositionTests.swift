import TarwinArchAarch64
import TarwinArchX64
import TarwinMM
import TarwinTaskCore
import XCTest

@testable import TarwinTaskLifecycle

private func trapFault(
  address: UInt64 = 0x6000,
  access: PageFaultAccess = .write,
  origin: PageFaultOrigin = .user,
  cause: PageFaultCause = .permission,
  shadowStackAccess: Bool = false,
  copyFixup: UInt64 = 0,
  protectionKeyDenied: Bool = false
) -> LifecycleMemoryFaultTranslation.Fault? {
  LifecycleMemoryFaultTranslation.Fault(
    pageFault: PageFault(address: address, access: access, origin: origin, cause: cause),
    shadowStackAccess: shadowStackAccess,
    copyFixup: copyFixup,
    protectionKeyDenied: protectionKeyDenied)
}

private func trapResources() -> ProcessResourceSummary {
  ProcessResourceSummary(
    handlesToClose: 3, memoryBytesToRelease: 128 * 1024,
    observersToNotify: 2, job: 2)!
}

private func withTrapFrame<T>(
  byteCount: Int,
  _ body: (UnsafeMutableRawBufferPointer) throws -> T
) rethrows -> T {
  let storage = UnsafeMutableRawPointer.allocate(byteCount: byteCount, alignment: 64)
  defer { storage.deallocate() }
  storage.initializeMemory(as: UInt8.self, repeating: 0, count: byteCount)
  return try body(UnsafeMutableRawBufferPointer(start: storage, count: byteCount))
}

private func storeTrapWord(
  _ frame: UnsafeMutableRawBufferPointer,
  byteOffset: Int,
  value: UInt64
) {
  frame.storeBytes(of: value, toByteOffset: byteOffset, as: UInt64.self)
}

final class LifecycleMemoryFaultTrapCompositionTests: XCTestCase {
  func testProtectionKeyTerminalResolutionBypassesDemandPaging() throws {
    try withProjectionLifecycle { lifecycle, _ in
      let fault = try XCTUnwrap(trapFault(protectionKeyDenied: true))
      var ownerCalls = 0
      let decision = LifecycleMemoryFaultTrapComposition.resolve(
        fault: fault,
        faulting: lifecycle.mainThread,
        lifecycle: lifecycle,
        handlePageFault: { _ in
          ownerCalls += 1
          return .waitForMemory
        })
      XCTAssertEqual(decision, .synchronousFault(.permission))
      XCTAssertEqual(ownerCalls, 0)

      let copyFault = try XCTUnwrap(
        trapFault(
          access: .read, origin: .kernelUserCopy,
          copyFixup: 0xffff_8000_2000, protectionKeyDenied: true))
      let copyDecision = LifecycleMemoryFaultTrapComposition.resolve(
        fault: copyFault,
        faulting: lifecycle.mainThread,
        lifecycle: lifecycle,
        handlePageFault: { _ in
          ownerCalls += 1
          return .waitForMemory
        })
      XCTAssertEqual(
        copyDecision,
        .copyFault(
          resumePC: 0xffff_8000_2000,
          exception: PageFaultException(kind: .permission, address: 0x6000)))
      XCTAssertEqual(ownerCalls, 0)
    }
  }

  func testNonCaptureMemoryOutcomesReturnBeforeTrapProjection() throws {
    try withProjectionLifecycle { lifecycle, jobs in
      let fault = try XCTUnwrap(trapFault(cause: .translation))
      var registers = [UInt64](repeating: 0xa5, count: ExceptionRegisterSnapshotShape.wordCount(for: .aarch64))
      var backtrace = [UInt64](repeating: 0, count: 2)
      var reads = 0
      var ownerCalls = 0
      var deliveries = 0
      let result = registers.withUnsafeMutableBufferPointer { registerStorage in
        backtrace.withUnsafeMutableBufferPointer { backtraceStorage in
          LifecycleMemoryFaultTrapComposition.resolveAndDeliver(
            lifecycle: &lifecycle,
            faulting: lifecycle.mainThread,
            fault: fault,
            frame: UnsafeRawBufferPointer(start: nil, count: 0),
            registerStorage: registerStorage,
            backtraceStorage: backtraceStorage,
            jobs: &jobs,
            systemCrashHandler: nil,
            threadKoid: 42,
            processKoid: 43,
            resources: trapResources(),
            readWord: { _ in
              reads += 1
              return nil
            },
            handlePageFault: { input in
              ownerCalls += 1
              XCTAssertEqual(input, fault.pageFault)
              return .waitForMemory
            },
            deliver: { _, _, _ in
              deliveries += 1
              return .resumeThread
            },
            recordExceptionCrashReport: { _ in false },
            recordBackingCrashReport: { _ in false })
        }
      }
      XCTAssertEqual(result, .waitForMemory)
      XCTAssertEqual(ownerCalls, 1)
      XCTAssertEqual(reads, 0)
      XCTAssertEqual(deliveries, 0)
      XCTAssertTrue(registers.allSatisfy { $0 == 0xa5 })
    }
  }

  func testTerminalMemoryExceptionCapturesAndRoutesThroughExceptionLanes() throws {
    try withProjectionLifecycle { lifecycle, jobs in
      guard case .started = lifecycle.startThread(lifecycle.mainThread) else {
        XCTFail("main thread did not start")
        return
      }
      XCTAssertTrue(lifecycle.setThreadExceptionChannel(of: lifecycle.mainThread, to: 10))
      let fault = try XCTUnwrap(trapFault(cause: .translation))
      withTrapFrame(byteCount: ArmTrapLayout.allocationSize) { frame in
        storeTrapWord(frame, byteOffset: 29 * 8, value: 0x8000)
        storeTrapWord(frame, byteOffset: ArmTrapLayout.elr, value: 0x1100)
        storeTrapWord(frame, byteOffset: ArmTrapLayout.tpidr, value: 0x40_0000)
        var registers = [UInt64](repeating: 0, count: ExceptionRegisterSnapshotShape.wordCount(for: .aarch64))
        var backtrace = [UInt64](repeating: 0, count: 4)
        let memory: [UInt64: UInt64] = [0x8000: 0, 0x8008: 0x1abc]
        var deliveries = 0
        let result = registers.withUnsafeMutableBufferPointer { registerStorage in
          backtrace.withUnsafeMutableBufferPointer { backtraceStorage in
            LifecycleMemoryFaultTrapComposition.resolveAndDeliver(
              lifecycle: &lifecycle,
              faulting: lifecycle.mainThread,
              fault: fault,
              frame: UnsafeRawBufferPointer(frame),
              registerStorage: registerStorage,
              backtraceStorage: backtraceStorage,
              jobs: &jobs,
              systemCrashHandler: nil,
              threadKoid: 42,
              processKoid: 43,
              resources: trapResources(),
              readWord: { memory[$0] },
              handlePageFault: { _ in
                .exception(PageFaultException(kind: .permission, address: 0x6000))
              },
              deliver: { channel, lane, message in
                deliveries += 1
                XCTAssertEqual(channel, 10)
                XCTAssertEqual(lane, .thread(threadKoid: 42))
                XCTAssertEqual(message.kind, .permission)
                XCTAssertEqual(message.faultingAddress, 0x6000)
                XCTAssertEqual(message.registers[32], 0x1100)
                XCTAssertEqual(Array(message.backtrace), [0x1100, 0x1abc])
                return .resumeThread
              },
              recordExceptionCrashReport: { _ in false },
              recordBackingCrashReport: { _ in false })
          }
        }
        guard case .exception(let delivery) = result else {
          XCTFail("memory exception did not enter exception delivery")
          return
        }
        XCTAssertEqual(delivery.outcome, .threadResumed(channel: 10))
        XCTAssertEqual(delivery.backtraceCapture.frameCount, 2)
        XCTAssertEqual(delivery.backtraceCapture.termination, .zeroFramePointer)
        XCTAssertEqual(deliveries, 1)
      }
    }
  }

  func testBackingFailureCapturesPublicEvidenceAndTerminatesWithoutExceptionLanes() throws {
    try withProjectionLifecycle { lifecycle, jobs in
      guard case .started = lifecycle.startThread(lifecycle.mainThread) else {
        XCTFail("main thread did not start")
        return
      }
      let fault = try XCTUnwrap(trapFault(cause: .translation))
      withTrapFrame(byteCount: ArmTrapLayout.allocationSize) { frame in
        storeTrapWord(frame, byteOffset: 29 * 8, value: 0x8000)
        storeTrapWord(frame, byteOffset: ArmTrapLayout.elr, value: 0x1100)
        storeTrapWord(frame, byteOffset: ArmTrapLayout.tpidr, value: 0x40_0000)
        var registers = [UInt64](repeating: 0, count: ExceptionRegisterSnapshotShape.wordCount(for: .aarch64))
        var backtrace = [UInt64](repeating: 0, count: 4)
        let memory: [UInt64: UInt64] = [0x8000: 0, 0x8008: 0x1abc]
        var events: [String] = []
        var exceptionDeliveries = 0
        let result = registers.withUnsafeMutableBufferPointer { registerStorage in
          backtrace.withUnsafeMutableBufferPointer { backtraceStorage in
            LifecycleMemoryFaultTrapComposition.resolveAndDeliver(
              lifecycle: &lifecycle,
              faulting: lifecycle.mainThread,
              fault: fault,
              frame: UnsafeRawBufferPointer(frame),
              registerStorage: registerStorage,
              backtraceStorage: backtraceStorage,
              jobs: &jobs,
              systemCrashHandler: nil,
              threadKoid: 42,
              processKoid: 43,
              resources: trapResources(),
              readWord: { memory[$0] },
              handlePageFault: { _ in
                .exception(PageFaultException(kind: .backingFailure, address: 0x6000))
              },
              deliver: { _, _, _ in
                exceptionDeliveries += 1
                return .resumeThread
              },
              recordExceptionCrashReport: { _ in false },
              sendBackingCrashReport: { evidence in
                XCTAssertEqual(evidence.faultingAddress, 0x6000)
                XCTAssertEqual(evidence.registers.isa, .aarch64)
                XCTAssertEqual(evidence.registers.word(at: 32), 0x1100)
                XCTAssertEqual(Array(evidence.backtrace), [0x1100, 0x1abc])
                events.append("send")
              },
              recordBackingCrashReport: { _ in
                events.append("record")
                return true
              },
              alreadyAtSafePoint: { _ in
                events.append("sweep")
                return false
              })
          }
        }
        guard case .backingFailure(let termination, let capture) = result else {
          XCTFail("backing failure did not enter backing termination")
          return
        }
        XCTAssertEqual(capture.frameCount, 2)
        XCTAssertEqual(capture.termination, .zeroFramePointer)
        guard case .processTerminated(let effects, let sweep, let recorded) = termination else {
          XCTFail("backing failure did not terminate the process")
          return
        }
        XCTAssertEqual(effects.reason, .crashed)
        XCTAssertEqual(effects.exitCode, 0)
        XCTAssertTrue(recorded)
        XCTAssertEqual(sweep.visited, 1)
        XCTAssertEqual(sweep.stoppedAtSafePoint, 1)
        XCTAssertEqual(events, ["send", "record"])
        XCTAssertEqual(exceptionDeliveries, 0)
      }
    }
  }


  func testBackingFailureInvalidTokenDoesNotCapture() throws {
    try withProjectionLifecycle { lifecycle, jobs in
      let fault = try XCTUnwrap(trapFault(cause: .translation))
      let bogus = try XCTUnwrap(ThreadExecutionToken(id: 999, generation: 1))
      var registers = [UInt64](repeating: 0xa5, count: ExceptionRegisterSnapshotShape.wordCount(for: .aarch64))
      var backtrace = [UInt64](repeating: 0, count: 2)
      var reads = 0
      let result = registers.withUnsafeMutableBufferPointer { registerStorage in
        backtrace.withUnsafeMutableBufferPointer { backtraceStorage in
          LifecycleMemoryFaultTrapComposition.resolveAndDeliver(
            lifecycle: &lifecycle,
            faulting: bogus,
            fault: fault,
            frame: UnsafeRawBufferPointer(start: nil, count: 0),
            registerStorage: registerStorage,
            backtraceStorage: backtraceStorage,
            jobs: &jobs,
            systemCrashHandler: nil,
            threadKoid: 42,
            processKoid: 43,
            resources: trapResources(),
            readWord: { _ in
              reads += 1
              return nil
            },
            handlePageFault: { _ in
              .exception(PageFaultException(kind: .backingFailure, address: 0x6000))
            },
            deliver: { _, _, _ in .resumeThread },
            recordExceptionCrashReport: { _ in false },
            recordBackingCrashReport: { _ in false })
        }
      }
      XCTAssertEqual(
        result,
        .backingFailure(
          outcome: .invalidToken,
          backtraceCapture: FrameBacktraceCapture(
            frameCount: 0, termination: .captureNotAttempted)))
      XCTAssertEqual(reads, 0)
      XCTAssertTrue(registers.allSatisfy { $0 == 0xa5 })
    }
  }

  func testContradictoryTerminalEvidenceDoesNotCapture() throws {
    try withProjectionLifecycle { lifecycle, jobs in
      let fault = try XCTUnwrap(trapFault(cause: .translation))
      var registers = [UInt64](repeating: 0xa5, count: ExceptionRegisterSnapshotShape.wordCount(for: .aarch64))
      var backtrace = [UInt64](repeating: 0, count: 2)
      var reads = 0
      let result = registers.withUnsafeMutableBufferPointer { registerStorage in
        backtrace.withUnsafeMutableBufferPointer { backtraceStorage in
          LifecycleMemoryFaultTrapComposition.resolveAndDeliver(
            lifecycle: &lifecycle,
            faulting: lifecycle.mainThread,
            fault: fault,
            frame: UnsafeRawBufferPointer(start: nil, count: 0),
            registerStorage: registerStorage,
            backtraceStorage: backtraceStorage,
            jobs: &jobs,
            systemCrashHandler: nil,
            threadKoid: 42,
            processKoid: 43,
            resources: trapResources(),
            readWord: { _ in
              reads += 1
              return nil
            },
            handlePageFault: { _ in
              // The memory owner's exact terminal address evidence is
              // contradictory with the faulting address it resolved.
              .exception(PageFaultException(kind: .permission, address: 0x7000))
            },
            deliver: { _, _, _ in .resumeThread },
            recordExceptionCrashReport: { _ in false },
            recordBackingCrashReport: { _ in false })
        }
      }
      XCTAssertEqual(result, .invalidMachineEvidence)
      XCTAssertEqual(reads, 0)
      XCTAssertTrue(registers.allSatisfy { $0 == 0xa5 })
    }
  }
}


final class LifecycleUserExceptionTrapCompositionTests: XCTestCase {
  func testDirectSynchronousFaultCapturesAndRoutesWithoutMemoryOwner() throws {
    try withProjectionLifecycle { lifecycle, jobs in
      guard case .started = lifecycle.startThread(lifecycle.mainThread) else {
        XCTFail("main thread did not start")
        return
      }
      XCTAssertTrue(lifecycle.setThreadExceptionChannel(of: lifecycle.mainThread, to: 10))
      withTrapFrame(byteCount: ArmTrapLayout.allocationSize) { frame in
        storeTrapWord(frame, byteOffset: 29 * 8, value: 0x8000)
        storeTrapWord(frame, byteOffset: ArmTrapLayout.elr, value: 0x1100)
        storeTrapWord(frame, byteOffset: ArmTrapLayout.tpidr, value: 0x40_0000)
        var registers = [UInt64](repeating: 0, count: ExceptionRegisterSnapshotShape.wordCount(for: .aarch64))
        var backtrace = [UInt64](repeating: 0, count: 4)
        let memory: [UInt64: UInt64] = [0x8000: 0, 0x8008: 0x1abc]
        var ownerCalls = 0
        var deliveries = 0
        let result = registers.withUnsafeMutableBufferPointer { registerStorage in
          backtrace.withUnsafeMutableBufferPointer { backtraceStorage in
            LifecycleUserExceptionTrapComposition.deliver(
              lifecycle: &lifecycle,
              faulting: lifecycle.mainThread,
              decision: .synchronousFault(.breakpoint),
              memoryFault: nil,
              faultingAddress: 0x1100,
              frame: UnsafeRawBufferPointer(frame),
              registerStorage: registerStorage,
              backtraceStorage: backtraceStorage,
              jobs: &jobs,
              systemCrashHandler: nil,
              threadKoid: 42,
              processKoid: 43,
              resources: trapResources(),
              readWord: { memory[$0] },
              handlePageFault: { _ in
                ownerCalls += 1
                return .waitForMemory
              },
              deliver: { channel, lane, message in
                deliveries += 1
                XCTAssertEqual(channel, 10)
                XCTAssertEqual(lane, .thread(threadKoid: 42))
                XCTAssertEqual(message.kind, .breakpoint)
                XCTAssertEqual(message.faultingAddress, 0x1100)
                XCTAssertEqual(Array(message.backtrace), [0x1100, 0x1abc])
                return .resumeThread
              },
              recordExceptionCrashReport: { _ in false },
              recordBackingCrashReport: { _ in false })
          }
        }
        guard case .synchronousFault(let delivery) = result else {
          XCTFail("direct synchronous fault did not enter exception delivery")
          return
        }
        XCTAssertEqual(delivery.outcome, .threadResumed(channel: 10))
        XCTAssertEqual(delivery.backtraceCapture.frameCount, 2)
        XCTAssertEqual(ownerCalls, 0)
        XCTAssertEqual(deliveries, 1)
      }
    }
  }

  func testMemoryOwnerRequiredDelegatesValidatedFaultToMemoryComposition() throws {
    try withProjectionLifecycle { lifecycle, jobs in
      let fault = try XCTUnwrap(trapFault(cause: .translation))
      var registers = [UInt64](repeating: 0, count: ExceptionRegisterSnapshotShape.wordCount(for: .aarch64))
      var backtrace = [UInt64](repeating: 0, count: 2)
      var ownerCalls = 0
      let result = registers.withUnsafeMutableBufferPointer { registerStorage in
        backtrace.withUnsafeMutableBufferPointer { backtraceStorage in
          LifecycleUserExceptionTrapComposition.deliver(
            lifecycle: &lifecycle,
            faulting: lifecycle.mainThread,
            decision: .memoryOwnerRequired,
            memoryFault: fault,
            faultingAddress: 0,
            frame: UnsafeRawBufferPointer(start: nil, count: 0),
            registerStorage: registerStorage,
            backtraceStorage: backtraceStorage,
            jobs: &jobs,
            systemCrashHandler: nil,
            threadKoid: 42,
            processKoid: 43,
            resources: trapResources(),
            readWord: { _ in nil },
            handlePageFault: { input in
              ownerCalls += 1
              XCTAssertEqual(input, fault.pageFault)
              return .waitForMemory
            },
            deliver: { _, _, _ in .resumeThread },
            recordExceptionCrashReport: { _ in false },
            recordBackingCrashReport: { _ in false })
        }
      }
      XCTAssertEqual(result, .memoryFault(.waitForMemory))
      XCTAssertEqual(ownerCalls, 1)
    }
  }

  func testContradictoryOrMissingMemoryEvidenceFailsBeforeCaptureAndOwner() throws {
    try withProjectionLifecycle { lifecycle, jobs in
      let fault = try XCTUnwrap(trapFault())
      var registers = [UInt64](repeating: 0xa5, count: ExceptionRegisterSnapshotShape.wordCount(for: .aarch64))
      var backtrace = [UInt64](repeating: 0, count: 2)
      var reads = 0
      var ownerCalls = 0
      func run(
        decision: LifecycleUserExceptionProjection.Decision,
        memoryFault: LifecycleMemoryFaultTranslation.Fault?
      ) -> LifecycleUserExceptionTrapComposition.Outcome {
        registers.withUnsafeMutableBufferPointer { registerStorage in
          backtrace.withUnsafeMutableBufferPointer { backtraceStorage in
            LifecycleUserExceptionTrapComposition.deliver(
              lifecycle: &lifecycle,
              faulting: lifecycle.mainThread,
              decision: decision,
              memoryFault: memoryFault,
              faultingAddress: 0,
              frame: UnsafeRawBufferPointer(start: nil, count: 0),
              registerStorage: registerStorage,
              backtraceStorage: backtraceStorage,
              jobs: &jobs,
              systemCrashHandler: nil,
              threadKoid: 42,
              processKoid: 43,
              resources: trapResources(),
              readWord: { _ in
                reads += 1
                return nil
              },
              handlePageFault: { _ in
                ownerCalls += 1
                return .waitForMemory
              },
              deliver: { _, _, _ in .resumeThread },
              recordExceptionCrashReport: { _ in false },
              recordBackingCrashReport: { _ in false })
          }
        }
      }
      XCTAssertEqual(run(decision: .memoryOwnerRequired, memoryFault: nil), .invalidMachineEvidence)
      XCTAssertEqual(
        run(decision: .synchronousFault(.breakpoint), memoryFault: fault),
        .invalidMachineEvidence)
      XCTAssertEqual(reads, 0)
      XCTAssertEqual(ownerCalls, 0)
      XCTAssertTrue(registers.allSatisfy { $0 == 0xa5 })
    }
  }
}

final class LifecyclePublicCrashRegisterCollectionTests: XCTestCase {
  func testX64VectorReordersTrapFrameAndCopiesExplicitPublicState() throws {
    try withTrapFrame(byteCount: X64TrapLayout.allocationSize) { frame in
      let general: [(Int, UInt64)] = [
        (X64TrapLayout.rax, 0xa0), (X64TrapLayout.rbx, 0xb0),
        (X64TrapLayout.rcx, 0xc0), (X64TrapLayout.rdx, 0xd0),
        (X64TrapLayout.rsi, 0x510), (X64TrapLayout.rdi, 0xd10),
        (X64TrapLayout.rbp, 0xbb), (X64TrapLayout.rsp, 0x550),
        (X64TrapLayout.r8, 0x88), (X64TrapLayout.r9, 0x99),
        (X64TrapLayout.r10, 0xaa), (X64TrapLayout.r11, 0xbb11),
        (X64TrapLayout.r12, 0xc12), (X64TrapLayout.r13, 0xd13),
        (X64TrapLayout.r14, 0xe14), (X64TrapLayout.r15, 0xf15),
        (X64TrapLayout.rip, 0x1a1c), (X64TrapLayout.cs, 0x1b),
        (X64TrapLayout.rflags, 0x202), (X64TrapLayout.ss, 0x23),
      ]
      for (offset, value) in general {
        storeTrapWord(frame, byteOffset: offset, value: value)
      }
      let state = X64PublicCrashRegisterState(
        originalRax: 0x2000_00c8, gsBase: 0x6500,
        ds: 0x2b, es: 0x2c, fs: 0x2d, gs: 0x2e)
      let vector = try XCTUnwrap(
        LifecyclePublicCrashRegisterCollection.x64Vector(
          frame: UnsafeRawBufferPointer(frame), x64FSBase: 0xf5ba5e, state: state))
      XCTAssertEqual(vector.isa, .x64)
      XCTAssertEqual(vector.wordCount, 27)
      XCTAssertEqual(vector.word(at: 0), 0xf15)
      XCTAssertEqual(vector.word(at: 1), 0xe14)
      XCTAssertEqual(vector.word(at: 2), 0xd13)
      XCTAssertEqual(vector.word(at: 3), 0xc12)
      XCTAssertEqual(vector.word(at: 4), 0xbb)
      XCTAssertEqual(vector.word(at: 5), 0xb0)
      XCTAssertEqual(vector.word(at: 6), 0xbb11)
      XCTAssertEqual(vector.word(at: 7), 0xaa)
      XCTAssertEqual(vector.word(at: 8), 0x99)
      XCTAssertEqual(vector.word(at: 9), 0x88)
      XCTAssertEqual(vector.word(at: 10), 0xa0)
      XCTAssertEqual(vector.word(at: 11), 0xc0)
      XCTAssertEqual(vector.word(at: 12), 0xd0)
      XCTAssertEqual(vector.word(at: 13), 0x510)
      XCTAssertEqual(vector.word(at: 14), 0xd10)
      XCTAssertEqual(vector.word(at: 15), 0x2000_00c8)
      XCTAssertEqual(vector.word(at: 16), 0x1a1c)
      XCTAssertEqual(vector.word(at: 17), 0x1b)
      XCTAssertEqual(vector.word(at: 18), 0x202)
      XCTAssertEqual(vector.word(at: 19), 0x550)
      XCTAssertEqual(vector.word(at: 20), 0x23)
      XCTAssertEqual(vector.word(at: 21), 0xf5ba5e)
      XCTAssertEqual(vector.word(at: 22), 0x6500)
      XCTAssertEqual(vector.word(at: 23), 0x2b)
      XCTAssertEqual(vector.word(at: 24), 0x2c)
      XCTAssertEqual(vector.word(at: 25), 0x2d)
      XCTAssertEqual(vector.word(at: 26), 0x2e)
    }
  }

  func testX64VectorRefusesMalformedFrameEvidence() throws {
    withTrapFrame(byteCount: X64TrapLayout.allocationSize) { frame in
      let state = X64PublicCrashRegisterState(
        originalRax: 0, gsBase: 0, ds: 0, es: 0, fs: 0, gs: 0)
      XCTAssertNil(
        LifecyclePublicCrashRegisterCollection.x64Vector(
          frame: UnsafeRawBufferPointer(frame), x64FSBase: 0, state: state))
      let short = UnsafeRawBufferPointer(
        start: frame.baseAddress, count: X64TrapLayout.allocationSize - 1)
      XCTAssertNil(
        LifecyclePublicCrashRegisterCollection.x64Vector(
          frame: short, x64FSBase: 1, state: state))
    }
  }

  func testX64BackingCaptureRequiresPublicStateBeforeUserReads() throws {
    withTrapFrame(byteCount: X64TrapLayout.allocationSize) { frame in
      storeTrapWord(frame, byteOffset: X64TrapLayout.rbp, value: 0x8000)
      storeTrapWord(frame, byteOffset: X64TrapLayout.rip, value: 0x1100)
      var registers = [UInt64](
        repeating: 0xa5, count: ExceptionRegisterSnapshotShape.wordCount(for: .x64))
      var backtrace = [UInt64](repeating: 0, count: 4)
      var reads = 0
      let assessment = registers.withUnsafeMutableBufferPointer { registerStorage in
        backtrace.withUnsafeMutableBufferPointer { backtraceStorage in
          LifecyclePublicCrashRegisterCollection.captureBackingFailure(
            isa: .x64,
            faultingAddress: 0x6000,
            frame: UnsafeRawBufferPointer(frame),
            x64FSBase: 0x9000,
            admittedThreadPointer: 0x9000,
            registerStorage: registerStorage,
            backtraceStorage: backtraceStorage,
            readWord: { _ in
              reads += 1
              return nil
            })
        }
      }
      guard case .invalidMachineEvidence(let capture) = assessment else {
        XCTFail("missing x64 public state was not invalid evidence")
        return
      }
      XCTAssertEqual(capture.termination, .captureNotAttempted)
      XCTAssertEqual(reads, 0)
      XCTAssertTrue(registers.allSatisfy { $0 == 0xa5 })
    }
  }

  func testX64BackingCaptureProducesPublicVectorAndBoundedBacktrace() throws {
    withTrapFrame(byteCount: X64TrapLayout.allocationSize) { frame in
      storeTrapWord(frame, byteOffset: X64TrapLayout.rbp, value: 0x8000)
      storeTrapWord(frame, byteOffset: X64TrapLayout.rip, value: 0x1100)
      storeTrapWord(frame, byteOffset: X64TrapLayout.rax, value: 0x51)
      storeTrapWord(frame, byteOffset: X64TrapLayout.r15, value: 0x515)
      storeTrapWord(frame, byteOffset: X64TrapLayout.cs, value: 0x1b)
      storeTrapWord(frame, byteOffset: X64TrapLayout.ss, value: 0x23)
      let state = X64PublicCrashRegisterState(
        originalRax: 0x2000_0051, gsBase: 0x6500,
        ds: 0x2b, es: 0x2c, fs: 0x2d, gs: 0x2e)
      var registers = [UInt64](
        repeating: 0, count: ExceptionRegisterSnapshotShape.wordCount(for: .x64))
      var backtrace = [UInt64](repeating: 0, count: 4)
      let memory: [UInt64: UInt64] = [0x8000: 0, 0x8008: 0x1abc]
      let assessment = registers.withUnsafeMutableBufferPointer { registerStorage in
        backtrace.withUnsafeMutableBufferPointer { backtraceStorage in
          LifecyclePublicCrashRegisterCollection.captureBackingFailure(
            isa: .x64,
            faultingAddress: 0x6000,
            frame: UnsafeRawBufferPointer(frame),
            x64FSBase: 0x9000,
            x64State: state,
            admittedThreadPointer: 0x9000,
            registerStorage: registerStorage,
            backtraceStorage: backtraceStorage,
            readWord: { memory[$0] })
        }
      }
      guard case .captured(let evidence, let capture) = assessment else {
        XCTFail("valid x64 backing evidence was not captured")
        return
      }
      XCTAssertEqual(capture.frameCount, 2)
      XCTAssertEqual(capture.termination, .zeroFramePointer)
      XCTAssertEqual(evidence.faultingAddress, 0x6000)
      XCTAssertEqual(evidence.registers.isa, .x64)
      XCTAssertEqual(evidence.registers.word(at: 0), 0x515)
      XCTAssertEqual(evidence.registers.word(at: 10), 0x51)
      XCTAssertEqual(evidence.registers.word(at: 15), 0x2000_0051)
      XCTAssertEqual(evidence.registers.word(at: 16), 0x1100)
      XCTAssertEqual(evidence.registers.word(at: 21), 0x9000)
      XCTAssertEqual(evidence.registers.word(at: 22), 0x6500)
      XCTAssertEqual(Array(evidence.backtrace), [0x1100, 0x1abc])
    }
  }

}
