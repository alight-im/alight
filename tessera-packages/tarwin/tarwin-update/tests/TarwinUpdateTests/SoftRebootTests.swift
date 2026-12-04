import TarwinBoot
import TarwinUpdate
import Testing

struct ModelRebootPlatform: SoftRebootPlatform {
  var events: [String] = []
  var clock: UInt64 = 1_000
  var pendingApps = 2
  var ackEveryWait = true
  var stored: [UInt8] = []
  var failLoad = false
  var failMeasure = false
  var failQuiesce = false
  var failPark = false
  var failPlacement = false
  var processesStayStopped = false
  var devicesStayStopped = false
  /// How the machine answers a restart through firmware.
  var restartAnswer = FirmwareRestart.accepted
  var reuseEntropy: InlineArray<8, UInt64>? = nil
  var blockAddress: UInt64 = 0x40_0000
  var blockCapacity = 4096
  var deadline: UInt64 = 0
  var measured: Digest256? = nil
  /// When set, PCR 12 is extended through the kernel's measurement state.
  var machine: MeasuredMachine? = nil
  var enteredAt: UInt64? = nil
  var quiesceStarted: UInt64 = 0
  let reserved = UnsafeMutableRawBufferPointer.allocate(byteCount: 1 << 14, alignment: 8)
  let signatureRoom = UnsafeMutableRawBufferPointer.allocate(byteCount: 256, alignment: 8)
  var storedSignature: [UInt8] = []
  let block = UnsafeMutableRawBufferPointer.allocate(byteCount: 8192, alignment: 4096)

  func now() -> UInt64 { clock }

  mutating func deliverTermination(deadline: UInt64) {
    events.append("terminate")
    self.deadline = deadline
  }

  func applicationsPending() -> Bool { pendingApps > 0 }

  mutating func waitForApplications(until deadline: UInt64) {
    if ackEveryWait {
      pendingApps -= 1
      clock += 10
    } else {
      clock = deadline
    }
  }

  mutating func loadBootSet(slot: BootSlot) -> BootSetObjects? {
    events.append("load \(slot.rawValue)")
    guard !failLoad else { return nil }
    reserved.copyBytes(from: stored)
    signatureRoom.copyBytes(from: storedSignature)
    return BootSetObjects(
      archive: UnsafeRawBufferPointer(rebasing: reserved[0..<stored.count]),
      signature: UnsafeRawBufferPointer(rebasing: signatureRoom[0..<storedSignature.count]))
  }

  /// Whether the boot set's kernel image is one for this machine and train.
  var kernelFits = true
  mutating func admitKernelImage(
    bootSet: BootSetObjects, train: TarwinTrainVersion,
    signed: (_ kernel: UnsafeRawBufferPointer) -> Bool
  ) -> Bool {
    events.append("admit")
    return kernelFits && signed(bootSet.archive)
  }

  mutating func unloadBootSet() { events.append("unload") }

  mutating func extendPCR12(bootSet: UnsafeRawBufferPointer, digest: Digest256) -> Bool {
    events.append("pcr12")
    guard !failMeasure else { return false }
    if let machine, !machine.measurements.extendPCR12(bootSet: bootSet, digest: digest) {
      return false
    }
    measured = digest
    return true
  }

  mutating func quiesceDevices() -> Bool {
    events.append("quiesce")
    clock += 5
    return !failQuiesce
  }

  mutating func stopProcesses() { events.append("stop") }
  mutating func maskInterrupts() { events.append("mask") }

  mutating func parkSecondaryCPUs() -> Bool {
    events.append("park")
    return !failPark
  }

  mutating func prepareHandoff(bootSet: UnsafeRawBufferPointer, options: UInt64) -> SoftRebootHandoff? {
    events.append("place")
    guard !failPlacement else { return nil }
    return SoftRebootHandoff(
      mapAddress: 0x9000, mapCount: 12, bootSetAddress: 0x80_0000,
      kernelVirtual: 0xffff_ffff_9120_0000, kernelPhysical: 0x120_0000, options: options,
      logAddress: 0x7000, logSize: 900,
      entropy: reuseEntropy ?? [11, 12, 13, 14, 15, 16, 17, 18],
      block: UnsafeMutableRawBufferPointer(rebasing: block[0..<blockCapacity]),
      blockAddress: blockAddress)
  }

