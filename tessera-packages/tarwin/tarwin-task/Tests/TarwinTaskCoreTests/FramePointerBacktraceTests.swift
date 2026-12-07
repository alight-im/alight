import TarwinTaskCore
import Testing

private func reader(_ words: [UInt64: UInt64]) -> (UInt64) -> UInt64? {
  { words[$0] }
}

private func captureWords(
  isa: TaskISA,
  pc: UInt64,
  fp: UInt64,
  capacity: Int,
  words: [UInt64: UInt64]
) -> (frames: [UInt64], capture: FrameBacktraceCapture) {
  var output = [UInt64](repeating: 0, count: capacity)
  return output.withUnsafeMutableBufferPointer { buffer in
    let capture = FramePointerBacktrace.capture(
      isa: isa, interruptedPC: pc, framePointer: fp, into: buffer, readWord: reader(words))
    return (Array(buffer.prefix(capture.frameCount)), capture)
  }
}

@Test func aarch64FrameChainCapturesInterruptedPCAndReturnAddresses() {
  let result = captureWords(
    isa: .aarch64, pc: 0x1f00, fp: 0x1000, capacity: 8,
    words: [
      0x1000: 0x1100, 0x1008: 0x2000,
      0x1100: 0, 0x1108: 0x2100,
    ])
  #expect(result.frames == [0x1f00, 0x2000, 0x2100])
  #expect(result.capture.termination == .zeroFramePointer)
  #expect(result.capture.complete)
}

@Test func x64FrameChainUsesFramePointerRecordAndEightByteAlignment() {
  let result = captureWords(
    isa: .x64, pc: 0x3000, fp: 0x1008, capacity: 8,
    words: [
      0x1008: 0x1018, 0x1010: 0x4000,
      0x1018: 0, 0x1020: 0x4100,
    ])
  #expect(result.frames == [0x3000, 0x4000, 0x4100])
  #expect(result.capture.termination == .zeroFramePointer)
}

@Test func rv64FrameChainReadsSavedFrameBelowTheFramePointer() {
  let result = captureWords(
    isa: .rv64, pc: 0x5000, fp: 0x1080, capacity: 8,
    words: [
      // Deliberately absent from fp/fp+8: a positive-layout implementation
      // cannot manufacture this chain.
      0x1070: 0x1100, 0x1078: 0x6000,
      0x10f0: 0, 0x10f8: 0x6100,
    ])
  #expect(result.frames == [0x5000, 0x6000, 0x6100])
  #expect(result.capture.termination == .zeroFramePointer)
}

@Test func malformedCyclesAndNonIncreasingFramesStopWithoutRepeating() {
  let cyclic = captureWords(
    isa: .aarch64, pc: 0x100, fp: 0x2000, capacity: 16,
    words: [0x2000: 0x2000, 0x2008: 0x300])
  #expect(cyclic.frames == [0x100])
  #expect(cyclic.capture.termination == .invalidFrameChain)

  let downward = captureWords(
    isa: .aarch64, pc: 0x100, fp: 0x2000, capacity: 16,
    words: [0x2000: 0x1000, 0x2008: 0x300])
  #expect(downward.frames == [0x100])
  #expect(downward.capture.termination == .invalidFrameChain)
}

@Test func unreadableMisalignedAndOverflowingFrameEvidencePreservesTheProvedPrefix() {
  let unreadable = captureWords(
    isa: .aarch64, pc: 0x100, fp: 0x2000, capacity: 8, words: [:])
  #expect(unreadable.frames == [0x100])
  #expect(unreadable.capture.termination == .unreadableFrame)

  let misaligned = captureWords(
    isa: .aarch64, pc: 0x100, fp: 0x2008, capacity: 8, words: [:])
  #expect(misaligned.frames == [0x100])
  #expect(misaligned.capture.termination == .misalignedFramePointer)

  let overflow = captureWords(
    isa: .x64, pc: 0x100, fp: UInt64.max - 7, capacity: 8, words: [:])
  #expect(overflow.frames == [0x100])
  #expect(overflow.capture.termination == .malformedFramePointer)

  let rvMisaligned = captureWords(
    isa: .rv64, pc: 0x100, fp: 8, capacity: 8, words: [:])
  #expect(rvMisaligned.frames == [0x100])
  #expect(rvMisaligned.capture.termination == .misalignedFramePointer)
}

