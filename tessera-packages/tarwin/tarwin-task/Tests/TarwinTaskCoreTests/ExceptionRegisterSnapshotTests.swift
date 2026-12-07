import TarwinTaskCore
import Testing

private func registerWords(for isa: TaskISA, body: (inout [UInt64]) -> Void = { _ in }) -> [UInt64] {
  var words = [UInt64](repeating: 0, count: ExceptionRegisterSnapshotShape.wordCount(for: isa))
  body(&words)
  return words
}

private func withRegisters<T>(
  for isa: TaskISA,
  mutate: (inout [UInt64]) -> Void = { _ in },
  _ body: (UnsafeBufferPointer<UInt64>) throws -> T
) rethrows -> T {
  var words = registerWords(for: isa)
  mutate(&words)
  return try words.withUnsafeBufferPointer(body)
}

@Test func canonicalRegisterShapesExposeArchitecturalControlWords() {
  #expect(ExceptionRegisterSnapshotShape.wordCount(for: .aarch64) == 40)
  #expect(ExceptionRegisterSnapshotShape.wordCount(for: .x64) == 27)
  #expect(ExceptionRegisterSnapshotShape.wordCount(for: .rv64) == 37)

  withRegisters(for: .aarch64, mutate: { words in
    words[29] = 0x2900
    words[32] = 0x3200
    words[35] = 0x3500
    words[38] = 0x3800
  }) { words in
    #expect(ExceptionRegisterSnapshotShape.validate(isa: .aarch64, words: words))
    #expect(ExceptionRegisterSnapshotShape.interruptedPC(isa: .aarch64, words: words) == 0x3200)
    #expect(ExceptionRegisterSnapshotShape.framePointer(isa: .aarch64, words: words) == 0x2900)
    #expect(ExceptionRegisterSnapshotShape.threadPointer(isa: .aarch64, words: words) == 0x3500)
    #expect(ExceptionRegisterSnapshotShape.userShadowStackPointer(isa: .aarch64, words: words) == 0x3800)
  }

  withRegisters(for: .x64, mutate: { words in
    words[6] = 0x600
    words[16] = 0x1600
    words[24] = 0x2400
    words[26] = 0x2600
  }) { words in
    #expect(ExceptionRegisterSnapshotShape.validate(isa: .x64, words: words))
    #expect(ExceptionRegisterSnapshotShape.interruptedPC(isa: .x64, words: words) == 0x1600)
    #expect(ExceptionRegisterSnapshotShape.framePointer(isa: .x64, words: words) == 0x600)
    #expect(ExceptionRegisterSnapshotShape.threadPointer(isa: .x64, words: words) == 0x2600)
    #expect(ExceptionRegisterSnapshotShape.userShadowStackPointer(isa: .x64, words: words) == 0x2400)
  }

  withRegisters(for: .rv64, mutate: { words in
    words[3] = 0x300
    words[7] = 0x700
    words[31] = 0x3100
    words[36] = 0x3600
  }) { words in
    #expect(ExceptionRegisterSnapshotShape.validate(isa: .rv64, words: words))
    #expect(ExceptionRegisterSnapshotShape.interruptedPC(isa: .rv64, words: words) == 0x3100)
    #expect(ExceptionRegisterSnapshotShape.framePointer(isa: .rv64, words: words) == 0x700)
    #expect(ExceptionRegisterSnapshotShape.threadPointer(isa: .rv64, words: words) == 0x300)
    #expect(ExceptionRegisterSnapshotShape.userShadowStackPointer(isa: .rv64, words: words) == 0x3600)
  }
}

@Test func snapshotCopyIsExactAndIndependentOfBorrowedTrapStorage() {
  var words = registerWords(for: .aarch64) { values in
    for index in values.indices { values[index] = UInt64(index + 1) * 0x100 }
  }
  let copied = words.withUnsafeBufferPointer { buffer in
    ExceptionRegisterSnapshot(isa: .aarch64, words: buffer)
  }
  #expect(copied != nil)
  words[0] = 0xffff
  words[39] = 0xeeee
  #expect(copied?.word(at: 0) == 0x100)
  #expect(copied?.word(at: 39) == 0x28_00)
  #expect(copied?.word(at: 40) == nil)
  #expect(copied?.interruptedPC == 0x21_00)
  #expect(copied?.framePointer == 0x1e_00)
  #expect(copied?.threadPointer == 0x24_00)
  #expect(copied?.userShadowStackPointer == 0x27_00)

  let short = [UInt64](repeating: 0, count: 39)
  let rejected = short.withUnsafeBufferPointer { buffer in
    ExceptionRegisterSnapshot(isa: .aarch64, words: buffer)
  }
  #expect(rejected == nil)
}

@Test func registerSnapshotWireRoundTripsCanonicallyAndRefusesMalformedRecords() throws {
  let source = try #require(withRegisters(for: .rv64, mutate: { words in
    for index in words.indices { words[index] = 0x1000 + UInt64(index * 17) }
  }) { ExceptionRegisterSnapshot(isa: .rv64, words: $0) })

  var output = [UInt8](repeating: 0, count: ExceptionRegisterSnapshotWire.byteCount(for: .rv64))
  let written = output.withUnsafeMutableBytes { buffer in
    ExceptionRegisterSnapshotWire.write(source, into: buffer)
  }
  #expect(written == .written(byteCount: output.count))

  let parsed = output.withUnsafeBytes { buffer in
    ExceptionRegisterSnapshotWire.parse(buffer)
  }
  guard case .valid(let roundTrip) = parsed else {
    Issue.record("canonical register snapshot wire did not parse")
    return
  }
  #expect(roundTrip == source)
  #expect(roundTrip.interruptedPC == source.interruptedPC)

  output[8] = 99
  let unknownISA = output.withUnsafeBytes { buffer in
    ExceptionRegisterSnapshotWire.parse(buffer)
  }
  #expect(unknownISA == .refused(.unknownISA(99)))
}

