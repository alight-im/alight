import TarwinArchAarch64
import TarwinArchRv64
import TarwinArchX64
import TarwinMM
import TarwinTaskCore
import XCTest

@testable import TarwinTaskLifecycle

private func archTrapResources() -> ProcessResourceSummary {
  ProcessResourceSummary(
    handlesToClose: 3, memoryBytesToRelease: 128 * 1024,
    observersToNotify: 2, job: 2)!
}

private func withArchTrapFrame<T>(
  byteCount: Int,
  _ body: (UnsafeMutableRawBufferPointer) throws -> T
) rethrows -> T {
  let storage = UnsafeMutableRawPointer.allocate(byteCount: byteCount, alignment: 64)
  defer { storage.deallocate() }
  storage.initializeMemory(as: UInt8.self, repeating: 0, count: byteCount)
  return try body(UnsafeMutableRawBufferPointer(start: storage, count: byteCount))
}

private func storeArchTrapWord(
  _ frame: UnsafeMutableRawBufferPointer,
  byteOffset: Int,
  value: UInt64
) {
  frame.storeBytes(of: value, toByteOffset: byteOffset, as: UInt64.self)
}

private func aarch64Syndrome(exceptionClass: UInt8, iss: UInt64 = 0) -> ArmExceptionSyndrome {
  ArmExceptionSyndrome(rawValue: UInt64(exceptionClass) << 26 | iss)
}

