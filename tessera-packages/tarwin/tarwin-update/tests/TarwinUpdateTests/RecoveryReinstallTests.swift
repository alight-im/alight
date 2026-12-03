import TRFS
import TarwinBoot
import TarwinUpdate
import Testing

/// The train of `makeFixture` as recovery carries it for `slot`: the system
/// image whole, as a delta from a formatted, empty volume.
func makeWholeImageFixture(
  slot: BootSlot,
  populate: (inout TrfsVolume<RamDisk>) -> Void = {
    populateBase(&$0)
    populateTarget(&$0)
  }
) -> TrainFixture {
  var fixture = makeFixture()
  let blank = RamDisk(blocks: systemVolumeBlocks)
  let scratch = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 8)
  defer { scratch.deallocate() }
  var volumes = TrfsSlotVolumes(a: blank, b: RamDisk(blocks: 4), scratch: scratch)!
  precondition(volumes.format(slot: .a))
  let whole = RamDisk(blank.live)
  let root = withVolume(whole, populate)
  let image = packDelta(base: blank, target: whole)!
  fixture.targetImage = whole.live
  fixture.targetRoot = root
  fixture.bootSet = ModelAuthority.bootSet(
    securityVersion: fixture.decoded.securityVersion, systemRoot: root, slot: slot,
    body: (0..<999).map { UInt8(truncatingIfNeeded: $0 &* 31) })
  fixture.resignBootSet()
  fixture.remanifest {
    $0.slot = slot
    $0.targetRoot = root
  }
  fixture.redelta(image, base: .zero)
  return fixture
}

extension InstallWorld {
  func reinstall(_ fixture: TrainFixture, slot: BootSlot, bootedSlot: UInt8 = 2)
    -> SlotReinstallResult
  {
    var snapshots = volumes
    return fixture.manifest.withUnsafeBytes { manifest in
      fixture.signature.withUnsafeBytes { signature in
        fixture.bootSet.withUnsafeBytes { archive in
          fixture.bootSetSignature.withUnsafeBytes { bootSetSignature in
            fixture.delta.withUnsafeBytes { image in
              reinstallSlot(
                slot: slot, bootedSlot: bootedSlot, manifest: manifest, signature: signature,
                bootSet: BootSetObjects(archive: archive, signature: bootSetSignature),
                image: image, authority: authority, drivers: drivers, snapshots: &snapshots,
                bootSets: &bootSets, slots: &slots)
            }
          }
        }
      }
    }
  }

  /// What `tarboot` would start now.
  func nextBoot() -> ProtectedBootSelection {
    var copy = slots
    return selectProtectedBootSlot(&copy, recoveryRequested: false)
  }

  /// Whether `slot` holds the fixture's system, by mounting it as the kernel does.
  func holdsSystem(_ fixture: TrainFixture, _ slot: BootSlot) -> Bool {
    withSystemMount(slot == .a ? diskA : diskB, root: fixture.targetRoot, content) == targetContent
  }
}

private func bothSlotsDead() -> ModelSlots {
  ModelSlots(
    configuration: ProtectedSlotConfiguration(
      active: 0, a: SlotState(tries: 0, confirmed: false),
      b: SlotState(tries: 0, confirmed: false), recoveryRequested: false))
}

private func garbage(_ seed: UInt8) -> [UInt8] {
  (0..<(systemVolumeBlocks * 4096)).map { UInt8(truncatingIfNeeded: $0 &* 131 &+ Int(seed)) }
}

