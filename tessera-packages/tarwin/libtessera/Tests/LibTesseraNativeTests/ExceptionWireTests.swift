import Foundation
import LibTesseraNative
import TarwinCallKernel
import TarwinObject
import Testing

// Parity between the kernel's canonical exception-offer writer/parser and
// the borrowing user-facing decoder. The kernel types stand for the machine
// side; `ExceptionReport` is what a debugger reads from the channel message.

private func encodedOffer(
  cause: ExceptionCause, lane: ExceptionDestination, exchange: UInt64 = 0x4455_6677_8899_AABB,
  thread: UInt64 = 0x1111, process: UInt64 = 0x2222, address: UInt64 = 0x3333_4444,
  registers: [UInt64] = [0xA0, 0xA1, 0xA2, 0xA3], backtrace: [UInt64] = [0xB0, 0xB1]
) throws -> [UInt8] {
  let count = try #require(exceptionWireByteCount(registers: registers.count, backtrace: backtrace.count))
  var bytes = [UInt8](repeating: 0, count: count)
  let written: Int? = registers.withUnsafeBufferPointer { registerWords in
    backtrace.withUnsafeBufferPointer { backtraceWords in
      guard
        let message = ExceptionMessage(
          cause: cause, threadKoid: thread, processKoid: process, faultingAddress: address,
          registers: registerWords, backtrace: backtraceWords)
      else { return nil }
      return bytes.withUnsafeMutableBytes { out in
        encodeExceptionMessage(message, exchange: exchange, lane: lane, into: out)
      }
    }
  }
  #expect(written == count)
  return bytes
}

private func withReport<R>(
  _ bytes: [UInt8], handles: [Handle] = [], _ body: (ExceptionReport?) throws -> R
) rethrows -> R {
  try bytes.withUnsafeBytes { wire in
    try handles.withUnsafeBufferPointer { handleWords in
      try body(ExceptionReport(wire: wire, handles: handleWords))
    }
  }
}

private func decodes(_ bytes: [UInt8], handles: [Handle] = []) -> Bool {
  withReport(bytes, handles: handles) { $0 != nil }
}

private func zero(_ bytes: inout [UInt8], _ range: Range<Int>) {
  for index in range { bytes[index] = 0 }
}

private func put32(_ value: UInt32, into bytes: inout [UInt8], at offset: Int) {
  for index in 0..<4 { bytes[offset + index] = UInt8((value >> UInt32(index * 8)) & 0xff) }
}

private func put64(_ value: UInt64, into bytes: inout [UInt8], at offset: Int) {
  bytes.withUnsafeMutableBytes { Wire.put(value, $0, offset) }
}

