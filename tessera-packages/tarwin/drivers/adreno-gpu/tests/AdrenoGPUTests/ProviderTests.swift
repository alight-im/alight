import XCTest

@testable import AdrenoGPU

/// Every test here drives the fake device model in FakeDevice.swift. They
/// check the driver's own logic: discovery, admission, ring encoding, DMA
/// retirement order, quarantine and counters. None is evidence about real
/// Adreno hardware, a native requester or a hosted GPU.
final class AdrenoProviderTests: XCTestCase {

  private func open(_ platform: FakeAdreno, _ profile: AdrenoProfile = testProfile())
    throws -> AdrenoGPUProvider
  {
    guard let candidate = AdrenoDiscovery.match(s23PlusNode()) else {
      throw XCTSkip("node does not match")
    }
    return try AdrenoGPUProvider(candidate: candidate, profile: profile, platform: platform)
  }

  func testMatchingDeviceIsStillUnavailableWithoutATrustedProfile() {
    let platform = FakeAdreno()
    XCTAssertNotNil(AdrenoDiscovery.match(s23PlusNode()))
    guard case .unavailable(let refusal) = AdrenoGPUOpener.open(s23PlusNode(), platform: platform)
    else { return XCTFail("a matching device must not be opened") }
    XCTAssertEqual(refusal, .notAdmitted)
    // Discovery alone touched no register, no memory and no interrupt.
    XCTAssertTrue(platform.registers.isEmpty)
    XCTAssertTrue(platform.memory.isEmpty)
    XCTAssertTrue(platform.pins.isEmpty)
  }

  func testOtherDevicesDoNotMatch() {
    XCTAssertNil(AdrenoDiscovery.match(s23PlusNode(identity: 0x4305_0a02)))
    XCTAssertNil(AdrenoDiscovery.match(s23PlusNode(bytes: 4096)))
    XCTAssertNil(AdrenoDiscovery.match(s23PlusNode(interrupts: 0)))
    guard case .unavailable(.notAdreno740) = AdrenoGPUOpener.open(
      s23PlusNode(identity: 0), platform: FakeAdreno())
    else { return XCTFail("unexpected match") }
  }

  func testRingIsProgrammedAndInterruptsUnmaskedOnOpen() throws {
    let platform = FakeAdreno()
    let provider = try open(platform)
    let base = UInt64(platform.read32(AdrenoRegister.CP_RB_BASE))
      | UInt64(platform.read32(AdrenoRegister.CP_RB_BASE_HI)) << 32
    XCTAssertTrue(provider.facts.gpuAddresses.contains(DeviceRange(base: base, length: 16384)))
    XCTAssertEqual(base % 4096, 0)
    XCTAssertEqual(platform.read32(AdrenoRegister.CP_RB_CNTL), AdrenoPM4.ringControl(bytes: 16384))
    XCTAssertEqual(platform.read32(AdrenoRegister.RBBM_INT_0_MASK), AdrenoInterrupt.enabled)
    XCTAssertEqual(provider.facts.chipID, AdrenoDiscovery.adreno740)
  }

  func testJobsRunInOrderAndCompleteTheirTimeline() throws {
    let platform = FakeAdreno()
    let provider = try open(platform)
    var ran: [UInt64] = []
    platform.execute = { address, _ in ran.append(address) }
    let commands = try provider.createBuffer(length: 256, cache: .writeCombined, gpuReadOnly: true)
    let data = try provider.createBuffer(length: 4096, cache: .cached, gpuReadOnly: false)
    let first = try provider.submit(job(commands, data, dwords: 8))
    let second = try provider.submit(job(commands, data, dwords: 12))
    XCTAssertEqual([first, second], [1, 2])
    XCTAssertEqual(platform.executed.map(\.dwords), [8, 12])
    XCTAssertEqual(ran, [commands.gpuAddress, commands.gpuAddress])
    XCTAssertTrue(try provider.waitTimeline(reaching: second, timeoutNanoseconds: 0))
    XCTAssertTrue(try provider.waitTimeline(reaching: first, timeoutNanoseconds: 0))
    XCTAssertThrowsError(try provider.waitTimeline(reaching: 3, timeoutNanoseconds: 0)) {
      XCTAssertEqual($0 as? AdrenoGPUStatus, .invalidArgument)
    }
  }