@Suite struct RecoveryReinstallTests {
  @Test func recoveryReinstallsBothSlotsOfADeviceThatBootsNeither() {
    let forA = makeWholeImageFixture(slot: .a)
    let forB = makeWholeImageFixture(slot: .b)
    let world = InstallWorld(forA)
    world.diskA = RamDisk(garbage(1))
    world.diskB = RamDisk(garbage(2))
    world.slots = bothSlotsDead()
    #expect(world.nextBoot() == .recovery)

    #expect(world.reinstall(forB, slot: .b) == .reinstalled(slot: .b))
    #expect(world.nextBoot() == .slot(.b))
    #expect(world.reinstall(forA, slot: .a) == .reinstalled(slot: .a))
    #expect(world.nextBoot() == .slot(.a))

    #expect(world.holdsSystem(forA, .a))
    #expect(world.holdsSystem(forB, .b))
    #expect(world.bootSets.stored[0] == forA.bootSet)
    #expect(world.bootSets.stored[1] == forB.bootSet)
    // B stays the fallback it was made, with its tries.
    #expect(world.slots.configuration?.b == SlotState(tries: 3, confirmed: false))
  }

  @Test func aSlotHoldingAnotherSystemIsReplacedWhole() {
    let fixture = makeWholeImageFixture(slot: .b)
    let world = InstallWorld(fixture)
    #expect(world.reinstall(fixture, slot: .b) == .reinstalled(slot: .b))
    #expect(world.holdsSystem(fixture, .b))
    // The other slot is not touched.
    #expect(world.diskA.live == world.baseImage)
    #expect(world.slots.configuration?.a == SlotState(tries: 3, confirmed: true))
  }

  @Test func onlyAKernelStartedFromTheRecoveryBootSetReinstalls() {
    let fixture = makeWholeImageFixture(slot: .b)
    for booted: UInt8 in [0, 1, 3, 255] {
      let world = InstallWorld(fixture)
      #expect(world.reinstall(fixture, slot: .b, bootedSlot: booted) == .refused(.notRecovery))
      #expect(world.untouched)
    }
  }

  @Test func anUpdateDeltaIsNotAWholeImage() {
    var fixture = makeFixture()
    fixture.retarget(.b)
    let world = InstallWorld(fixture)
    #expect(world.reinstall(fixture, slot: .b) == .refused(.notAWholeImage))
    #expect(world.untouched)
  }

  @Test func aTrainRefusedAsAnUpdateIsRefusedBeforeAnythingIsWritten() {
    let good = makeWholeImageFixture(slot: .b)

    var forged = good
    forged.signature[3] ^= 1
    var world = InstallWorld(forged)
    #expect(world.reinstall(forged, slot: .b) == .refused(.train(.manifestSignature)))
    #expect(world.untouched)

    // A train published for the other slot.
    world = InstallWorld(good)
    #expect(world.reinstall(good, slot: .a) == .refused(.train(.wrongSlot)))
    #expect(world.untouched)

    // Below the anti-rollback floor: recovery does not downgrade past it.
    world = InstallWorld(good)
    world.authority.floor = good.decoded.securityVersion + 1
    guard case .refused(.train) = world.reinstall(good, slot: .b) else {
      Issue.record("a rolled-back train was reinstalled")
      return
    }
    #expect(world.untouched)

    var damaged = good
    damaged.delta[damaged.delta.count / 2] ^= 0x40
    world = InstallWorld(damaged)
    guard case .refused(.train) = world.reinstall(damaged, slot: .b) else {
      Issue.record("a damaged image was reinstalled")
      return
    }
    #expect(world.untouched)
  }

  @Test func recoveryRewritesADamagedSlotOfTheTrainTheDeviceAlreadyRan() {
    // An update must be newer than the running train; recovery runs none.
    let fixture = makeWholeImageFixture(slot: .a)
    let world = InstallWorld(fixture)
    world.diskA = RamDisk(fixture.targetImage)
    world.diskA.live[9 * 4096 + 17] ^= 1
    world.diskA.stable = world.diskA.live
    #expect(world.reinstall(fixture, slot: .a) == .reinstalled(slot: .a))
    #expect(world.holdsSystem(fixture, .a))
    // The damaged sector is rewritten although the anchor named this image.
    #expect(Array(world.diskA.live[8192...]) == Array(fixture.targetImage[8192...]))
  }

