import Testing

@testable import TarwinArchAarch64

private struct GuardedMemory: ArmCallChainMemory {
  var words: [UInt64: UInt64] = [:]
  var droppedAddresses: Set<UInt64> = []

  mutating func readWord(at address: UInt64) -> UInt64? {
    guard !droppedAddresses.contains(address) else { return nil }
    return words[address]
  }
}

private func guardedWindow() throws -> ArmGuardedControlStackWindow {
  try #require(ArmGuardedControlStackWindow(baseAddress: 0x4800, length: 0x18))
}

private func guardedWalker(
  _ window: ArmGuardedControlStackWindow, depth: UInt8 = 32
) throws -> ArmGuardedControlCallChainWalker {
  try #require(ArmGuardedControlCallChainWalker(window: window, depth: depth))
}

private func liveGuardedMemory() -> GuardedMemory {
  var memory = GuardedMemory()
  memory.words[0x4800] = 0xaaaa_0000
  memory.words[0x4808] = 0xbbbb_0000
  memory.words[0x4810] = 0xcccc_0000
  return memory
}

@Test func guardedWindowAdmitsOnlyAlignedEntryExtentsWithoutOverflow() throws {
  let window = try guardedWindow()
  #expect(window.endAddress == 0x4818)
  #expect(window.containsEntry(at: 0x4800))
  #expect(window.containsEntry(at: 0x4810))
  #expect(!window.containsEntry(at: 0x4804))
  #expect(!window.containsEntry(at: 0x4818))

  #expect(ArmGuardedControlStackWindow(baseAddress: 0x4804, length: 0x18) == nil)
  #expect(ArmGuardedControlStackWindow(baseAddress: 0x4800, length: 4) == nil)
  #expect(ArmGuardedControlStackWindow(baseAddress: UInt64.max - 8, length: 16) == nil)
}

@Test func liveGuardedEntriesCaptureInArchitecturalPopOrder() throws {
  let window = try guardedWindow()
  let walker = try guardedWalker(window)
  var memory = liveGuardedMemory()
  let chain = walker.capture(gcsPointer: 0x4800, memory: &memory)

  #expect(chain.termination == .complete)
  #expect(chain.count == 3)
  #expect(chain[0] == 0xaaaa_0000)
  #expect(chain[1] == 0xbbbb_0000)
  #expect(chain[2] == 0xcccc_0000)
  #expect(chain[3] == nil)
}

@Test func anEmptyLiveGuardedStackAtTheWindowTopIsComplete() throws {
  let window = try guardedWindow()
  let walker = try guardedWalker(window)
  var memory = liveGuardedMemory()
  let chain = walker.capture(gcsPointer: window.endAddress, memory: &memory)
  #expect(chain.termination == .complete)
  #expect(chain.count == 0)
  #expect(chain[0] == nil)
}

@Test func malformedGuardedEvidenceStopsWithoutLosingProvenReturnEntries() throws {
  let window = try guardedWindow()
  let walker = try guardedWalker(window)
  var memory = liveGuardedMemory()

  let unaligned = walker.capture(gcsPointer: 0x4804, memory: &memory)
  #expect(unaligned.termination == .invalidPointer)
  #expect(unaligned.count == 0)

  let outside = walker.capture(gcsPointer: 0x6000, memory: &memory)
  #expect(outside.termination == .invalidPointer)
  #expect(outside.count == 0)

  memory.droppedAddresses.insert(0x4808)
  let unreadable = walker.capture(gcsPointer: 0x4800, memory: &memory)
  #expect(unreadable.termination == .unreadableEntry)
  #expect(unreadable.count == 1)
  #expect(unreadable[0] == 0xaaaa_0000)

  memory = liveGuardedMemory()
  memory.words[0x4808] = 0
  let zero = walker.capture(gcsPointer: 0x4800, memory: &memory)
  #expect(zero.termination == .complete)
  #expect(zero.count == 1)
  #expect(zero[0] == 0xaaaa_0000)

  memory = liveGuardedMemory()
  memory.words[0x4808] = 0xbbbb_0001
  let malformed = walker.capture(gcsPointer: 0x4800, memory: &memory)
  #expect(malformed.termination == .malformedEntry)
  #expect(malformed.count == 1)
  #expect(malformed[0] == 0xaaaa_0000)
}

@Test func validCapTokensAreFilteredRatherThanPublishedAsReturnAddresses() throws {
  let window = try #require(ArmGuardedControlStackWindow(baseAddress: 0x4800, length: 0x20))
  let walker = try guardedWalker(window)
  var memory = GuardedMemory()
  memory.words[0x4800] = 0xaaaa_0000
  memory.words[0x4808] = 0x4001  // valid cap token for 0x4808: page bits plus token 1
  memory.words[0x4810] = 0xbbbb_0000
  memory.words[0x4818] = 0

  let chain = walker.capture(gcsPointer: 0x4800, memory: &memory)
  #expect(chain.termination == .complete)
  #expect(chain.count == 2)
  #expect(chain[0] == 0xaaaa_0000)
  #expect(chain[1] == 0xbbbb_0000)

  memory.words[0x4808] = 0x4005  // in-progress switch token is not stable PC evidence
  let inProgress = walker.capture(gcsPointer: 0x4800, memory: &memory)
  #expect(inProgress.termination == .malformedEntry)
  #expect(inProgress.count == 1)
}