  func testBufferLengthValidationDistinguishesApertureGeometryFromOccupancy() throws {
    let platform = FakeAdreno()
    let provider = try open(platform, testProfile(apertureLength: 7 * 4096))
    // Six pages plus two bytes rounds exactly to the seven-page aperture.
    // It is well-formed memory but cannot fit beside the ring and memstore.
    XCTAssertThrowsError(
      try provider.createBuffer(length: 6 * 4096 + 2, cache: .cached, gpuReadOnly: false)
    ) { XCTAssertEqual($0 as? AdrenoGPUStatus, .outOfMemory) }
    // One byte more rounds beyond the aperture and is malformed instead.
    XCTAssertThrowsError(
      try provider.createBuffer(length: 7 * 4096 + 1, cache: .cached, gpuReadOnly: false)
    ) { XCTAssertEqual($0 as? AdrenoGPUStatus, .invalidArgument) }
  }

  func testGpuWritesAreVisibleThroughTheClientMapping() throws {
    let platform = FakeAdreno()
    let provider = try open(platform)
    let commands = try provider.createBuffer(length: 256, cache: .writeCombined, gpuReadOnly: true)
    let data = try provider.createBuffer(length: 4096, cache: .cached, gpuReadOnly: false)
    platform.execute = { [weak platform] _, count in
      platform?.host(data.gpuAddress)?.storeBytes(of: count.littleEndian, as: UInt32.self)
    }
    let value = try provider.submit(job(commands, data, dwords: 42))
    XCTAssertTrue(try provider.waitTimeline(reaching: value, timeoutNanoseconds: 0))
    XCTAssertEqual(UInt32(littleEndian: data.cpuAddress.load(as: UInt32.self)), 42)
  }

  func testTimeoutIsNotRetirement() throws {
    let platform = FakeAdreno()
    platform.runOnDoorbell = false
    let provider = try open(platform)
    let commands = try provider.createBuffer(length: 256, cache: .writeCombined, gpuReadOnly: true)
    let data = try provider.createBuffer(length: 4096, cache: .cached, gpuReadOnly: false)
    let value = try provider.submit(job(commands, data, dwords: 4))
    XCTAssertFalse(try provider.waitTimeline(reaching: value, timeoutNanoseconds: 1000))
    // The job never retired, so nothing may be freed or refunded.
    try provider.closeBuffer(data.handle)
    XCTAssertTrue(platform.closed.isEmpty)
    XCTAssertTrue(platform.refunded.isEmpty)
    XCTAssertEqual(platform.pins.count, 4)
  }

  func testClosedBuffersKeepTheirPinUntilTheirJobsRetire() throws {
    let platform = FakeAdreno()
    platform.runOnDoorbell = false
    let provider = try open(platform)
    let commands = try provider.createBuffer(length: 256, cache: .writeCombined, gpuReadOnly: true)
    let data = try provider.createBuffer(length: 4096, cache: .cached, gpuReadOnly: false)
    let value = try provider.submit(job(commands, data, dwords: 4))
    try provider.closeBuffer(data.handle)
    XCTAssertNotNil(platform.mappings[data.gpuAddress])
    platform.runOnDoorbell = true
    platform.write32(AdrenoRegister.CP_RB_WPTR, platform.read32(AdrenoRegister.CP_RB_WPTR))
    XCTAssertTrue(try provider.waitTimeline(reaching: value, timeoutNanoseconds: 0))
    XCTAssertNil(platform.mappings[data.gpuAddress])
    XCTAssertTrue(platform.closed.contains(where: { platform.memory[$0]?.bytes == 4096 }))
    XCTAssertNotNil(platform.mappings[commands.gpuAddress])
  }

