import Testing
import TarwinArchX64

/// Recoverable memory whose absent words model a copy fault. Dictionary
/// storage is host-test machinery only; the architecture walker itself uses
/// fixed caller-provided output storage.
private struct ChainMemory: X64CallChainMemory {
  var words: [UInt64: UInt64]
  var reads: [UInt64] = []

  init(_ words: [UInt64: UInt64]) { self.words = words }

  mutating func readWord(at address: UInt64) -> UInt64? {
    reads.append(address)
    return words[address]
  }
}

private func userBounds(
  _ lower: UInt64 = 0x1000,
  _ upper: UInt64 = 0x5000
) throws -> X64FrameChainBounds {
  try #require(
    X64FrameChainBounds(
      lowerBound: lower, upperBound: upper, space: .user, la57: false))
}

private func walkUser(
  seed: UInt64 = 0x200,
  firstFrame: UInt64,
  bounds: X64FrameChainBounds,
  memory: inout ChainMemory,
  capacity: Int = 16
) -> (X64FrameChainWalkResult, [UInt64]) {
  var output = [UInt64](repeating: 0, count: capacity)
  let result = output.withUnsafeMutableBufferPointer { buffer in
    x64WalkFrameChain(
      seedInstructionPointer: seed,
      firstFramePointer: firstFrame,
      bounds: bounds,
      space: .user,
      memory: &memory,
      into: buffer)
  }
  return (result, output)
}

@Test func frameChainBoundsRequireCanonicalCompleteAlignedRecords() throws {
  let bounds = try userBounds()
  #expect(bounds.containsFrame(at: 0x1000))
  #expect(!bounds.containsFrame(at: 0x1001))
  #expect(!bounds.containsFrame(at: 0x0fff))
  #expect(!bounds.containsFrame(at: 0x4ff8))
  #expect(bounds.containsFrame(at: 0x4ff0))

  #expect(X64FrameChainBounds(lowerBound: 0x1000, upperBound: 0x1008, space: .user) == nil)
  #expect(X64FrameChainBounds(lowerBound: 0x1000, upperBound: 0x1000, space: .user) == nil)
  #expect(
    X64FrameChainBounds(
      lowerBound: x64KernelHalfBase(la57: false), upperBound: 0x2000, space: .user) == nil)
  #expect(
    X64FrameChainBounds(
      lowerBound: x64KernelHalfBase(la57: false),
      upperBound: x64KernelHalfBase(la57: false) + 0x1000,
      space: .kernel) != nil)
}

@Test func frameChainWalkProducesSeedThenExactCallers() throws {
  var memory = ChainMemory([
    0x1100: 0x1200, 0x1108: 0x31,
    0x1200: 0x1300, 0x1208: 0x71,
    0x1300: 0, 0x1308: 0x95,
  ])
  let (result, output) = walkUser(
    firstFrame: 0x1100, bounds: try userBounds(), memory: &memory)
  #expect(result.termination == .completed)
  #expect(result.framesWritten == 4)
  #expect(Array(output.prefix(4)) == [0x200, 0x31, 0x71, 0x95])
  #expect(memory.reads == [0x1100, 0x1108, 0x1200, 0x1208, 0x1300, 0x1308])
}

@Test func absentFramePointerProducesSeedOnlyCompleteChain() throws {
  var memory = ChainMemory([:])
  let (result, output) = walkUser(
    firstFrame: 0, bounds: try userBounds(), memory: &memory, capacity: 4)
  #expect(result == X64FrameChainWalkResult(framesWritten: 1, termination: .completed))
  #expect(output[0] == 0x200)
  #expect(memory.reads.isEmpty)
}

@Test func frameChainRejectsNonMonotonicOrCyclicNextPointerBeforeFollowingIt() throws {
  var memory = ChainMemory([
    0x1100: 0x1100, 0x1108: 0x31
  ])
  let (result, output) = walkUser(
    firstFrame: 0x1100, bounds: try userBounds(), memory: &memory)
  #expect(result.termination == .invalidFramePointer)
  #expect(result.framesWritten == 2)
  #expect(Array(output.prefix(2)) == [0x200, 0x31])
  #expect(memory.reads == [0x1100, 0x1108])
}

