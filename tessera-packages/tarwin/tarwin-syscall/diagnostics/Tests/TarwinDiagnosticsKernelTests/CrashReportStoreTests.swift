import TarwinCallKernel
import TarwinDiagnosticsKernel
import TarwinObject
import TarwinTrace
import XCTest

/// Behavioral tests of production system crash recording and service draining.
final class CrashReportStoreTests: XCTestCase {
  private final class Machine: KernelCrashReportMachine {
    let crashReports: UnsafePointer<KernelCrashReportSpace>
    let identity: KernelCrashIdentity?
    var wakes = 0
    var persists = 0

    init(space: UnsafePointer<KernelCrashReportSpace>, identity: KernelCrashIdentity?) {
      crashReports = space
      self.identity = identity
    }

    func wakeCrashReportReader() { wakes += 1 }
    func persistCrashReportStore() { persists += 1 }
  }

  private func makeSpace(
    slots: Int = 4, payloadBytes: Int = 512
  ) -> (UnsafeMutableRawBufferPointer, UnsafeMutablePointer<KernelCrashReportCursor>) {
    let bytes = KernelCrashReportLayout.regionBytes(slots: slots, payloadBytes: payloadBytes)!
    let storage = UnsafeMutableRawBufferPointer.allocate(byteCount: bytes, alignment: 4096)
    let cursor = UnsafeMutablePointer<KernelCrashReportCursor>.allocate(capacity: 1)
    cursor.initialize(to: KernelCrashReportCursor())
    return (storage, cursor)
  }

  private func destroy(
    _ storage: UnsafeMutableRawBufferPointer,
    _ cursor: UnsafeMutablePointer<KernelCrashReportCursor>
  ) {
    cursor.deinitialize(count: 1)
    cursor.deallocate()
    storage.deallocate()
  }

  private func exceptionMessage(
    registers: UnsafeBufferPointer<UInt64>, backtrace: UnsafeBufferPointer<UInt64>
  ) -> ExceptionMessage {
    ExceptionMessage(
      cause: .tirTrap(code: 0x1234), threadKoid: 0xbeef, processKoid: 0xca55,
      faultingAddress: 0x7788, registers: registers, backtrace: backtrace)!
  }

  /// An unhandled exception becomes a canonical commit-last crash report:
  /// identity, packed reason, registers and frames all survive through the
  /// format owner's validator rather than test-local offset knowledge.
  func testExceptionRecordIsCanonicalAndReadable() {
    let (storage, cursor) = makeSpace()
    var space = KernelCrashReportSpace(
      storage: storage, slots: 4, payloadBytes: 512, cursor: cursor)!
    defer { destroy(storage, cursor) }
    let identity = KernelCrashIdentity(
      application: 0x0102_0304_0506_0708, team: 0x1112_1314_1516_1718,
      signingSource: 3, developerMode: true)!
    var registerWords: [UInt64] = [0x0123_4567_89ab_cdef, 0xfedc_ba98_7654_3210]
    var frames: [UInt64] = [0x1000, 0x2000, 0x3000]
    registerWords.withUnsafeBufferPointer { registers in
      frames.withUnsafeBufferPointer { backtrace in
        withUnsafePointer(to: &space) { spacePointer in
          let machine = Machine(space: spacePointer, identity: identity)
          let outcome = KernelCrashReportRecorder.recordException(
            exceptionMessage(registers: registers, backtrace: backtrace), identity: identity, machine: machine)
          XCTAssertEqual(outcome, .published(readerWaiting: false))
          XCTAssertGreaterThan(machine.persists, 0)
          XCTAssertEqual(machine.wakes, 0)
        }
      }
    }

    var reader = KernelCrashReportReader(mapping: space.serviceRegion)!
    guard case .report(let evidence) = reader.read() else {
      XCTFail("expected one crash report")
      return
    }
    XCTAssertEqual(evidence.sequence, 1)
    let validated = evidence.validation
    XCTAssertEqual(validated.process, 0xca55)
    XCTAssertEqual(validated.thread, 0xbeef)
    XCTAssertEqual(validated.runtimeCode, 0x1234_0006)
    XCTAssertEqual(validated.cause, .exception)
    XCTAssertEqual(validated.retiredMemoryPage, 0)
    XCTAssertEqual(validated.faultAddress, 0x7788)
    XCTAssertEqual(validated.signingSource, 3)
    XCTAssertTrue(validated.developerMode)
    XCTAssertFalse(validated.truncated)
    XCTAssertEqual(validated.applicationBytes, 8)
    XCTAssertEqual(validated.teamBytes, 8)
    let byte: (UInt64) -> UInt8 = { evidence.bytes.baseAddress!.load(fromByteOffset: Int($0), as: UInt8.self) }
    XCTAssertEqual(crashReportApplicationByte(validated, 0, byte), 0x08)
    XCTAssertEqual(crashReportApplicationByte(validated, 7, byte), 0x01)
    XCTAssertEqual(crashReportTeamByte(validated, 0, byte), 0x18)
    XCTAssertEqual(crashReportRegisterByte(validated, 0, byte), 0xef)
    XCTAssertEqual(crashReportFrame(validated, 0, byte), 0x1000)
    XCTAssertEqual(crashReportFrame(validated, 2, byte), 0x3000)
    reader.accept()
    guard case .empty = reader.read() else {
      XCTFail("accepted report must be the only pending report")
      return
    }
  }