@Test func registerSnapshotWireValidationCoversCountShapeReservedBytesAndExactLength() throws {
  let source = try #require(withRegisters(for: .x64, mutate: { _ in }) {
    ExceptionRegisterSnapshot(isa: .x64, words: $0)
  })
  var output = [UInt8](repeating: 0, count: ExceptionRegisterSnapshotWire.byteCount(for: .x64))
  let written = output.withUnsafeMutableBytes { buffer in
    ExceptionRegisterSnapshotWire.write(source, into: buffer)
  }
  #expect(written == .written(byteCount: output.count))

  output[12] = 26
  let badCount = output.withUnsafeBytes { ExceptionRegisterSnapshotWire.parse($0) }
  #expect(badCount == .refused(.wordCountMismatch(expected: 27, actual: 26)))
  output[12] = 27

  output[9] = 1
  let reserved = output.withUnsafeBytes { ExceptionRegisterSnapshotWire.parse($0) }
  #expect(reserved == .refused(.nonzeroReserved))
  output[9] = 0

  let short = output.withUnsafeBytes { buffer in
    ExceptionRegisterSnapshotWire.parse(UnsafeRawBufferPointer(rebasing: buffer.dropLast()))
  }
  let expected = ExceptionRegisterSnapshotWire.byteCount(for: .x64)
  #expect(short == .refused(.inexactByteCount(expected: expected, actual: expected - 1)))

  output.append(0)
  let long = output.withUnsafeBytes { ExceptionRegisterSnapshotWire.parse($0) }
  #expect(long == .refused(.inexactByteCount(expected: expected, actual: expected + 1)))
  output.removeLast()

  output[4] = 2
  let version = output.withUnsafeBytes { ExceptionRegisterSnapshotWire.parse($0) }
  #expect(version == .refused(.unsupportedVersion(2)))
}

@Test func undersizedRegisterWireOutputIsUnchanged() throws {
  let source = try #require(withRegisters(for: .aarch64, mutate: { _ in }) {
    ExceptionRegisterSnapshot(isa: .aarch64, words: $0)
  })
  var output = [UInt8](repeating: 0xa5, count: ExceptionRegisterSnapshotWire.byteCount(for: .aarch64) - 1)
  let outcome = output.withUnsafeMutableBytes { buffer in
    ExceptionRegisterSnapshotWire.write(source, into: buffer)
  }
  #expect(outcome == .outputTooSmall(
    required: ExceptionRegisterSnapshotWire.byteCount(for: .aarch64), actual: output.count))
  #expect(output.allSatisfy { $0 == 0xa5 })
}

@Test func captureRejectsRegistersThatDisagreeWithDecodedTrapScalars() {
  var storage = [UInt64](repeating: 0, count: 4)
  var registers = registerWords(for: .aarch64)
  registers[29] = 0x2000
  registers[32] = 0x1000
  var reads: [UInt64] = []
  let result = storage.withUnsafeMutableBufferPointer { backtrace in
    registers.withUnsafeBufferPointer { registerBuffer in
      ExceptionCapture.capture(
        isa: .aarch64, kind: .breakpoint, faultingAddress: 0,
        interruptedPC: 0x1000, framePointer: 0x3000,
        registers: registerBuffer, backtraceStorage: backtrace
      ) { address in
        reads.append(address)
        return nil
      }
    }
  }
  #expect(result.message == nil)
  #expect(result.backtraceCapture.termination == .captureNotAttempted)
  #expect(reads.isEmpty)
}

@Test func captureRejectsMalformedRegisterShapeBeforeReadingUserFrames() {
  var storage = [UInt64](repeating: 0, count: 4)
  let malformedRegisters: [UInt64] = [1, 2, 3]
  var reads: [UInt64] = []
  let result = storage.withUnsafeMutableBufferPointer { backtrace in
    malformedRegisters.withUnsafeBufferPointer { registers in
      ExceptionCapture.capture(
        isa: .aarch64, kind: .breakpoint, faultingAddress: 0,
        interruptedPC: 0x1000, framePointer: 0x2000,
        registers: registers, backtraceStorage: backtrace
      ) { address in
        reads.append(address)
        return nil
      }
    }
  }
  #expect(result.message == nil)
  #expect(result.backtraceCapture.frameCount == 0)
  #expect(result.backtraceCapture.termination == .captureNotAttempted)
  #expect(reads.isEmpty)
}

@Test func registerCopyAndWireValidationStayFixedAtMaximumShape() throws {
  let source = try #require(withRegisters(for: .aarch64, mutate: { words in
    for index in words.indices { words[index] = UInt64(index) ^ 0x5a5a }
  }) { ExceptionRegisterSnapshot(isa: .aarch64, words: $0) })
  var output = [UInt8](repeating: 0, count: ExceptionRegisterSnapshotWire.byteCount(for: .aarch64))
  measureKernelOperations {
    for _ in 0..<2_048 {
      let written = output.withUnsafeMutableBytes { buffer in
        ExceptionRegisterSnapshotWire.write(source, into: buffer)
      }
      guard case .written = written else {
        Issue.record("register wire write failed in scale loop")
        return
      }
      let parsed = output.withUnsafeBytes { buffer in
        ExceptionRegisterSnapshotWire.parse(buffer)
      }
      guard case .valid(let copy) = parsed, copy == source else {
        Issue.record("register wire roundtrip failed in scale loop")
        return
      }
    }
  }
}
