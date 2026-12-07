import TarwinTaskCore
import Testing

private func snapshotFor(_ isa: TaskISA, mutate: (inout [UInt64]) -> Void = { _ in }) -> ExceptionRegisterSnapshot {
  var words = [UInt64](repeating: 0, count: ExceptionRegisterSnapshotShape.wordCount(for: isa))
  mutate(&words)
  return words.withUnsafeBufferPointer { ExceptionRegisterSnapshot(isa: isa, words: $0)! }
}

private func withFrames<T>(
  _ frames: [UInt64], _ body: (UnsafeBufferPointer<UInt64>) throws -> T
) rethrows -> T {
  try frames.withUnsafeBufferPointer(body)
}

private func writeMessage(
  kind: SynchronousFaultKind = .unmappedPage,
  faultingAddress: UInt64 = 0,
  isa: TaskISA = .aarch64,
  frames: [UInt64] = [],
  outputSize: Int? = nil
) -> (outcome: ExceptionMessageWireWriteOutcome, bytes: [UInt8]) {
  let snapshot = snapshotFor(isa)
  let required = ExceptionMessageWire.byteCount(for: isa, frameCount: frames.count)
  var bytes = [UInt8](repeating: 0xAA, count: outputSize ?? required)
  let outcome = withFrames(frames) { frameBuffer in
    bytes.withUnsafeMutableBytes { buffer in
      ExceptionMessageWire.write(
        kind: kind,
        faultingAddress: faultingAddress,
        snapshot: snapshot,
        backtrace: frameBuffer,
        into: buffer)
    }
  }
  return (outcome, bytes)
}

@Test func wireRoundtripPreservesExactEvidenceAcrossEveryISA() {
  for isa in [TaskISA.aarch64, .x64, .rv64] {
    let frames: [UInt64] = [0x1000, 0x2000, 0x3000]
    let (outcome, bytes) = writeMessage(
      kind: .tagCheck, faultingAddress: 0xDEAD_0000, isa: isa, frames: frames)
    guard case .written(let byteCount) = outcome else {
      Issue.record("write refused: \(outcome)")
      return
    }
    #expect(byteCount == ExceptionMessageWire.byteCount(for: isa, frameCount: frames.count))
    let parsed = bytes.withUnsafeBytes { ExceptionMessageWire.parse($0) }
    guard case .valid(let value) = parsed else {
      Issue.record("parse refused: \(parsed)")
      return
    }
    #expect(value.kind == .tagCheck)
    #expect(value.runtimeCode == TIRRuntimeFault.tagCheck)
    #expect(value.faultingAddress == 0xDEAD_0000)
    #expect(value.snapshot.isa == isa)
    #expect(value.frameCount == 3)
    #expect(value.frame(at: 0) == 0x1000)
    #expect(value.frame(at: 1) == 0x2000)
    #expect(value.frame(at: 2) == 0x3000)
    #expect(value.frame(at: 3) == nil)
  }
}

@Test func wireLayoutMatchesCanonicalByteOrderExactly() {
  let frames: [UInt64] = [0x1122_3344_5566_7788]
  let (outcome, bytes) = writeMessage(
    kind: .forwardEdgeIntegrity, faultingAddress: 0x0102_0304_0506_0708,
    isa: .x64, frames: frames)
  guard case .written = outcome else {
    Issue.record("write refused")
    return
  }
  bytes.withUnsafeBytes { buffer in
    // Header: magic TEXM, version 1, kind 9, runtime code 12, all little-endian.
    #expect(buffer[0] == 0x4D && buffer[1] == 0x58 && buffer[2] == 0x45 && buffer[3] == 0x54)
    #expect(buffer[4] == 1 && buffer[5] == 0 && buffer[6] == 0 && buffer[7] == 0)
    #expect(buffer[8] == 9 && buffer[9] == 0 && buffer[10] == 0 && buffer[11] == 0)
    #expect(buffer[12] == 12 && buffer[13] == 0 && buffer[14] == 0 && buffer[15] == 0)
    #expect(buffer[16] == 0x08 && buffer[17] == 0x07 && buffer[18] == 0x06 && buffer[19] == 0x05)
    #expect(buffer[20] == 0x04 && buffer[21] == 0x03 && buffer[22] == 0x02 && buffer[23] == 0x01)
    #expect(buffer[24] == 1 && buffer[25] == 0 && buffer[26] == 0 && buffer[27] == 0)
    #expect(buffer[28] == 0 && buffer[29] == 0 && buffer[30] == 0 && buffer[31] == 0)
    // The embedded register snapshot begins with its own canonical header.
    #expect(buffer[32] == 0x53 && buffer[33] == 0x52 && buffer[34] == 0x58 && buffer[35] == 0x45)
    // The first backtrace frame follows the exact x64 snapshot extent.
    let frameOffset = 32 + ExceptionRegisterSnapshotWire.byteCount(for: .x64)
    #expect(buffer[frameOffset] == 0x88 && buffer[frameOffset + 1] == 0x77)
    #expect(buffer[frameOffset + 6] == 0x22 && buffer[frameOffset + 7] == 0x11)
  }
}

