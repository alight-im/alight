import TarwinArchAarch64
import TarwinArchRv64
import TarwinArchX64
import TarwinPanic
import Testing

@testable import TarwinPanicFaults

/// A trap frame as words, each word holding a value derived from its offset
/// unless the test sets it.
struct Frame {
  var words: [UInt64]
  init(bytes: Int) {
    words = (0..<bytes / 8).map { 0x1000_0000_0000_0000 | UInt64($0) << 8 }
  }
  subscript(offset: Int) -> UInt64 {
    get { words[offset / 8] }
    set { words[offset / 8] = newValue }
  }
  /// The frame in memory aligned as a port's frame view requires. The
  /// caller deallocates it.
  func aligned(to alignment: Int) -> UnsafeMutableRawBufferPointer {
    let storage = UnsafeMutableRawBufferPointer.allocate(
      byteCount: words.count * 8, alignment: alignment)
    words.withUnsafeBytes { storage.copyMemory(from: $0) }
    return storage
  }
}

/// What a capture received.
struct Captured {
  var registers: [UInt8] = []
  var frames: [UInt64] = []
  func word(_ index: Int) -> UInt64 {
    (0..<8).reduce(0) { $0 | UInt64(registers[index * 8 + $1]) << UInt64($1 * 8) }
  }
}

func capture<F: KernelFaultFrame>(
  _ kind: F.Type, _ frame: Frame, stack: StackBounds?, memory: [UInt64: UInt64] = [:],
  frameLimit: Int = 16, registerCapacity: Int = .max
) -> Captured {
  var captured = Captured()
  captureKernelFault(
    kind, word: { frame[$0] }, stack: stack, frameLimit: frameLimit,
    readStack: { memory[$0] ?? 0 },
    put: { offset, value in
      guard captured.registers.count < registerCapacity else { return false }
      #expect(Int(offset) == captured.registers.count)
      captured.registers.append(value)
      return true
    },
    emit: {
      captured.frames.append($0)
      return true
    })
  return captured
}

@Suite struct Aarch64FaultTests {
  func frame(esr: UInt64, elr: UInt64 = 0xffff_8000_0010_2030, far: UInt64 = 0) -> Frame {
    var frame = Frame(bytes: ArmTrapLayout.allocationSize)
    frame[ArmTrapLayout.esr] = esr
    frame[ArmTrapLayout.elr] = elr
    frame[ArmTrapLayout.faultAddress] = far
    return frame
  }
  func cause(_ frame: Frame, site: UInt16? = nil) -> PanicCause {
    ArmKernelFaultFrame.cause(cpu: 3, word: { frame[$0] }, trapSite: { _ in site })
  }
  let dataAbort: UInt64 = 0x25 << 26 | 1 << 25