@Test func frameChainFailClosedOnUnreadableMemoryAndCrossHalfReturn() throws {
  var unreadable = ChainMemory([0x1100: 0x1200])
  let missing = walkUser(
    firstFrame: 0x1100, bounds: try userBounds(), memory: &unreadable)
  #expect(missing.0.termination == .unreadableMemory)
  #expect(missing.0.framesWritten == 1)

  var crossHalf = ChainMemory([
    0x1100: 0x1200, 0x1108: x64KernelHalfBase(la57: false) + 0x100
  ])
  let crossed = walkUser(
    firstFrame: 0x1100, bounds: try userBounds(), memory: &crossHalf)
  #expect(crossed.0.termination == .invalidReturnAddress)
  #expect(crossed.0.framesWritten == 1)

  var invalidSeed = ChainMemory([:])
  let seeded = walkUser(
    seed: x64KernelHalfBase(la57: false), firstFrame: 0,
    bounds: try userBounds(), memory: &invalidSeed)
  #expect(seeded.0 == X64FrameChainWalkResult(framesWritten: 0, termination: .invalidSeed))
  #expect(invalidSeed.reads.isEmpty)
}

@Test func frameChainCapacityIsExactAndDoesNotReadOneFrameTooFar() throws {
  var memory = ChainMemory([
    0x1100: 0x1200, 0x1108: 0x31,
    0x1200: 0x1300, 0x1208: 0x71,
    0x1300: 0, 0x1308: 0x95,
  ])
  let (result, output) = walkUser(
    firstFrame: 0x1100, bounds: try userBounds(), memory: &memory, capacity: 3)
  #expect(result.termination == .capacityReached)
  #expect(result.framesWritten == 3)
  #expect(output == [0x200, 0x31, 0x71])
  #expect(memory.reads == [0x1100, 0x1108, 0x1200, 0x1208])
}

@Test func userShadowWindowAcceptsEmptyAndActiveAlignedUserRanges() {
  #expect(X64UserShadowChainWindow(pointer: 0x5000, end: 0x5000) != nil)
  let window = X64UserShadowChainWindow(pointer: 0x4fe8, end: 0x5000)
  #expect(window?.entries == 3)
  #expect(X64UserShadowChainWindow(pointer: 0x4fe9, end: 0x5000) == nil)
  #expect(X64UserShadowChainWindow(pointer: 0x5000, end: 0x4ff8) == nil)
  #expect(
    X64UserShadowChainWindow(
      pointer: x64KernelHalfBase(la57: false), end: x64KernelHalfBase(la57: false) + 0x1000) == nil)
}

private func walkShadow(
  pointer: UInt64,
  end: UInt64,
  memory: inout ChainMemory,
  capacity: Int = 8
) -> (X64ShadowChainWalkResult, [UInt64]) {
  var output = [UInt64](repeating: 0, count: capacity)
  guard let window = X64UserShadowChainWindow(pointer: pointer, end: end) else {
    return (X64ShadowChainWalkResult(framesWritten: 0, termination: .invalidShadowStack), output)
  }
  let result = output.withUnsafeMutableBufferPointer { buffer in
    x64WalkUserShadowChain(window: window, memory: &memory, into: buffer)
  }
  return (result, output)
}

@Test func userShadowChainWalksContiguousReturnAddressesTowardTheEnd() {
  var memory = ChainMemory([
    0x4fe8: 0x31,
    0x4ff0: 0x71,
    0x4ff8: 0x95,
  ])
  let (result, output) = walkShadow(pointer: 0x4fe8, end: 0x5000, memory: &memory)
  #expect(result == X64ShadowChainWalkResult(framesWritten: 3, termination: .completed))
  #expect(Array(output.prefix(3)) == [0x31, 0x71, 0x95])
  #expect(memory.reads == [0x4fe8, 0x4ff0, 0x4ff8])

  var emptyMemory = ChainMemory([:])
  let empty = walkShadow(pointer: 0x5000, end: 0x5000, memory: &emptyMemory, capacity: 0)
  #expect(empty.0 == X64ShadowChainWalkResult(framesWritten: 0, termination: .completed))
  #expect(emptyMemory.reads.isEmpty)
}