  /// Memory-error recording uses cause fifteen and the retired physical page,
  /// while still carrying the proved thread evidence supplied by the memory
  /// error owner.
  func testMemoryErrorRecordUsesRetiredPageAndMemoryErrorCause() {
    let (storage, cursor) = makeSpace()
    var space = KernelCrashReportSpace(
      storage: storage, slots: 4, payloadBytes: 512, cursor: cursor)!
    defer { destroy(storage, cursor) }
    let identity = KernelCrashIdentity(
      application: 99, team: 0, signingSource: 1, developerMode: false)!
    var registerWords: [UInt64] = [42]
    var frames: [UInt64] = []
    registerWords.withUnsafeBufferPointer { registers in
      frames.withUnsafeBufferPointer { backtrace in
        let evidence = MemoryErrorCrashEvidence(
          threadKoid: 7, processKoid: 0xca55, retiredPage: 0x5000,
          registers: registers, backtrace: backtrace)!
        withUnsafePointer(to: &space) { spacePointer in
          let machine = Machine(space: spacePointer, identity: identity)
          XCTAssertEqual(
            KernelCrashReportRecorder.recordMemoryError(evidence, identity: identity, machine: machine),
            .published(readerWaiting: false))
        }
      }
    }
    var reader = KernelCrashReportReader(mapping: space.serviceRegion)!
    guard case .report(let evidence) = reader.read() else {
      XCTFail("expected memory-error report")
      return
    }
    XCTAssertEqual(evidence.validation.runtimeCode, 15)
    XCTAssertEqual(evidence.validation.cause, .memoryError)
    XCTAssertEqual(evidence.validation.retiredMemoryPage, 0x5000)
    XCTAssertEqual(evidence.validation.faultAddress, 0x5000)
    XCTAssertEqual(evidence.validation.teamBytes, 0)
    XCTAssertEqual(evidence.validation.storedFrameCount, 0)
  }

