import Foundation
import LibTesseraNative
import TarwinCallKernel
import TarwinObject
import Testing

// Parity between the kernel's canonical crash-report writer/parser and the
// borrowing user-facing decoder. The kernel types stand for the producing
// system; `CrashReport` is what a process registered with Crash.setReporter
// reads from the channel message.

private func encodedReport(
  cause: CrashReportCause,
  thread: UInt64 = 0x1111,
  process: UInt64 = 0x2222,
  address: UInt64 = 0x3333_4444,
  registers: [UInt64] = [0xA0, 0xA1, 0xA2, 0xA3],
  backtrace: [UInt64] = [0xB0, 0xB1]
) throws -> [UInt8] {
  let count = try #require(crashReportWireByteCount(
    registers: registers.count, backtrace: backtrace.count))
  var bytes = [UInt8](repeating: 0, count: count)
  let exceptionCause: ExceptionCause
  switch cause {
  case .exception(let exception): exceptionCause = exception
  case .memoryError: exceptionCause = .pageNotMapped
  }
  let written: Int? = registers.withUnsafeBufferPointer { registerWords in
    backtrace.withUnsafeBufferPointer { backtraceWords in
      guard
        let message = ExceptionMessage(
          cause: exceptionCause, threadKoid: thread, processKoid: process,
          faultingAddress: address, registers: registerWords, backtrace: backtraceWords)
      else { return nil }
      return bytes.withUnsafeMutableBytes { out in
        encodeCrashReport(message, cause: cause, into: out)
      }
    }
  }
  #expect(written == count)
  return bytes
}

private func withReport<R>(
  _ bytes: [UInt8], handles: [Handle] = [], _ body: (CrashReport?) throws -> R
) rethrows -> R {
  try bytes.withUnsafeBytes { wire in
    try handles.withUnsafeBufferPointer { handleWords in
      try body(CrashReport(wire: wire, handles: handleWords))
    }
  }
}

private func decodes(_ bytes: [UInt8], handles: [Handle] = []) -> Bool {
  withReport(bytes, handles: handles) { $0 != nil }
}

private func put32(_ value: UInt32, into bytes: inout [UInt8], at offset: Int) {
  bytes.withUnsafeMutableBytes { Wire.put(value, $0, offset) }
}

private func put64(_ value: UInt64, into bytes: inout [UInt8], at offset: Int) {
  bytes.withUnsafeMutableBytes { Wire.put(value, $0, offset) }
}

@Test func crashReportDecodesEveryKernelCauseInCanonicalForm() throws {
  let causes: [(ExceptionCause, ExceptionReport.Cause, UInt32)] = [
    (.pageNotMapped, .pageNotMapped, 1),
    (.permission, .permission, 2),
    (.alignment, .alignment, 3),
    (.undefinedInstruction, .undefinedInstruction, 4),
    (.breakpoint, .breakpoint, 5),
    (.tirTrap(code: 0x2001), .tirTrap(code: 0x2001), 6),
    (.forwardEdgeIntegrity, .forwardEdgeIntegrity, 7),
    (.returnAddressIntegrity, .returnAddressIntegrity, 8),
    (.stackProtector, .stackProtector, 9),
    (.stackOverflowGuard, .stackOverflowGuard, 10),
    (.tagCheck, .tagCheck, 11),
    (.pointerAuthentication, .pointerAuthentication, 12),
    (.controlFlow, .controlFlow, 13),
    (.shadowStack, .shadowStack, 14),
  ]
  let registers: [UInt64] = [0x0101_0202_0303_0404, 0x1111_2121_3131_4141, 0x5151_6161_7171_8181]
  let backtrace: [UInt64] = [0xAAAA_0000_1111_2222, 0xBBBB_3333_4444_5555, 0xCCCC_6666_7777_8888]

  for (kernelCause, userCause, causeCode) in causes {
    let bytes = try encodedReport(
      cause: .exception(kernelCause), registers: registers, backtrace: backtrace)
    try withReport(bytes) { decoded in
      let report = try #require(decoded)
      #expect(report.cause == .exception(userCause))
      #expect(report.cause.tirRuntimeCode == kernelCause.tirRuntimeCode)
      #expect(report.reason & 0xffff == causeCode)
      #expect(report.reason >> 16 == UInt32(kernelCause.tirRuntimeCode ?? 0))
      #expect(report.threadKoid == 0x1111)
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

      try bytes.withUnsafeBytes { wire in
        let kernelDecoded = try #require(decodeCrashReport(bytes: wire))
        if case .exception(let decodedCause) = kernelDecoded.cause {
          #expect(decodedCause == kernelCause)
        } else {
          Issue.record("an exception crash decoded as memory termination")
        }
      }
    }
  }

  let memory = try encodedReport(cause: .memoryError)
  try withReport(memory) { decoded in
    let report = try #require(decoded)
    #expect(report.cause == .memoryError)
    #expect(report.reason == 15)
    #expect(report.cause.tirRuntimeCode == nil)
  }

  // An empty backtrace is canonical evidence for an architecture that proves
  // no frame precedes the faulting frame; only the register snapshot must
  // be nonempty.
  let noFrames = try encodedReport(cause: .exception(.alignment), backtrace: [])
  try withReport(noFrames) { decoded in
    let report = try #require(decoded)
    #expect(report.backtrace.count == 0)
    #expect(report.backtrace.word(at: 0) == nil)
  }

  #expect(CrashReport.ordinal == crashReportWireOrdinal())
  #expect(CrashReport.interfaceVersion == crashReportWireInterfaceVersion)
}

