import TarwinArchAarch64
import Testing

// A model of firmware implementing the TRNG interface (DEN0098): a counter
// generator behind the three calls, with the ways firmware can misbehave.
private struct ModelFirmware: ArmEntropyFirmware {
  var versionWord: UInt64 = 0x0001_0000
  var hasRandom64 = true
  /// Statuses answered to the next TRNG_RND64 calls before entropy flows.
  var pendingStatuses: [Int64] = []
  /// Set bits above the count asked for.
  var spill = false
  /// Hand out the same entropy on every call.
  var stuck = false
  var state: UInt64 = 0x9e37_79b9_7f4a_7c15
  var randomCalls = 0
  var bitsAsked: [UInt64] = []

  mutating func next() -> UInt64 {
    if !stuck { state = state &* 6364136223846793005 &+ 1442695040888963407 }
    return state ^ (state >> 29)
  }

  mutating func call(_ function: ArmTRNGFunctionID, _ argument: UInt64) -> ArmSMCCCResults {
    let garbage: UInt64 = 0xdead_beef_dead_beef
    switch function {
    case .version:
      return ArmSMCCCResults(x0: versionWord, x1: garbage, x2: garbage, x3: garbage)
    case .features:
      let known = argument == UInt64(ArmTRNGFunctionID.random64.rawValue) && hasRandom64
      return ArmSMCCCResults(
        x0: known ? 0 : UInt64(UInt32(bitPattern: -1)), x1: garbage, x2: garbage, x3: garbage)
    case .uuid:
      return ArmSMCCCResults(x0: 1, x1: 2, x2: 3, x3: 4)
    case .random64:
      randomCalls += 1
      bitsAsked.append(argument)
      if !pendingStatuses.isEmpty {
        let status = pendingStatuses.removeFirst()
        return ArmSMCCCResults(x0: UInt64(bitPattern: status), x1: garbage, x2: garbage, x3: garbage)
      }
      guard argument >= 1, argument <= 192 else {
        return ArmSMCCCResults(x0: UInt64(bitPattern: -2), x1: 0, x2: 0, x3: 0)
      }
      var words: [UInt64] = [next(), next(), next()]  // x3, x2, x1
      var remaining = argument
      for index in 0..<3 {
        if remaining >= 64 {
          remaining -= 64
        } else {
          words[index] &= (1 << remaining) - 1
          if spill { words[index] |= 1 << 63 }
          remaining = 0
        }
      }
      return ArmSMCCCResults(x0: 0, x1: words[2], x2: words[1], x3: words[0])
    }
  }
}

/// A word source that follows a script, then counts up.
private struct Script: ArmEntropyWords {
  var steps: [ArmEntropyWord]
  var draws = 0
  var counter: UInt64 = 1000
  mutating func draw() -> ArmEntropyWord {
    draws += 1
    if !steps.isEmpty { return steps.removeFirst() }
    counter += 1
    return .word(counter)
  }
}

@Test func fillTakesEveryWordFromTheSourceInOrder() {
  var source = Script(steps: [.word(7), .word(8), .word(9)])
  var health = ArmEntropyHealth()
  var words = InlineArray<3, UInt64>(repeating: 0)
  #expect(armFillEntropy(&words, from: &source, health: &health, draws: 3) == .filled)
  #expect(words[0] == 7 && words[1] == 8 && words[2] == 9)
  #expect(source.draws == 3)
}

@Test func busySourceIsRetriedWithinTheDrawBound() {
  var source = Script(steps: [.busy, .word(1), .busy, .busy, .word(2)])
  var health = ArmEntropyHealth()
  var words = InlineArray<2, UInt64>(repeating: 0)
  #expect(armFillEntropy(&words, from: &source, health: &health, draws: 5) == .filled)
  #expect(words[0] == 1 && words[1] == 2)
}

@Test func starvedFillLeavesNoPartialEntropyAndCanBeRepeated() {
  var source = Script(steps: [.word(5), .busy, .busy, .busy])
  var health = ArmEntropyHealth()
  var words = InlineArray<2, UInt64>(repeating: 0xffff)
  #expect(armFillEntropy(&words, from: &source, health: &health, draws: 4) == .starved)
  #expect(words[0] == 0 && words[1] == 0)
  #expect(source.draws == 4)
  // Starving is not failing: the source recovers and the next fill succeeds.
  #expect(!health.failed)
  #expect(armFillEntropy(&words, from: &source, health: &health, draws: 2) == .filled)
  #expect(words[0] != 0 && words[1] != 0 && words[0] != words[1])
}

@Test func noDrawsAllowedFillsNothing() {
  var source = Script(steps: [])
  var health = ArmEntropyHealth()
  var words = InlineArray<1, UInt64>(repeating: 3)
  #expect(armFillEntropy(&words, from: &source, health: &health, draws: 0) == .starved)
  #expect(words[0] == 0 && source.draws == 0)
}