  /// Mandatory evidence never truncates: an oversized register snapshot is
  /// rejected whole, while a small slot keeps the report and explicitly marks
  /// only the tail of the frame chain truncated.
  func testCapacityTruncatesOnlyFramesAndRejectsIncompleteMandatoryEvidence() {
    let (storage, cursor) = makeSpace(slots: 2, payloadBytes: 128)
    var space = KernelCrashReportSpace(
      storage: storage, slots: 2, payloadBytes: 128, cursor: cursor)!
    defer { destroy(storage, cursor) }
    let identity = KernelCrashIdentity(
      application: 1, team: 0, signingSource: 0, developerMode: false)!
    var registerWords: [UInt64] = [1]
    var frames: [UInt64] = [1, 2, 3, 4]
    registerWords.withUnsafeBufferPointer { registers in
      frames.withUnsafeBufferPointer { backtrace in
        withUnsafePointer(to: &space) { spacePointer in
          let machine = Machine(space: spacePointer, identity: identity)
          XCTAssertEqual(
            KernelCrashReportRecorder.recordException(
              exceptionMessage(registers: registers, backtrace: backtrace), identity: identity, machine: machine),
            .published(readerWaiting: false))
        }
      }
    }
    var reader = KernelCrashReportReader(mapping: space.serviceRegion)!
    guard case .report(let evidence) = reader.read() else {
      XCTFail("expected truncated report")
      return
    }
    XCTAssertTrue(evidence.validation.truncated)
    XCTAssertEqual(evidence.validation.frameCount, 4)
    XCTAssertLessThan(evidence.validation.storedFrameCount, 4)

    var manyRegisters = [UInt64](repeating: 7, count: 8)
    manyRegisters.withUnsafeBufferPointer { registers in
      frames.withUnsafeBufferPointer { backtrace in
        withUnsafePointer(to: &space) { spacePointer in
          let machine = Machine(space: spacePointer, identity: identity)
          XCTAssertEqual(
            KernelCrashReportRecorder.recordException(
              exceptionMessage(registers: registers, backtrace: backtrace), identity: identity, machine: machine),
            .rejected)
        }
      }
    }
  }


  /// A replacement crash handler resumes after the accepted tail instead of
  /// replaying retained evidence, while corruption in a slot is invalid
  /// evidence rather than a consumable report.
  func testReplacementResumeAndCorruptionFailClosed() {
    let (storage, cursor) = makeSpace(slots: 2, payloadBytes: 256)
    var space = KernelCrashReportSpace(
      storage: storage, slots: 2, payloadBytes: 256, cursor: cursor)!
    defer { destroy(storage, cursor) }
    let identity = KernelCrashIdentity(
      application: 1, team: 0, signingSource: 0, developerMode: false)!
    var registerWords: [UInt64] = [1]
    var frames: [UInt64] = []
    registerWords.withUnsafeBufferPointer { registers in
      frames.withUnsafeBufferPointer { backtrace in
        withUnsafePointer(to: &space) { spacePointer in
          let machine = Machine(space: spacePointer, identity: identity)
          XCTAssertEqual(
            KernelCrashReportRecorder.recordException(
              exceptionMessage(registers: registers, backtrace: backtrace), identity: identity, machine: machine),
            .published(readerWaiting: false))
        }
      }
    }
    var firstReader = KernelCrashReportReader(mapping: space.serviceRegion)!
    guard case .report = firstReader.read() else {
      XCTFail("expected initial report")
      return
    }
    firstReader.accept()
    var replacement = KernelCrashReportReader(mapping: space.serviceRegion)!
    guard case .empty = replacement.read() else {
      XCTFail("replacement reader must resume after the accepted report")
      return
    }

    // Publish a second report, then damage its committed container byte.
    // Exact validation refuses it instead of skipping to another interpretation.
    registerWords.withUnsafeBufferPointer { registers in
      frames.withUnsafeBufferPointer { backtrace in
        withUnsafePointer(to: &space) { spacePointer in
          let machine = Machine(space: spacePointer, identity: identity)
          XCTAssertEqual(
            KernelCrashReportRecorder.recordException(
              exceptionMessage(registers: registers, backtrace: backtrace), identity: identity, machine: machine),
            .published(readerWaiting: false))
        }
      }
    }
    let stride = KernelCrashReportLayout.stride(payloadBytes: 256)!
    space.serviceRegion.baseAddress!.storeBytes(
      of: UInt8(0),
      toByteOffset: KernelCrashReportLayout.pageBytes + stride + KernelCrashReportLayout.slotHeaderBytes,
      as: UInt8.self)
    var damaged = KernelCrashReportReader(mapping: space.serviceRegion)!
    guard case .invalid = damaged.read() else {
      XCTFail("damaged committed report must be invalid")
      return
    }
  }