@Test func outputBoundIsExactAndDoesNotReadAnotherFrameRecord() {
  var reads: [UInt64] = []
  var output = [UInt64](repeating: 0, count: 2)
  let capture = output.withUnsafeMutableBufferPointer { buffer in
    FramePointerBacktrace.capture(
      isa: .aarch64, interruptedPC: 0x100, framePointer: 0x2000, into: buffer
    ) { address in
      reads.append(address)
      return address == 0x2000 ? 0x2100 : 0x300
    }
  }
  #expect(Array(output.prefix(capture.frameCount)) == [0x100, 0x300])
  #expect(capture.termination == .outputFull)
  // Exactly the first frame record is read. After its return address fills the
  // bounded output, unwinding stops before touching the caller record.
  #expect(reads == [0x2000, 0x2008])
}

@Test func exceptionCapturePublishesTheExactBacktracePrefixAndTerminator() {
  var storage = [UInt64](repeating: 0, count: 4)
  var registers = [UInt64](repeating: 0, count: ExceptionRegisterSnapshotShape.wordCount(for: .aarch64))
  registers[29] = 0x2000
  registers[32] = 0x1000
  storage.withUnsafeMutableBufferPointer { backtraceStorage in
    registers.withUnsafeBufferPointer { registerBuffer in
      let captured = ExceptionCapture.message(
        isa: .aarch64, kind: .tagCheck, faultingAddress: 0xdead,
        interruptedPC: 0x1000, framePointer: 0x2000,
        registers: registerBuffer, backtraceStorage: backtraceStorage,
        readWord: reader([0x2000: 0, 0x2008: 0x1800]))
      #expect(captured != nil)
      #expect(captured?.backtraceCapture.termination == .zeroFramePointer)
      #expect(captured?.backtraceCapture.frameCount == 2)
      #expect(captured?.message.runtimeCode == TIRRuntimeFault.tagCheck)
      if let backtrace = captured?.message.backtrace {
        #expect(Array(backtrace) == [0x1000, 0x1800])
      }
    }
  }
}

@Test func invalidInterruptedPCProducesNoExceptionMessage() {
  var storage = [UInt64](repeating: 0, count: 2)
  let registers = [UInt64](repeating: 0, count: ExceptionRegisterSnapshotShape.wordCount(for: .x64))
  storage.withUnsafeMutableBufferPointer { backtraceStorage in
    registers.withUnsafeBufferPointer { registerBuffer in
      let captured = ExceptionCapture.message(
        isa: .x64, kind: .breakpoint, faultingAddress: 0,
        interruptedPC: 0, framePointer: 0,
        registers: registerBuffer, backtraceStorage: backtraceStorage,
        readWord: reader([:]))
      #expect(captured == nil)
    }
  }
}

@Test func deepChainCaptureCostIsBoundedByOutputCapacity() {
  var words: [UInt64: UInt64] = [:]
  let frame: UInt64 = 0x10_0000
  for index in 0..<512 {
    let current = frame + UInt64(index * 0x100)
    let next = index == 511 ? 0 : current + 0x100
    words[current] = next
    words[current + 8] = 0x2000 + UInt64(index)
  }
  measureKernelOperations {
    let result = captureWords(
      isa: .aarch64, pc: 0x1000, fp: frame, capacity: 256, words: words)
    #expect(result.capture.frameCount == 256)
    #expect(result.capture.termination == .outputFull)
    #expect(result.frames.first == 0x1000)
    #expect(result.frames.last == 0x2000 + 254)
  }
}
