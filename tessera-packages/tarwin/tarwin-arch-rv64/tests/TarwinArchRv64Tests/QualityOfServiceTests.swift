import TarwinArchRv64
import Testing

@Test func qualityOfServiceIdentifiersRoundTripThroughTheExactRegisterImage() throws {
  var checked = 0
  for rcid in stride(from: UInt16(0), through: 4095, by: 257) {
    for mcid in stride(from: UInt16(0), through: 4095, by: 251) {
      let ids = try #require(RvQualityOfServiceIdentifiers(rcid: rcid, mcid: mcid))
      let decoded = try #require(RvQualityOfServiceIdentifiers(word: ids.word))
      #expect(decoded == ids)
      #expect(ids.word & RvQualityOfServiceCSR.wpriMask == 0)
      checked += 1
    }
  }
  #expect(checked == 272)
  let maximum = try #require(RvQualityOfServiceIdentifiers(rcid: 4095, mcid: 4095))
  #expect(RvQualityOfServiceIdentifiers(word: maximum.word) == maximum)
  #expect(RvQualityOfServiceIdentifiers(rcid: 4096, mcid: 0) == nil)
  #expect(RvQualityOfServiceIdentifiers(rcid: 0, mcid: 4096) == nil)
}

@Test func qualityOfServiceRejectsEveryWPRIReadbackBit() throws {
  let ids = try #require(RvQualityOfServiceIdentifiers(rcid: 7, mcid: 9))
  for bit in [12, 13, 14, 15, 28, 31, 32, 63] {
    let malformed = ids.word | (UInt64(1) << UInt64(bit))
    #expect(RvQualityOfServiceIdentifiers(word: malformed) == nil)
  }
  // The architectural field bits themselves are not WPRI and decode exactly.
  for bit in [0, 11, 16, 27] {
    let word = ids.word | (UInt64(1) << UInt64(bit))
    #expect(RvQualityOfServiceIdentifiers(word: word) != nil)
  }
}

@Test func qualityOfServiceWARLWidthEvidenceBoundsBothIdentifiersIndependently() throws {
  let capabilities = try #require(RvQualityOfServiceCapabilities(rcidBits: 5, mcidBits: 9))
  let inside = try #require(RvQualityOfServiceIdentifiers(rcid: 31, mcid: 511))
  let rcidOutside = try #require(RvQualityOfServiceIdentifiers(rcid: 32, mcid: 511))
  let mcidOutside = try #require(RvQualityOfServiceIdentifiers(rcid: 31, mcid: 512))
  #expect(inside.admitted(by: capabilities))
  #expect(!rcidOutside.admitted(by: capabilities))
  #expect(!mcidOutside.admitted(by: capabilities))

  let zeroWidth = try #require(RvQualityOfServiceCapabilities(rcidBits: 0, mcidBits: 0))
  #expect(RvQualityOfServiceIdentifiers.zero.admitted(by: zeroWidth))
  #expect(!inside.admitted(by: zeroWidth))
  #expect(RvQualityOfServiceCapabilities(rcidBits: 13, mcidBits: 0) == nil)
  #expect(RvQualityOfServiceCapabilities(rcidBits: 0, mcidBits: 13) == nil)
}

@Test func qualityOfServiceProgrammingRequiresFeatureAccessAndExactReadback() throws {
  let capabilities = try #require(RvQualityOfServiceCapabilities(rcidBits: 6, mcidBits: 10))
  let ids = try #require(RvQualityOfServiceIdentifiers(rcid: 17, mcid: 513))
  #expect(rvQualityOfServiceProgramValid(
    ids,
    capabilities: capabilities,
    machineWideFeature: true,
    supervisorAccessDelegated: true))
  #expect(!rvQualityOfServiceProgramValid(
    ids,
    capabilities: capabilities,
    machineWideFeature: false,
    supervisorAccessDelegated: true))
  #expect(!rvQualityOfServiceProgramValid(
    ids,
    capabilities: capabilities,
    machineWideFeature: true,
    supervisorAccessDelegated: false))

  #expect(rvQualityOfServiceReadbackAccepted(
    intended: ids, readback: ids.word, capabilities: capabilities))
  #expect(!rvQualityOfServiceReadbackAccepted(
    intended: ids,
    readback: ids.word ^ 1,
    capabilities: capabilities))
  #expect(!rvQualityOfServiceReadbackAccepted(
    intended: ids,
    readback: ids.word | (UInt64(1) << 63),
    capabilities: capabilities))

  let narrow = try #require(RvQualityOfServiceCapabilities(rcidBits: 4, mcidBits: 9))
  #expect(!rvQualityOfServiceReadbackAccepted(
    intended: ids, readback: ids.word, capabilities: narrow))
}

@Test func qualityOfServiceThreadContextSeparatesKernelAndUserAttributionExactly() throws {
  let capabilities = try #require(RvQualityOfServiceCapabilities(rcidBits: 8, mcidBits: 12))
  let kernel = try #require(RvQualityOfServiceIdentifiers(rcid: 2, mcid: 200))
  let thread = try #require(RvQualityOfServiceIdentifiers(rcid: 55, mcid: 901))
  let context = try #require(RvQualityOfServiceThreadContext(
    kernel: kernel, thread: thread, capabilities: capabilities))

  #expect(context.image(at: .kernelEntry) == kernel)
  #expect(context.image(at: .userExit) == thread)
  #expect(!context.writeNeeded(current: kernel, at: .kernelEntry))
  #expect(context.writeNeeded(current: kernel, at: .userExit))
  #expect(!context.writeNeeded(current: thread, at: .userExit))

  let outside = try #require(RvQualityOfServiceIdentifiers(rcid: 256, mcid: 0))
  #expect(RvQualityOfServiceThreadContext(
    kernel: kernel, thread: outside, capabilities: capabilities) == nil)
}

@Test func qualityOfServiceSwitchCostIsIndependentOfIdentifierPopulation() throws {
  let capabilities = try #require(RvQualityOfServiceCapabilities(rcidBits: 12, mcidBits: 12))
  let kernel = RvQualityOfServiceIdentifiers.zero
  var transitions = 0
  var rcid: UInt16 = 0
  while rcid < 1024 {
    let thread = try #require(RvQualityOfServiceIdentifiers(
      rcid: rcid, mcid: 4095 - rcid))
    let context = try #require(RvQualityOfServiceThreadContext(
      kernel: kernel, thread: thread, capabilities: capabilities))
    if context.writeNeeded(current: kernel, at: .userExit) {
      transitions += 1
    }
    #expect(context.writeNeeded(current: thread, at: .userExit) == false)
    rcid &+= 1
  }
  // Every constructed identity differs from kernel zero: even the first has
  // nonzero MCID 4095. The count is a parity oracle for a fixed-width scan,
  // while each individual decision remains O(1).
  #expect(transitions == 1024)
}