@Test func stuckSourceFailsItsHealthTestForGood() {
  // A generator stuck at one value reports success on every read.
  var source = Script(steps: [.word(42), .word(42), .word(43), .word(44)])
  var health = ArmEntropyHealth()
  var words = InlineArray<4, UInt64>(repeating: 0)
  #expect(armFillEntropy(&words, from: &source, health: &health, draws: 16) == .failed)
  #expect(words[0] == 0 && words[1] == 0 && words[2] == 0 && words[3] == 0)
  #expect(health.failed)
  // The source is not asked again, however well it behaves afterwards.
  let drawsSoFar = source.draws
  #expect(armFillEntropy(&words, from: &source, health: &health, draws: 16) == .failed)
  #expect(source.draws == drawsSoFar)
}

@Test func repeatAcrossTwoFillsIsCaught() {
  var source = Script(steps: [.word(1), .word(9), .word(9)])
  var health = ArmEntropyHealth()
  var first = InlineArray<2, UInt64>(repeating: 0)
  var second = InlineArray<1, UInt64>(repeating: 0)
  #expect(armFillEntropy(&first, from: &source, health: &health, draws: 2) == .filled)
  #expect(armFillEntropy(&second, from: &source, health: &health, draws: 1) == .failed)
  #expect(second[0] == 0)
}

@Test func sourceFailureFailsTheFillAndLatches() {
  var source = Script(steps: [.word(1), .failed])
  var health = ArmEntropyHealth()
  var words = InlineArray<2, UInt64>(repeating: 0)
  #expect(armFillEntropy(&words, from: &source, health: &health, draws: 8) == .failed)
  #expect(words[0] == 0 && health.failed)
}

@Test func firmwareVersionWordsDecode() {
  #expect(ArmTRNGVersion(returnWord: 0x0001_0000) == ArmTRNGVersion(major: 1, minor: 0))
  #expect(ArmTRNGVersion(returnWord: 0x0001_0002)?.supportsTarwin == true)
  #expect(ArmTRNGVersion(returnWord: 0x0002_0000)?.supportsTarwin == false)
  #expect(ArmTRNGVersion(returnWord: 0x0000_0005)?.supportsTarwin == false)
  // NOT_SUPPORTED as a 32-bit and as a sign-extended word, and stray upper bits.
  #expect(ArmTRNGVersion(returnWord: 0xffff_ffff) == nil)
  #expect(ArmTRNGVersion(returnWord: UInt64.max) == nil)
  #expect(ArmTRNGVersion(returnWord: 0x1_0001_0000) == nil)
}

@Test func firmwareWithoutTheInterfaceIsNoSource() {
  var absent = ModelFirmware()
  absent.versionWord = UInt64(UInt32(bitPattern: -1))
  #expect(ArmFirmwareEntropy(firmware: absent) == nil)
  var later = ModelFirmware()
  later.versionWord = 0x0002_0000
  #expect(ArmFirmwareEntropy(firmware: later) == nil)
  var narrow = ModelFirmware()
  narrow.hasRandom64 = false
  #expect(ArmFirmwareEntropy(firmware: narrow) == nil)
  // Finding the interface draws nothing from it.
  let found = ArmFirmwareEntropy(firmware: ModelFirmware())
  #expect(found?.version == ArmTRNGVersion(major: 1, minor: 0))
  #expect(found?.firmware.randomCalls == 0)
}