@Test func exceptionReportDecodesEveryKernelCauseAndLaneInCanonicalForm() throws {
  let causes: [(ExceptionCause, ExceptionReport.Cause)] = [
    (.pageNotMapped, .pageNotMapped),
    (.permission, .permission),
    (.alignment, .alignment),
    (.undefinedInstruction, .undefinedInstruction),
    (.breakpoint, .breakpoint),
    (.tirTrap(code: 0x2001), .tirTrap(code: 0x2001)),
    (.forwardEdgeIntegrity, .forwardEdgeIntegrity),
    (.returnAddressIntegrity, .returnAddressIntegrity),
    (.stackProtector, .stackProtector),
    (.stackOverflowGuard, .stackOverflowGuard),
    (.tagCheck, .tagCheck),
    (.pointerAuthentication, .pointerAuthentication),
    (.controlFlow, .controlFlow),
    (.shadowStack, .shadowStack),
  ]
  let laneCases: [(ExceptionDestination, ExceptionReport.Lane)] = [
    (.thread(threadKoid: 0x1111), .thread(threadKoid: 0x1111)),
    (.process(processKoid: 0x2222), .process(processKoid: 0x2222)),
    (.job(jobKoid: 0x303), .job(jobKoid: 0x303)),
    (.systemCrashHandler, .systemCrashHandler),
  ]
  let registers: [UInt64] = [0x0101_0202_0303_0404, 0x1111_2121_3131_4141, 0x5151_6161_7171_8181]
  let backtrace: [UInt64] = [0xAAAA_0000_1111_2222, 0xBBBB_3333_4444_5555, 0xCCCC_6666_7777_8888]

  for (kernelCause, userCause) in causes {
    for (kernelLane, userLane) in laneCases {
      let bytes = try encodedOffer(
        cause: kernelCause, lane: kernelLane, registers: registers, backtrace: backtrace)
      try withReport(bytes) { decoded in
        let report = try #require(decoded)
        #expect(report.cause == userCause)
        #expect(report.lane == userLane)
        #expect(report.exchange == 0x4455_6677_8899_AABB)
        #expect(report.threadKoid == 0x1111)
        #expect(report.processKoid == 0x2222)
        #expect(report.faultingAddress == 0x3333_4444)
        #expect(report.registers.count == registers.count)
        #expect(report.backtrace.count == backtrace.count)
        for index in registers.indices {
          #expect(report.registers.word(at: index) == registers[index])
        }
        for index in backtrace.indices {
          #expect(report.backtrace.word(at: index) == backtrace[index])
        }
        #expect(report.registers.word(at: registers.count) == nil)
        #expect(report.backtrace.word(at: -1) == nil)
        #expect(report.cause.tirRuntimeCode == kernelCause.tirRuntimeCode)
      }
    }
  }

  #expect(ExceptionReport.ordinal == exceptionWireOrdinal())
}

@Test func exceptionReportRefusesNonCanonicalOrForeignBytes() throws {
  let base = try encodedOffer(cause: .pageNotMapped, lane: .process(processKoid: 0x2222))
  #expect(decodes(base))

  // The handle array is part of the transport contract even though it is
  // outside the byte body: exception offers carry no handles.
  #expect(!decodes(base, handles: [Handle(raw: 7)]))

  var trailing = base
  trailing.append(0)
  #expect(!decodes(trailing))
  #expect(!decodes(Array(base.dropLast())))

  var zeroExchange = base
  zero(&zeroExchange, 0..<8)
  #expect(!decodes(zeroExchange))

  for offset in [8, 16, 20, 36] {
    var damaged = base
    damaged[offset] ^= 1
    #expect(!decodes(damaged))
  }

  var unknownCause = base
  put32(99, into: &unknownCause, at: 24)
  #expect(!decodes(unknownCause))

  var impossibleTirCombination = base
  put32(1, into: &impossibleTirCombination, at: 32)
  #expect(!decodes(impossibleTirCombination))

  // Runtime diagnostics are the sixteen-bit values the crash-report reason
  // can carry; a wider scalar is not a second spelling of a truncated code.
  var wideTirCode = base
  put32(6, into: &wideTirCode, at: 24)
  put32(UInt32(UInt16.max) + 1, into: &wideTirCode, at: 32)
  #expect(!decodes(wideTirCode))

  var subjectlessLane = base
  zero(&subjectlessLane, 64..<72)
  #expect(!decodes(subjectlessLane))

  var noRegisters = base
  zero(&noRegisters, 72..<80)
  #expect(!decodes(noRegisters))

  // The producer never makes an exception without its faulting thread and
  // process, and a thread or process lane cannot name a different object
  // than the fault evidence it carries.
  var noThread = base
  put64(0, into: &noThread, at: 40)
  #expect(!decodes(noThread))

  var noProcess = base
  put64(0, into: &noProcess, at: 48)
  #expect(!decodes(noProcess))

  var foreignProcessLane = base
  put64(0x2223, into: &foreignProcessLane, at: 64)
  #expect(!decodes(foreignProcessLane))

  var threadLaneForProcess = base
  put32(1, into: &threadLaneForProcess, at: 28)
  put64(0x1111, into: &threadLaneForProcess, at: 64)
  #expect(decodes(threadLaneForProcess))
  put64(0x1112, into: &threadLaneForProcess, at: 64)
  #expect(!decodes(threadLaneForProcess))

  var lyingRegisterCount = base
  put32(UInt32.max, into: &lyingRegisterCount, at: 72)
  #expect(!decodes(lyingRegisterCount))
}