  /// An attended full ring drops new evidence and counts it rather than
  /// overwriting what the crash service has not consumed. Detached operation
  /// keeps the newest bounded history, and the reader skips exactly to it.
  func testAttendanceControlsFullRingBehavior() {
    let (storage, cursor) = makeSpace(slots: 2, payloadBytes: 256)
    var space = KernelCrashReportSpace(
      storage: storage, slots: 2, payloadBytes: 256, cursor: cursor)!
    defer { destroy(storage, cursor) }
    let identity = KernelCrashIdentity(
      application: 1, team: 0, signingSource: 0, developerMode: false)!
    var registerWords: [UInt64] = [1]
    var frames: [UInt64] = []
    space.setServiceAttached(true)
    registerWords.withUnsafeBufferPointer { registers in
      frames.withUnsafeBufferPointer { backtrace in
        withUnsafePointer(to: &space) { spacePointer in
          let machine = Machine(space: spacePointer, identity: identity)
          let message = exceptionMessage(registers: registers, backtrace: backtrace)
          XCTAssertEqual(KernelCrashReportRecorder.recordException(message, identity: identity, machine: machine), .published(readerWaiting: false))
          XCTAssertEqual(KernelCrashReportRecorder.recordException(message, identity: identity, machine: machine), .published(readerWaiting: false))
          XCTAssertEqual(KernelCrashReportRecorder.recordException(message, identity: identity, machine: machine), .droppedFull)
        }
      }
    }
    XCTAssertEqual(space.lostCount, 1)
    var reader = KernelCrashReportReader(mapping: space.serviceRegion)!
    guard case .report(let first) = reader.read() else {
      XCTFail("expected first retained report")
      return
    }
    XCTAssertEqual(first.sequence, 1)
    reader.accept()
    guard case .report(let second) = reader.read() else {
      XCTFail("expected second retained report")
      return
    }
    XCTAssertEqual(second.sequence, 2)
    reader.accept()
    guard case .empty = reader.read() else {
      XCTFail("dropped report must not appear after retained reports")
      return
    }

    let (detachedStorage, detachedCursor) = makeSpace(slots: 2, payloadBytes: 256)
    var detachedSpace = KernelCrashReportSpace(
      storage: detachedStorage, slots: 2, payloadBytes: 256, cursor: detachedCursor)!
    defer { destroy(detachedStorage, detachedCursor) }
    var trailingReader = KernelCrashReportReader(mapping: detachedSpace.serviceRegion)!
    registerWords.withUnsafeBufferPointer { registers in
      frames.withUnsafeBufferPointer { backtrace in
        withUnsafePointer(to: &detachedSpace) { spacePointer in
          let machine = Machine(space: spacePointer, identity: identity)
          let message = exceptionMessage(registers: registers, backtrace: backtrace)
          for _ in 0..<3 {
            XCTAssertEqual(
              KernelCrashReportRecorder.recordException(message, identity: identity, machine: machine),
              .published(readerWaiting: false))
          }
        }
      }
    }
    guard case .skipped(let retained) = trailingReader.read() else {
      XCTFail("overwritten detached evidence must be reported as skipped")
      return
    }
    XCTAssertEqual(retained, 2)
    XCTAssertGreaterThan(trailingReader.lostCount(), 0)
    guard case .report(let oldestRetained) = trailingReader.read() else {
      XCTFail("expected oldest retained detached report")
      return
    }
    XCTAssertEqual(oldestRetained.sequence, 2)
    trailingReader.accept()
    guard case .report(let newest) = trailingReader.read() else {
      XCTFail("expected newest detached report")
      return
    }
    XCTAssertEqual(newest.sequence, 3)
  }