@Test func wireParseRefusesMalformedInputBeforeProducingAnyValue() {
  let (_, validBytes) = writeMessage(kind: .permission, isa: .rv64, frames: [1, 2])
  func parse(_ bytes: [UInt8]) -> ExceptionMessageWireAssessment {
    bytes.withUnsafeBytes { ExceptionMessageWire.parse($0) }
  }
  guard case .valid = parse(validBytes) else {
    Issue.record("reference message did not parse")
    return
  }

  // Short input.
  #expect(parse(Array(validBytes.prefix(10))) == .refused(.shortInput))
  #expect(parse(Array(validBytes.prefix(31))) == .refused(.shortInput))

  // Bad magic.
  var badMagic = validBytes
  badMagic[0] ^= 0xFF
  #expect(parse(badMagic) == .refused(.badMagic))

  // Unsupported version.
  var badVersion = validBytes
  badVersion[4] = 2
  #expect(parse(badVersion) == .refused(.unsupportedVersion(2)))

  // Nonzero reserved bytes.
  var badReserved = validBytes
  badReserved[28] = 1
  #expect(parse(badReserved) == .refused(.nonzeroReserved))

  // Unknown kind domain value.
  var badKind = validBytes
  badKind[8] = 99
  #expect(parse(badKind) == .refused(.unknownKind(99)))

  // Trailing or missing bytes break exactness.
  #expect(parse(validBytes + [0]) == .refused(.inexactByteCount(expected: validBytes.count, actual: validBytes.count + 1)))
  #expect(parse(Array(validBytes.dropLast())) == .refused(.inexactByteCount(expected: validBytes.count, actual: validBytes.count - 1)))

  // Corrupted embedded snapshot header is invalid snapshot evidence.
  var badSnapshot = validBytes
  badSnapshot[32] ^= 0xFF
  #expect(parse(badSnapshot) == .refused(.invalidSnapshot))
}

@Test func wireRuntimeCodeEvidenceIsExactForEveryKind() {
  // Kinds without a runtime code must carry zero on the wire.
  var bytes = writeMessage(kind: .alignment, isa: .aarch64).bytes
  bytes[12] = 5
  #expect(bytes.withUnsafeBytes { ExceptionMessageWire.parse($0) } == .refused(.inconsistentRuntimeCode))

  // Fixed-code kinds must restate their exact canonical code.
  var wrong = writeMessage(kind: .stackOverflowGuard, isa: .aarch64).bytes
  wrong[12] = 13
  #expect(wrong.withUnsafeBytes { ExceptionMessageWire.parse($0) } == .refused(.inconsistentRuntimeCode))

  // A TIR trap carries its nonzero trap-table code.
  let trap = writeMessage(kind: .tirTrap(code: 77), isa: .x64)
  guard case .valid(let trapValue) = trap.bytes.withUnsafeBytes({ ExceptionMessageWire.parse($0) })
  else {
    Issue.record("trap message did not parse")
    return
  }
  #expect(trapValue.kind == .tirTrap(code: 77))
  #expect(trapValue.runtimeCode == 77)

  // A zero or widened trap code is malformed evidence.
  var zeroTrap = writeMessage(kind: .tirTrap(code: 77), isa: .x64).bytes
  zeroTrap[12] = 0
  #expect(zeroTrap.withUnsafeBytes { ExceptionMessageWire.parse($0) } == .refused(.inconsistentRuntimeCode))
  var wideTrap = writeMessage(kind: .tirTrap(code: 77), isa: .x64).bytes
  wideTrap[14] = 1
  #expect(wideTrap.withUnsafeBytes { ExceptionMessageWire.parse($0) } == .refused(.inconsistentRuntimeCode))
}

@Test func wireWriteRefusalLeavesOutputUntouched() {
  let snapshot = snapshotFor(.aarch64)
  let frames: [UInt64] = Array(1...65)
  withFrames(frames) { frameBuffer in
    // Too many frames: nothing is written.
    var bytes = [UInt8](repeating: 0xAA, count: ExceptionMessageWire.maximumByteCount)
    let refusedFrames = bytes.withUnsafeMutableBytes { buffer in
      ExceptionMessageWire.write(
        kind: .breakpoint, faultingAddress: 0, snapshot: snapshot,
        backtrace: frameBuffer, into: buffer)
    }
    #expect(refusedFrames == .refused(.tooManyFrames(count: 65, maximum: 64)))
    #expect(bytes.allSatisfy { $0 == 0xAA })

    // Undersized output: nothing is written.
    let exact = ExceptionMessageWire.byteCount(for: .aarch64, frameCount: 2)
    var short = [UInt8](repeating: 0xAA, count: exact - 1)
    let refusedSize = short.withUnsafeMutableBytes { buffer in
      withFrames([1, 2]) { twoFrames in
        ExceptionMessageWire.write(
          kind: .breakpoint, faultingAddress: 0, snapshot: snapshot,
          backtrace: twoFrames, into: buffer)
      }
    }
    #expect(refusedSize == .refused(.outputTooSmall(required: exact, actual: exact - 1)))
    #expect(short.allSatisfy { $0 == 0xAA })
  }
}