@Test func guardedDepthValidationIsExactAtTheSampleChainCapacity() throws {
  let window = try guardedWindow()
  let shallow = try guardedWalker(window, depth: 2)
  var memory = liveGuardedMemory()
  let limited = shallow.capture(gcsPointer: 0x4800, memory: &memory)
  #expect(limited.termination == .depthLimit)
  #expect(limited.count == 2)
  #expect(limited[1] == 0xbbbb_0000)

  #expect(ArmGuardedControlCallChainWalker(window: window, depth: 0) == nil)
  #expect(ArmGuardedControlCallChainWalker(window: window, depth: 129) == nil)
  #expect(ArmGuardedControlCallChainWalker(window: window, depth: 128) != nil)
}

@Test func trapFramesSelectUserOrKernelGuardedPointerByInterruptedExceptionLevel() throws {
  let bytes = UnsafeMutableRawBufferPointer.allocate(
    byteCount: ArmTrapLayout.allocationSize, alignment: 16)
  defer { bytes.deallocate() }
  bytes.initializeMemory(as: UInt8.self, repeating: 0)
  let base = try #require(bytes.baseAddress)
  base.storeBytes(of: UInt64(0xdddd_0000), toByteOffset: ArmTrapLayout.elr, as: UInt64.self)
  base.storeBytes(of: UInt64(0x4800), toByteOffset: ArmTrapLayout.userGCSPointer, as: UInt64.self)
  base.storeBytes(of: UInt64(0x4808), toByteOffset: ArmTrapLayout.kernelGCSPointer, as: UInt64.self)
  guard case .some(let userFrame) = ArmTrapFrame(bytes: bytes) else {
    Issue.record("missing user trap frame")
    return
  }

  let window = try guardedWindow()
  let walker = try guardedWalker(window)
  var memory = liveGuardedMemory()
  let user = userFrame.captureGuardedControlCallChain(walker: walker, memory: &memory)
  #expect(user.termination == .complete)
  #expect(user[0] == 0xaaaa_0000)

  base.storeBytes(of: UInt64(8), toByteOffset: ArmTrapLayout.spsr, as: UInt64.self)
  guard case .some(let kernelFrame) = ArmTrapFrame(bytes: bytes) else {
    Issue.record("missing kernel trap frame")
    return
  }
  let kernel = kernelFrame.captureGuardedControlCallChain(walker: walker, memory: &memory)
  #expect(kernel.termination == .complete)
  #expect(kernel[0] == 0xbbbb_0000)
}

@Test func guardedCaptureAgreesWithAnIndependentHardwarePopModel() throws {
  let window = try #require(ArmGuardedControlStackWindow(baseAddress: 0x4800, length: 0x100))
  let walker = try guardedWalker(window)
  var memory = GuardedMemory()

  // Model the architectural stack directly: a call pre-decrements GCSPR and
  // writes one entry; a pop reads at GCSPR and then advances it by eight.
  // The call sequence is oldest-to-newest, so the independent consumer must
  // see it in reverse. This is parity with the hardware mechanism rather
  // than a restatement of the walker's loop.
  let pushed: [UInt64] = [0xaaaa_0000, 0xbbbb_0000, 0xcccc_0000, 0xdddd_0000]
  var hardwarePointer = window.endAddress
  for value in pushed {
    hardwarePointer -= 8
    memory.words[hardwarePointer] = value
  }

  let chain = walker.capture(gcsPointer: hardwarePointer, memory: &memory)
  #expect(chain.termination == .complete)
  #expect(chain.count == UInt8(pushed.count))
  for (index, expected) in pushed.reversed().enumerated() {
    #expect(chain[UInt8(index)] == expected)
    #expect(memory.words[hardwarePointer + UInt64(index * 8)] == expected)
  }
  #expect(hardwarePointer + UInt64(pushed.count * 8) == window.endAddress)
}

@Test func guardedControlCaptureStaysBoundedAtScale() throws {
  let clock = ContinuousClock()
  let window = try guardedWindow()
  let walker = try guardedWalker(window)
  var checksum: UInt64 = 0
  let elapsed = clock.measure {
    for iteration in 0..<100_000 {
      var memory = liveGuardedMemory()
      let chain = walker.capture(gcsPointer: 0x4800, memory: &memory)
      checksum &+= UInt64(chain.count) &+ (chain[0] ?? 0)
    }
  }
  #expect(checksum != 0)
  print("aarch64 guarded-control capture: 100000 bounded chains in \(elapsed)")
}