  @Test func aTranslationFaultInTheKernelIsAnUnexpectedFaultAtItsAddress() {
    let frame = frame(esr: dataAbort | 0x07, far: 0xffff_8000_dead_b000)
    #expect(
      cause(frame)
        == .kernelFault(
          cpu: 3, pc: 0xffff_8000_0010_2030, address: 0xffff_8000_dead_b000,
          syndrome: dataAbort | 0x07))
  }

  @Test func aTagCheckFaultIsMemoryCorruption() {
    let frame = frame(esr: dataAbort | 0x11, far: 0x0f00_8000_0000_1000)
    let cause = cause(frame)
    #expect(cause.code == .memoryCorruption)
    #expect(
      cause
        == .tagCheck(
          cpu: 3, pc: 0xffff_8000_0010_2030, address: 0x0f00_8000_0000_1000,
          syndrome: dataAbort | 0x11))
  }

  @Test func anAbortWhoseAddressIsNotValidReportsNone() {
    let data = frame(esr: dataAbort | 1 << 10 | 0x10, far: 0x1234)
    #expect(cause(data).address == 0)
    let instruction = frame(esr: 0x21 << 26 | 1 << 10 | 0x10, far: 0x1234)
    #expect(cause(instruction).address == 0)
  }

  @Test func classesThatSetNoFaultAddressReportNone() {
    // An undefined instruction, a stack-alignment fault and a branch-target
    // fault leave the fault address register as it was.
    for exceptionClass: UInt64 in [0x00, 0x26, 0x0d, 0x2d, 0x1c] {
      let frame = frame(esr: exceptionClass << 26, far: 0x5555)
      let cause = cause(frame)
      #expect(cause.code == .unexpectedKernelFault)
      #expect(cause.address == 0)
      #expect(cause.subject == exceptionClass << 26)
    }
  }

  @Test func anInstructionAbortAndAMisalignedProgramCounterReportTheirAddress() {
    #expect(cause(frame(esr: 0x21 << 26 | 0x0f, far: 0x40)).address == 0x40)
    #expect(cause(frame(esr: 0x22 << 26, far: 0x42)).address == 0x42)
  }

  @Test func aBreakAtARegisteredSiteCarriesTheSitesCode() {
    let frame = frame(esr: 0x3c << 26 | 1)
    let registered = cause(frame, site: PanicCode.assertionFailed.rawValue)
    #expect(registered.code == .assertionFailed)
    #expect(registered.pc == 0xffff_8000_0010_2030)
    // A break nothing registered is not a trap site.
    #expect(cause(frame).code == .unexpectedKernelFault)
    // Only a break is looked up.
    let abort = self.frame(esr: dataAbort | 0x07)
    #expect(cause(abort, site: PanicCode.assertionFailed.rawValue).code == .unexpectedKernelFault)
  }

  @Test func theRegisterSectionIsWhatThePortsFrameViewReads() {
    var frame = frame(esr: dataAbort | 0x07, far: 0xfeed)
    frame[ArmTrapLayout.spsr] = 0x3c9
    let captured = capture(ArmKernelFaultFrame.self, frame, stack: nil)
    #expect(captured.registers.count == Int(ArmKernelFaultFrame.registerBytes))
    let storage = frame.aligned(to: 16)
    defer { storage.deallocate() }
    guard let view = unsafe ArmTrapFrame(bytes: storage) else {
      Issue.record("the port refused the frame")
      return
    }
    for index in 0..<31 { #expect(captured.word(index) == view.integerRegister(index)) }
    #expect(captured.word(31) == view.stackPointer)
    #expect(captured.word(32) == view.exceptionLink)
    #expect(captured.word(33) == view.savedProgramState)
    #expect(captured.word(34) == view.exceptionSyndrome.rawValue)
    #expect(captured.word(35) == view.faultAddress)
    #expect(captured.word(35) == 0xfeed)
    #expect(captured.frames == [0xffff_8000_0010_2030])
  }

  @Test func theBacktraceFollowsFrameRecordsFromTheInterruptedFramePointer() throws {
    var frame = frame(esr: dataAbort | 0x07)
    let stack = try #require(StackBounds(low: 0x8000, high: 0x9000))
    frame[29 * 8] = 0x8100
    let memory: [UInt64: UInt64] = [
      0x8100: 0x8200, 0x8108: 0xaaaa, 0x8200: 0x8300, 0x8208: 0xbbbb, 0x8300: 0, 0x8308: 0,
    ]
    let captured = capture(ArmKernelFaultFrame.self, frame, stack: stack, memory: memory)
    #expect(captured.frames == [0xffff_8000_0010_2030, 0xaaaa, 0xbbbb])
  }
}

@Suite struct X64FaultTests {
  func frame(vector: UInt64, error: UInt64 = 0, cr2: UInt64 = 0) -> Frame {
    var frame = Frame(bytes: X64TrapLayout.allocationSize)
    frame[X64TrapLayout.vector] = vector
    frame[X64TrapLayout.error] = error
    frame[X64TrapLayout.cr2] = cr2
    frame[X64TrapLayout.rip] = 0xffff_ffff_8000_1234
    return frame
  }
  func cause(_ frame: Frame, site: UInt16? = nil) -> PanicCause {
    X64KernelFaultFrame.cause(cpu: 1, word: { frame[$0] }, trapSite: { _ in site })
  }