@Test func firmwareEntropyUsesEveryBitOfACallOnce() throws {
  var source = try #require(ArmFirmwareEntropy(firmware: ModelFirmware()))
  var reference = ModelFirmware()
  var health = ArmEntropyHealth()
  var words = InlineArray<7, UInt64>(repeating: 0)
  #expect(armFillEntropy(&words, from: &source, health: &health, draws: 7) == .filled)
  // Seven words need three calls of 192 bits; the words are the firmware's,
  // least significant first, none handed out twice.
  #expect(source.firmware.randomCalls == 3)
  #expect(source.firmware.bitsAsked == [192, 192, 192])
  for index in 0..<7 { #expect(words[index] == reference.next()) }
  // The two words left over from the third call come out before a new call.
  #expect(source.draw() == .word(reference.next()))
  #expect(source.draw() == .word(reference.next()))
  #expect(source.firmware.randomCalls == 3)
  #expect(source.draw() == .word(reference.next()))
  #expect(source.firmware.randomCalls == 4)
}

@Test func firmwareWithNoEntropyIsBusyNotBroken() throws {
  var firmware = ModelFirmware()
  firmware.pendingStatuses = [-3, -3]
  var source = try #require(ArmFirmwareEntropy(firmware: firmware))
  #expect(source.draw() == .busy)
  #expect(source.draw() == .busy)
  guard case .word = source.draw() else {
    Issue.record("entropy did not follow NO_ENTROPY")
    return
  }
}

@Test(arguments: [Int64(-1), -2, -4, 1, Int64.min])
func firmwareRefusalEndsTheSource(status: Int64) throws {
  var firmware = ModelFirmware()
  firmware.pendingStatuses = [status]
  var source = try #require(ArmFirmwareEntropy(firmware: firmware))
  #expect(source.draw() == .failed)
  // It is not called again.
  #expect(source.draw() == .failed)
  #expect(source.firmware.randomCalls == 1)
  var health = ArmEntropyHealth()
  var words = InlineArray<2, UInt64>(repeating: 1)
  #expect(armFillEntropy(&words, from: &source, health: &health, draws: 8) == .failed)
  #expect(words[0] == 0 && words[1] == 0)
}

@Test func stuckFirmwareIsCaughtByTheHealthTest() throws {
  var firmware = ModelFirmware()
  firmware.stuck = true
  var source = try #require(ArmFirmwareEntropy(firmware: firmware))
  var health = ArmEntropyHealth()
  var words = InlineArray<8, UInt64>(repeating: 0)
  #expect(armFillEntropy(&words, from: &source, health: &health, draws: 64) == .failed)
  #expect(health.failed)
}

@Test func random64DecodingHoldsFirmwareToTheBitsAskedFor() {
  var firmware = ModelFirmware()
  for bits: UInt64 in [1, 63, 64, 65, 127, 128, 129, 191, 192] {
    let results = firmware.call(.random64, bits)
    guard case .entropy(let low, let middle, let high) = armTRNGDecodeRandom64(results, bits: bits)
    else {
      Issue.record("\(bits) bits refused")
      continue
    }
    #expect(low == results.x3 && middle == results.x2 && high == results.x1)
  }
  // A bit above the count asked for is not entropy the interface defines.
  firmware.spill = true
  for bits: UInt64 in [1, 63, 65, 127, 129, 191] {
    #expect(armTRNGDecodeRandom64(firmware.call(.random64, bits), bits: bits) == .refused)
  }
  #expect(
    armTRNGDecodeRandom64(ArmSMCCCResults(x0: 0, x1: 1, x2: 0, x3: 5), bits: 64) == .refused)
  #expect(
    armTRNGDecodeRandom64(ArmSMCCCResults(x0: 0, x1: 0, x2: 1, x3: 5), bits: 64) == .refused)
  // Counts the interface does not have.
  let any = ArmSMCCCResults(x0: 0, x1: 0, x2: 0, x3: 0)
  #expect(armTRNGDecodeRandom64(any, bits: 0) == .refused)
  #expect(armTRNGDecodeRandom64(any, bits: 193) == .refused)
  // Statuses.
  let noEntropy = ArmSMCCCResults(x0: UInt64(bitPattern: -3), x1: 9, x2: 9, x3: 9)
  #expect(armTRNGDecodeRandom64(noEntropy, bits: 192) == .noEntropy)
  // A 32-bit NO_ENTROPY in a 64-bit call is not the status the call defines.
  let narrow = ArmSMCCCResults(x0: UInt64(UInt32(bitPattern: -3)), x1: 0, x2: 0, x3: 0)
  #expect(armTRNGDecodeRandom64(narrow, bits: 192) == .refused)
}

@Test func featuresWordDecodes() {
  #expect(armTRNGFunctionIsImplemented(featuresResult: 0))
  #expect(armTRNGFunctionIsImplemented(featuresResult: 1))
  #expect(!armTRNGFunctionIsImplemented(featuresResult: 0xffff_ffff))
  #expect(!armTRNGFunctionIsImplemented(featuresResult: UInt64.max))
}

@Test func sourceSelectionPrefersTheProcessorWhenEveryCPUHasIt() {
  #expect(armEntropySourceKind(processorRandomOnEveryCPU: true, firmwareInterface: true) == .processor)
  #expect(armEntropySourceKind(processorRandomOnEveryCPU: true, firmwareInterface: false) == .processor)
  #expect(armEntropySourceKind(processorRandomOnEveryCPU: false, firmwareInterface: true) == .firmware)
  #expect(armEntropySourceKind(processorRandomOnEveryCPU: false, firmwareInterface: false) == nil)
}

// The cost of a fill is its draws, whatever was drawn before: a million
// words drawn in fills of eight take the time of a million draws, and the
// time for a fill does not grow with the source's history.
@Test func fillCostIsIndependentOfHistory() throws {
  var source = try #require(ArmFirmwareEntropy(firmware: ModelFirmware()))
  var health = ArmEntropyHealth()
  var words = InlineArray<8, UInt64>(repeating: 0)
  let clock = ContinuousClock()
  func fills(_ count: Int) -> Duration {
    clock.measure {
      for _ in 0..<count {
        guard armFillEntropy(&words, from: &source, health: &health, draws: 8) == .filled else {
          Issue.record("fill failed")
          return
        }
      }
    }
  }
  let early = fills(2_000)
  _ = fills(125_000)
  let late = fills(2_000)
  let callsBefore = source.firmware.randomCalls
  _ = fills(3)
  // Twenty-four words are exactly eight firmware calls: no call is wasted.
  #expect(source.firmware.randomCalls - callsBefore == 8)
  print("entropy fill of 8 words: \(early / 2_000) early, \(late / 2_000) after 1,000,000 words")
  #expect(late < early * 8 + .milliseconds(5))
}
