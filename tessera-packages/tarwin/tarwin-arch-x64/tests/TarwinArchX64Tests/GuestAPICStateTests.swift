import Testing

@testable import TarwinArchX64

private typealias L = X64GuestAPICStateLayout

private func capabilities(
  identifier: UInt32 = 0x24, bootProcessor: Bool = false
) -> X64GuestAPICCapabilities {
  guard let capabilities = X64GuestAPICCapabilities(
    identifier: identifier, bootProcessor: bootProcessor)
  else { fatalError("test capabilities must be well formed") }
  return capabilities
}

private func base(mode: X64GuestAPICMode, bootProcessor: Bool = false) -> UInt64 {
  var value = L.defaultBase | (bootProcessor ? L.bootProcessorBit : 0)
  if mode != .disabled { value |= L.globalEnableBit }
  if mode == .x2apic { value |= L.x2APICEnableBit }
  return value
}

private func xapicImage(
  identifier: UInt32 = 0x24, bootProcessor: Bool = false
) -> InlineArray<36, UInt64> {
  let caps = capabilities(identifier: identifier, bootProcessor: bootProcessor)
  var words = X64GuestAPICState(capabilities: caps).words
  words[L.spurious] = 0x1ff
  words[L.logicalDestination] = 0x4300_0000
  words[L.destinationFormat] = 0x8fff_ffff
  words[L.taskPriority] = 0x70
  words[L.interruptCommand] = UInt64(0xee) << 56 | 1 << 14 | 6 << 8 | 0x40
  words[L.lvtTimer] = 0x40 | 1 << 17
  words[L.lvtMachineCheck] = 4 << 8 | 0x41
  words[L.lvtThermal] = 4 << 8 | 0x42
  words[L.lvtPerformance] = 0x43
  words[L.lvtLint0] = 1 << 13 | 1 << 15 | 0x44
  words[L.lvtLint1] = 1 << 13 | 0x45
  words[L.lvtError] = 0x46
  words[L.timerDivide] = 0xb
  words[L.timerInitialCount] = 1_000
  words[L.timerCurrentCount] = 997
  words[L.tscDeadline] = 0x1234_5678_9abc_def0
  words[L.nmiPending] = 1
  words[L.requestedBase] = 1 << 32
  words[L.inServiceBase] = 1 << 33
  words[L.triggerModeBase] = 1 << 34
  return words
}

private func x2Image(identifier: UInt32 = 0x24) -> InlineArray<36, UInt64> {
  var words = xapicImage(identifier: identifier)
  let caps = capabilities(identifier: identifier)
  words[L.base] = base(mode: .x2apic)
  words[L.logicalDestination] = UInt64(caps.x2LogicalDestination)
  words[L.destinationFormat] = 0xffff_ffff
  words[L.interruptCommand] = UInt64(0x1234_5678) << 32 | 1 << 14 | 0x40
  return words
}

@Test func capabilityEvidenceAndLogicalDestination() {
  #expect(X64GuestAPICCapabilities(identifier: 0, bootProcessor: true) != nil)
  #expect(X64GuestAPICCapabilities(identifier: 0xffff_fffe, bootProcessor: false) != nil)
  #expect(X64GuestAPICCapabilities(identifier: 0xffff_ffff, bootProcessor: false) == nil)
  #expect(capabilities(identifier: 0x24).x2LogicalDestination == 0x0002_0010)
  #expect(capabilities(identifier: 0x1f).x2LogicalDestination == 0x0001_8000)
  #expect(capabilities(identifier: 0x100).x2LogicalDestination == 0x0010_0001)
}

@Test func apicBaseModeDecoding() {
  let caps = capabilities(bootProcessor: true)
  #expect(x64GuestAPICMode(base: base(mode: .disabled, bootProcessor: true), capabilities: caps) == .disabled)
  #expect(x64GuestAPICMode(base: base(mode: .xapic, bootProcessor: true), capabilities: caps) == .xapic)
  #expect(x64GuestAPICMode(base: base(mode: .x2apic, bootProcessor: true), capabilities: caps) == .x2apic)
  #expect(
    x64GuestAPICMode(
      base: L.defaultBase | L.bootProcessorBit | L.x2APICEnableBit,
      capabilities: caps) == nil)
  #expect(x64GuestAPICMode(base: base(mode: .xapic), capabilities: caps) == nil)
  #expect(x64GuestAPICMode(base: base(mode: .xapic, bootProcessor: true) | 0x1000, capabilities: caps) == nil)
  #expect(x64GuestAPICMode(base: 0xfee1_0000 | L.bootProcessorBit | L.globalEnableBit, capabilities: caps) == nil)
}

