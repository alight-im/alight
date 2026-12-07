import Testing
import TarwinHVNested

@testable import TarwinHV

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

private final class ConfidentialTestLog {
  var events: [String] = []
}

private final class RecordingConfidentialPlatform: ConfidentialGuestPlatform {
  let log: ConfidentialTestLog
  var refusedPopulations = Set<UInt64>()
  var refusedReclaims = Set<UInt64>()
  var refusesCPU = false
  var refusesActivation = false
  var suppliesReport = true
  var active = false

  init(log: ConfidentialTestLog) { self.log = log }

  func populatePrivate(
    address: UInt64, frame: UInt64, source: UnsafeRawPointer?, measured: Bool
  ) -> Bool {
    log.events.append("platform-populate:\(address):\(frame):\(source == nil ? 0 : 1):\(measured ? 1 : 0)")
    guard !refusedPopulations.contains(address) else { return false }
    return true
  }

  func reclaimPrivate(address: UInt64, frame: UInt64) -> Bool {
    log.events.append("platform-reclaim:\(address):\(frame)")
    return !refusedReclaims.contains(address)
  }

  func makeCPU(index: UInt64, entry: UInt64) -> Bool {
    log.events.append("platform-cpu:\(index):\(entry)")
    return !refusesCPU
  }

  func activate() -> Bool {
    log.events.append("platform-activate")
    guard !refusesActivation else { return false }
    active = true
    return true
  }

  func destroy() -> Bool {
    log.events.append("platform-destroy")
    active = false
    return true
  }

  func attestationReport(
    challenge: TVISAAttestationChallenge
  ) -> TVISAAttestationReport? {
    log.events.append("platform-attest")
    guard suppliesReport else { return nil }
    var measurement = InlineArray<32, UInt8>(repeating: 0)
    var authentication = InlineArray<32, UInt8>(repeating: 0)
    for index in 0..<32 {
      measurement[index] = UInt8(index)
      authentication[index] = UInt8(255 - index)
    }
    return TVISAAttestationReport(
      measurement: measurement, challenge: challenge, authentication: authentication)
  }
}

private final class RecordingFrameOwnership: ConfidentialFrameOwnership {
  let log: ConfidentialTestLog
  var held = Set<UInt64>()

  init(log: ConfidentialTestLog) { self.log = log }

  func takeFrame(_ frame: UInt64) -> Bool {
    log.events.append("frame-take:\(frame)")
    return held.insert(frame).inserted
  }

  func giveFrame(_ frame: UInt64) {
    log.events.append("frame-give:\(frame)")
    held.remove(frame)
  }
}


private struct CountingConfidentialPlatform: ConfidentialGuestPlatform {
  mutating func populatePrivate(
    address _: UInt64, frame _: UInt64, source _: UnsafeRawPointer?, measured _: Bool
  ) -> Bool { true }
  mutating func reclaimPrivate(address _: UInt64, frame _: UInt64) -> Bool { true }
  mutating func makeCPU(index _: UInt64, entry _: UInt64) -> Bool { true }
  mutating func activate() -> Bool { true }
  mutating func destroy() -> Bool { true }
}

private struct CountingFrameOwnership: ConfidentialFrameOwnership {
  private(set) var heldCount = 0
  mutating func takeFrame(_ frame: UInt64) -> Bool {
    heldCount += 1
    return true
  }
  mutating func giveFrame(_ frame: UInt64) { heldCount -= 1 }
}

private struct RecordingAttestationMemory: ConfidentialGuestMemoryPort {
  let log: ConfidentialTestLog
  var challenge = TVISAAttestationChallenge()
  var challengeReadable = true
  var destinationValid = true
  var publicationSucceeds = true
  var storedReport: TVISAAttestationReport?

  mutating func loadAttestationChallenge(address: UInt64) -> TVISAAttestationChallenge? {
    log.events.append("memory-read-challenge:\(address)")
    return challengeReadable ? challenge : nil
  }

