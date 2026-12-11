import Testing
import TarwinArchX64

/// Offset form of a canonical Tarwin user address in these tests. The
/// architecture excludes the first 4 GiB of user space, so synthetic frames
/// use this floor rather than low legacy addresses.
private func user(_ offset: UInt64) -> UInt64 { 0x1_0000_0000 + offset }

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

private func withSampleTrapFrame(
  fromUser: UInt64,
  rip: UInt64,
  rbp: UInt64,
  _ body: (borrowing X64TrapFrame) -> Void
) {
  let storage = UnsafeMutableRawBufferPointer.allocate(
    byteCount: X64TrapLayout.allocationSize,
    alignment: X64TrapLayout.alignment)
  defer { storage.deallocate() }
  storage.initializeMemory(as: UInt8.self, repeating: 0)
  guard let base = storage.baseAddress, let frame = X64TrapFrame(bytes: storage) else {
    Issue.record("trap-frame fixture construction failed")
    return
  }
  base.storeBytes(of: rip, toByteOffset: X64TrapLayout.rip, as: UInt64.self)
  base.storeBytes(of: rbp, toByteOffset: X64TrapLayout.rbp, as: UInt64.self)
  base.storeBytes(of: fromUser, toByteOffset: X64TrapLayout.fromUser, as: UInt64.self)
  body(frame)
}

private func userBounds(
  _ lower: UInt64 = user(0x1000),
  _ upper: UInt64 = user(0x5000)
) throws -> X64FrameChainBounds {
  try #require(
    X64FrameChainBounds(
      lowerBound: lower, upperBound: upper, space: .user, la57: false))
}

private func walkUser(
  seed: UInt64 = user(0x200),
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
  #expect(bounds.containsFrame(at: user(0x1000)))
  #expect(!bounds.containsFrame(at: user(0x1001)))
  // The x64 frame record is sixteen-byte aligned; an eight-byte-aligned
  // pointer is merely qword-aligned memory, not an ABI frame base.
  #expect(!bounds.containsFrame(at: user(0x1008)))
  #expect(!bounds.containsFrame(at: 0x0fff))
  #expect(!bounds.containsFrame(at: user(0x4ff8)))
  #expect(bounds.containsFrame(at: user(0x4ff0)))

  #expect(X64FrameChainBounds(lowerBound: user(0x1000), upperBound: user(0x1008), space: .user) == nil)
  #expect(X64FrameChainBounds(lowerBound: user(0x1000), upperBound: user(0x1000), space: .user) == nil)
  #expect(
    X64FrameChainBounds(
      lowerBound: x64KernelHalfBase(la57: false), upperBound: user(0x2000), space: .user) == nil)
  #expect(
    X64FrameChainBounds(
      lowerBound: x64KernelHalfBase(la57: false),
      upperBound: x64KernelHalfBase(la57: false) + 0x1000,
      space: .kernel) != nil)
}

@Test func performanceFrameContextBindsPrivilegeModeAndFrameAlignment() {
  var extracted: X64PerformanceFrameContext?
  withSampleTrapFrame(fromUser: 1, rip: user(0x200), rbp: user(0x1100)) { frame in
    extracted = X64PerformanceFrameContext(frame: frame)
  }
  #expect(extracted?.space == .user)
  #expect(extracted?.interruptedPC == user(0x200))
  #expect(extracted?.framePointer == user(0x1100))

  var misalignedRejected = false
  withSampleTrapFrame(fromUser: 1, rip: user(0x200), rbp: user(0x1108)) { frame in
    misalignedRejected = X64PerformanceFrameContext(frame: frame) == nil
  }
  #expect(misalignedRejected)

  var crossHalfRejected = false
  withSampleTrapFrame(
    fromUser: 1, rip: x64KernelHalfBase(la57: false) + 0x200, rbp: 0
  ) { frame in
    crossHalfRejected = X64PerformanceFrameContext(frame: frame) == nil
  }
  #expect(crossHalfRejected)
}

@Test func trapFrameCaptureRefusesAWalkerForAnotherPrivilege() throws {
  let kernelBase = x64KernelHalfBase(la57: false)
  let bounds = try #require(
    X64FrameChainBounds(
      lowerBound: kernelBase + 0x1000, upperBound: kernelBase + 0x5000, space: .kernel))
  guard let walker = X64FramePointerCallChainWalker(bounds: bounds, depth: 8, space: .kernel)
  else {
    Issue.record("kernel walker construction failed")
    return
  }
  var memory = ChainMemory([:])
  var captureWasRefused = false
  withSampleTrapFrame(fromUser: 1, rip: user(0x200), rbp: user(0x1100)) { frame in
    captureWasRefused = frame.captureFramePointerCallChain(walker: walker, memory: &memory) == nil
  }
  #expect(captureWasRefused)
  #expect(memory.reads.isEmpty)
}