@Test func errorAndCommandValidation() {
  #expect(x64GuestAPICErrorStateValid(visible: 0xef, pending: 0))
  #expect(x64GuestAPICErrorStateValid(visible: 0x20, pending: 0x80))
  #expect(!x64GuestAPICErrorStateValid(visible: 0x10, pending: 0))
  #expect(!x64GuestAPICErrorStateValid(visible: 0, pending: 0x100))
  #expect(!x64GuestAPICErrorStateValid(visible: 0x1_0000_0000, pending: 0))

  let xapicCommand = UInt64(0xee) << 56 | 1 << 15 | 1 << 14 | 6 << 8 | 0x40
  #expect(x64GuestAPICInterruptCommandValid(xapicCommand, mode: .xapic))
  #expect(!x64GuestAPICInterruptCommandValid(xapicCommand | 1 << 12, mode: .xapic))
  #expect(!x64GuestAPICInterruptCommandValid(xapicCommand | 1 << 20, mode: .xapic))
  #expect(!x64GuestAPICInterruptCommandValid(xapicCommand | UInt64(1) << 55, mode: .xapic))
  #expect(
    x64GuestAPICInterruptCommandValid(
      UInt64(0xffff_ffff) << 32 | L.interruptCommandWritableLow,
      mode: .x2apic))
  #expect(
    !x64GuestAPICInterruptCommandValid(
      UInt64(0xffff_ffff) << 32 | L.interruptCommandWritableLow | 1 << 13,
      mode: .x2apic))
  #expect(x64GuestAPICInterruptCommandValid(0, mode: .disabled))
  #expect(!x64GuestAPICInterruptCommandValid(1, mode: .disabled))
}

@Test func localVectorAndTimerValidation() {
  #expect(
    x64GuestAPICLocalVectorValid(
      0xff | 7 << 8 | 1 << 13 | 1 << 15 | 1 << 16,
      deliveryMode: true, pin: true, softwareEnabled: true))
  #expect(
    !x64GuestAPICLocalVectorValid(
      1 << 12, deliveryMode: true, pin: false, softwareEnabled: true))
  #expect(
    !x64GuestAPICLocalVectorValid(
      1 << 13, deliveryMode: false, pin: false, softwareEnabled: true))
  #expect(
    !x64GuestAPICLocalVectorValid(
      0x40, deliveryMode: true, pin: false, softwareEnabled: false))
  #expect(
    x64GuestAPICLocalVectorValid(
      0x40 | 1 << 16, deliveryMode: true, pin: false, softwareEnabled: false))

  #expect(
    x64GuestAPICTimerStateValid(
      lvt: 0x40 | 1 << 17, divide: 0xb, initialCount: 100, currentCount: 99,
      deadline: UInt64.max, softwareEnabled: true))
  #expect(
    !x64GuestAPICTimerStateValid(
      lvt: 3 << 17, divide: 0, initialCount: 0, currentCount: 0,
      deadline: 0, softwareEnabled: true))
  #expect(
    !x64GuestAPICTimerStateValid(
      lvt: 1 << 12, divide: 0, initialCount: 0, currentCount: 0,
      deadline: 0, softwareEnabled: true))
  #expect(
    !x64GuestAPICTimerStateValid(
      lvt: 0, divide: 4, initialCount: 0, currentCount: 0,
      deadline: 0, softwareEnabled: true))
  #expect(
    !x64GuestAPICTimerStateValid(
      lvt: 0, divide: 0, initialCount: 10, currentCount: 11,
      deadline: 0, softwareEnabled: true))
  #expect(
    !x64GuestAPICTimerStateValid(
      lvt: 0, divide: 0, initialCount: 0, currentCount: 0,
      deadline: 0, softwareEnabled: false))
  #expect(
    x64GuestAPICTimerStateValid(
      lvt: 1 << 16, divide: 0, initialCount: 0, currentCount: 0,
      deadline: 0, softwareEnabled: false))
}

@Test func vectorBitmapValidation() {
  #expect(x64GuestAPICVectorBitmapLowWordValid(0xffff_0000))
  #expect(!x64GuestAPICVectorBitmapLowWordValid(1))
  #expect(!x64GuestAPICVectorBitmapLowWordValid(0x8000))
  #expect(x64GuestAPICVectorBitmapLowWordValid(0x1_0000))
}

@Test func apicResetStateValidatesAndRoundTrips() {
  let caps = capabilities(bootProcessor: true)
  let reset = X64GuestAPICState(capabilities: caps)
  #expect(X64GuestAPICState.valid(reset.words, capabilities: caps))
  #expect(reset.words[L.base] == base(mode: .xapic, bootProcessor: true))
  #expect(reset.words[L.destinationFormat] == 0xffff_ffff)
  #expect(reset.words[L.spurious] == 0xff)

  let storage = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: L.wordCount)
  defer { storage.deallocate() }
  #expect(reset.copyWords(into: storage))
  #expect(X64GuestAPICState.valid(UnsafeBufferPointer(storage), capabilities: caps))
  let short = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: L.wordCount - 1)
  defer { short.deallocate() }
  #expect(!reset.copyWords(into: short))
}

@Test func populatedXAPICImageValidates() {
  let caps = capabilities()
  let words = xapicImage()
  #expect(X64GuestAPICState.valid(words, capabilities: caps))
  #expect(X64GuestAPICState(words: words, capabilities: caps) != nil)
}