  mutating func enterKernel(blockAddress: UInt64, quiesceStarted: UInt64) {
    events.append("enter")
    enteredAt = blockAddress
    self.quiesceStarted = quiesceStarted
  }

  mutating func releaseSecondaryCPUs() { events.append("release") }
  mutating func unmaskInterrupts() { events.append("unmask") }
  mutating func resumeProcesses() -> Bool {
    events.append("resume processes")
    return !processesStayStopped
  }
  mutating func resumeDevices() -> Bool {
    events.append("resume devices")
    return !devicesStayStopped
  }
}

extension ModelRebootPlatform: TrainSwitchPlatform {
  mutating func restartThroughFirmware() -> FirmwareRestart {
    events.append("restart")
    return restartAnswer
  }
  mutating func resetMachine() { events.append("reset") }
}

/// The block `tarboot` gave the running kernel.
func carriedBootInfo(_ producer: TarwinTrainVersion) -> BootInfo {
  var info = emptyBootInfo()
  info.year = producer.year
  info.month = producer.month
  info.week = producer.week
  info.mapAddress = 0x5000
  info.mapCount = 9
  info.rsdp = 0xe_0000
  info.uefiTable = 0xf_0000
  info.framebuffer = 0xc000_0000
  info.width = 1920
  info.height = 1080
  info.stride = 7680
  info.format = 1
  info.bootSet = 0x60_0000
  info.bootSetSize = 500
  info.entropy0 = 1
  info.entropy1 = 2
  info.entropy7 = 3
  info.logAddress = 0x7000
  info.logSize = 600
  info.kernelVirtual = 0xffff_ffff_8000_0000
  info.kernelPhysical = 0x20_0000
  info.options = 1
  info.panicRecord = 0x1234_5000
  info.slot = 0
  info.security = 0b0_1001
  return info
}

struct RebootWorld {
  var fixture: TrainFixture
  var authority = ModelAuthority()
  var slots: ModelSlots
  var platform = ModelRebootPlatform()
  var path: UpdatePath
  var budget: UInt64 = 5_000

  /// A system on which the fixture's train was just installed.
  init(_ fixture: TrainFixture = makeFixture()) {
    self.fixture = fixture
    let world = InstallWorld(fixture)
    guard case .installed(_, let path) = world.install(fixture) else {
      fatalError("fixture does not install")
    }
    self.path = path
    slots = world.slots
    slots.writes = 0
    platform.stored = world.bootSets.stored[BootSlot.b.rawValue]!
    platform.storedSignature = world.bootSets.signatures[BootSlot.b.rawValue]!
  }

  mutating func reboot(carried: BootInfo? = nil) -> SoftRebootOutcome {
    softReboot(
      manifest: fixture.decoded, path: path, target: .b, running: fixture.running,
      carried: carried ?? carriedBootInfo(fixture.running.train), terminationBudget: budget,
      authority: authority, slots: &slots, platform: &platform)
  }

  /// The switch to the train, as `installed` reports its installation (by
  /// default: installed in slot B with the path the installation chose).
  mutating func switchTrain(_ installed: TrainUpdateOutcome? = nil) -> TrainSwitch {
    switchToInstalledTrain(
      installed ?? .installed(slot: .b, path: path), manifest: fixture.decoded,
      running: fixture.running, carried: carriedBootInfo(fixture.running.train),
      terminationBudget: budget, authority: authority, slots: &slots, platform: &platform)
  }

  /// Decode the block the new kernel was handed, with TarwinBoot's decoder.
  func handedBlock() -> [UInt8] { Array(platform.block[0..<4096]) }
}