  func testAFailedDrainKeepsTheAddressAndChargeAndRetriesLater() throws {
    let platform = FakeAdreno()
    let provider = try open(platform)
    let commands = try provider.createBuffer(length: 256, cache: .writeCombined, gpuReadOnly: true)
    let data = try provider.createBuffer(length: 4096, cache: .cached, gpuReadOnly: false)
    let value = try provider.submit(job(commands, data, dwords: 4))
    XCTAssertTrue(try provider.waitTimeline(reaching: value, timeoutNanoseconds: 0))
    platform.drainFails = true
    try provider.closeBuffer(data.handle)
    XCTAssertTrue(platform.refunded.isEmpty)
    XCTAssertTrue(platform.closed.isEmpty)
    XCTAssertEqual(platform.pins.count, 4, "a failed drain must not release the pin")
    // The same address stays reserved: a new buffer cannot take it.
    let other = try provider.createBuffer(length: 4096, cache: .cached, gpuReadOnly: false)
    XCTAssertNotEqual(other.gpuAddress, data.gpuAddress)
    platform.drainFails = false
    try provider.closeBuffer(other.handle)
    // The retry finishes the earlier retirement too, then refunds both.
    XCTAssertEqual(platform.pins.count, 3)
    XCTAssertEqual(platform.refunded.count, 2)
  }

  func testInvalidJobsAreRefusedBeforeTheRing() throws {
    let platform = FakeAdreno()
    let provider = try open(platform)
    let commands = try provider.createBuffer(length: 256, cache: .writeCombined, gpuReadOnly: true)
    let data = try provider.createBuffer(length: 4096, cache: .cached, gpuReadOnly: false)
    func refused(_ job: AdrenoGPUJob, _ status: AdrenoGPUStatus) {
      XCTAssertThrowsError(try provider.submit(job)) {
        XCTAssertEqual($0 as? AdrenoGPUStatus, status)
      }
      XCTAssertTrue(platform.executed.isEmpty)
    }
    refused(AdrenoGPUJob(commands: [], buffers: []), .invalidArgument)
    // A command buffer that is not listed with read access.
    refused(
      AdrenoGPUJob(
        commands: [.init(handle: commands.handle, byteOffset: 0, dwordCount: 4)],
        buffers: [.init(handle: commands.handle, usage: .write)]), .invalidArgument)
    // Writing a GPU-read-only buffer.
    refused(
      AdrenoGPUJob(
        commands: [.init(handle: commands.handle, byteOffset: 0, dwordCount: 4)],
        buffers: [
          .init(handle: commands.handle, usage: [.read, .write])
        ]), .invalidArgument)
    // Past the end of the buffer, and an unaligned offset.
    refused(
      AdrenoGPUJob(
        commands: [.init(handle: commands.handle, byteOffset: 0, dwordCount: 4097)],
        buffers: [.init(handle: commands.handle, usage: .read)]), .invalidArgument)
    refused(
      AdrenoGPUJob(
        commands: [.init(handle: commands.handle, byteOffset: 2, dwordCount: 4)],
        buffers: [.init(handle: commands.handle, usage: .read)]), .invalidArgument)
    // A handle that was never issued, and one listed twice.
    refused(
      AdrenoGPUJob(
        commands: [.init(handle: 999, byteOffset: 0, dwordCount: 4)],
        buffers: [.init(handle: 999, usage: .read)]), .unknownHandle)
    refused(
      AdrenoGPUJob(
        commands: [.init(handle: commands.handle, byteOffset: 0, dwordCount: 4)],
        buffers: [
          .init(handle: commands.handle, usage: .read), .init(handle: data.handle, usage: .write),
          .init(handle: data.handle, usage: .read),
        ]), .invalidArgument)
  }

  func testUsageBitsReachTheDomainUnwidened() throws {
    let platform = FakeAdreno()
    let provider = try open(platform)
    let readOnly = try provider.createBuffer(length: 4096, cache: .cached, gpuReadOnly: true)
    XCTAssertEqual(platform.mappings[readOnly.gpuAddress]?.span.access, .deviceRead)
    let readWrite = try provider.createBuffer(length: 4096, cache: .cached, gpuReadOnly: false)
    XCTAssertEqual(platform.mappings[readWrite.gpuAddress]?.span.access, .both)
  }

