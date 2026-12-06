import Testing

@testable import TarwinArchAarch64

/// Sparse safe-memory evidence for frame-chain tests. Unmapped words are nil;
/// nothing is fabricated for a missing page or a stale frame pointer.
private struct ChainMemory: ArmCallChainMemory {
  var words: [UInt64: UInt64] = [:]
  var droppedAddresses: Set<UInt64> = []

  mutating func readWord(at address: UInt64) -> UInt64? {
    guard !droppedAddresses.contains(address) else { return nil }
    return words[address]
  }
}

private func window() throws -> ArmCallChainWindow {
  try #require(ArmCallChainWindow(baseAddress: 0x1000, length: 0x1000))
}

private func walker(
  _ window: ArmCallChainWindow, depth: UInt8 = 32
) throws -> ArmFramePointerCallChainWalker {
  try #require(ArmFramePointerCallChainWalker(window: window, depth: depth))
}

private func goodMemory() -> ChainMemory {
  var memory = ChainMemory()
  memory.words[0x1800] = 0x1900
  memory.words[0x1808] = 0xaaaa_0000
  memory.words[0x1900] = 0
  memory.words[0x1908] = 0xbbbb_0000
  return memory
}

@Test func windowAcceptsOnlyCompleteAlignedFrameRecordsWithoutOverflow() throws {
  let window = try window()
  #expect(window.endAddress == 0x2000)
  #expect(window.containsFrameRecord(at: 0x1000))
  #expect(window.containsFrameRecord(at: 0x1ff0))
  #expect(!window.containsFrameRecord(at: 0x1008))
  #expect(!window.containsFrameRecord(at: 0x0ff0))
  #expect(!window.containsFrameRecord(at: 0x1ff8))

  #expect(ArmCallChainWindow(baseAddress: 0x1000, length: 8) == nil)
  #expect(ArmCallChainWindow(baseAddress: UInt64.max - 8, length: 16) == nil)
}

@Test func aCompleteFrameChainPreservesInterruptedPCAndCallerOrder() throws {
  let window = try window()
  let walker = try walker(window)
  var memory = goodMemory()

  let chain = walker.capture(interruptedPC: 0xcccc_0000, framePointer: 0x1800, memory: &memory)
  #expect(chain.termination == .complete)
  #expect(chain.count == 3)
  #expect(chain[0] == 0xcccc_0000)
  #expect(chain[1] == 0xaaaa_0000)
  #expect(chain[2] == 0xbbbb_0000)
  #expect(chain[3] == nil)
}

@Test func aZeroInitialFramePointerIsTheABICompleteRoot() throws {
  let window = try window()
  let walker = try walker(window)
  var memory = ChainMemory()
  let chain = walker.capture(interruptedPC: 1, framePointer: 0, memory: &memory)
  #expect(chain.termination == .complete)
  #expect(chain.count == 1)
  #expect(chain[0] == 1)
}

@Test func invalidFrameShapeStopsWithPartialEvidenceRatherThanEscapingTheStack() throws {
  let window = try window()
  let walker = try walker(window)
  var memory = goodMemory()

  let unaligned = walker.capture(interruptedPC: 1, framePointer: 0x1808, memory: &memory)
  #expect(unaligned.termination == .invalidFrame)
  #expect(unaligned.count == 1)

  let outside = walker.capture(interruptedPC: 1, framePointer: 0x3000, memory: &memory)
  #expect(outside.termination == .invalidFrame)
  #expect(outside.count == 1)

  memory.words[0x1800] = 0x3000
  let escaped = walker.capture(interruptedPC: 1, framePointer: 0x1800, memory: &memory)
  #expect(escaped.termination == .invalidFrame)
  #expect(escaped.count == 2)
  #expect(escaped[1] == 0xaaaa_0000)
}