@Test func exceptionReportVectorCountsMustEndExactlyAtTheMessageEnd() throws {
  let registers: [UInt64] = [1, 2, 3, 4, 5]
  let backtrace: [UInt64] = [6, 7, 8]
  let base = try encodedOffer(
    cause: .tagCheck, lane: .thread(threadKoid: 0x1111), registers: registers,
    backtrace: backtrace)
  #expect(decodes(base))

  // A count that runs past the body is malformed, and one that stops early
  // leaves trailing bytes rather than a second valid spelling.
  var longBacktrace = base
  let backtraceCountOffset = 80 + registers.count * 8
  put32(1_000, into: &longBacktrace, at: backtraceCountOffset)
  #expect(!decodes(longBacktrace))

  var shortBacktrace = base
  put32(UInt32(backtrace.count - 1), into: &shortBacktrace, at: backtraceCountOffset)
  #expect(!decodes(shortBacktrace))

  // The borrowing views expose exactly the vector extents, no more.
  try withReport(base) { decoded in
    let report = try #require(decoded)
    #expect(report.registers.word(at: 4) == 5)
    #expect(report.registers.word(at: 5) == nil)
    #expect(report.backtrace.word(at: 2) == 8)
    #expect(report.backtrace.word(at: 3) == nil)
  }
}

@Test func aarch64RegisterSnapshotInterpretsTheContractLayoutWithoutCopying() throws {
  let registers = (0..<34).map { UInt64(0x1000 + $0) }
  let bytes = try encodedOffer(
    cause: .breakpoint, lane: .thread(threadKoid: 0x1111), registers: registers,
    backtrace: [0x2222])
  try withReport(bytes) { decoded in
    let report = try #require(decoded)
    let snapshot = try #require(report.registers.aarch64)
    #expect(snapshot.x(0) == registers[0])
    #expect(snapshot.x(17) == registers[17])
    #expect(snapshot.x(30) == registers[30])
    #expect(snapshot.x(31) == nil)
    #expect(snapshot.x(-1) == nil)
    #expect(snapshot.stackPointer == registers[31])
    #expect(snapshot.programCounter == registers[32])
    #expect(snapshot.processorState == registers[33])
  }

  // Width is architecture evidence. One word fewer or more is never read as
  // a partial or padded aarch64 snapshot.
  for count in [33, 35] {
    let wrongWidth = try encodedOffer(
      cause: .breakpoint, lane: .thread(threadKoid: 0x1111),
      registers: Array(registers.prefix(33)) + (count == 35 ? [0xAAAA, 0xBBBB] : []),
      backtrace: [])
    try withReport(wrongWidth) { decoded in
      let report = try #require(decoded)
      #expect(report.registers.count == count)
      #expect(report.registers.aarch64 == nil)
    }
  }
}

@Test func x64RegisterSnapshotInterpretsTheCrossBackendLayoutWithoutCopying() throws {
  let registers = (0..<27).map { UInt64(0x4000 + $0) }
  let bytes = try encodedOffer(
    cause: .breakpoint, lane: .process(processKoid: 0x2222), registers: registers,
    backtrace: [0x3333])
  try withReport(bytes) { decoded in
    let report = try #require(decoded)
    let snapshot = try #require(report.registers.x64)
    #expect(snapshot.value(.r15) == registers[0])
    #expect(snapshot.value(.rbx) == registers[5])
    #expect(snapshot.value(.rdi) == registers[14])
    #expect(snapshot.value(.originalRax) == registers[15])
    #expect(snapshot.instructionPointer == registers[16])
    #expect(snapshot.flags == registers[18])
    #expect(snapshot.stackPointer == registers[19])
    #expect(snapshot.value(.gs) == registers[26])
    // Width remains architecture evidence: aarch64's 34-word snapshot is
    // never read as x64, and x64 is never read as aarch64.
    #expect(report.registers.aarch64 == nil)
  }

  for count in [26, 28] {
    var wrong = registers
    if count == 26 { wrong.removeLast() } else { wrong.append(0xFFFF) }
    let wrongWidth = try encodedOffer(
      cause: .breakpoint, lane: .process(processKoid: 0x2222), registers: wrong,
      backtrace: [])
    try withReport(wrongWidth) { decoded in
      let report = try #require(decoded)
      #expect(report.registers.count == count)
      #expect(report.registers.x64 == nil)
    }
  }
}