  func testAStuckDoorbellQuarantinesTheJobsBuffers() throws {
    let platform = FakeAdreno()
    let provider = try open(platform)
    let commands = try provider.createBuffer(length: 256, cache: .writeCombined, gpuReadOnly: true)
    let data = try provider.createBuffer(length: 4096, cache: .cached, gpuReadOnly: false)
    platform.doorbellSticks = true
    XCTAssertThrowsError(try provider.submit(job(commands, data, dwords: 4))) {
      XCTAssertEqual($0 as? AdrenoGPUStatus, .deviceLost)
    }
    // Indeterminate: the pins, addresses and charges stay, closing frees nothing.
    try provider.closeBuffer(data.handle)
    try provider.closeBuffer(commands.handle)
    XCTAssertEqual(platform.pins.count, 4)
    XCTAssertTrue(platform.refunded.isEmpty)
    XCTAssertTrue(platform.closed.isEmpty)
    XCTAssertThrowsError(try provider.submit(job(commands, data, dwords: 4)))
  }

  func testFatalInterruptsAndDisconnectsLoseTheDeviceWithoutRefunds() throws {
    for failure in [0, 1] {
      let platform = FakeAdreno()
      platform.runOnDoorbell = false
      let provider = try open(platform)
      let commands = try provider.createBuffer(length: 256, cache: .writeCombined, gpuReadOnly: true)
      let data = try provider.createBuffer(length: 4096, cache: .cached, gpuReadOnly: false)
      let value = try provider.submit(job(commands, data, dwords: 4))
      if failure == 0 {
        platform.fatalInterrupt = AdrenoInterrupt.RBBM_HANG_DETECT
      } else {
        platform.irqResult = .disconnected
      }
      XCTAssertThrowsError(try provider.waitTimeline(reaching: value, timeoutNanoseconds: 1)) {
        XCTAssertEqual($0 as? AdrenoGPUStatus, .deviceLost)
      }
      try provider.closeBuffer(data.handle)
      XCTAssertTrue(platform.refunded.isEmpty)
      XCTAssertEqual(platform.pins.count, 4)
      XCTAssertThrowsError(try provider.createBuffer(length: 4096, cache: .cached, gpuReadOnly: false))
    }
  }

  func testCancelledWaitsDoNotCertifyRetirement() throws {
    let platform = FakeAdreno()
    platform.runOnDoorbell = false
    platform.irqResult = .cancelled
    let provider = try open(platform)
    let commands = try provider.createBuffer(length: 256, cache: .writeCombined, gpuReadOnly: true)
    let data = try provider.createBuffer(length: 4096, cache: .cached, gpuReadOnly: false)
    let value = try provider.submit(job(commands, data, dwords: 4))
    XCTAssertThrowsError(try provider.waitTimeline(reaching: value, timeoutNanoseconds: 1)) {
      XCTAssertEqual($0 as? AdrenoGPUStatus, .cancelled)
    }
    try provider.closeBuffer(data.handle)
    XCTAssertTrue(platform.refunded.isEmpty)
  }

  func testCounterIsReadWhenTheProfileHasOneAndRefusedOtherwise() throws {
    let platform = FakeAdreno()
    let provider = try open(platform)
    platform.registers[AdrenoRegister.CP_ALWAYS_ON_COUNTER] = 0x1000
    platform.registers[AdrenoRegister.CP_ALWAYS_ON_COUNTER_HI] = 7
    XCTAssertEqual(try provider.readCounter(), 7 << 32 | 0x1000)
    let without = try open(FakeAdreno(), testProfile(counterHz: nil))
    XCTAssertNil(without.facts.counterHz)
    XCTAssertThrowsError(try without.readCounter()) {
      XCTAssertEqual($0 as? AdrenoGPUStatus, .unsupported)
    }
  }