final class LifecycleArchitectureTrapCompositionTests: XCTestCase {
  func testAarch64DirectUserFaultProjectsAndRoutesWithoutMemoryOwner() throws {
    try withProjectionLifecycle { lifecycle, jobs in
      guard case .started = lifecycle.startThread(lifecycle.mainThread) else {
        XCTFail("main thread did not start")
        return
      }
      XCTAssertTrue(lifecycle.setThreadExceptionChannel(of: lifecycle.mainThread, to: 10))
      withArchTrapFrame(byteCount: ArmTrapLayout.allocationSize) { frame in
        storeArchTrapWord(frame, byteOffset: 29 * 8, value: 0x8000)
        storeArchTrapWord(frame, byteOffset: ArmTrapLayout.elr, value: 0x1100)
        storeArchTrapWord(frame, byteOffset: ArmTrapLayout.tpidr, value: 0x40_0000)
        storeArchTrapWord(
          frame, byteOffset: ArmTrapLayout.vectorSlotKind,
          value: UInt64(ArmExceptionVectorSlot.lowerA64Sync.rawValue))
        storeArchTrapWord(frame, byteOffset: ArmTrapLayout.faultAddress, value: 0)
        storeArchTrapWord(
          frame, byteOffset: ArmTrapLayout.esr,
          value: aarch64Syndrome(exceptionClass: 0x3c).rawValue)
        var registers = [UInt64](repeating: 0, count: ExceptionRegisterSnapshotShape.wordCount(for: .aarch64))
        var backtrace = [UInt64](repeating: 0, count: 4)
        let memory: [UInt64: UInt64] = [0x8000: 0, 0x8008: 0x1abc]
        var ownerCalls = 0
        var deliveries = 0
        let outcome = registers.withUnsafeMutableBufferPointer { registerStorage in
          backtrace.withUnsafeMutableBufferPointer { backtraceStorage in
            LifecycleArchitectureTrapComposition.deliverAarch64(
              slot: .lowerA64Sync,
              syndrome: aarch64Syndrome(exceptionClass: 0x3c),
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
              threadKoid: 42,
              processKoid: 43,
              resources: archTrapResources(),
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
        guard case .userFault(.synchronousFault(let delivery)) = outcome else {
          XCTFail("aarch64 breakpoint did not become direct exception delivery")
          return
        }
        XCTAssertEqual(delivery.outcome, .threadResumed(channel: 10))
        XCTAssertEqual(delivery.backtraceCapture.frameCount, 2)
        XCTAssertEqual(ownerCalls, 0)
        XCTAssertEqual(deliveries, 1)
      }
    }
  }

  func testAarch64UserAlignmentAbortRoutesDirectlyWithFaultAddress() throws {
    try withProjectionLifecycle { lifecycle, jobs in
      guard case .started = lifecycle.startThread(lifecycle.mainThread) else {
        XCTFail("main thread did not start")
        return
      }
      XCTAssertTrue(lifecycle.setThreadExceptionChannel(of: lifecycle.mainThread, to: 10))
      withArchTrapFrame(byteCount: ArmTrapLayout.allocationSize) { frame in
        storeArchTrapWord(frame, byteOffset: 29 * 8, value: 0x8000)
        storeArchTrapWord(frame, byteOffset: ArmTrapLayout.elr, value: 0x1100)
        storeArchTrapWord(frame, byteOffset: ArmTrapLayout.tpidr, value: 0x40_0000)
        storeArchTrapWord(
          frame, byteOffset: ArmTrapLayout.vectorSlotKind,
          value: UInt64(ArmExceptionVectorSlot.lowerA64Sync.rawValue))
        storeArchTrapWord(frame, byteOffset: ArmTrapLayout.faultAddress, value: 0x6004)
        storeArchTrapWord(
          frame, byteOffset: ArmTrapLayout.esr,
          value: aarch64Syndrome(exceptionClass: 0x24, iss: 0x21).rawValue)
        var registers = [UInt64](repeating: 0, count: ExceptionRegisterSnapshotShape.wordCount(for: .aarch64))
        var backtrace = [UInt64](repeating: 0, count: 4)
        let memory: [UInt64: UInt64] = [0x8000: 0, 0x8008: 0x1abc]
        var ownerCalls = 0
        let outcome = registers.withUnsafeMutableBufferPointer { registerStorage in
          backtrace.withUnsafeMutableBufferPointer { backtraceStorage in
            LifecycleArchitectureTrapComposition.deliverAarch64(
              slot: .lowerA64Sync,
              syndrome: aarch64Syndrome(exceptionClass: 0x24, iss: 0x21),
              faultAddress: 0x6004,
              exceptionLink: 0x1100,
              copyFaults: .empty,
              translationControl: 0,
              directFaultingAddress: 0,
              trapCodeAt: { _ in nil },
              lifecycle: &lifecycle,
              faulting: lifecycle.mainThread,
              frame: UnsafeRawBufferPointer(frame),
              registerStorage: registerStorage,
              backtraceStorage: backtraceStorage,
              jobs: &jobs,
              systemCrashHandler: nil,
              threadKoid: 42,
              processKoid: 43,
              resources: archTrapResources(),
              readWord: { memory[$0] },
              handlePageFault: { _ in
                ownerCalls += 1
                return .waitForMemory
              },
              deliver: { channel, lane, message in
                XCTAssertEqual(channel, 10)
                XCTAssertEqual(lane, .thread(threadKoid: 42))
                XCTAssertEqual(message.kind, .alignment)
                XCTAssertEqual(message.faultingAddress, 0x6004)
                return .resumeThread
              },
              recordExceptionCrashReport: { _ in false },
              recordBackingCrashReport: { _ in false })
          }
        }
        guard case .userFault(.synchronousFault(let delivery)) = outcome else {
          XCTFail("aarch64 alignment abort did not become direct exception delivery")
          return
        }
        XCTAssertEqual(delivery.outcome, .threadResumed(channel: 10))
        XCTAssertEqual(ownerCalls, 0)
      }
    }
  }

  func testAarch64UserDataAbortEntersMemoryOwnerBeforeExceptionCapture() throws {
    try withProjectionLifecycle { lifecycle, jobs in
      guard case .started = lifecycle.startThread(lifecycle.mainThread) else {
        XCTFail("main thread did not start")
        return
      }
      XCTAssertTrue(lifecycle.setThreadExceptionChannel(of: lifecycle.mainThread, to: 10))
      withArchTrapFrame(byteCount: ArmTrapLayout.allocationSize) { frame in
        storeArchTrapWord(frame, byteOffset: 29 * 8, value: 0x8000)
        storeArchTrapWord(frame, byteOffset: ArmTrapLayout.elr, value: 0x1100)
        storeArchTrapWord(frame, byteOffset: ArmTrapLayout.tpidr, value: 0x40_0000)
        storeArchTrapWord(
          frame, byteOffset: ArmTrapLayout.vectorSlotKind,
          value: UInt64(ArmExceptionVectorSlot.lowerA64Sync.rawValue))
        storeArchTrapWord(frame, byteOffset: ArmTrapLayout.faultAddress, value: 0x6000)
        storeArchTrapWord(
          frame, byteOffset: ArmTrapLayout.esr,
          value: aarch64Syndrome(exceptionClass: 0x24, iss: 0x04).rawValue)
        var registers = [UInt64](repeating: 0, count: ExceptionRegisterSnapshotShape.wordCount(for: .aarch64))
        var backtrace = [UInt64](repeating: 0, count: 4)
        let memory: [UInt64: UInt64] = [0x8000: 0, 0x8008: 0x1abc]
        var ownerCalls = 0
        let outcome = registers.withUnsafeMutableBufferPointer { registerStorage in
          backtrace.withUnsafeMutableBufferPointer { backtraceStorage in
            LifecycleArchitectureTrapComposition.deliverAarch64(
              slot: .lowerA64Sync,
              syndrome: aarch64Syndrome(exceptionClass: 0x24, iss: 0x04),
              faultAddress: 0x6000,
              exceptionLink: 0x1100,
              copyFaults: .empty,
              translationControl: 0,
              directFaultingAddress: 0,
              trapCodeAt: { _ in nil },
              lifecycle: &lifecycle,
              faulting: lifecycle.mainThread,
              frame: UnsafeRawBufferPointer(frame),
              registerStorage: registerStorage,
              backtraceStorage: backtraceStorage,
              jobs: &jobs,
              systemCrashHandler: nil,
              threadKoid: 42,
              processKoid: 43,
              resources: archTrapResources(),
              readWord: { memory[$0] },
              handlePageFault: { input in
                ownerCalls += 1
                XCTAssertEqual(input.address, 0x6000)
                XCTAssertEqual(input.access, .read)
                XCTAssertEqual(input.origin, .user)
                XCTAssertEqual(input.cause, .translation)
                return .exception(PageFaultException(kind: .pageNotMapped, address: 0x6000))
              },
              deliver: { channel, lane, message in
                XCTAssertEqual(channel, 10)
                XCTAssertEqual(lane, .thread(threadKoid: 42))
                XCTAssertEqual(message.kind, .unmappedPage)
                XCTAssertEqual(message.faultingAddress, 0x6000)
                return .resumeThread
              },
              recordExceptionCrashReport: { _ in false },
              recordBackingCrashReport: { _ in false })
          }
        }
        guard case .memoryFault(.exception(let delivery)) = outcome else {
          XCTFail("aarch64 data abort did not enter memory-fault composition")
          return
        }
        XCTAssertEqual(delivery.outcome, .threadResumed(channel: 10))
        XCTAssertEqual(ownerCalls, 1)
      }
    }
  }

  func testX64KernelCopyPageFaultWaitsForMemoryInsteadOfTakingFixupFirst() throws {
    try withProjectionLifecycle { lifecycle, jobs in
      withArchTrapFrame(byteCount: X64TrapLayout.allocationSize) { frame in
        storeArchTrapWord(frame, byteOffset: X64TrapLayout.vector, value: 14)
        storeArchTrapWord(frame, byteOffset: X64TrapLayout.error, value: 2)
        storeArchTrapWord(frame, byteOffset: X64TrapLayout.cr2, value: 0x6000)
        storeArchTrapWord(frame, byteOffset: X64TrapLayout.rip, value: 0x2000)
        storeArchTrapWord(frame, byteOffset: X64TrapLayout.fromUser, value: 0)
        var registers = [UInt64](repeating: 0xa5, count: ExceptionRegisterSnapshotShape.wordCount(for: .x64))
        var backtrace = [UInt64](repeating: 0, count: 2)
        var ownerCalls = 0
        let copyFaults = X64ExpectedUserCopyFaults(
          copyinHeadAccess: 0x2000, copyinFixup: 0x3000)
        let outcome = registers.withUnsafeMutableBufferPointer { registerStorage in
          backtrace.withUnsafeMutableBufferPointer { backtraceStorage in
            LifecycleArchitectureTrapComposition.deliverX64(
              vector: 14,
              errorCode: 2,
              faultAddress: 0x6000,
              instructionPointer: 0x2000,
              fromUser: false,
              copyFaults: copyFaults,
              directFaultingAddress: 0,
              trapCodeAt: { _ in nil },
              lifecycle: &lifecycle,
              faulting: lifecycle.mainThread,
              frame: UnsafeRawBufferPointer(frame),
              x64FSBase: 0,
              registerStorage: registerStorage,
              backtraceStorage: backtraceStorage,
              jobs: &jobs,
              systemCrashHandler: nil,
              threadKoid: 42,
              processKoid: 43,
              resources: archTrapResources(),
              readWord: { _ in nil },
              handlePageFault: { input in
                ownerCalls += 1
                XCTAssertEqual(input.address, 0x6000)
                XCTAssertEqual(input.access, .write)
                XCTAssertEqual(input.origin, .kernelUserCopy)
                XCTAssertEqual(input.cause, .translation)
                return .waitForMemory
              },
              deliver: { _, _, _ in .resumeThread },
              recordExceptionCrashReport: { _ in false },
              recordBackingCrashReport: { _ in false })
          }
        }
        XCTAssertEqual(outcome, .memoryFault(.waitForMemory))
        XCTAssertEqual(ownerCalls, 1)
        XCTAssertTrue(registers.allSatisfy { $0 == 0xa5 })
      }
    }
  }

  func testX64MalformedPageFaultCannotFallThroughToCopyFixup() throws {
    try withProjectionLifecycle { lifecycle, jobs in
      withArchTrapFrame(byteCount: X64TrapLayout.allocationSize) { frame in
        storeArchTrapWord(frame, byteOffset: X64TrapLayout.vector, value: 14)
        storeArchTrapWord(frame, byteOffset: X64TrapLayout.error, value: 2 | 8)
        storeArchTrapWord(frame, byteOffset: X64TrapLayout.cr2, value: 0x6000)
        storeArchTrapWord(frame, byteOffset: X64TrapLayout.rip, value: 0x2000)
        storeArchTrapWord(frame, byteOffset: X64TrapLayout.fromUser, value: 0)
        var registers = [UInt64](repeating: 0xa5, count: ExceptionRegisterSnapshotShape.wordCount(for: .x64))
        var backtrace = [UInt64](repeating: 0, count: 2)
        var ownerCalls = 0
        var reads = 0
        let copyFaults = X64ExpectedUserCopyFaults(
          copyinHeadAccess: 0x2000, copyinFixup: 0x3000)
        let outcome = registers.withUnsafeMutableBufferPointer { registerStorage in
          backtrace.withUnsafeMutableBufferPointer { backtraceStorage in
            LifecycleArchitectureTrapComposition.deliverX64(
              vector: 14,
              errorCode: 2 | 8,
              faultAddress: 0x6000,
              instructionPointer: 0x2000,
              fromUser: false,
              copyFaults: copyFaults,
              directFaultingAddress: 0,
              trapCodeAt: { _ in nil },
              lifecycle: &lifecycle,
              faulting: lifecycle.mainThread,
              frame: UnsafeRawBufferPointer(frame),
              x64FSBase: 0,
              registerStorage: registerStorage,
              backtraceStorage: backtraceStorage,
              jobs: &jobs,
              systemCrashHandler: nil,
              threadKoid: 42,
              processKoid: 43,
              resources: archTrapResources(),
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
        XCTAssertEqual(outcome, .invalidMachineEvidence)
        XCTAssertEqual(ownerCalls, 0)
        XCTAssertEqual(reads, 0)
        XCTAssertTrue(registers.allSatisfy { $0 == 0xa5 })
      }
    }
  }

  func testRv64KernelCopyPageFaultWaitsForMemoryInsteadOfTakingFixupFirst() throws {
    try withProjectionLifecycle { lifecycle, jobs in
      withArchTrapFrame(byteCount: Rv64TrapLayout.allocationSize) { frame in
        storeArchTrapWord(frame, byteOffset: Rv64TrapLayout.scause, value: RvTrapCause.loadPageFault.rawValue)
        storeArchTrapWord(frame, byteOffset: Rv64TrapLayout.stval, value: 0x6000)
        storeArchTrapWord(frame, byteOffset: Rv64TrapLayout.sepc, value: 0x2000)
        storeArchTrapWord(frame, byteOffset: Rv64TrapLayout.fromUser, value: 0)
        var registers = [UInt64](repeating: 0xa5, count: ExceptionRegisterSnapshotShape.wordCount(for: .rv64))
        var backtrace = [UInt64](repeating: 0, count: 2)
        var ownerCalls = 0
        let copyFaults = RvExpectedUserCopyFaults(
          copyinHeadAccess: 0x2000, copyinFixup: 0x3000)
        let outcome = registers.withUnsafeMutableBufferPointer { registerStorage in
          backtrace.withUnsafeMutableBufferPointer { backtraceStorage in
            LifecycleArchitectureTrapComposition.deliverRv64(
              cause: .loadPageFault,
              trapValue: 0x6000,
              exceptionPC: 0x2000,
              fromUser: false,
              copyFaults: copyFaults,
              leaf: nil,
              directFaultingAddress: 0,
              trapCodeAt: { _ in nil },
              lifecycle: &lifecycle,
              faulting: lifecycle.mainThread,
              frame: UnsafeRawBufferPointer(frame),
              registerStorage: registerStorage,
              backtraceStorage: backtraceStorage,
              jobs: &jobs,
              systemCrashHandler: nil,
              threadKoid: 42,
              processKoid: 43,
              resources: archTrapResources(),
              readWord: { _ in nil },
              handlePageFault: { input in
                ownerCalls += 1
                XCTAssertEqual(input.address, 0x6000)
                XCTAssertEqual(input.access, .read)
                XCTAssertEqual(input.origin, .kernelUserCopy)
                XCTAssertEqual(input.cause, .translation)
                return .waitForMemory
              },
              deliver: { _, _, _ in .resumeThread },
              recordExceptionCrashReport: { _ in false },
              recordBackingCrashReport: { _ in false })
          }
        }
        XCTAssertEqual(outcome, .memoryFault(.waitForMemory))
        XCTAssertEqual(ownerCalls, 1)
        XCTAssertTrue(registers.allSatisfy { $0 == 0xa5 })
      }
    }
  }

  func testRv64PhysicalAccessFaultCannotFallThroughToUserException() throws {
    try withProjectionLifecycle { lifecycle, jobs in
      withArchTrapFrame(byteCount: Rv64TrapLayout.allocationSize) { frame in
        storeArchTrapWord(frame, byteOffset: Rv64TrapLayout.scause, value: RvTrapCause.loadAccessFault.rawValue)
        storeArchTrapWord(frame, byteOffset: Rv64TrapLayout.stval, value: 0x6000)
        storeArchTrapWord(frame, byteOffset: Rv64TrapLayout.sepc, value: 0x1100)
        storeArchTrapWord(frame, byteOffset: Rv64TrapLayout.fromUser, value: 1)
        var registers = [UInt64](repeating: 0xa5, count: ExceptionRegisterSnapshotShape.wordCount(for: .rv64))
        var backtrace = [UInt64](repeating: 0, count: 2)
        var ownerCalls = 0
        var reads = 0
        let outcome = registers.withUnsafeMutableBufferPointer { registerStorage in
          backtrace.withUnsafeMutableBufferPointer { backtraceStorage in
            LifecycleArchitectureTrapComposition.deliverRv64(
              cause: .loadAccessFault,
              trapValue: 0x6000,
              exceptionPC: 0x1100,
              fromUser: true,
              copyFaults: .empty,
              leaf: nil,
              directFaultingAddress: 0,
              trapCodeAt: { _ in nil },
              lifecycle: &lifecycle,
              faulting: lifecycle.mainThread,
              frame: UnsafeRawBufferPointer(frame),
              registerStorage: registerStorage,
              backtraceStorage: backtraceStorage,
              jobs: &jobs,
              systemCrashHandler: nil,
              threadKoid: 42,
              processKoid: 43,
              resources: archTrapResources(),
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
        XCTAssertEqual(outcome, .invalidMachineEvidence)
        XCTAssertEqual(ownerCalls, 0)
        XCTAssertEqual(reads, 0)
        XCTAssertTrue(registers.allSatisfy { $0 == 0xa5 })
      }
    }
  }

  func testArchitectureNonUserDispositionsPassThroughWithoutMemoryOrCapture() throws {
    try withProjectionLifecycle { lifecycle, jobs in
      withArchTrapFrame(byteCount: ArmTrapLayout.allocationSize) { frame in
        storeArchTrapWord(
          frame, byteOffset: ArmTrapLayout.vectorSlotKind,
          value: UInt64(ArmExceptionVectorSlot.lowerA64Sync.rawValue))
        storeArchTrapWord(frame, byteOffset: ArmTrapLayout.faultAddress, value: 0)
        storeArchTrapWord(frame, byteOffset: ArmTrapLayout.esr, value: aarch64Syndrome(exceptionClass: 0x15).rawValue)
        storeArchTrapWord(frame, byteOffset: ArmTrapLayout.elr, value: 0x1100)
        var registers = [UInt64](repeating: 0xa5, count: ExceptionRegisterSnapshotShape.wordCount(for: .aarch64))
        var backtrace = [UInt64](repeating: 0, count: 2)
        var ownerCalls = 0
        var reads = 0
        let outcome = registers.withUnsafeMutableBufferPointer { registerStorage in
          backtrace.withUnsafeMutableBufferPointer { backtraceStorage in
            LifecycleArchitectureTrapComposition.deliverAarch64(
              slot: .lowerA64Sync,
              syndrome: aarch64Syndrome(exceptionClass: 0x15),
              faultAddress: 0,
              exceptionLink: 0x1100,
              copyFaults: .empty,
              translationControl: 0,
              directFaultingAddress: 0,
              trapCodeAt: { _ in nil },
              lifecycle: &lifecycle,
              faulting: lifecycle.mainThread,
              frame: UnsafeRawBufferPointer(frame),
              registerStorage: registerStorage,
              backtraceStorage: backtraceStorage,
              jobs: &jobs,
              systemCrashHandler: nil,
              threadKoid: 42,
              processKoid: 43,
              resources: archTrapResources(),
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
        XCTAssertEqual(outcome, .systemCall)
        XCTAssertEqual(ownerCalls, 0)
        XCTAssertEqual(reads, 0)
        XCTAssertTrue(registers.allSatisfy { $0 == 0xa5 })
      }
    }
  }

  func testScalarEvidenceOutsideThePinnedFrameIsRefusedBeforeDecodeOrCapture() throws {
    try withProjectionLifecycle { lifecycle, jobs in
      withArchTrapFrame(byteCount: ArmTrapLayout.allocationSize) { frame in
        storeArchTrapWord(
          frame, byteOffset: ArmTrapLayout.vectorSlotKind,
          value: UInt64(ArmExceptionVectorSlot.lowerA64Sync.rawValue))
        storeArchTrapWord(frame, byteOffset: ArmTrapLayout.faultAddress, value: 0x6000)
        storeArchTrapWord(
          frame, byteOffset: ArmTrapLayout.esr,
          value: aarch64Syndrome(exceptionClass: 0x24, iss: 0x04).rawValue)
        var registers = [UInt64](repeating: 0xa5, count: ExceptionRegisterSnapshotShape.wordCount(for: .aarch64))
        var backtrace = [UInt64](repeating: 0, count: 2)
        var ownerCalls = 0
        var reads = 0
        let outcome = registers.withUnsafeMutableBufferPointer { registerStorage in
          backtrace.withUnsafeMutableBufferPointer { backtraceStorage in
            LifecycleArchitectureTrapComposition.deliverAarch64(
              slot: .lowerA64Sync,
              syndrome: aarch64Syndrome(exceptionClass: 0x24, iss: 0x04),
              faultAddress: 0x6000,
              exceptionLink: 0x2200,
              copyFaults: .empty,
              translationControl: 0,
              directFaultingAddress: 0,
              trapCodeAt: { _ in nil },
              lifecycle: &lifecycle,
              faulting: lifecycle.mainThread,
              frame: UnsafeRawBufferPointer(frame),
              registerStorage: registerStorage,
              backtraceStorage: backtraceStorage,
              jobs: &jobs,
              systemCrashHandler: nil,
              threadKoid: 42,
              processKoid: 43,
              resources: archTrapResources(),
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
        XCTAssertEqual(outcome, .invalidMachineEvidence)
        XCTAssertEqual(ownerCalls, 0)
        XCTAssertEqual(reads, 0)
        XCTAssertTrue(registers.allSatisfy { $0 == 0xa5 })
      }
    }
  }

  func testAarch64KernelCopyDataAbortWaitsForMemoryInsteadOfTakingFixupFirst() throws {
    try withProjectionLifecycle { lifecycle, jobs in
      withArchTrapFrame(byteCount: ArmTrapLayout.allocationSize) { frame in
        storeArchTrapWord(
          frame, byteOffset: ArmTrapLayout.vectorSlotKind,
          value: UInt64(ArmExceptionVectorSlot.currentSPxSync.rawValue))
        storeArchTrapWord(frame, byteOffset: ArmTrapLayout.faultAddress, value: 0x6000)
        storeArchTrapWord(
          frame, byteOffset: ArmTrapLayout.esr,
          value: aarch64Syndrome(exceptionClass: 0x25, iss: 0x44).rawValue)
        storeArchTrapWord(frame, byteOffset: ArmTrapLayout.elr, value: 0x2000)
        var registers = [UInt64](repeating: 0xa5, count: ExceptionRegisterSnapshotShape.wordCount(for: .aarch64))
        var backtrace = [UInt64](repeating: 0, count: 2)
        var ownerCalls = 0
        let copyFaults = ArmExpectedUserCopyFaults(
          copyinHeadAccess: 0x2000, copyinFixup: 0x3000)
        let outcome = registers.withUnsafeMutableBufferPointer { registerStorage in
          backtrace.withUnsafeMutableBufferPointer { backtraceStorage in
            LifecycleArchitectureTrapComposition.deliverAarch64(
              slot: .currentSPxSync,
              syndrome: aarch64Syndrome(exceptionClass: 0x25, iss: 0x44),
              faultAddress: 0x6000,
              exceptionLink: 0x2000,
              copyFaults: copyFaults,
              translationControl: 0,
              directFaultingAddress: 0,
              trapCodeAt: { _ in nil },
              lifecycle: &lifecycle,
              faulting: lifecycle.mainThread,
              frame: UnsafeRawBufferPointer(frame),
              registerStorage: registerStorage,
              backtraceStorage: backtraceStorage,
              jobs: &jobs,
              systemCrashHandler: nil,
              threadKoid: 42,
              processKoid: 43,
              resources: archTrapResources(),
              readWord: { _ in nil },
              handlePageFault: { input in
                ownerCalls += 1
                XCTAssertEqual(input.address, 0x6000)
                XCTAssertEqual(input.access, .write)
                XCTAssertEqual(input.origin, .kernelUserCopy)
                XCTAssertEqual(input.cause, .translation)
                return .waitForMemory
              },
              deliver: { _, _, _ in .resumeThread },
              recordExceptionCrashReport: { _ in false },
              recordBackingCrashReport: { _ in false })
          }
        }
        XCTAssertEqual(outcome, .memoryFault(.waitForMemory))
        XCTAssertEqual(ownerCalls, 1)
        XCTAssertTrue(registers.allSatisfy { $0 == 0xa5 })
      }
    }
  }

  func testAarch64MismatchedAbortPrivilegeCannotFallThroughToNearestUserFault() throws {
    try withProjectionLifecycle { lifecycle, jobs in
      withArchTrapFrame(byteCount: ArmTrapLayout.allocationSize) { frame in
        storeArchTrapWord(
          frame, byteOffset: ArmTrapLayout.vectorSlotKind,
          value: UInt64(ArmExceptionVectorSlot.lowerA64Sync.rawValue))
        storeArchTrapWord(frame, byteOffset: ArmTrapLayout.faultAddress, value: 0x6000)
        storeArchTrapWord(
          frame, byteOffset: ArmTrapLayout.esr,
          value: aarch64Syndrome(exceptionClass: 0x25, iss: 0x04).rawValue)
        storeArchTrapWord(frame, byteOffset: ArmTrapLayout.elr, value: 0x1100)
        var registers = [UInt64](repeating: 0xa5, count: ExceptionRegisterSnapshotShape.wordCount(for: .aarch64))
        var backtrace = [UInt64](repeating: 0, count: 2)
        var ownerCalls = 0
        var reads = 0
        let outcome = registers.withUnsafeMutableBufferPointer { registerStorage in
          backtrace.withUnsafeMutableBufferPointer { backtraceStorage in
            LifecycleArchitectureTrapComposition.deliverAarch64(
              slot: .lowerA64Sync,
              syndrome: aarch64Syndrome(exceptionClass: 0x25, iss: 0x04),
              faultAddress: 0x6000,
              exceptionLink: 0x1100,
              copyFaults: .empty,
              translationControl: 0,
              directFaultingAddress: 0,
              trapCodeAt: { _ in nil },
              lifecycle: &lifecycle,
              faulting: lifecycle.mainThread,
              frame: UnsafeRawBufferPointer(frame),
              registerStorage: registerStorage,
              backtraceStorage: backtraceStorage,
              jobs: &jobs,
              systemCrashHandler: nil,
              threadKoid: 42,
              processKoid: 43,
              resources: archTrapResources(),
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
        XCTAssertEqual(outcome, .invalidMachineEvidence)
        XCTAssertEqual(ownerCalls, 0)
        XCTAssertEqual(reads, 0)
        XCTAssertTrue(registers.allSatisfy { $0 == 0xa5 })
      }
    }
  }


  func testX64ScalarEvidenceOutsideThePinnedFrameIsRefusedBeforeDecode() throws {
    try withProjectionLifecycle { lifecycle, jobs in
      withArchTrapFrame(byteCount: X64TrapLayout.allocationSize) { frame in
        storeArchTrapWord(frame, byteOffset: X64TrapLayout.vector, value: 14)
        storeArchTrapWord(frame, byteOffset: X64TrapLayout.error, value: 2)
        storeArchTrapWord(frame, byteOffset: X64TrapLayout.cr2, value: 0x6000)
        storeArchTrapWord(frame, byteOffset: X64TrapLayout.rip, value: 0x2000)
        var registers = [UInt64](repeating: 0xa5, count: ExceptionRegisterSnapshotShape.wordCount(for: .x64))
        var backtrace = [UInt64](repeating: 0, count: 2)
        var ownerCalls = 0
        let outcome = registers.withUnsafeMutableBufferPointer { registerStorage in
          backtrace.withUnsafeMutableBufferPointer { backtraceStorage in
            LifecycleArchitectureTrapComposition.deliverX64(
              vector: 14,
              errorCode: 2,
              faultAddress: 0x6000,
              instructionPointer: 0x2100,
              fromUser: false,
              copyFaults: X64ExpectedUserCopyFaults(
                copyinHeadAccess: 0x2000, copyinFixup: 0x3000),
              directFaultingAddress: 0,
              trapCodeAt: { _ in nil },
              lifecycle: &lifecycle,
              faulting: lifecycle.mainThread,
              frame: UnsafeRawBufferPointer(frame),
              x64FSBase: 0,
              registerStorage: registerStorage,
              backtraceStorage: backtraceStorage,
              jobs: &jobs,
              systemCrashHandler: nil,
              threadKoid: 42,
              processKoid: 43,
              resources: archTrapResources(),
              readWord: { _ in nil },
              handlePageFault: { _ in
                ownerCalls += 1
                return .waitForMemory
              },
              deliver: { _, _, _ in .resumeThread },
              recordExceptionCrashReport: { _ in false },
              recordBackingCrashReport: { _ in false })
          }
        }
        XCTAssertEqual(outcome, .invalidMachineEvidence)
        XCTAssertEqual(ownerCalls, 0)
        XCTAssertTrue(registers.allSatisfy { $0 == 0xa5 })
      }
    }
  }

  func testRv64ScalarEvidenceOutsideThePinnedFrameIsRefusedBeforeDecode() throws {
    try withProjectionLifecycle { lifecycle, jobs in
      withArchTrapFrame(byteCount: Rv64TrapLayout.allocationSize) { frame in
        storeArchTrapWord(frame, byteOffset: Rv64TrapLayout.scause, value: RvTrapCause.loadPageFault.rawValue)
        storeArchTrapWord(frame, byteOffset: Rv64TrapLayout.stval, value: 0x6000)
        storeArchTrapWord(frame, byteOffset: Rv64TrapLayout.sepc, value: 0x2000)
        var registers = [UInt64](repeating: 0xa5, count: ExceptionRegisterSnapshotShape.wordCount(for: .rv64))
        var backtrace = [UInt64](repeating: 0, count: 2)
        var ownerCalls = 0
        let outcome = registers.withUnsafeMutableBufferPointer { registerStorage in
          backtrace.withUnsafeMutableBufferPointer { backtraceStorage in
            LifecycleArchitectureTrapComposition.deliverRv64(
              cause: .loadPageFault,
              trapValue: 0x6000,
              exceptionPC: 0x2100,
              fromUser: false,
              copyFaults: RvExpectedUserCopyFaults(
                copyinHeadAccess: 0x2000, copyinFixup: 0x3000),
              leaf: nil,
              directFaultingAddress: 0,
              trapCodeAt: { _ in nil },
              lifecycle: &lifecycle,
              faulting: lifecycle.mainThread,
              frame: UnsafeRawBufferPointer(frame),
              registerStorage: registerStorage,
              backtraceStorage: backtraceStorage,
              jobs: &jobs,
              systemCrashHandler: nil,
              threadKoid: 42,
              processKoid: 43,
              resources: archTrapResources(),
              readWord: { _ in nil },
              handlePageFault: { _ in
                ownerCalls += 1
                return .waitForMemory
              },
              deliver: { _, _, _ in .resumeThread },
              recordExceptionCrashReport: { _ in false },
              recordBackingCrashReport: { _ in false })
          }
        }
        XCTAssertEqual(outcome, .invalidMachineEvidence)
        XCTAssertEqual(ownerCalls, 0)
        XCTAssertTrue(registers.allSatisfy { $0 == 0xa5 })
      }
    }
  }

}