@Test func riscv64RegisterSnapshotInterpretsTheCrossBackendLayoutWithoutCopying() throws {
  let registers = (0..<32).map { UInt64(0x6000 + $0) }
  let bytes = try encodedOffer(
    cause: .undefinedInstruction, lane: .thread(threadKoid: 0x1111), registers: registers,
    backtrace: [0x4444])
  try withReport(bytes) { decoded in
    let report = try #require(decoded)
    let snapshot = try #require(report.registers.riscv64)
    #expect(snapshot.programCounter == registers[0])
    #expect(snapshot.returnAddress == registers[1])
    #expect(snapshot.stackPointer == registers[2])
    #expect(snapshot.value(.gp) == registers[3])
    #expect(snapshot.value(.s0) == registers[8])
    #expect(snapshot.value(.a0) == registers[10])
    #expect(snapshot.value(.a7) == registers[17])
    #expect(snapshot.value(.s11) == registers[27])
    #expect(snapshot.value(.t6) == registers[31])
    // The widths of the other architectures are not rv64 evidence.
    #expect(report.registers.aarch64 == nil)
    #expect(report.registers.x64 == nil)
    guard case .riscv64 = report.registers.snapshot(for: .riscv64) else {
      Issue.record("machine architecture did not select the rv64 snapshot")
      return
    }
    func absent(_ architecture: MachineInfo.Architecture) -> Bool {
      if case .none = report.registers.snapshot(for: architecture) { return true }
      return false
    }
    #expect(absent(.arm64))
    #expect(absent(.x64))
  }

  for count in [31, 33] {
    var wrong = registers
    if count == 31 { wrong.removeLast() } else { wrong.append(0xFFFF) }
    let wrongWidth = try encodedOffer(
      cause: .undefinedInstruction, lane: .thread(threadKoid: 0x1111), registers: wrong,
      backtrace: [])
    try withReport(wrongWidth) { decoded in
      let report = try #require(decoded)
      #expect(report.registers.count == count)
      #expect(report.registers.riscv64 == nil)
    }
  }
}

@Test func crashReportRegisterVectorHasTheSameAarch64Layout() throws {
  let registers = (0..<34).map { UInt64(0x2000 + $0) }
  let count = try #require(crashReportWireByteCount(registers: registers.count, backtrace: 1))
  var bytes = [UInt8](repeating: 0, count: count)
  let written: Int? = registers.withUnsafeBufferPointer { registerWords in
    [UInt64(0x9000)].withUnsafeBufferPointer { backtraceWords in
      guard
        let message = ExceptionMessage(
          cause: .permission, threadKoid: 0x1111, processKoid: 0x2222,
          faultingAddress: 0x3000, registers: registerWords, backtrace: backtraceWords)
      else { return nil }
      return bytes.withUnsafeMutableBytes { encodeCrashReport(message, into: $0) }
    }
  }
  #expect(written == count)
  try bytes.withUnsafeBytes { wire in
    let report = try #require(
      CrashReport(wire: wire, handles: UnsafeBufferPointer(start: nil, count: 0)))
    let snapshot = try #require(report.registers.aarch64)
    #expect(snapshot.x(0) == registers[0])
    #expect(snapshot.x(30) == registers[30])
    #expect(snapshot.stackPointer == registers[31])
    #expect(snapshot.programCounter == registers[32])
    #expect(snapshot.processorState == registers[33])
  }
}