  @Test func aPageFaultReportsItsAddressAndErrorCode() {
    let cause = cause(frame(vector: 14, error: 0x3, cr2: 0xffff_c000_0000_0008))
    #expect(
      cause
        == .kernelFault(
          cpu: 1, pc: 0xffff_ffff_8000_1234, address: 0xffff_c000_0000_0008,
          syndrome: 14 << 32 | 3))
  }

  @Test func otherVectorsHaveNoAddress() {
    for vector: UInt64 in [0, 6, 8, 13, 21] {
      let cause = cause(frame(vector: vector, error: 0x18, cr2: 0x7777))
      #expect(cause.code == .unexpectedKernelFault)
      #expect(cause.address == 0)
      #expect(cause.subject >> 32 == vector)
      #expect(cause.subject & 0xffff_ffff == 0x18)
    }
  }

  @Test func faultsOnDifferentVectorsHaveDifferentSyndromes() {
    #expect(cause(frame(vector: 13, error: 8)).subject != cause(frame(vector: 12, error: 8)).subject)
  }

  @Test func aTrapInstructionAtARegisteredSiteCarriesTheSitesCode() {
    // `ud2` and `int3`.
    for vector: UInt64 in [6, 3] {
      let trap = frame(vector: vector)
      #expect(cause(trap, site: PanicCode.memoryCorruption.rawValue).code == .memoryCorruption)
      #expect(cause(trap).code == .unexpectedKernelFault)
    }
    #expect(
      cause(frame(vector: 13), site: PanicCode.memoryCorruption.rawValue).code
        == .unexpectedKernelFault)
  }

  @Test func theRegisterSectionIsWhatThePortsFrameViewReads() throws {
    let frame = frame(vector: 14, error: 2, cr2: 0xbeef)
    let captured = capture(X64KernelFaultFrame.self, frame, stack: nil)
    #expect(captured.registers.count == Int(X64KernelFaultFrame.registerBytes))
    let storage = frame.aligned(to: X64TrapLayout.alignment)
    defer { storage.deallocate() }
    guard let view = unsafe X64TrapFrame(bytes: storage) else {
      Issue.record("the port refused the frame")
      return
    }
    for index in 0..<16 { #expect(captured.word(index) == view.integerRegister(index)) }
    #expect(captured.word(16) == view.instructionPointer)
    #expect(captured.word(17) == view.flags)
    #expect(captured.word(18) == view.codeSegment)
    #expect(captured.word(19) == view.stackSegment)
    #expect(captured.word(20) == view.errorCode)
    #expect(captured.word(21) == view.vector)
    #expect(captured.word(22) == view.faultAddress)
  }

  @Test func theBacktraceFollowsTheBasePointer() throws {
    var frame = frame(vector: 13)
    let stack = try #require(StackBounds(low: 0x8000, high: 0x9000))
    frame[X64TrapLayout.rbp] = 0x8800
    let captured = capture(
      X64KernelFaultFrame.self, frame, stack: stack,
      memory: [0x8800: 0x8900, 0x8808: 0x1111, 0x8900: 0, 0x8908: 0x2222])
    #expect(captured.frames == [0xffff_ffff_8000_1234, 0x1111, 0x2222])
  }
}

@Suite struct Rv64FaultTests {
  func frame(cause: RvTrapCause, stval: UInt64 = 0) -> Frame {
    var frame = Frame(bytes: Rv64TrapLayout.size)
    frame[Rv64TrapLayout.scause] = cause.rawValue
    frame[Rv64TrapLayout.stval] = stval
    frame[Rv64TrapLayout.sepc] = 0xffff_ffc0_0000_4444
    return frame
  }
  func cause(_ frame: Frame, site: UInt16? = nil) -> PanicCause {
    Rv64KernelFaultFrame.cause(cpu: 2, word: { frame[$0] }, trapSite: { _ in site })
  }