  func testTheRingWrapsWithoutLosingAJob() throws {
    let platform = FakeAdreno()
    let provider = try open(platform, testProfile(ringBytes: 4096))
    let commands = try provider.createBuffer(length: 256, cache: .writeCombined, gpuReadOnly: true)
    let data = try provider.createBuffer(length: 4096, cache: .cached, gpuReadOnly: false)
    var last: UInt64 = 0
    for index in 1...200 {
      last = try provider.submit(job(commands, data, dwords: UInt32(index)))
      XCTAssertTrue(try provider.waitTimeline(reaching: last, timeoutNanoseconds: 0))
    }
    XCTAssertEqual(last, 200)
    XCTAssertEqual(platform.executed.map(\.dwords), (1...200).map(UInt32.init))
  }

  func testAnUnmappableRegisterWindowFailsTheOpen() {
    let platform = FakeAdreno()
    platform.mapRegistersFails = true
    XCTAssertThrowsError(try open(platform)) {
      XCTAssertEqual($0 as? AdrenoGPUStatus, .system(AdrenoGPUProvider.EIO))
    }
    XCTAssertTrue(platform.memory.isEmpty)
  }

  func testOutOfMemoryLeavesNoChargeBehind() throws {
    let platform = FakeAdreno()
    let provider = try open(platform)
    platform.allocationFails = true
    XCTAssertThrowsError(try provider.createBuffer(length: 4096, cache: .cached, gpuReadOnly: false)) {
      XCTAssertEqual($0 as? AdrenoGPUStatus, .outOfMemory)
    }
    XCTAssertEqual(platform.memory.values.filter(\.charged).count, 2)
  }

  func testAFailedInstallIsRetiredBeforeItsChargeIsRefunded() throws {
    let platform = FakeAdreno()
    let provider = try open(platform)
    platform.mapFails = true
    platform.drainFails = true
    XCTAssertThrowsError(try provider.createBuffer(length: 4096, cache: .cached, gpuReadOnly: false))
    XCTAssertTrue(platform.refunded.isEmpty, "undrained pin keeps its charge")
    XCTAssertEqual(platform.pins.count, 3)
    platform.drainFails = false
    XCTAssertThrowsError(try provider.createBuffer(length: 4096, cache: .cached, gpuReadOnly: false))
    XCTAssertEqual(platform.refunded.count, 1)
    XCTAssertEqual(platform.pins.count, 3)
  }

  func testFactsCarryTheGmemExtentAndCounterWidthOfTheProfile() throws {
    let provider = try open(
      FakeAdreno(),
      testProfile(gmemBase: 0x2000_0000, gmemBytes: 3 * 1024 * 1024, counterBits: 48))
    XCTAssertEqual(provider.facts.gmemBase, 0x2000_0000)
    XCTAssertEqual(provider.facts.gmemBytes, 3 * 1024 * 1024)
    XCTAssertEqual(provider.facts.counterBits, 48)
    XCTAssertEqual(provider.facts.counterHz, 19_200_000)
  }

  func testMalformedGmemAndCounterProfilesAreRefusedBeforeTouchingThePlatform() {
    for profile in [
      testProfile(gmemBytes: 0),
      testProfile(gmemBase: .max - 1024, gmemBytes: 4096),
      testProfile(counterBits: 0),
      testProfile(counterBits: 65),
    ] {
      let platform = FakeAdreno()
      XCTAssertThrowsError(try open(platform, profile)) {
        XCTAssertEqual($0 as? AdrenoGPUStatus, .invalidArgument)
      }
      XCTAssertTrue(platform.registers.isEmpty)
      XCTAssertTrue(platform.memory.isEmpty)
      XCTAssertTrue(platform.pins.isEmpty)
    }
  }