@Suite struct SoftRebootTests {
  @Test func theStepsRunInTheSpecifiedOrder() {
    var world = RebootWorld()
    #expect(world.reboot() == .entered)
    #expect(
      world.platform.events == [
        "terminate", "load 1", "admit", "pcr12", "quiesce", "stop", "mask", "park", "place", "enter",
      ])
    #expect(world.platform.measured == digest(world.fixture.bootSet))
    #expect(world.platform.enteredAt == world.platform.blockAddress)
  }

  @Test func theNewKernelReceivesABlockEquivalentToTarboots() {
    var world = RebootWorld()
    #expect(world.reboot() == .entered)
    let block = world.handedBlock()
    let running = world.fixture.running.train
    let carried = carriedBootInfo(running)

    // The new kernel's own admission accepts it (§33.4)...
    let admission = block.withUnsafeBytes {
      admitBootBlock(header: $0, window: world.fixture.decoded.window)
    }
    #expect(admission == .accepted(producer: running))

    // ...and it is byte-for-byte the Appendix A.1 encoding of the expected contents.
    var expected = carried
    expected.mapAddress = 0x9000
    expected.mapCount = 12
    expected.bootSet = 0x80_0000
    expected.bootSetSize = UInt64(world.fixture.bootSet.count)
    expected.entropy0 = 11
    expected.entropy1 = 12
    expected.entropy2 = 13
    expected.entropy3 = 14
    expected.entropy4 = 15
    expected.entropy5 = 16
    expected.entropy6 = 17
    expected.entropy7 = 18
    expected.logAddress = 0x7000
    expected.logSize = 900
    expected.kernelVirtual = 0xffff_ffff_9120_0000
    expected.kernelPhysical = 0x120_0000
    expected.options = 4
    expected.panicRecord = 0
    expected.slot = BootSlot.b.rawValue
    expected.security = carried.security | 0x10
    #expect(validBootInfo(expected))
    #expect(block == (0..<4096).map { bootInfoByte(expected, offset: UInt64($0)) })

    // What differs from a tarboot block for the same boot is only the soft reboot bit.
    var cold = expected
    cold.security = carried.security
    let differing = (0..<4096).filter {
      bootInfoByte(cold, offset: UInt64($0)) != block[$0]
    }
    #expect(differing.count == 1)
  }

  @Test func theNewKernelReceivesTheBootSetsSignedOptionsAndDebugState() throws {
    var world = RebootWorld(makeFixture(bootKernelOptions: 1 << 5, bootDebugImage: true))
    #expect(world.reboot() == .entered)

    var decoder = beginBootInfo(world.platform.blockAddress, capacity: 4096)
    for byte in world.handedBlock() { #expect(acceptBootByte(&decoder, byte: byte)) }
    let handed = try #require(decoder.decoded)
    #expect(handed.options == 1 << 5)
    // The signed debug bit is set even though the kernel that made the
    // handoff was not a debug image; the machine's other security facts and
    // the soft-reboot bit are kept.
    #expect(handed.security & 0x02 != 0)
    #expect(handed.security & 0x10 != 0)
    #expect(handed.security & 0x01 == carriedBootInfo(world.fixture.running.train).security & 0x01)
    #expect(handed.security & 0x0c == carriedBootInfo(world.fixture.running.train).security & 0x0c)
  }

  @Test func aReleaseImageDoesNotInheritTheOldKernelsDebugBit() throws {
    var world = RebootWorld(makeFixture(bootDebugImage: false))
    var carried = carriedBootInfo(world.fixture.running.train)
    carried.security |= 0x02
    #expect(world.reboot(carried: carried) == .entered)

    var decoder = beginBootInfo(world.platform.blockAddress, capacity: 4096)
    for byte in world.handedBlock() { #expect(acceptBootByte(&decoder, byte: byte)) }
    let handed = try #require(decoder.decoded)
    #expect(handed.security & 0x02 == 0)
    #expect(handed.security & 0x10 != 0)
  }

  @Test func theSlotTryIsConsumedAsTarbootWould() {
    var world = RebootWorld()
    var cold = world.slots
    #expect(world.reboot() == .entered)
    #expect(selectProtectedBootSlot(&cold, recoveryRequested: false) == .slot(.b))
    #expect(world.slots.configuration == cold.configuration)
  }

  @Test func appsGetUntilTheDeadlineAndNoLonger() {
    var prompt = RebootWorld()
    prompt.platform.pendingApps = 3
    let start = prompt.platform.clock
    #expect(prompt.reboot() == .entered)
    #expect(prompt.platform.deadline == start + prompt.budget)
    #expect(prompt.platform.pendingApps == 0)
    #expect(prompt.platform.quiesceStarted < prompt.platform.deadline)

    // Apps that never acknowledge do not hold the reboot past the deadline.
    var stuck = RebootWorld()
    stuck.platform.ackEveryWait = false
    #expect(stuck.reboot() == .entered)
    #expect(stuck.platform.pendingApps == 2)
    #expect(stuck.platform.quiesceStarted == stuck.platform.deadline)

    var none = RebootWorld()
    none.budget = 0
    #expect(none.reboot() == .aborted(.noTerminationBudget))
    #expect(none.platform.events.isEmpty)
  }

  @Test func ineligibleRebootsDisturbNothing() {
    var live = RebootWorld(makeFixture(kernelChanged: false))
    #expect(live.path == .liveActivation)
    #expect(live.reboot() == .aborted(.notEligible))

    var firmware = RebootWorld(makeFixture(firmwareChanged: true))
    #expect(firmware.reboot() == .aborted(.notEligible))

    var unarmed = RebootWorld()
    unarmed.slots = bootedFromA()
    #expect(unarmed.reboot() == .aborted(.slotNotArmed))

    var unreadable = RebootWorld()
    unreadable.slots.configuration = nil
    #expect(unreadable.reboot() == .aborted(.slotNotArmed))

    for world in [live, firmware, unarmed, unreadable] {
      #expect(world.platform.events.isEmpty)
      #expect(world.slots.writes == 0)
    }
  }

  @Test func aBootSetThatFailsVerificationInReservedMemoryIsNeverMeasuredOrEntered() {
    let cases: [(SoftRebootAbort, (inout RebootWorld) -> Void)] = [
      (.bootSetUnavailable, { $0.platform.failLoad = true }),
      (.bootSetCorrupt, { $0.platform.stored[200] ^= 4 }),
      (.bootSetCorrupt, { $0.platform.stored.removeLast() }),
      (.bootSetCorrupt, { $0.platform.storedSignature[5] ^= 4 }),
      (.bootSetRollback, { $0.authority.floor = 8 }),
      (
        .bootSetSignature,
        {
          $0.platform.stored[$0.platform.stored.count - 2] ^= 1
          let b = $0.platform.stored
          $0.fixture.remanifest { $0.bootSetDigest = digest(b) }
        }
      ),
      (.bootSetMismatch, { $0.fixture.remanifest { $0.securityVersion = 6 } }),
      // A kernel image `tarboot` would not install from this boot set.
      (.kernelImage, { $0.platform.kernelFits = false }),
      (.kernelImage, { $0.authority.kernelSigned = false }),
      (
        // A properly signed boot set of this train, but the one for the
        // other slot: `tarboot` would refuse it here, so it is not entered.
        .bootSetMismatch,
        {
          $0.platform.stored[40] = BootSlot.a.rawValue
          $0.platform.storedSignature = ModelAuthority.signBootSet($0.platform.stored)
          let (b, s) = ($0.platform.stored, $0.platform.storedSignature)
          $0.fixture.remanifest {
            $0.bootSetDigest = digest(b)
            $0.bootSetSignatureDigest = digest(s)
          }
        }
      ),
    ]
    for (index, (expected, change)) in cases.enumerated() {
      var world = RebootWorld()
      change(&world)
      #expect(world.reboot() == .aborted(expected), "case \(index)")
      #expect(!world.platform.events.contains("pcr12"), "case \(index)")
      #expect(!world.platform.events.contains("quiesce"), "case \(index)")
      #expect(world.platform.enteredAt == nil)
      // The slot keeps its tries: the firmware path can still boot the train.
      #expect(world.slots.writes == 0, "case \(index)")
    }
  }

  @Test func afterTheMeasurementEveryFailureEndsInAFullReboot() {
    let cases: [(SoftRebootFailure, (inout RebootWorld) -> Void)] = [
      (.measurement, { $0.platform.failMeasure = true }),
      (.slotSelection, { $0.slots.failWrites = true }),
      (.quiesce, { $0.platform.failQuiesce = true }),
      (.parking, { $0.platform.failPark = true }),
      (.placement, { $0.platform.failPlacement = true }),
      (.bootBlock, { $0.platform.blockAddress = 0x40_0800 }),
      (.bootBlock, { $0.platform.blockCapacity = 4095 }),
      (.bootBlock, { $0.platform.reuseEntropy = [0, 0, 0, 0, 0, 0, 0, 0] }),
      (.bootBlock, { $0.platform.reuseEntropy = [1, 2, 0, 0, 0, 0, 0, 3] }),
    ]
    for (index, (expected, change)) in cases.enumerated() {
      var world = RebootWorld()
      change(&world)
      #expect(world.reboot() == .fullRebootRequired(expected), "case \(index)")
      #expect(world.platform.enteredAt == nil, "case \(index)")
    }
  }

  /// UP-048: what step 3 stopped runs again, in the reverse order, before
  /// the caller is told to reboot through firmware.
  @Test func aFailureAfterTheStopUndoesStepThreeInReverse() {
    let cases: [(SoftRebootFailure, (inout RebootWorld) -> Void)] = [
      (.parking, { $0.platform.failPark = true }),
      (.placement, { $0.platform.failPlacement = true }),
      (.bootBlock, { $0.platform.blockCapacity = 4095 }),
    ]
    for (index, (expected, change)) in cases.enumerated() {
      var world = RebootWorld()
      change(&world)
      #expect(world.reboot() == .fullRebootRequired(expected), "case \(index)")
      let events = world.platform.events
      let stop = try! #require(events.firstIndex(of: "stop"))
      let undo = events[stop...].filter {
        ["release", "unmask", "resume processes", "resume devices"].contains($0)
      }
      #expect(undo == ["release", "unmask", "resume processes", "resume devices"], "case \(index)")
    }
  }

  @Test func aQuiesceThatFailsAsksOnlyTheDevicesBack() {
    var world = RebootWorld()
    world.platform.failQuiesce = true
    #expect(world.reboot() == .fullRebootRequired(.quiesce))
    let events = world.platform.events
    #expect(events.contains("resume devices"))
    for never in ["stop", "mask", "park", "release", "unmask", "resume processes"] {
      #expect(!events.contains(never), "\(never)")
    }
  }

  @Test func aStopThatCannotBeUndoneAsksForAResetOfTheMachineAsItStands() {
    let cases: [(SoftRebootFailure, (inout RebootWorld) -> Void)] = [
      (.quiesce, { $0.platform.failQuiesce = true; $0.platform.devicesStayStopped = true }),
      (.parking, { $0.platform.failPark = true; $0.platform.processesStayStopped = true }),
      (.placement, { $0.platform.failPlacement = true; $0.platform.devicesStayStopped = true }),
    ]
    for (index, (expected, change)) in cases.enumerated() {
      var world = RebootWorld()
      change(&world)
      #expect(world.reboot() == .resetRequired(expected), "case \(index)")
      #expect(world.platform.enteredAt == nil, "case \(index)")
    }
    // Devices are asked back even when a process stays stopped.
    var world = RebootWorld()
    world.platform.failPark = true
    world.platform.processesStayStopped = true
    _ = world.reboot()
    #expect(world.platform.events.last { $0.hasPrefix("resume") } == "resume devices")
  }

  @Test func theServicesTargetIsMeasuredFromTheStartOfStepThree() {
    let start: UInt64 = 77_000
    #expect(softRebootWithinTarget(quiesceStarted: start, servicesRunning: start))
    #expect(
      softRebootWithinTarget(
        quiesceStarted: start, servicesRunning: start + softRebootServicesBudget))
    #expect(
      !softRebootWithinTarget(
        quiesceStarted: start, servicesRunning: start + softRebootServicesBudget + 1))
    #expect(!softRebootWithinTarget(quiesceStarted: start, servicesRunning: start - 1))
  }
}