@Test func crashReportRegisterVectorsHaveTheSameX64AndRv64Layouts() throws {
  func crashVector(_ registers: [UInt64]) throws -> [UInt8] {
    let count = try #require(crashReportWireByteCount(registers: registers.count, backtrace: 1))
    var bytes = [UInt8](repeating: 0, count: count)
    let written: Int? = registers.withUnsafeBufferPointer { registerWords in
      [UInt64(0x9000)].withUnsafeBufferPointer { backtraceWords in
        guard
          let message = ExceptionMessage(
            cause: .breakpoint, threadKoid: 0x1111, processKoid: 0x2222,
            faultingAddress: 0x3000, registers: registerWords, backtrace: backtraceWords)
        else { return nil }
        return bytes.withUnsafeMutableBytes { encodeCrashReport(message, into: $0) }
      }
    }
    #expect(written == count)
    return bytes
  }

  let x64Registers = (0..<27).map { UInt64(0x7100 + $0) }
  try crashVector(x64Registers).withUnsafeBytes { wire in
    let report = try #require(
      CrashReport(wire: wire, handles: UnsafeBufferPointer(start: nil, count: 0)))
    let snapshot = try #require(report.registers.x64)
    #expect(snapshot.value(.r15) == x64Registers[0])
    #expect(snapshot.instructionPointer == x64Registers[16])
    #expect(snapshot.stackPointer == x64Registers[19])
    let typed = report.registers.snapshot(for: .x64)
    guard case .x64 = typed else {
      Issue.record("machine architecture did not select the crash x64 snapshot")
      return
    }
    #expect(typed?.programCounter == x64Registers[16])
    #expect(typed?.stackPointer == x64Registers[19])
  }

  let rv64Registers = (0..<32).map { UInt64(0x8100 + $0) }
  try crashVector(rv64Registers).withUnsafeBytes { wire in
    let report = try #require(
      CrashReport(wire: wire, handles: UnsafeBufferPointer(start: nil, count: 0)))
    let snapshot = try #require(report.registers.riscv64)
    #expect(snapshot.programCounter == rv64Registers[0])
    #expect(snapshot.returnAddress == rv64Registers[1])
    #expect(snapshot.value(.t6) == rv64Registers[31])
    let typed = report.registers.snapshot(for: .riscv64)
    guard case .riscv64 = typed else {
      Issue.record("machine architecture did not select the crash rv64 snapshot")
      return
    }
    #expect(typed?.programCounter == rv64Registers[0])
    #expect(typed?.stackPointer == rv64Registers[2])
  }
}

@Test func exceptionReportDecodesEmptyBacktraceAndLargestCanonicalChannelMessage() throws {
  // An empty backtrace is canonical when the architecture proves no frame
  // precedes the faulting frame; only the register snapshot must be nonempty.
  let noFrames = try encodedOffer(
    cause: .alignment, lane: .process(processKoid: 0x2222), backtrace: [])
  try withReport(noFrames) { decoded in
    let report = try #require(decoded)
    #expect(report.backtrace.count == 0)
    #expect(report.backtrace.word(at: 0) == nil)
  }

  // 88 bytes of header, scalar fields and vector counts plus 8,181 u64
  // words is exactly the 65,536-byte channel-message maximum.
  let registers = [UInt64](repeating: 0x1111_2222_3333_4444, count: 4_091)
  let backtrace = [UInt64](repeating: 0x5555_6666_7777_8888, count: 4_090)
  let bytes = try encodedOffer(
    cause: .returnAddressIntegrity, lane: .systemCrashHandler,
    registers: registers, backtrace: backtrace)
  #expect(bytes.count == MessageEncoder.maximumBytes)

  try withReport(bytes) { decoded in
    let report = try #require(decoded)
    #expect(report.cause == .returnAddressIntegrity)
    #expect(report.registers.count == registers.count)
    #expect(report.backtrace.count == backtrace.count)
    #expect(report.registers.word(at: 0) == registers[0])
    #expect(report.registers.word(at: registers.count - 1) == registers.last)
    #expect(report.backtrace.word(at: 0) == backtrace[0])
    #expect(report.backtrace.word(at: backtrace.count - 1) == backtrace.last)
  }
}