  /// A sleeping crash-handler service is signalled exactly through the
  /// machine hook when publication clears its waiting word.
  func testWaitingReaderIsWokenOnPublication() {
    let (storage, cursor) = makeSpace()
    var space = KernelCrashReportSpace(
      storage: storage, slots: 4, payloadBytes: 512, cursor: cursor)!
    defer { destroy(storage, cursor) }
    let identity = KernelCrashIdentity(
      application: 1, team: 0, signingSource: 0, developerMode: false)!
    var reader = KernelCrashReportReader(mapping: space.serviceRegion)!
    reader.announceWaiting()
    var registerWords: [UInt64] = [1]
    var frames: [UInt64] = []
    registerWords.withUnsafeBufferPointer { registers in
      frames.withUnsafeBufferPointer { backtrace in
        withUnsafePointer(to: &space) { spacePointer in
          let machine = Machine(space: spacePointer, identity: identity)
          XCTAssertEqual(
            KernelCrashReportRecorder.recordException(
              exceptionMessage(registers: registers, backtrace: backtrace), identity: identity, machine: machine),
            .published(readerWaiting: true))
          XCTAssertEqual(machine.wakes, 1)
        }
      }
    }
  }




  /// While the service is attached, a report it has validated but not yet
  /// accepted remains unconsumed evidence: later publications fill other slots
  /// and then drop, never rewrite the bytes the service is copying.
  func testAttachedPublicationNeverReplacesAPendingReport() {
    let (storage, cursor) = makeSpace(slots: 2, payloadBytes: 256)
    var space = KernelCrashReportSpace(
      storage: storage, slots: 2, payloadBytes: 256, cursor: cursor)!
    defer { destroy(storage, cursor) }
    space.setServiceAttached(true)
    let identity = KernelCrashIdentity(
      application: 1, team: 0, signingSource: 0, developerMode: false)!
    var registerWords: [UInt64] = [0x0123]
    var frames: [UInt64] = []
    let serviceRegion = space.serviceRegion
    registerWords.withUnsafeBufferPointer { registers in
      frames.withUnsafeBufferPointer { backtrace in
        withUnsafePointer(to: &space) { spacePointer in
          let machine = Machine(space: spacePointer, identity: identity)
          let message = exceptionMessage(registers: registers, backtrace: backtrace)
          XCTAssertEqual(
            KernelCrashReportRecorder.recordException(message, identity: identity, machine: machine),
            .published(readerWaiting: false))

          var reader = KernelCrashReportReader(mapping: serviceRegion)!
          guard case .report(let pending) = reader.read() else {
            XCTFail("expected pending report")
            return
          }
          XCTAssertEqual(
            KernelCrashReportRecorder.recordException(message, identity: identity, machine: machine),
            .published(readerWaiting: false))
          XCTAssertEqual(
            KernelCrashReportRecorder.recordException(message, identity: identity, machine: machine),
            .droppedFull)
          let byte: (UInt64) -> UInt8 = {
            pending.bytes.baseAddress!.load(fromByteOffset: Int($0), as: UInt8.self)
          }
          XCTAssertEqual(pending.sequence, 1)
          XCTAssertEqual(crashReportRegisterByte(pending.validation, 0, byte), 0x23)
          reader.accept()
        }
      }
    }
  }

  /// Overlapping replacement services may both validate the same report, but
  /// their accepts cannot rewind the shared consumption tail and make a later
  /// service archive the same evidence twice.
  func testOverlappingReaderAcceptanceNeverRewindsConsumption() {
    let (storage, cursor) = makeSpace(slots: 2, payloadBytes: 256)
    var space = KernelCrashReportSpace(
      storage: storage, slots: 2, payloadBytes: 256, cursor: cursor)!
    defer { destroy(storage, cursor) }
    let identity = KernelCrashIdentity(
      application: 1, team: 0, signingSource: 0, developerMode: false)!
    var registerWords: [UInt64] = [1]
    var frames: [UInt64] = []
    registerWords.withUnsafeBufferPointer { registers in
      frames.withUnsafeBufferPointer { backtrace in
        withUnsafePointer(to: &space) { spacePointer in
          let machine = Machine(space: spacePointer, identity: identity)
          let message = exceptionMessage(registers: registers, backtrace: backtrace)
          XCTAssertEqual(
            KernelCrashReportRecorder.recordException(message, identity: identity, machine: machine),
            .published(readerWaiting: false))
          XCTAssertEqual(
            KernelCrashReportRecorder.recordException(message, identity: identity, machine: machine),
            .published(readerWaiting: false))
        }
      }
    }

    var old = KernelCrashReportReader(mapping: space.serviceRegion)!
    guard case .report(let first) = old.read() else {
      XCTFail("expected first report")
      return
    }
    XCTAssertEqual(first.sequence, 1)
    old.accept()
    guard case .report(let pending) = old.read() else {
      XCTFail("expected old service's pending second report")
      return
    }
    XCTAssertEqual(pending.sequence, 2)

    var replacement = KernelCrashReportReader(mapping: space.serviceRegion)!
    guard case .report(let copied) = replacement.read() else {
      XCTFail("replacement must be able to finish the same pending report")
      return
    }
    XCTAssertEqual(copied.sequence, 2)
    replacement.accept()
    old.accept()

    var later = KernelCrashReportReader(mapping: space.serviceRegion)!
    guard case .empty = later.read() else {
      XCTFail("the older accept must not rewind evidence already consumed")
      return
    }
  }