  func testPlacementNeverOverlapsTheGmemExtent() throws {
    // The aperture is 4 MiB at 0x1_0000_0000; GMEM owns its first 2 MiB.
    // Scripted random words make the ring, memstore and one retryable buffer
    // candidate deterministic: the first buffer candidate lands inside GMEM
    // and must be skipped, the retry lands outside it.
    let apertureBase: UInt64 = 0x1_0000_0000
    let page: UInt64 = 4096
    func word(choices: UInt64, index: UInt64, sequence: UInt64) -> UInt64 {
      // The fake adds the sequence number to the stored word, so the
      // effective random word is choices * 8 + index: always past the biased
      // tail rejection and selecting exactly the wanted page index.
      choices * 8 + index - sequence
    }
    let platform = FakeAdreno()
    platform.words = [
      word(choices: 1021, index: 600, sequence: 0),  // ring, 16 KiB: offset 600 * 4096
      word(choices: 1024, index: 700, sequence: 1),  // memstore page: offset 700 * 4096
      word(choices: 1024, index: 100, sequence: 2),  // buffer first try: inside GMEM
      word(choices: 1024, index: 800, sequence: 3),  // buffer retry: outside GMEM
    ]
    let provider = try open(
      platform,
      testProfile(gmemBase: apertureBase, gmemBytes: 2 * 1024 * 1024))
    let ringBase = UInt64(platform.read32(AdrenoRegister.CP_RB_BASE))
      | UInt64(platform.read32(AdrenoRegister.CP_RB_BASE_HI)) << 32
    XCTAssertEqual(ringBase, apertureBase + 600 * page)
    let gmemEnd = apertureBase + 2 * 1024 * 1024
    XCTAssertGreaterThanOrEqual(ringBase, gmemEnd)
    let buffer = try provider.createBuffer(length: 4096, cache: .cached, gpuReadOnly: false)
    XCTAssertEqual(buffer.gpuAddress, apertureBase + 800 * page)
    XCTAssertGreaterThanOrEqual(buffer.gpuAddress, gmemEnd)
    XCTAssertEqual(platform.wordIndex, 4, "the overlapping candidate was retried, not accepted")
  }

  private func job(_ commands: AdrenoGPUGrant, _ data: AdrenoGPUGrant, dwords: UInt32)
    -> AdrenoGPUJob
  {
    AdrenoGPUJob(
      commands: [.init(handle: commands.handle, byteOffset: 0, dwordCount: dwords)],
      buffers: [
        .init(handle: commands.handle, usage: .read), .init(handle: data.handle, usage: .write),
      ])
  }
}

final class AdrenoDmaGeometryTests: XCTestCase {
  func testRandomAllocationExcludesRetiringPagesAndRejectsMisalignment() {
    let aperture = DeviceRange(base: 0x8000, length: 0x4000)
    let held = [DeviceRange(base: 0x9000, length: 4096)]
    XCTAssertEqual(chooseDmaAddress(aperture, 4096, 4096, 1, held), .unavailable)
    switch chooseDmaAddress(aperture, 4096, 4096, 3, held) {
    case .selected(let address): XCTAssertEqual(address, 0xb000)
    case .unavailable: XCTFail("a non-overlapping candidate must be selectable")
    }
    XCTAssertEqual(chooseDmaAddress(aperture, 4095, 4096, 0, held), .unavailable)
  }

  func testRandomAllocationDropsExactlyTheBiasedTailOfRandomWords() {
    // Five whole pages give five candidates; the rejection space of the
    // modulo is one word, so exactly random word zero is unavailable and
    // every other word selects its page without favoring low addresses.
    let aperture = DeviceRange(base: 0, length: 5 * 4096)
    XCTAssertEqual(chooseDmaAddress(aperture, 4096, 4096, 0, []), .unavailable)
    for word in [UInt64(1), 2, 3, 4] {
      XCTAssertEqual(
        chooseDmaAddress(aperture, 4096, 4096, word, []), .selected(word * 4096))
    }
    XCTAssertEqual(chooseDmaAddress(aperture, 4096, 4096, 6, []), .selected(4096))
    XCTAssertEqual(
      chooseDmaAddress(aperture, 4096, 4096, UInt64.max, []),
      .selected((UInt64.max % 5) * 4096))
  }