@Test func userShadowChainRejectsMalformedReturnEvidenceWithoutIncludingIt() {
  var zero = ChainMemory([0x4ff8: 0])
  let zeroResult = walkShadow(pointer: 0x4ff8, end: 0x5000, memory: &zero)
  #expect(zeroResult.0.termination == .invalidReturnAddress)
  #expect(zeroResult.0.framesWritten == 0)

  var kernel = ChainMemory([0x4ff8: x64KernelHalfBase(la57: false) + 0x40])
  let kernelResult = walkShadow(pointer: 0x4ff8, end: 0x5000, memory: &kernel)
  #expect(kernelResult.0.termination == .invalidReturnAddress)
  #expect(kernelResult.0.framesWritten == 0)

  var missing = ChainMemory([:])
  let missingResult = walkShadow(pointer: 0x4ff8, end: 0x5000, memory: &missing)
  #expect(missingResult.0.termination == .unreadableMemory)
  #expect(missingResult.0.framesWritten == 0)
}

@Test func userShadowCapacityStopsBeforeReadingBeyondOutput() {
  var memory = ChainMemory([
    0x4fe8: 0x31,
    0x4ff0: 0x71,
    0x4ff8: 0x95,
  ])
  let (result, output) = walkShadow(
    pointer: 0x4fe8, end: 0x5000, memory: &memory, capacity: 2)
  #expect(result.termination == .capacityReached)
  #expect(result.framesWritten == 2)
  #expect(Array(output.prefix(2)) == [0x31, 0x71])
  #expect(memory.reads == [0x4fe8, 0x4ff0])
}

@Test func frameAndShadowCallerPositionsAreComparedWithoutInventingEvidence() {
  var frame = [UInt64](repeating: 0, count: 4)
  var shadow = [UInt64](repeating: 0, count: 3)
  frame[0] = 0x200
  frame[1] = 0x31
  frame[2] = 0x71
  shadow[0] = 0x31
  shadow[1] = 0x71
  shadow[2] = 0x95
  frame.withUnsafeBufferPointer { frameBuffer in
    shadow.withUnsafeBufferPointer { shadowBuffer in
      #expect(x64CallerChainsAgree(frameChain: frameBuffer, shadowChain: shadowBuffer, callerIndex: 0) == true)
      #expect(x64CallerChainsAgree(frameChain: frameBuffer, shadowChain: shadowBuffer, callerIndex: 1) == true)
      #expect(x64CallerChainsAgree(frameChain: frameBuffer, shadowChain: shadowBuffer, callerIndex: 2) == nil)
      #expect(x64CallerChainsAgree(frameChain: frameBuffer, shadowChain: shadowBuffer, callerIndex: .max) == nil)
    }
  }
  frame[2] = 0x72
  frame.withUnsafeBufferPointer { frameBuffer in
    shadow.withUnsafeBufferPointer { shadowBuffer in
      #expect(x64CallerChainsAgree(frameChain: frameBuffer, shadowChain: shadowBuffer, callerIndex: 1) == false)
    }
  }
}

@Test func frameChainWalkCostAndOutputRemainExactAtTraceScale() throws {
  // A 1,024-frame synthetic chain is far beyond the trace record's caller
  // cap. Strictly increasing frame pointers prove termination without a
  // visited table, so the walk reads exactly two words per frame and writes
  // exactly capacity entries.
  var words: [UInt64: UInt64] = [:]
  var frame: UInt64 = 0x1000
  var index: UInt64 = 0
  while index < 1_024 {
    let next = index == 1_023 ? 0 : frame + 0x10
    words[frame] = next
    words[frame + 8] = 0x40 + index
    frame = next == 0 ? frame : next
    index += 1
  }
  var memory = ChainMemory(words)
  let bounds = try #require(
    X64FrameChainBounds(lowerBound: 0x1000, upperBound: 0x5100, space: .user))
  var output = [UInt64](repeating: 0, count: 1_025)
  let result = output.withUnsafeMutableBufferPointer { buffer in
    x64WalkFrameChain(
      seedInstructionPointer: 0x20,
      firstFramePointer: 0x1000,
      bounds: bounds,
      space: .user,
      memory: &memory,
      into: buffer)
  }
  #expect(result.termination == .completed)
  #expect(result.framesWritten == 1_025)
  #expect(memory.reads.count == 2_048)
  #expect(output[0] == 0x20 && output[1] == 0x40 && output[1_024] == 0x40 + 1_023)
}