@Test func unreadableWordsZeroLinksAndCyclesHaveDistinctTerminationEvidence() throws {
  let window = try window()
  let walker = try walker(window)
  var memory = goodMemory()

  memory.droppedAddresses.insert(0x1808)
  let unreadable = walker.capture(interruptedPC: 1, framePointer: 0x1800, memory: &memory)
  #expect(unreadable.termination == .unreadableFrame)
  #expect(unreadable.count == 1)

  memory = goodMemory()
  memory.words[0x1808] = 0
  let zeroLink = walker.capture(interruptedPC: 1, framePointer: 0x1800, memory: &memory)
  #expect(zeroLink.termination == .zeroReturnAddress)
  #expect(zeroLink.count == 1)

  memory = goodMemory()
  memory.words[0x1800] = 0x1800
  let cycle = walker.capture(interruptedPC: 1, framePointer: 0x1800, memory: &memory)
  #expect(cycle.termination == .nonMonotonicChain)
  #expect(cycle.count == 1)

  memory = goodMemory()
  memory.words[0x1800] = 0x1700
  let downward = walker.capture(interruptedPC: 1, framePointer: 0x1800, memory: &memory)
  #expect(downward.termination == .nonMonotonicChain)
  #expect(downward.count == 1)
}

@Test func depthLimitIsExactAndAZeroProgramCounterProducesNoInventedFrame() throws {
  let window = try window()
  let shallow = try walker(window, depth: 2)
  var memory = goodMemory()
  let limited = shallow.capture(interruptedPC: 1, framePointer: 0x1800, memory: &memory)
  #expect(limited.termination == .depthLimit)
  #expect(limited.count == 2)
  #expect(limited[1] == 0xaaaa_0000)

  let full = try walker(window)
  let invalidPC = full.capture(interruptedPC: 0, framePointer: 0x1800, memory: &memory)
  #expect(invalidPC.termination == .invalidProgramCounter)
  #expect(invalidPC.count == 0)

  #expect(ArmFramePointerCallChainWalker(window: window, depth: 0) == nil)
  #expect(ArmFramePointerCallChainWalker(window: window, depth: 33) == nil)
}

@Test func aTrapFrameSuppliesTheInterruptedPCAndFramePointerForCapture() throws {
  let bytes = UnsafeMutableRawBufferPointer.allocate(
    byteCount: ArmTrapLayout.allocationSize, alignment: 16)
  defer { bytes.deallocate() }
  bytes.initializeMemory(as: UInt8.self, repeating: 0)
  let base = try #require(bytes.baseAddress)
  base.storeBytes(of: UInt64(0x1800), toByteOffset: 29 * 8, as: UInt64.self)
  base.storeBytes(of: UInt64(0xcccc_0000), toByteOffset: ArmTrapLayout.elr, as: UInt64.self)
  guard case .some(let frame) = ArmTrapFrame(bytes: bytes) else {
    Issue.record("missing trap frame")
    return
  }

  let window = try window()
  let walker = try walker(window)
  var memory = goodMemory()
  let chain = try #require(frame.captureFramePointerCallChain(walker: walker, memory: &memory))
  #expect(chain.termination == .complete)
  #expect(chain.count == 3)
  #expect(chain[0] == 0xcccc_0000)
  #expect(chain[1] == 0xaaaa_0000)
  #expect(chain[2] == 0xbbbb_0000)
}

@Test func sampleEvidencePreservesCounterIdentityAndBoundedCapture() throws {
  let window = try window()
  let walker = try walker(window)
  var memory = goodMemory()
  let chain = walker.capture(interruptedPC: 0x100, framePointer: 0x1800, memory: &memory)
  let event = try #require(ArmPerformanceCounterEvent(rawEvent: 0x08, scope: .kernel))
  let sample = ArmPerformanceSampleEvidence(
    counterIndex: 2, event: event, sampleOrdinal: 77, callChain: chain)
  #expect(sample.counterIndex == 2)
  #expect(sample.event == event)
  #expect(sample.sampleOrdinal == 77)
  #expect(sample.callChain.termination == .complete)
}

@Test func frameChainValidationAndCaptureStayBoundedAtScale() throws {
  let clock = ContinuousClock()
  let window = try window()
  let walker = try walker(window)
  var checksum: UInt64 = 0
  let elapsed = clock.measure {
    for iteration in 0..<100_000 {
      var memory = goodMemory()
      let chain = walker.capture(
        interruptedPC: UInt64(iteration + 1), framePointer: 0x1800, memory: &memory)
      checksum &+= UInt64(chain.count) &+ (chain[1] ?? 0)
    }
  }
  #expect(checksum != 0)
  print("aarch64 frame-pointer capture: 100000 bounded chains in \(elapsed)")
}