  func testRandomAllocationSpansTheWholeApertureAndRefusesMisalignedGeometry() {
    let aperture = DeviceRange(base: 0x1_0000, length: 0x4000)
    // A request consuming the whole aperture has exactly one candidate:
    // the aperture base, however the random word falls.
    XCTAssertEqual(
      chooseDmaAddress(aperture, 0x4000, 4096, UInt64.max, []), .selected(0x1_0000))
    // A misaligned aperture base or misaligned length is not an aligned
    // window, however convenient the random word would be.
    XCTAssertEqual(
      chooseDmaAddress(DeviceRange(base: 0x1_0800, length: 0x4000), 4096, 4096, 3, []),
      .unavailable)
    // A page size that is not a power of two is no alignment at all.
    XCTAssertEqual(chooseDmaAddress(aperture, 4096, 0x1800, 3, []), .unavailable)
    XCTAssertEqual(chooseDmaAddress(aperture, 0, 4096, 3, []), .unavailable)
    XCTAssertEqual(chooseDmaAddress(aperture, 0x8000, 4096, 3, []), .unavailable)
  }

  func testAbuttingOccupiedRangesDoNotOverlapButInvalidOnesQuarantine() {
    let aperture = DeviceRange(base: 0x1000, length: 0x3000)
    // An occupied range ending exactly where the candidate begins shares
    // no page with it.
    let abutting = [DeviceRange(base: 0x1000, length: 4096)]
    XCTAssertEqual(chooseDmaAddress(aperture, 4096, 4096, 1, abutting), .selected(0x2000))
    // Occupied memory whose own geometry is not representable must never
    // be collided with: no candidate is available at all.
    let invalid = [DeviceRange(base: 0x1000, length: 0)]
    XCTAssertEqual(chooseDmaAddress(aperture, 4096, 4096, 1, invalid), .unavailable)
    XCTAssertEqual(chooseDmaAddress(aperture, 4096, 4096, 2, invalid), .unavailable)
  }

  func testDeviceRangeContainmentAndOverlapAreExactAtTheirEdges() {
    let outer = DeviceRange(base: 0x1000, length: 0x4000)
    XCTAssertTrue(outer.valid())
    XCTAssertFalse(DeviceRange(base: 0x1000, length: 0).valid())
    // A range whose last byte is exactly the top of the address space does
    // not wrap; one byte more cannot be represented.
    XCTAssertTrue(DeviceRange(base: UInt64.max - 1, length: 2).valid())
    XCTAssertFalse(DeviceRange(base: UInt64.max - 1, length: 3).valid())
    XCTAssertTrue(outer.contains(outer))
    XCTAssertTrue(outer.contains(DeviceRange(base: 0x1000, length: 4096)))
    XCTAssertTrue(outer.contains(DeviceRange(base: 0x4000, length: 0x1000)))
    XCTAssertFalse(outer.contains(DeviceRange(base: 0x4000, length: 0x1001)))
    XCTAssertFalse(outer.contains(DeviceRange(base: 0x0fff, length: 4096)))
    // Ranges that share exactly one edge do not overlap.
    XCTAssertFalse(outer.overlaps(DeviceRange(base: 0x5000, length: 4096)))
    XCTAssertFalse(DeviceRange(base: 0x5000, length: 4096).overlaps(outer))
    XCTAssertTrue(outer.overlaps(DeviceRange(base: 0x4fff, length: 4096)))
    XCTAssertTrue(DeviceRange(base: 0x4fff, length: 4096).overlaps(outer))
  }