  /// A service-controlled tail outside the committed sequence range is not
  /// evidence of consumption. The kernel treats it as no consumption at all,
  /// so an attended full ring drops newer evidence rather than overwriting
  /// reports nobody accepted.
  func testInvalidSharedTailFailsClosedAsNoConsumption() {
    let (storage, cursor) = makeSpace(slots: 2, payloadBytes: 256)
    var space = KernelCrashReportSpace(
      storage: storage, slots: 2, payloadBytes: 256, cursor: cursor)!
    defer { destroy(storage, cursor) }
    let identity = KernelCrashIdentity(
      application: 1, team: 0, signingSource: 0, developerMode: false)!
    var registerWords: [UInt64] = [1]
    var frames: [UInt64] = []
    space.setServiceAttached(true)
    let serviceRegion = space.serviceRegion
    registerWords.withUnsafeBufferPointer { registers in
      frames.withUnsafeBufferPointer { backtrace in
        withUnsafePointer(to: &space) { spacePointer in
          let machine = Machine(space: spacePointer, identity: identity)
          let message = exceptionMessage(registers: registers, backtrace: backtrace)
          XCTAssertEqual(
            KernelCrashReportRecorder.recordException(message, identity: identity, machine: machine),
            .published(readerWaiting: false))
          XCTAssertEqual(
            KernelCrashReportRecorder.recordException(message, identity: identity, machine: machine),
            .published(readerWaiting: false))
          // Head is two, so tail four claims consumption of a sequence that
          // has never been published.
          serviceRegion.baseAddress!.storeBytes(
            of: UInt64(4).littleEndian,
            toByteOffset: KernelCrashReportLayout.tailOffset, as: UInt64.self)
          XCTAssertEqual(
            KernelCrashReportRecorder.recordException(message, identity: identity, machine: machine),
            .droppedFull)
        }
      }
    }
    XCTAssertEqual(space.publishedCount, 2)
    XCTAssertEqual(space.lostCount, 1)
  }

  /// Unproved process identity and an unrepresentable frame chain fail closed:
  /// no half-valid system crash evidence is committed.
  func testUnprovedIdentityAndOversizedFrameChainAreRejected() {
    let (storage, cursor) = makeSpace()
    var space = KernelCrashReportSpace(
      storage: storage, slots: 4, payloadBytes: 512, cursor: cursor)!
    defer { destroy(storage, cursor) }
    var registerWords: [UInt64] = [1]
    var frames = [UInt64](repeating: 1, count: 257)
    registerWords.withUnsafeBufferPointer { registers in
      frames.withUnsafeBufferPointer { backtrace in
        withUnsafePointer(to: &space) { spacePointer in
          let missing = Machine(space: spacePointer, identity: nil)
          let message = exceptionMessage(registers: registers, backtrace: backtrace)
          XCTAssertEqual(KernelCrashReportRecorder.recordException(message, identity: nil, machine: missing), .rejected)
          let identity = KernelCrashIdentity(
            application: 1, team: 0, signingSource: 0, developerMode: false)!
          let machine = Machine(space: spacePointer, identity: identity)
          XCTAssertEqual(KernelCrashReportRecorder.recordException(message, identity: identity, machine: machine), .rejected)
        }
      }
    }
    XCTAssertEqual(space.publishedCount, 0)
  }

