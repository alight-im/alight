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
    (.thread(threadKoid: 0x101), .thread(threadKoid: 0x101)),
    (.process(processKoid: 0x202), .process(processKoid: 0x202)),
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
  let base = try encodedOffer(cause: .pageNotMapped, lane: .process(processKoid: 0x202))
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

  var subjectlessLane = base
  zero(&subjectlessLane, 64..<72)
  #expect(!decodes(subjectlessLane))

  var noRegisters = base
  zero(&noRegisters, 72..<80)
  #expect(!decodes(noRegisters))

  var lyingRegisterCount = base
  put32(UInt32.max, into: &lyingRegisterCount, at: 72)
  #expect(!decodes(lyingRegisterCount))
}

@Test func exceptionReportVectorCountsMustEndExactlyAtTheMessageEnd() throws {
  let registers: [UInt64] = [1, 2, 3, 4, 5]
  let backtrace: [UInt64] = [6, 7, 8]
  let base = try encodedOffer(
    cause: .tagCheck, lane: .thread(threadKoid: 0x101), registers: registers,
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