  func testRetirementResumesAtFirstUnacknowledgedStep() {
    var retirement = DmaRetirement(domain: 9, pin: 7, base: 4096, bytes: 4096, phase: .mapped)
    var order = 0
    let detach: (UInt64, UInt64, UInt64) -> Bool = { domain, address, bytes in
      order = order * 10 + 1
      return domain == 9 && address == 4096 && bytes == 4096
    }
    let flush: (UInt64, UInt64, UInt64) -> Bool = { _, _, _ in
      order = order * 10 + 2
      return true
    }
    let timeout: (UInt64, UInt64, UInt64) -> Bool = { _, _, _ in false }
    var releaseAllowed = false
    let releasePin: (UInt64) -> Bool = { pin in
      order = order * 10 + Int(pin)
      return releaseAllowed
    }

    XCTAssertFalse(retirement.retire(detach, flush, timeout, flush, releasePin))
    XCTAssertEqual(order, 12)
    XCTAssertEqual(retirement.phase, .ioFlushed)
    XCTAssertFalse(retirement.retire(timeout, timeout, flush, timeout, releasePin))
    XCTAssertEqual(retirement.phase, .deviceFlushed)
    XCTAssertEqual(order, 122)
    XCTAssertFalse(retirement.retire(timeout, timeout, timeout, flush, releasePin))
    XCTAssertEqual(retirement.phase, .writesDrained)
    XCTAssertEqual(order, 12227)
    releaseAllowed = true
    XCTAssertTrue(retirement.retire(timeout, timeout, timeout, timeout, releasePin))
    XCTAssertTrue(retirement.retire(timeout, timeout, timeout, timeout, releasePin))
    XCTAssertEqual(retirement.phase, .released)
    XCTAssertEqual(order, 122277)
  }

  func testDiscoveryIgnoresFrameBufferApertures() {
    let frameBufferOnly = AdrenoDiscoveredDevice(
      identity: AdrenoDiscovery.adreno740,
      mmio: AdrenoMmioApertureList([
        AdrenoMmioAperture(range: DeviceRange(base: 0x3d00000, length: 1 << 20), frameBuffer: true)
      ])!,
      wiredInterrupts: 1)!
    XCTAssertNil(AdrenoDiscovery.match(frameBufferOnly))

    let both = AdrenoDiscoveredDevice(
      identity: AdrenoDiscovery.adreno740,
      mmio: AdrenoMmioApertureList([
        AdrenoMmioAperture(range: DeviceRange(base: 0x3d00000, length: 1 << 20), frameBuffer: true),
        AdrenoMmioAperture(range: DeviceRange(base: 0x4000000, length: 1 << 20), frameBuffer: false),
      ])!,
      wiredInterrupts: 1)!
    XCTAssertEqual(AdrenoDiscovery.match(both)?.registers.base, 0x4000000)
  }

  func testOverflowingApertureInventoryIsNotRepresentable() {
    let aperture = AdrenoMmioAperture(
      range: DeviceRange(base: 0x3d00000, length: 1 << 20), frameBuffer: false)
    var list = AdrenoMmioApertureList()
    for _ in 0..<AdrenoMmioApertureList.capacity {
      XCTAssertTrue(list.append(aperture))
    }
    XCTAssertFalse(list.append(aperture))
    XCTAssertTrue(list.overflowed)
    XCTAssertNil(AdrenoDiscoveredDevice(
      identity: AdrenoDiscovery.adreno740, mmio: list, wiredInterrupts: 1))
    XCTAssertNil(AdrenoMmioApertureList(Array(repeating: aperture, count: 17)))
  }
}

final class AdrenoPacketTests: XCTestCase {
  func testType7HeadersRoundTripWithTheirParityBits() {
    for opcode in [AdrenoPM4.CP_NOP, AdrenoPM4.CP_INDIRECT_BUFFER, AdrenoPM4.CP_EVENT_WRITE7] {
      for count in [UInt32(0), 1, 3, 0x3fff] {
        let header = AdrenoPM4.pkt7(opcode, count: count)
        let decoded = AdrenoPM4.decode7(header)
        XCTAssertEqual(decoded?.opcode, opcode)
        XCTAssertEqual(decoded?.count, count)
        XCTAssertNil(AdrenoPM4.decode7(header ^ 1 << 15), "bad parity must not decode")
        XCTAssertNil(AdrenoPM4.decode7(header & 0x0fff_ffff))
      }
    }
  }

  func testRingControlEncodesTheBufferSize() {
    XCTAssertEqual(AdrenoPM4.ringControl(bytes: 4096) & 0x3f, 9)
    XCTAssertEqual(AdrenoPM4.ringControl(bytes: 16384) & 0x3f, 11)
    XCTAssertEqual(AdrenoPM4.ringControl(bytes: 4096) >> 8 & 0x3f, 2)
  }
}