  @Test func memoryFaultsReportTheirAddress() {
    for trap: RvTrapCause in [
      .loadPageFault, .storePageFault, .instructionPageFault, .loadAccessFault,
      .storeAccessFault, .instructionAccessFault, .loadAddressMisaligned,
      .storeAddressMisaligned, .instructionAddressMisaligned,
    ] {
      #expect(
        cause(frame(cause: trap, stval: 0xffff_ffd0_0000_0010))
          == .kernelFault(
            cpu: 2, pc: 0xffff_ffc0_0000_4444, address: 0xffff_ffd0_0000_0010,
            syndrome: trap.rawValue))
    }
  }

  @Test func aTrapValueThatIsNotAnAddressIsNotReportedAsOne() {
    // An illegal instruction's bits and a software check's kind.
    #expect(cause(frame(cause: .illegalInstruction, stval: 0x1050_0073)).address == 0)
    #expect(cause(frame(cause: .softwareCheck, stval: 2)).address == 0)
    #expect(cause(frame(cause: .softwareCheck, stval: 2)).subject == RvTrapCause.softwareCheck.rawValue)
  }

  @Test func aTrapInstructionAtARegisteredSiteCarriesTheSitesCode() {
    // `unimp` and `ebreak`.
    for trap: RvTrapCause in [.illegalInstruction, .breakpoint] {
      let trap = frame(cause: trap)
      #expect(cause(trap, site: PanicCode.assertionFailed.rawValue).code == .assertionFailed)
      #expect(cause(trap).code == .unexpectedKernelFault)
    }
    #expect(
      cause(frame(cause: .loadPageFault), site: PanicCode.assertionFailed.rawValue).code
        == .unexpectedKernelFault)
  }

  @Test func theRegisterSectionIsWhatThePortsFrameViewReads() throws {
    let frame = frame(cause: .loadPageFault, stval: 0xabc0)
    let captured = capture(Rv64KernelFaultFrame.self, frame, stack: nil)
    #expect(captured.registers.count == Int(Rv64KernelFaultFrame.registerBytes))
    let storage = frame.aligned(to: Rv64TrapLayout.alignment)
    defer { storage.deallocate() }
    guard let view = unsafe Rv64TrapFrame(base: UInt64(UInt(bitPattern: storage.baseAddress)))
    else {
      Issue.record("the port refused the frame")
      return
    }
    for index in 0..<31 { #expect(captured.word(index) == view.loadWord(index * 8)) }
    #expect(captured.word(31) == view.loadWord(Rv64TrapLayout.sepc))
    #expect(captured.word(33) == view.cause.rawValue)
    #expect(captured.word(34) == view.trapValue)
  }

  @Test func theBacktraceReadsRecordsBelowTheFramePointer() throws {
    var frame = frame(cause: .loadPageFault)
    let stack = try #require(StackBounds(low: 0x8000, high: 0x9000))
    frame[Rv64TrapLayout.s0] = 0x8810
    let captured = capture(
      Rv64KernelFaultFrame.self, frame, stack: stack,
      memory: [0x8800: 0x8910, 0x8808: 0x1111, 0x8900: 0, 0x8908: 0x2222])
    #expect(captured.frames == [0xffff_ffc0_0000_4444, 0x1111, 0x2222])
  }
}