@Test func populatedX2APICImageValidatesAgainstIdentity() {
  let words = x2Image(identifier: 0x24)
  #expect(X64GuestAPICState.valid(words, capabilities: capabilities(identifier: 0x24)))
  #expect(!X64GuestAPICState.valid(words, capabilities: capabilities(identifier: 0x25)))

  var wrongFormat = words
  wrongFormat[L.destinationFormat] = 0x8fff_ffff
  #expect(!X64GuestAPICState.valid(wrongFormat, capabilities: capabilities(identifier: 0x24)))
  var wrongLogical = words
  wrongLogical[L.logicalDestination] = 0x4300_0000
  #expect(!X64GuestAPICState.valid(wrongLogical, capabilities: capabilities(identifier: 0x24)))
}

@Test func malformedImagesAreRefusedWithoutPartialAdmission() {
  let caps = capabilities()
  var words = xapicImage()

  words[L.reservedBase] = 1
  #expect(X64GuestAPICState(words: words, capabilities: caps) == nil)
  words[L.reservedBase] = 0

  words[L.taskPriority] = 0x100
  #expect(X64GuestAPICState(words: words, capabilities: caps) == nil)
  words[L.taskPriority] = 0x70

  words[L.spurious] = 1 << 10
  #expect(X64GuestAPICState(words: words, capabilities: caps) == nil)
  words[L.spurious] = 0x1ff

  words[L.errorVisible] = 0x10
  #expect(X64GuestAPICState(words: words, capabilities: caps) == nil)
  words[L.errorVisible] = 0

  words[L.interruptCommand] |= 1 << 12
  #expect(X64GuestAPICState(words: words, capabilities: caps) == nil)
  words[L.interruptCommand] &= ~UInt64(1 << 12)

  words[L.logicalDestination] = 0x0043_0000
  #expect(X64GuestAPICState(words: words, capabilities: caps) == nil)
  words[L.logicalDestination] = 0x4300_0000

  words[L.destinationFormat] = 0x8fff_fffe
  #expect(X64GuestAPICState(words: words, capabilities: caps) == nil)
  words[L.destinationFormat] = 0x8fff_ffff

  words[L.lvtLint0] |= 1 << 12
  #expect(X64GuestAPICState(words: words, capabilities: caps) == nil)
  words[L.lvtLint0] &= ~UInt64(1 << 12)

  words[L.timerCurrentCount] = 1_001
  #expect(X64GuestAPICState(words: words, capabilities: caps) == nil)
  words[L.timerCurrentCount] = 997

  words[L.requestedBase] |= 1
  #expect(X64GuestAPICState(words: words, capabilities: caps) == nil)
  words[L.requestedBase] &= ~UInt64(1)
  words[L.inServiceBase] |= 0x8000
  #expect(X64GuestAPICState(words: words, capabilities: caps) == nil)
  words[L.inServiceBase] &= ~UInt64(0x8000)
  words[L.triggerModeBase] |= 2
  #expect(X64GuestAPICState(words: words, capabilities: caps) == nil)
  words[L.triggerModeBase] &= ~UInt64(2)

  words[L.nmiPending] = 2
  #expect(X64GuestAPICState(words: words, capabilities: caps) == nil)
  words[L.nmiPending] = 1

  #expect(X64GuestAPICState(words: words, capabilities: caps) != nil)
}

@Test func softwareDisabledAPICForcesEveryLVTMask() {
  let caps = capabilities()
  var words = xapicImage()
  words[L.spurious] = 0xff  // valid vector, software-enable bit clear
  for index in L.lvtTimer...L.lvtError { words[index] |= 1 << 16 }
  #expect(X64GuestAPICState.valid(words, capabilities: caps))

  words[L.lvtError] &= ~UInt64(1 << 16)
  #expect(!X64GuestAPICState.valid(words, capabilities: caps))
}

@Test func disabledAPICImageIsExactlyItsResetState() {
  let caps = capabilities(bootProcessor: true)
  var words = X64GuestAPICState(capabilities: caps).words
  words[L.base] = base(mode: .disabled, bootProcessor: true)
  #expect(X64GuestAPICState.valid(words, capabilities: caps))

  words[L.lvtThermal] &= ~UInt64(1 << 16)
  #expect(!X64GuestAPICState.valid(words, capabilities: caps))
  words[L.lvtThermal] |= 1 << 16
  words[L.requestedBase + 2] = 1 << 20
  #expect(!X64GuestAPICState.valid(words, capabilities: caps))
  words[L.requestedBase + 2] = 0
  words[L.spurious] = 0x1ff
  #expect(!X64GuestAPICState.valid(words, capabilities: caps))
}

@Test func identityRoundTripPreservesExactWords() throws {
  let caps = capabilities()
  var words = xapicImage()
  let admitted = try #require(X64GuestAPICState(words: words, capabilities: caps))
  #expect(admitted == X64GuestAPICState(words: words, capabilities: caps))
  words[L.tscDeadline] ^= 1
  #expect(admitted != X64GuestAPICState(words: words, capabilities: caps))
}