  mutating func validateAttestationReportDestination(address: UInt64) -> Bool {
    log.events.append("memory-validate-report:\(address)")
    return destinationValid
  }

  mutating func storeAttestationReport(address: UInt64, report: TVISAAttestationReport) -> Bool {
    log.events.append("memory-store-report:\(address)")
    guard publicationSucceeds else { return false }
    storedReport = report
    return true
  }
}

private func confidentialGeometry() -> ConfidentialGuestGeometry {
  guard let geometry = ConfidentialGuestGeometry(
    pageBytes: 4096, privateLimit: UInt64(1) << 47, addressBits: 48)
  else {
    Issue.record("valid test geometry was refused")
    return ConfidentialGuestGeometry(pageBytes: 4096, privateLimit: UInt64(1) << 31, addressBits: 32)!
  }
  return geometry
}

private func withIndex<NodeResult>(
  nodes: Int = 256, _ body: (inout ConfidentialGuestPageIndex) throws -> NodeResult
) rethrows -> NodeResult {
  var words = [UInt64](repeating: 0, count: nodes * ConfidentialGuestPageIndex.nodeSlots)
  return try words.withUnsafeMutableBufferPointer { storage in
    var index = ConfidentialGuestPageIndex(
      storage: storage, geometry: confidentialGeometry())!
    return try body(&index)
  }
}

@Test func confidentialRadixIndexTracksSparsePagesWithoutDenseMemory() throws {
  withIndex { index in
    let addresses: [UInt64] = [0x1000, 0x2000, 0x1_0000_0000, 0x20_0000_0000 - 0x1000]
    for (offset, address) in addresses.enumerated() {
      let frame = UInt64(0x100 + offset) * 4096
      #expect(index.insertPopulated(address: address, frame: frame) == .inserted)
      #expect(index.page(at: address) == ConfidentialGuestPage(
        address: address, frame: frame, state: .populated))
    }

    #expect(index.insertPopulated(address: 0x1000, frame: 0x9000) == .occupied)
    #expect(index.insertPopulated(address: 0x1800, frame: 0x9000) == .invalid)
    #expect(index.insertPopulated(address: UInt64(1) << 47, frame: 0x9000) == .invalid)
    #expect(index.insertPopulated(address: 0x3000, frame: 0x1800) == .invalid)

    #expect(index.removePage(at: 0x2000)?.frame == 0x101000)
    #expect(index.page(at: 0x2000) == nil)
    let tombstoned = index.changeState(at: 0x1000, to: .reclaimedTombstone)
    #expect(tombstoned)
    #expect(index.insertPopulated(address: 0x1000, frame: 0x9000) == .occupied)
    #expect(index.firstPopulatedPage()?.state == .populated)
  }
}