@Test func frameChainWalkProducesSeedThenExactCallers() throws {
  var memory = ChainMemory([
    user(0x1100): user(0x1200), user(0x1108): user(0x31),
    user(0x1200): user(0x1300), user(0x1208): user(0x71),
    user(0x1300): 0, user(0x1308): user(0x95),
  ])
  let (result, output) = walkUser(
    firstFrame: user(0x1100), bounds: try userBounds(), memory: &memory)
  #expect(result.termination == .completed)
  #expect(result.framesWritten == 4)
  #expect(Array(output.prefix(4)) == [user(0x200), user(0x31), user(0x71), user(0x95)])
  #expect(memory.reads == [user(0x1100), user(0x1108), user(0x1200), user(0x1208), user(0x1300), user(0x1308)])
}

@Test func absentFramePointerProducesSeedOnlyCompleteChain() throws {
  var memory = ChainMemory([:])
  let (result, output) = walkUser(
    firstFrame: 0, bounds: try userBounds(), memory: &memory, capacity: 4)
  #expect(result == X64FrameChainWalkResult(framesWritten: 1, termination: .completed))
  #expect(output[0] == user(0x200))
  #expect(memory.reads.isEmpty)
}

@Test func frameChainRejectsNonMonotonicOrCyclicNextPointerBeforeFollowingIt() throws {
  var memory = ChainMemory([
    user(0x1100): user(0x1100), user(0x1108): user(0x31)
  ])
  let (result, output) = walkUser(
    firstFrame: user(0x1100), bounds: try userBounds(), memory: &memory)
  #expect(result.termination == .invalidFramePointer)
  #expect(result.framesWritten == 2)
  #expect(Array(output.prefix(2)) == [user(0x200), user(0x31)])
  #expect(memory.reads == [user(0x1100), user(0x1108)])
}

@Test func frameChainFailClosedOnUnreadableMemoryAndCrossHalfReturn() throws {
  var unreadable = ChainMemory([user(0x1100): user(0x1200)])
  let missing = walkUser(
    firstFrame: user(0x1100), bounds: try userBounds(), memory: &unreadable)
  #expect(missing.0.termination == .unreadableMemory)
  #expect(missing.0.framesWritten == 1)

  var crossHalf = ChainMemory([
    user(0x1100): user(0x1200), user(0x1108): x64KernelHalfBase(la57: false) + 0x100
  ])
  let crossed = walkUser(
    firstFrame: user(0x1100), bounds: try userBounds(), memory: &crossHalf)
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
    user(0x1100): user(0x1200), user(0x1108): user(0x31),
    user(0x1200): user(0x1300), user(0x1208): user(0x71),
    user(0x1300): 0, user(0x1308): user(0x95),
  ])
  let (result, output) = walkUser(
    firstFrame: user(0x1100), bounds: try userBounds(), memory: &memory, capacity: 3)
  #expect(result.termination == .capacityReached)
  #expect(result.framesWritten == 3)
  #expect(output == [user(0x200), user(0x31), user(0x71)])
  #expect(memory.reads == [user(0x1100), user(0x1108), user(0x1200), user(0x1208)])
}

@Test func userShadowWindowAcceptsEmptyAndActiveAlignedUserRanges() {
  #expect(X64UserShadowChainWindow(pointer: user(0x5000), end: user(0x5000)) != nil)
  let window = X64UserShadowChainWindow(pointer: user(0x4fe8), end: user(0x5000))
  #expect(window?.entries == 3)
  #expect(X64UserShadowChainWindow(pointer: user(0x4fe9), end: user(0x5000)) == nil)
  #expect(X64UserShadowChainWindow(pointer: user(0x5000), end: user(0x4ff8)) == nil)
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
    user(0x4fe8): user(0x31),
    user(0x4ff0): user(0x71),
    user(0x4ff8): user(0x95),
  ])
  let (result, output) = walkShadow(pointer: user(0x4fe8), end: user(0x5000), memory: &memory)
  #expect(result == X64ShadowChainWalkResult(framesWritten: 3, termination: .completed))
  #expect(Array(output.prefix(3)) == [user(0x31), user(0x71), user(0x95)])
  #expect(memory.reads == [user(0x4fe8), user(0x4ff0), user(0x4ff8)])

  var emptyMemory = ChainMemory([:])
  let empty = walkShadow(pointer: user(0x5000), end: user(0x5000), memory: &emptyMemory, capacity: 0)
  #expect(empty.0 == X64ShadowChainWalkResult(framesWritten: 0, termination: .completed))
  #expect(emptyMemory.reads.isEmpty)
}