  /// Service backpressure is not consumption: the same pending report is
  /// copied and offered again, the sink receives service-owned stable bytes,
  /// and only acceptance releases the slot.
  func testServiceBackpressureReoffersPendingReportBeforeAcceptance() {
    let (storage, cursor) = makeSpace()
    var space = KernelCrashReportSpace(
      storage: storage, slots: 4, payloadBytes: 512, cursor: cursor)!
    defer { destroy(storage, cursor) }
    space.setServiceAttached(true)
    let identity = KernelCrashIdentity(
      application: 1, team: 0, signingSource: 0, developerMode: false)!
    var registerWords: [UInt64] = [1]
    var frames: [UInt64] = []
    registerWords.withUnsafeBufferPointer { registers in
      frames.withUnsafeBufferPointer { backtrace in
        withUnsafePointer(to: &space) { spacePointer in
          let machine = Machine(space: spacePointer, identity: identity)
          XCTAssertEqual(
            KernelCrashReportRecorder.recordException(
              exceptionMessage(registers: registers, backtrace: backtrace), identity: identity, machine: machine),
            .published(readerWaiting: false))
        }
      }
    }

    let scratch = UnsafeMutableRawBufferPointer.allocate(byteCount: 512, alignment: 16)
    defer { scratch.deallocate() }
    var service = KernelCrashReportService(mapping: space.serviceRegion, scratch: scratch)!
    var offers: [UInt64] = []
    XCTAssertEqual(
      service.step { record in
        offers.append(record.sequence)
        return false
      }, .backpressure)
    XCTAssertEqual(
      service.step { record in
        offers.append(record.sequence)
        XCTAssertEqual(record.bytes.baseAddress, UnsafeRawPointer(scratch.baseAddress!))
        XCTAssertEqual(record.bytes[0], CrashReportLayout.committed)
        return true
      }, .progress)
    XCTAssertEqual(offers, [1, 1])

    // The sink's bytes came from the stable copy, not the shared slot: even
    // corrupting the committed container after acceptance cannot rewrite the
    // evidence the sink archived.
    space.serviceRegion.baseAddress!.storeBytes(
      of: UInt8(0),
      toByteOffset: KernelCrashReportLayout.pageBytes + KernelCrashReportLayout.slotHeaderBytes,
      as: UInt8.self)
    XCTAssertEqual(scratch.baseAddress!.load(as: UInt8.self), CrashReportLayout.committed)
    XCTAssertEqual(service.step { _ in true }, .empty)
  }

  /// A scratch too small for the complete report leaves the evidence pending;
  /// a replacement service with adequate pinned storage can still archive it.
  func testServiceScratchTooSmallDoesNotConsumeReport() {
    let (storage, cursor) = makeSpace(slots: 2, payloadBytes: 256)
    var space = KernelCrashReportSpace(
      storage: storage, slots: 2, payloadBytes: 256, cursor: cursor)!
    defer { destroy(storage, cursor) }
    let identity = KernelCrashIdentity(
      application: 1, team: 0, signingSource: 0, developerMode: false)!
    var registerWords: [UInt64] = [1]
    var frames: [UInt64] = []
    registerWords.withUnsafeBufferPointer { registers in
      frames.withUnsafeBufferPointer { backtrace in
        withUnsafePointer(to: &space) { spacePointer in
          let machine = Machine(space: spacePointer, identity: identity)
          XCTAssertEqual(
            KernelCrashReportRecorder.recordException(
              exceptionMessage(registers: registers, backtrace: backtrace), identity: identity, machine: machine),
            .published(readerWaiting: false))
        }
      }
    }

    let small = UnsafeMutableRawBufferPointer.allocate(byteCount: 16, alignment: 16)
    do {
      var tooSmall = KernelCrashReportService(mapping: space.serviceRegion, scratch: small)!
      XCTAssertEqual(tooSmall.step { _ in true }, .scratchTooSmall)
    }
    small.deallocate()

    let adequate = UnsafeMutableRawBufferPointer.allocate(byteCount: 256, alignment: 16)
    defer { adequate.deallocate() }
    var replacement = KernelCrashReportService(mapping: space.serviceRegion, scratch: adequate)!
    var drained: UInt64 = 0
    XCTAssertEqual(
      replacement.step { record in
        drained = record.sequence
        return true
      }, .progress)
    XCTAssertEqual(drained, 1)
  }