@Test func confidentialLifecyclePreservesHostedConstructionAndTombstoneSemantics() throws {
  withIndex { index in
    let log = ConfidentialTestLog()
    var platform = RecordingConfidentialPlatform(log: log)
    var ownership = RecordingFrameOwnership(log: log)
    var machine = ConfidentialGuestMachine(geometry: confidentialGeometry())
    let source = UnsafeMutableRawPointer.allocate(byteCount: 4096, alignment: 16)
    source.initializeMemory(as: UInt8.self, repeating: 0x5a, count: 4096)
    defer { source.deallocate() }
    let frame: UInt64 = 0x20_000

    #expect(machine.populate(
      index: &index, address: 0x1000, frame: frame, source: UnsafeRawPointer(source),
      platform: &platform, ownership: &ownership) == .populated)
    #expect(ownership.held.contains(frame))
    #expect(log.events == [
      "frame-take:131072", "platform-populate:4096:131072:1:1",
    ])

    #expect(machine.populate(
      index: &index, address: 0x1000, frame: 0x30_000, source: nil,
      platform: &platform, ownership: &ownership) == .occupied)
    let reclaimedBeforeActivation = machine.reclaim(
      index: &index, address: 0x1000, platform: &platform, ownership: &ownership)
    #expect(reclaimedBeforeActivation)
    #expect(!ownership.held.contains(frame))
    // Construction reclaim is measured history, not a tombstone: the hosted
    // model permits honest repopulation before activation and the measurement
    // records both operations.
    #expect(machine.populate(
      index: &index, address: 0x1000, frame: frame, source: nil,
      platform: &platform, ownership: &ownership) == .populated)

    #expect(machine.makeCPU(entry: 0x2000, entryAlignment: 4, platform: &platform) == .created)
    let activated = machine.activate(platform: &platform)
    #expect(activated)
    #expect(machine.phase == .active)

    // Active guests may receive only zeroed pages. Supplied contents after
    // activation would be unmeasured host-controlled data.
    #expect(machine.populate(
      index: &index, address: 0x3000, frame: 0x40_000, source: UnsafeRawPointer(source),
      platform: &platform, ownership: &ownership) == .invalid)
    #expect(machine.populate(
      index: &index, address: 0x3000, frame: 0x40_000, source: nil,
      platform: &platform, ownership: &ownership) == .populated)
    #expect(log.events.contains("platform-populate:12288:262144:0:0"))

    let reclaimedAfterActivation = machine.reclaim(
      index: &index, address: 0x3000, platform: &platform, ownership: &ownership)
    #expect(reclaimedAfterActivation)
    #expect(index.page(at: 0x3000)?.state == .reclaimedTombstone)
    #expect(machine.populate(
      index: &index, address: 0x3000, frame: 0x50_000, source: nil,
      platform: &platform, ownership: &ownership) == .occupied)

    let destroyed = machine.destroy(platform: &platform)
    #expect(destroyed)
    #expect(machine.populate(
      index: &index, address: 0x4000, frame: 0x50_000, source: nil,
      platform: &platform, ownership: &ownership) == .destroyed)
  }
}

@Test func confidentialPopulationRefusalLeavesFrameAndPageUntouched() throws {
  withIndex { index in
    let log = ConfidentialTestLog()
    var platform = RecordingConfidentialPlatform(log: log)
    var ownership = RecordingFrameOwnership(log: log)
    var machine = ConfidentialGuestMachine(geometry: confidentialGeometry())
    platform.refusedPopulations.insert(0x8000)

    #expect(machine.populate(
      index: &index, address: 0x8000, frame: 0x60_000, source: nil,
      platform: &platform, ownership: &ownership) == .hardwareRefused)
    #expect(index.page(at: 0x8000) == nil)
    #expect(ownership.held.isEmpty)
    #expect(machine.populatedPageCount == 0)
  }
}

@Test func confidentialAttestationPreflightsMemoryBeforePlatformEvidence() throws {
  withIndex { index in
    let log = ConfidentialTestLog()
    var platform = RecordingConfidentialPlatform(log: log)
    var machine = ConfidentialGuestMachine(geometry: confidentialGeometry())
    var memory = RecordingAttestationMemory(log: log)
    memory.challenge[3] = 0xa5

    #expect(machine.attestation(
      challengeAddress: 0x1000, reportAddress: 0x2000,
      memory: &memory, platform: &platform) == .unavailable)
    #expect(!log.events.contains("platform-attest"))

    #expect(machine.makeCPU(entry: 0x1000, entryAlignment: 4, platform: &platform) == .created)
    let activatedForAttestation = machine.activate(platform: &platform)
    #expect(activatedForAttestation)
    log.events.removeAll()
    #expect(machine.attestation(
      challengeAddress: 0x1000, reportAddress: 0x2000,
      memory: &memory, platform: &platform) == .written)
    #expect(log.events == [
      "memory-read-challenge:4096", "memory-validate-report:8192",
      "platform-attest", "memory-store-report:8192",
    ])
    #expect(memory.storedReport?[TVISAAttestationFormat.challengeOffset + 3] == 0xa5)

    memory.destinationValid = false
    log.events.removeAll()
    #expect(machine.attestation(
      challengeAddress: 0x1000, reportAddress: 0x2000,
      memory: &memory, platform: &platform) == .reportMemoryFault)
    #expect(!log.events.contains("platform-attest"))

    memory.destinationValid = true
    platform.suppliesReport = false
    #expect(machine.attestation(
      challengeAddress: 0x1000, reportAddress: 0x2000,
      memory: &memory, platform: &platform) == .unprotected)
    #expect(machine.attestation(
      challengeAddress: UInt64(1) << 47, reportAddress: 0x2000,
      memory: &memory, platform: &platform) == .unprotected)
  }
}