@Test func userShadowChainRejectsMalformedReturnEvidenceWithoutIncludingIt() {
  var zero = ChainMemory([user(0x4ff8): 0])
  let zeroResult = walkShadow(pointer: user(0x4ff8), end: user(0x5000), memory: &zero)
  #expect(zeroResult.0.termination == .invalidReturnAddress)
  #expect(zeroResult.0.framesWritten == 0)

  var kernel = ChainMemory([user(0x4ff8): x64KernelHalfBase(la57: false) + 0x40])
  let kernelResult = walkShadow(pointer: user(0x4ff8), end: user(0x5000), memory: &kernel)
  #expect(kernelResult.0.termination == .invalidReturnAddress)
  #expect(kernelResult.0.framesWritten == 0)

  var missing = ChainMemory([:])
  let missingResult = walkShadow(pointer: user(0x4ff8), end: user(0x5000), memory: &missing)
  #expect(missingResult.0.termination == .unreadableMemory)
  #expect(missingResult.0.framesWritten == 0)
}

@Test func userShadowCapacityStopsBeforeReadingBeyondOutput() {
  var memory = ChainMemory([
    user(0x4fe8): user(0x31),
    user(0x4ff0): user(0x71),
    user(0x4ff8): user(0x95),
  ])
  let (result, output) = walkShadow(
    pointer: user(0x4fe8), end: user(0x5000), memory: &memory, capacity: 2)
  #expect(result.termination == .capacityReached)
  #expect(result.framesWritten == 2)
  #expect(Array(output.prefix(2)) == [user(0x31), user(0x71)])
  #expect(memory.reads == [user(0x4fe8), user(0x4ff0)])
}

@Test func frameAndShadowCallerPositionsAreComparedWithoutInventingEvidence() {
  var frame = [UInt64](repeating: 0, count: 3)
  var shadow = [UInt64](repeating: 0, count: 3)
  frame[0] = user(0x200)
  frame[1] = user(0x31)
  frame[2] = user(0x71)
  shadow[0] = user(0x31)
  shadow[1] = user(0x71)
  shadow[2] = user(0x95)
  frame.withUnsafeBufferPointer { frameBuffer in
    shadow.withUnsafeBufferPointer { shadowBuffer in
      #expect(x64CallerChainsAgree(frameChain: frameBuffer, shadowChain: shadowBuffer, callerIndex: 0) == true)
      #expect(x64CallerChainsAgree(frameChain: frameBuffer, shadowChain: shadowBuffer, callerIndex: 1) == true)
      #expect(x64CallerChainsAgree(frameChain: frameBuffer, shadowChain: shadowBuffer, callerIndex: 2) == nil)
      #expect(x64CallerChainsAgree(frameChain: frameBuffer, shadowChain: shadowBuffer, callerIndex: .max) == nil)
    }
  }
  frame[2] = user(0x72)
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
  var frame: UInt64 = user(0x1000)
  var index: UInt64 = 0
  while index < 1_024 {
    let next = index == 1_023 ? 0 : frame + 0x10
    words[frame] = next
    words[frame + 8] = user(0x40 + index)
    frame = next == 0 ? frame : next
    index += 1
  }
  var memory = ChainMemory(words)
  let bounds = try #require(
    X64FrameChainBounds(lowerBound: user(0x1000), upperBound: user(0x5100), space: .user))
  var output = [UInt64](repeating: 0, count: 1_025)
  let result = output.withUnsafeMutableBufferPointer { buffer in
    x64WalkFrameChain(
      seedInstructionPointer: user(0x20),
      firstFramePointer: user(0x1000),
      bounds: bounds,
      space: .user,
      memory: &memory,
      into: buffer)
  }
  #expect(result.termination == .completed)
  #expect(result.framesWritten == 1_025)
  #expect(memory.reads.count == 2_048)
  #expect(output[0] == user(0x20) && output[1] == user(0x40) && output[1_024] == user(0x40) + 1_023)
}