@Test func crashReportRefusesNonCanonicalOrForeignBytes() throws {
  let base = try encodedReport(cause: .exception(.pageNotMapped))
  #expect(decodes(base))

  // Reports carry no handles, even when the byte body is otherwise exact.
  #expect(!decodes(base, handles: [Handle(raw: 7)]))

  var trailing = base
  trailing.append(0)
  #expect(!decodes(trailing))
  #expect(!decodes(Array(base.dropLast())))

  for offset in [0, 8, 16, 20, 36] {
    var damaged = base
    damaged[offset] ^= 1
    #expect(!decodes(damaged))
  }

  var zeroThread = base
  put64(0, into: &zeroThread, at: 24)
  #expect(!decodes(zeroThread))

  var unknownCause = base
  put32(99, into: &unknownCause, at: 32)
  #expect(!decodes(unknownCause))

  var impossibleTirCombination = base
  put32(1 | (1 << 16), into: &impossibleTirCombination, at: 32)
  #expect(!decodes(impossibleTirCombination))

  var tirTrapWithoutCode = base
  put32(6, into: &tirTrapWithoutCode, at: 32)
  #expect(!decodes(tirTrapWithoutCode))

  var memoryErrorWithCode = base
  put32(15 | (1 << 16), into: &memoryErrorWithCode, at: 32)
  #expect(!decodes(memoryErrorWithCode))

  var noRegisters = base
  put64(0, into: &noRegisters, at: 48)
  #expect(!decodes(noRegisters))

  var partialRegisterWord = base
  put64(4, into: &partialRegisterWord, at: 48)
  #expect(!decodes(partialRegisterWord))

  var lyingRegisterCount = base
  put64(UInt64.max, into: &lyingRegisterCount, at: 48)
  #expect(!decodes(lyingRegisterCount))
}

@Test func crashReportVectorCountsMustEndExactlyAtTheMessageEnd() throws {
  let registers: [UInt64] = [1, 2, 3, 4, 5]
  let backtrace: [UInt64] = [6, 7, 8]
  let base = try encodedReport(
    cause: .exception(.tagCheck), registers: registers, backtrace: backtrace)
  #expect(decodes(base))

  let backtraceCountOffset = 56 + registers.count * 8
  var longBacktrace = base
  put64(1_000, into: &longBacktrace, at: backtraceCountOffset)
  #expect(!decodes(longBacktrace))

  var shortBacktrace = base
  put64(UInt64(backtrace.count - 1), into: &shortBacktrace, at: backtraceCountOffset)
  #expect(!decodes(shortBacktrace))

  try withReport(base) { decoded in
    let report = try #require(decoded)
    #expect(report.registers.word(at: 4) == 5)
    #expect(report.registers.word(at: 5) == nil)
    #expect(report.backtrace.word(at: 2) == 8)
    #expect(report.backtrace.word(at: 3) == nil)
  }
}

@Test func crashReportDecodesTheLargestCanonicalChannelMessage() throws {
  // 64 bytes of header, scalar fields and vector counts plus 8,184 u64
  // words is exactly the 65,536-byte channel-message maximum.
  let registers = [UInt64](repeating: 0x1111_2222_3333_4444, count: 4_092)
  let backtrace = [UInt64](repeating: 0x5555_6666_7777_8888, count: 4_092)
  let bytes = try encodedReport(
    cause: .exception(.returnAddressIntegrity), registers: registers, backtrace: backtrace)
  #expect(bytes.count == MessageEncoder.maximumBytes)

  try withReport(bytes) { decoded in
    let report = try #require(decoded)
    #expect(report.cause == .exception(.returnAddressIntegrity))
    #expect(report.registers.count == registers.count)
    #expect(report.backtrace.count == backtrace.count)
    #expect(report.registers.word(at: 0) == registers[0])
    #expect(report.registers.word(at: registers.count - 1) == registers.last)
    #expect(report.backtrace.word(at: 0) == backtrace[0])
    #expect(report.backtrace.word(at: backtrace.count - 1) == backtrace.last)
  }
}