@Test func confidentialTeardownReclaimsIndependentPagesAroundOneRefusal() throws {
  withIndex { index in
    let log = ConfidentialTestLog()
    var platform = RecordingConfidentialPlatform(log: log)
    var ownership = RecordingFrameOwnership(log: log)
    var machine = ConfidentialGuestMachine(geometry: confidentialGeometry())
    let addresses: [UInt64] = [0x1000, 0x1_0000_0000, 0x20_0000_0000 - 0x1000]

    for (offset, address) in addresses.enumerated() {
      #expect(machine.populate(
        index: &index, address: address, frame: UInt64(0x80 + offset) * 4096,
        source: nil, platform: &platform, ownership: &ownership) == .populated)
    }
    let destroyedBeforeReclaim = machine.destroy(platform: &platform)
    #expect(destroyedBeforeReclaim)
    platform.refusedReclaims.insert(addresses[0])

    let firstReclaimCompleted = machine.reclaimAll(
      index: &index, platform: &platform, ownership: &ownership)
    #expect(!firstReclaimCompleted)
    #expect(machine.populatedPageCount == 1)
    #expect(index.page(at: addresses[0])?.state == .populated)
    #expect(index.page(at: addresses[1]) == nil)
    #expect(index.page(at: addresses[2]) == nil)
    #expect(ownership.held.count == 1)

    platform.refusedReclaims.removeAll()
    let secondReclaimCompleted = machine.reclaimAll(
      index: &index, platform: &platform, ownership: &ownership)
    #expect(secondReclaimCompleted)
    #expect(machine.populatedPageCount == 0)
    #expect(ownership.held.isEmpty)
  }
}

@Test func confidentialFrameOwnershipIsMachineWideAcrossGuests() throws {
  let nodeWords = 8 * ConfidentialGuestPageIndex.nodeSlots
  var firstIndexWords = [UInt64](repeating: 0, count: nodeWords)
  var secondIndexWords = [UInt64](repeating: 0, count: nodeWords)
  var ownershipWords = [UInt64](repeating: 0, count: 1)
  try firstIndexWords.withUnsafeMutableBufferPointer { firstStorage in
    try secondIndexWords.withUnsafeMutableBufferPointer { secondStorage in
      try ownershipWords.withUnsafeMutableBufferPointer { ownershipStorage in
        var firstIndex = try #require(ConfidentialGuestPageIndex(
          storage: firstStorage, geometry: confidentialGeometry()))
        var secondIndex = try #require(ConfidentialGuestPageIndex(
          storage: secondStorage, geometry: confidentialGeometry()))
        var ownership = try #require(ConfidentialFrameRangeOwnership(
          storage: ownershipStorage, baseFrame: 0x90_000, frameCount: 8, pageBytes: 4096))
        let log = ConfidentialTestLog()
        var firstPlatform = RecordingConfidentialPlatform(log: log)
        var secondPlatform = RecordingConfidentialPlatform(log: log)
        var first = ConfidentialGuestMachine(geometry: confidentialGeometry())
        var second = ConfidentialGuestMachine(geometry: confidentialGeometry())
        let frame: UInt64 = 0x90_000

        let firstPopulation = first.populate(
          index: &firstIndex, address: 0x1000, frame: frame, source: nil,
          platform: &firstPlatform, ownership: &ownership)
        let contendingPopulation = second.populate(
          index: &secondIndex, address: 0x1000, frame: frame, source: nil,
          platform: &secondPlatform, ownership: &ownership)
        #expect(firstPopulation == .populated)
        #expect(contendingPopulation == .frameUnavailable)
        #expect(second.populatedPageCount == 0)

        let destroyed = first.destroy(platform: &firstPlatform)
        #expect(destroyed)
        let reclaimed = first.reclaimAll(
          index: &firstIndex, platform: &firstPlatform, ownership: &ownership)
        #expect(reclaimed)
        let laterPopulation = second.populate(
          index: &secondIndex, address: 0x1000, frame: frame, source: nil,
          platform: &secondPlatform, ownership: &ownership)
        #expect(laterPopulation == .populated)
      }
    }
  }
}