  /// Overwrite loss is explicit service evidence: a drain that began behind
  /// the retained window first reports the skip, then resumes with the oldest
  /// report still whole rather than fabricating or silently dropping it.
  func testServiceReportsOverwriteSkipThenResumesAtOldestRetainedReport() {
    let (storage, cursor) = makeSpace(slots: 2, payloadBytes: 256)
    var space = KernelCrashReportSpace(
      storage: storage, slots: 2, payloadBytes: 256, cursor: cursor)!
    defer { destroy(storage, cursor) }
    let identity = KernelCrashIdentity(
      application: 1, team: 0, signingSource: 0, developerMode: false)!
    let scratch = UnsafeMutableRawBufferPointer.allocate(byteCount: 256, alignment: 16)
    defer { scratch.deallocate() }
    var service = KernelCrashReportService(mapping: space.serviceRegion, scratch: scratch)!
    var registerWords: [UInt64] = [1]
    var frames: [UInt64] = []
    registerWords.withUnsafeBufferPointer { registers in
      frames.withUnsafeBufferPointer { backtrace in
        withUnsafePointer(to: &space) { spacePointer in
          let machine = Machine(space: spacePointer, identity: identity)
          let message = exceptionMessage(registers: registers, backtrace: backtrace)
          for _ in 0..<3 {
            XCTAssertEqual(
              KernelCrashReportRecorder.recordException(message, identity: identity, machine: machine),
              .published(readerWaiting: false))
          }
        }
      }
    }

    XCTAssertEqual(service.step { _ in true }, .skipped(to: 2))
    var drained: UInt64 = 0
    XCTAssertEqual(
      service.step { record in
        drained = record.sequence
        return true
      }, .progress)
    XCTAssertEqual(drained, 2)
  }

  /// The crash handler's whole-ring drain surfaces overwrite loss and then
  /// delivers the retained reports, rather than making the service drive that
  /// recovery through repeated single-step plumbing.
  func testDrainSurfacesOverwriteSkipsThenDeliversRetainedReports() {
    let (storage, cursor) = makeSpace(slots: 2, payloadBytes: 256)
    var space = KernelCrashReportSpace(
      storage: storage, slots: 2, payloadBytes: 256, cursor: cursor)!
    defer { destroy(storage, cursor) }
    let identity = KernelCrashIdentity(
      application: 1, team: 0, signingSource: 0, developerMode: false)!
    let scratch = UnsafeMutableRawBufferPointer.allocate(byteCount: 256, alignment: 16)
    defer { scratch.deallocate() }
    var service = KernelCrashReportService(mapping: space.serviceRegion, scratch: scratch)!
    var registerWords: [UInt64] = [1]
    var frames: [UInt64] = []
    registerWords.withUnsafeBufferPointer { registers in
      frames.withUnsafeBufferPointer { backtrace in
        withUnsafePointer(to: &space) { spacePointer in
          let machine = Machine(space: spacePointer, identity: identity)
          let message = exceptionMessage(registers: registers, backtrace: backtrace)
          for _ in 0..<3 {
            XCTAssertEqual(
              KernelCrashReportRecorder.recordException(message, identity: identity, machine: machine),
              .published(readerWaiting: false))
          }
        }
      }
    }

    var skips: [UInt64] = []
    var drained: [UInt64] = []
    XCTAssertEqual(
      service.drain(
        skip: { skips.append($0) },
        sink: { record in
          drained.append(record.sequence)
          return true
        }), .empty)
    XCTAssertEqual(skips, [2])
    XCTAssertEqual(drained, [2, 3])
    XCTAssertEqual(service.step { _ in true }, .empty)
  }
}