  @Test func anInterruptedReinstallationNeverLeavesTheSlotBootableAndCompletesWhenRepeated() {
    // A small image: every write and flush of its installation is cut.
    let fixture = makeWholeImageFixture(slot: .b) {
      let bin = $0.create(1, name: Array("bin".utf8), kind: .directory)!
      putFile(&$0, bin, "init", [1, 2, 3, 4])
    }
    var cut = 0
    var completed = false
    while !completed {
      for cacheSurvived in [false, true] {
        for tear in [false, true] {
          let world = InstallWorld(fixture)
          world.diskB.operationsBeforeCut = cut
          let first = world.reinstall(fixture, slot: .b)
          if case .reinstalled = first {
            completed = true
            continue
          }
          #expect(world.bootSets.stored.isEmpty)
          // The half-written slot is not one tarboot selects.
          #expect(world.nextBoot() == .slot(.a))
          #expect(world.slots.configuration?.a == SlotState(tries: 3, confirmed: true))
          world.diskB = world.diskB.afterPowerCut(cacheSurvived: cacheSurvived, tear: tear)
          #expect(world.reinstall(fixture, slot: .b) == .reinstalled(slot: .b))
          let program = withSystemMount(world.diskB, root: fixture.targetRoot) {
            readFile($0, ["bin", "init"])
          }
          #expect(program == [1, 2, 3, 4])
          #expect(world.nextBoot() == .slot(.b))
        }
      }
      cut += 1
    }
    #expect(cut > 4)
  }

  @Test func aFailedBootSetWriteLeavesTheSlotOutOfTheBootOrder() {
    let fixture = makeWholeImageFixture(slot: .b)
    let world = InstallWorld(fixture)
    world.bootSets.corruptOnWrite = true
    #expect(world.reinstall(fixture, slot: .b) == .refused(.train(.bootSetWriteFailed)))
    #expect(world.nextBoot() == .slot(.a))
    world.bootSets.corruptOnWrite = false
    #expect(world.reinstall(fixture, slot: .b) == .reinstalled(slot: .b))
  }

  @Test func unreadableOrUnwritableSlotStateStopsBeforeTheVolumeIsTouched() {
    let fixture = makeWholeImageFixture(slot: .b)
    let live = ModelSlots(
      configuration: ProtectedSlotConfiguration(
        active: 1, a: SlotState(tries: 3, confirmed: true),
        b: SlotState(tries: 3, confirmed: true), recoveryRequested: false))
    var world = InstallWorld(fixture)
    world.slots.configuration = nil
    #expect(world.reinstall(fixture, slot: .b) == .refused(.slotStateUncertain))
    #expect(world.diskB.live == world.baseImage && world.bootSets.stored.isEmpty)

    world = InstallWorld(fixture)
    world.slots = live
    world.slots.failWrites = true
    #expect(world.reinstall(fixture, slot: .b) == .refused(.slotStateUncertain))
    #expect(world.diskB.live == world.baseImage && world.bootSets.stored.isEmpty)
  }

  @Test func formattingMatchesTrfsFormattingABlankVolume() {
    let disk = RamDisk(garbage(7))
    let scratch = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 8)
    defer { scratch.deallocate() }
    var volumes = TrfsSlotVolumes(a: disk, b: RamDisk(blocks: 4), scratch: scratch)!
    let formatted = volumes.format(slot: .a)
    #expect(formatted)
    // The anchors are the ones TRFS writes when it formats a blank volume.
    let blank = RamDisk(blocks: systemVolumeBlocks)
    withVolume(blank)
    #expect(Array(disk.live[0..<8192]) == Array(blank.live[0..<8192]))
    #expect(disk.stable == disk.live)
    var volume = TrfsVolume(media: disk, scratch: scratch)!
    let mounted = volume.mount()
    #expect(mounted)
    // And it accepts files as a freshly formatted one does.
    let root = withVolume(disk, populateBase)
    #expect(!root.isZero)
  }
}