@Test func confidentialConstructionFailurePublishesNoMeasurementTransition() {
  let log = ConfidentialTestLog()
  var platform = RecordingConfidentialPlatform(log: log)
  var machine = ConfidentialGuestMachine(geometry: confidentialGeometry())
  platform.refusesCPU = true

  let cpuOutcome = machine.makeCPU(entry: 0x1000, entryAlignment: 4, platform: &platform)
  #expect(cpuOutcome == .hardwareRefused)
  #expect(machine.cpuCount == 0)

  platform.refusesCPU = false
  platform.refusesActivation = true
  let created = machine.makeCPU(entry: 0x1000, entryAlignment: 4, platform: &platform)
  #expect(created == .created)
  let activation = machine.activate(platform: &platform)
  #expect(!activation)
  #expect(machine.phase == .constructing)

  platform.refusesActivation = false
  let retry = machine.activate(platform: &platform)
  #expect(retry)
  #expect(machine.phase == .active)
  let lateCPU = machine.makeCPU(entry: 0x2000, entryAlignment: 4, platform: &platform)
  #expect(lateCPU == .unavailable)
}

@Test func confidentialCPUCreationStopsAtMachineObjectBound() {
  let log = ConfidentialTestLog()
  var platform = RecordingConfidentialPlatform(log: log)
  var machine = ConfidentialGuestMachine(geometry: confidentialGeometry())
  var failures = 0
  for index in 0..<512 {
    let outcome = machine.makeCPU(
      entry: UInt64(0x1000 + index * 4), entryAlignment: 4, platform: &platform)
    if outcome != .created { failures += 1 }
  }
  let overflowing = machine.makeCPU(entry: 0x1000, entryAlignment: 4, platform: &platform)
  #expect(failures == 0)
  #expect(machine.cpuCount == 512)
  #expect(overflowing == .limit)
}

@Test func confidentialGeometrySeparatesPrivateAndSharedMemoryExactly() {
  let geometry = confidentialGeometry()
  let limit = UInt64(1) << 47
  #expect(geometry.isPrivateRange(base: limit - 32, length: 32))
  #expect(!geometry.isPrivateRange(base: limit - 31, length: 32))
  #expect(geometry.isSharedRange(base: limit, length: 4096))
  #expect(!geometry.isSharedRange(base: limit - 4096, length: 8192))
  #expect(!geometry.isSharedRange(base: geometry.addressLimit - 2048, length: 4096))
  #expect(!geometry.isSharedRange(base: limit, length: 0))
}