@Suite struct CaptureTests {
  @Test func aCaptureAreaThatRefusesARegisterByteStillGetsTheBacktrace() throws {
    var frame = Frame(bytes: X64TrapLayout.allocationSize)
    frame[X64TrapLayout.rip] = 0x4000
    frame[X64TrapLayout.rbp] = 0x8800
    let stack = try #require(StackBounds(low: 0x8000, high: 0x9000))
    let captured = capture(
      X64KernelFaultFrame.self, frame, stack: stack, memory: [0x8800: 0, 0x8808: 0x1111],
      registerCapacity: 20)
    #expect(captured.registers.count == 20)
    #expect(captured.frames == [0x4000, 0x1111])
  }

  @Test func aDamagedFramePointerEndsTheBacktraceAtTheFault() throws {
    var frame = Frame(bytes: X64TrapLayout.allocationSize)
    frame[X64TrapLayout.rip] = 0x4000
    frame[X64TrapLayout.rbp] = 0xdead_0000
    let stack = try #require(StackBounds(low: 0x8000, high: 0x9000))
    var reads = 0
    var frames: [UInt64] = []
    captureKernelFault(
      X64KernelFaultFrame.self, word: { frame[$0] }, stack: stack, frameLimit: 16,
      readStack: { _ in
        reads += 1
        return 0
      }, put: { _, _ in true },
      emit: {
        frames.append($0)
        return true
      })
    #expect(frames == [0x4000])
    #expect(reads == 0)
  }

  @Test func noFrameIsEmittedWhenTheCaptureHoldsNone() {
    let frame = Frame(bytes: X64TrapLayout.allocationSize)
    #expect(capture(X64KernelFaultFrame.self, frame, stack: nil, frameLimit: 0).frames.isEmpty)
  }

  @Test func returnAddressesAreStrippedBeforeTheyAreRecorded() throws {
    var frame = Frame(bytes: ArmTrapLayout.allocationSize)
    frame[ArmTrapLayout.elr] = 0x00a5_8000_0000_1000
    frame[29 * 8] = 0x8100
    let stack = try #require(StackBounds(low: 0x8000, high: 0x9000))
    let memory: [UInt64: UInt64] = [0x8100: 0, 0x8108: 0x00c3_8000_0000_2000]
    var frames: [UInt64] = []
    captureKernelFault(
      ArmKernelFaultFrame.self, word: { frame[$0] }, stack: stack, frameLimit: 8,
      strip: { $0 | 0xffff_0000_0000_0000 }, readStack: { memory[$0] ?? 0 },
      put: { _, _ in true },
      emit: {
        frames.append($0)
        return true
      })
    #expect(frames == [0xffff_8000_0000_1000, 0xffff_8000_0000_2000])
  }
}

import XCTest

final class CaptureBenchmark: XCTestCase {
  /// A fault at the bottom of a full-depth chain: the capture reads each
  /// register word once and two stack words per frame.
  func testCaptureBenchmarkAtFullStackDepth() throws {
    let depth = 4096
    let stack = try XCTUnwrap(StackBounds(low: 0x10_0000, high: 0x10_0000 + UInt64(16 * depth)))
    var table = [UInt64](repeating: 0, count: 2 * depth)
    for record in 0..<depth - 1 {
      table[record * 2] = stack.low + UInt64(record + 1) * 16
      table[record * 2 + 1] = 0x4000 + UInt64(record)
    }
    var frame = Frame(bytes: ArmTrapLayout.allocationSize)
    frame[29 * 8] = stack.low
    var frameReads = 0
    var stackReads = 0
    measure {
      frameReads = 0
      stackReads = 0
      for _ in 0..<200 {
        captureKernelFault(
          ArmKernelFaultFrame.self,
          word: {
            frameReads += 1
            return frame[$0]
          }, stack: stack, frameLimit: depth,
          readStack: {
            stackReads += 1
            return table[Int(($0 - stack.low) / 8)]
          }, put: { _, _ in true }, emit: { _ in true })
      }
    }
    XCTAssertEqual(frameReads, 200 * (ArmKernelFaultFrame.registerWords + 2))
    XCTAssertLessThanOrEqual(stackReads, 200 * 2 * depth)
  }
}