@Test func wireMessageCompositionCopiesRegistersBeforeWriting() {
  // An ExceptionMessage whose borrowed registers do not match the ISA's
  // canonical shape is refused before any byte reaches the output.
  let registers = [UInt64](repeating: 0, count: 3)
  let backtrace: [UInt64] = [0x1000]
  let message = registers.withUnsafeBufferPointer { registerBuffer in
    backtrace.withUnsafeBufferPointer { frameBuffer in
      ExceptionMessage(
        kind: .unmappedPage, faultingAddress: 0x40,
        registers: registerBuffer, backtrace: frameBuffer)
    }
  }
  #expect(message != nil)
  var output = [UInt8](repeating: 0xAA, count: ExceptionMessageWire.maximumByteCount)
  let outcome = output.withUnsafeMutableBytes { buffer in
    message!.writeWire(isa: .aarch64, into: buffer)
  }
  #expect(outcome == .refused(.invalidSnapshot))
  #expect(output.allSatisfy { $0 == 0xAA })

  // Canonical-shape registers compose into a complete valid message.
  var canonical = [UInt64](repeating: 0, count: ExceptionRegisterSnapshotShape.wordCount(for: .x64))
  canonical[16] = 0xC0DE
  let good = canonical.withUnsafeBufferPointer { registerBuffer in
    backtrace.withUnsafeBufferPointer { frameBuffer in
      ExceptionMessage(
        kind: .controlFlow, faultingAddress: 0x50,
        registers: registerBuffer, backtrace: frameBuffer)
    }
  }
  let written = output.withUnsafeMutableBytes { buffer in
    good!.writeWire(isa: .x64, into: buffer)
  }
  guard case .written(let byteCount) = written else {
    Issue.record("composition write refused")
    return
  }
  let parsed = output.withUnsafeBytes { buffer in
    ExceptionMessageWire.parse(UnsafeRawBufferPointer(rebasing: buffer[0..<byteCount]))
  }
  guard case .valid(let value) = parsed else {
    Issue.record("composition parse refused")
    return
  }
  #expect(value.snapshot.interruptedPC == 0xC0DE)
  #expect(value.frameCount == 1)
  #expect(value.frame(at: 0) == 0x1000)
}

@Test func wireMaximumShapeStaysBoundedAndExact() {
  #expect(ExceptionMessageWire.maximumByteCount
    == 32 + ExceptionRegisterSnapshotWire.byteCount(for: .aarch64) + 64 * 8)
  let frames: [UInt64] = Array(0...63)
  let (outcome, bytes) = writeMessage(
    kind: .tagCheck, isa: .aarch64, frames: frames)
  guard case .written(let byteCount) = outcome else {
    Issue.record("maximum write refused")
    return
  }
  #expect(byteCount == ExceptionMessageWire.maximumByteCount)
  guard case .valid(let value) = bytes.withUnsafeBytes({ ExceptionMessageWire.parse($0) }) else {
    Issue.record("maximum parse refused")
    return
  }
  #expect(value.frameCount == 64)
}

@Test func wireWriteAndParseStayFixedCostAtMaximumShape() {
  let frames: [UInt64] = Array(0...63)
  let snapshot = snapshotFor(.aarch64) { words in
    for index in words.indices { words[index] = UInt64(index) ^ 0xA5A5 }
  }
  var output = [UInt8](repeating: 0, count: ExceptionMessageWire.maximumByteCount)
  measureKernelOperations {
    for _ in 0..<2_048 {
      let written = withFrames(frames) { frameBuffer in
        output.withUnsafeMutableBytes { buffer in
          ExceptionMessageWire.write(
            kind: .tagCheck, faultingAddress: 0x1000,
            snapshot: snapshot, backtrace: frameBuffer, into: buffer)
        }
      }
      guard case .written(let byteCount) = written else {
        Issue.record("message wire write failed in scale loop")
        return
      }
      let parsed = output.withUnsafeBytes { buffer in
        ExceptionMessageWire.parse(UnsafeRawBufferPointer(rebasing: buffer[0..<byteCount]))
      }
      guard case .valid(let value) = parsed, value.frameCount == 64 else {
        Issue.record("message wire roundtrip failed in scale loop")
        return
      }
    }
  }
}