@Test func confidentialFrameRangeOwnershipIsExactAndConstantCost() throws {
  var words = [UInt64](repeating: 0, count: 2)
  try words.withUnsafeMutableBufferPointer { storage in
    var ownership = try #require(ConfidentialFrameRangeOwnership(
      storage: storage, baseFrame: 0x20_000, frameCount: 96, pageBytes: 4096))

    let firstTake = ownership.takeFrame(0x20_000)
    let highTake = ownership.takeFrame(0x20_000 + 95 * 4096)
    let duplicateTake = ownership.takeFrame(0x20_000)
    let outOfRangeTake = ownership.takeFrame(0x20_000 + 96 * 4096)
    let misalignedTake = ownership.takeFrame(0x20_800)
    #expect(firstTake)
    #expect(highTake)
    #expect(!duplicateTake)
    #expect(!outOfRangeTake)
    #expect(!misalignedTake)
    #expect(ownership.holdsFrame(0x20_000))
    #expect(ownership.holdsFrame(0x20_000 + 95 * 4096))

    ownership.giveFrame(0x20_000)
    #expect(!ownership.holdsFrame(0x20_000))
    let retaken = ownership.takeFrame(0x20_000)
    #expect(retaken)
    ownership.giveFrame(0x1f_000)
    #expect(ownership.holdsFrame(0x20_000))
    #expect(ownership.holdsFrame(0x20_000 + 95 * 4096))
  }
}

@Test func confidentialPopulationProvesRadixCapacityBeforeDonation() throws {
  withIndex(nodes: 2) { index in
    let log = ConfidentialTestLog()
    var platform = RecordingConfidentialPlatform(log: log)
    var ownership = RecordingFrameOwnership(log: log)
    var machine = ConfidentialGuestMachine(geometry: confidentialGeometry())

    let outcome = machine.populate(
      index: &index, address: 0x20_0000_0000, frame: 0x70_000, source: nil,
      platform: &platform, ownership: &ownership)
    #expect(outcome == .capacity)
    #expect(log.events.isEmpty)
    #expect(index.page(at: 0x20_0000_0000) == nil)
    #expect(machine.populatedPageCount == 0)
  }
}

private func monotonicNanoseconds() -> UInt64 {
  var time = timespec()
  clock_gettime(CLOCK_THREAD_CPUTIME_ID, &time)
  return UInt64(time.tv_sec) &* 1_000_000_000 &+ UInt64(time.tv_nsec)
}

/// Scale evidence for the confidential-page lifecycle: sparse insertion and
/// lookup use a fixed-depth radix walk, so batch cost must not rise with the
/// number of pages already in the guest. The frames are unique and spread
/// across high radix branches to exercise node reuse rather than one dense
/// run of addresses.
@Test func confidentialPopulationCostDoesNotGrowAtScale() throws {
  let nodeCount = 4096
  var words = [UInt64](repeating: 0, count: nodeCount * ConfidentialGuestPageIndex.nodeSlots)
  try words.withUnsafeMutableBufferPointer { storage in
    var index = try #require(ConfidentialGuestPageIndex(
      storage: storage, geometry: confidentialGeometry()))
    var platform = CountingConfidentialPlatform()
    var ownership = CountingFrameOwnership()
    var machine = ConfidentialGuestMachine(geometry: confidentialGeometry())
    let iterations = 3072
    let batch = 512
    var times: [UInt64] = []
    var failures = 0
    var start = monotonicNanoseconds()

    for iteration in 0..<iterations {
      let bank = UInt64(iteration & 7) << 32
      let address = bank + UInt64(iteration / 8 + 1) * 4096
      let frame = UInt64(iteration + 1) * 4096
      if machine.populate(
        index: &index, address: address, frame: frame, source: nil,
        platform: &platform, ownership: &ownership) != .populated
      {
        failures += 1
      }
      if index.page(at: address)?.frame != frame { failures += 1 }
      if (iteration + 1) % batch == 0 {
        let end = monotonicNanoseconds()
        times.append(end - start)
        start = end
      }
    }

    #expect(failures == 0)
    #expect(machine.populatedPageCount == UInt64(iterations))
    let halves = times.count / 2
    let early = times[..<halves].sorted()[halves / 2]
    let late = times[halves...].sorted()[halves / 2]
    print("confidential population batch times (ns per \(batch) pages): \(times)")
    #expect(late <= max(early * 3, 250_000))
  }
}
