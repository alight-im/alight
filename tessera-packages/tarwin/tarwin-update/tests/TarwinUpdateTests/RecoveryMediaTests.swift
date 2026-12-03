import TarwinBoot
import TarwinUpdate
import Testing

/// The files of a carried train for `slot`, as another implementation's
/// tools copy them onto the volume.
private func carry(_ fixture: TrainFixture, slot: BootSlot, on formatted: Formatted) {
  let letter = slot == .a ? "A" : "B"
  formatted.put("EFI/TARWIN/TRAIN/TRAIN-\(letter).MAN", fixture.manifest)
  formatted.put("EFI/TARWIN/TRAIN/TRAIN-\(letter).SIG", fixture.signature)
  formatted.put("EFI/TARWIN/TRAIN/BOOT-\(letter).TIR", fixture.bootSet)
  formatted.put("EFI/TARWIN/TRAIN/BOOT-\(letter).SIG", fixture.bootSetSignature)
  formatted.put("EFI/TARWIN/TRAIN/IMAGE-\(letter).TDL", fixture.delta)
}

private func stagingSize(_ fixture: TrainFixture) -> Int {
  trainManifestBytes + trainSignatureCapacity + fixture.bootSet.count
    + fixture.bootSetSignature.count + fixture.delta.count
}

private func deadSlots() -> ModelSlots {
  ModelSlots(
    configuration: ProtectedSlotConfiguration(
      active: 0, a: SlotState(tries: 0, confirmed: false),
      b: SlotState(tries: 0, confirmed: false), recoveryRequested: false))
}

extension InstallWorld {
  func restore(
    _ download: borrowing TrainDownload, slot: BootSlot, repair: Bool, bootedSlot: UInt8 = 2
  ) -> SlotRepairResult {
    var snapshots = volumes
    return restoreSlot(
      slot: slot, bootedSlot: bootedSlot, from: download, repair: repair, authority: authority,
      drivers: drivers, snapshots: &snapshots, bootSets: &bootSets, slots: &slots)
  }
}

/// A completed download of `fixture` for `slot`, from a transport that holds it.
private func downloaded(_ fixture: TrainFixture, slot: BootSlot, into staging: Staging)
  -> TrainDownload
{
  var download = TrainDownload(staging: staging.memory)!
  var transport = ModelTransport(fixture)
  precondition(
    download.advance(
      transport: &transport, authority: ModelAuthority(), restoring: slot, chunk: 1 << 16)
      == .complete)
  return download
}

private func work(image: Bool, bootSet: Bool) -> SlotRepairWork {
  var work = SlotRepairWork()
  work.systemImage = image
  work.bootSet = bootSet
  return work
}

@Suite(.enabled(if: haveTools, "needs mtools on PATH"))
struct RecoveryMediaTests {
  @Test(arguments: [true, false])
  func aTrainCarriedOnAFatVolumeReinstallsASlotThatBootsNothing(wide: Bool) {
    let fixture = makeWholeImageFixture(slot: .b)
    let formatted = Formatted(wide: wide)
    defer { formatted.remove() }
    formatted.makeFolder("EFI/TARWIN/TRAIN")
    carry(fixture, slot: .b, on: formatted)
    let room = Room(1 << 16)
    var source = EspTrainSource(
      volume: EspBootSets(media: formatted.disk, scratch: room.memory)!, slot: .b)

    let staging = Staging(stagingSize(fixture))
    var download = TrainDownload(staging: staging.memory)!
    // A chunk that is no multiple of a sector or a cluster.
    #expect(
      download.advance(
        transport: &source, authority: ModelAuthority(), restoring: .b, chunk: 4999) == .complete)
    #expect(Array(download.staged(.manifest)) == fixture.manifest)
    #expect(Array(download.staged(.signature)) == fixture.signature)
    #expect(Array(download.staged(.bootSet)) == fixture.bootSet)
    #expect(Array(download.staged(.bootSetSignature)) == fixture.bootSetSignature)
    #expect(Array(download.staged(.delta)) == fixture.delta)

    let world = InstallWorld(fixture)
    world.diskB = RamDisk([UInt8](repeating: 0x5a, count: fixture.baseImage.count))
    world.slots = deadSlots()
    #expect(world.nextBoot() == .recovery)
    #expect(
      world.restore(download, slot: .b, repair: false)
        == .repaired(slot: .b, rewrote: work(image: true, bootSet: true)))
    #expect(world.nextBoot() == .slot(.b))
    #expect(world.holdsSystem(fixture, .b))
    #expect(world.bootSets.stored[1] == fixture.bootSet)
  }

  @Test func readsAtAnyOffsetReturnTheFilesBytes() {
    let fixture = makeWholeImageFixture(slot: .a)
    let formatted = Formatted(wide: false, clusterSectors: 2)
    defer { formatted.remove() }
    formatted.makeFolder("EFI/TARWIN/TRAIN")
    carry(fixture, slot: .a, on: formatted)
    let room = Room(1 << 16)
    var source = EspTrainSource(
      volume: EspBootSets(media: formatted.disk, scratch: room.memory)!, slot: .a)
    let image = fixture.delta
    var state: UInt64 = 0x9e37_79b9
    func next(_ bound: Int) -> Int {
      state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
      return Int((state >> 33) % UInt64(bound))
    }
    var buffer = [UInt8](repeating: 0, count: 9000)
    // Forwards, backwards, across clusters, and between files.
    for round in 0..<400 {
      let offset = next(image.count + 100)
      let count = 1 + next(buffer.count)
      let got = buffer.withUnsafeMutableBytes {
        source.read(
          .delta, at: UInt64(offset),
          into: UnsafeMutableRawBufferPointer(rebasing: $0[0..<count]))
      }
      let expected = offset < image.count ? Array(image[offset..<min(offset + count, image.count)]) : []
      #expect(got == expected.count)
      #expect(Array(buffer[0..<(got ?? 0)]) == expected)
      if round % 7 == 0 {
        let at = next(fixture.bootSet.count)
        let other = buffer.withUnsafeMutableBytes {
          source.read(
            .bootSet, at: UInt64(at), into: UnsafeMutableRawBufferPointer(rebasing: $0[0..<64]))
        }
        #expect(other == min(64, fixture.bootSet.count - at))
        #expect(Array(buffer[0..<(other ?? 0)]) == Array(fixture.bootSet[at..<(at + (other ?? 0))]))
      }
    }
  }

  @Test func aVolumeMissingAPartOfTheTrainIsRefusedAndNothingIsStaged() {
    let fixture = makeWholeImageFixture(slot: .b)
    for missing in ["TRAIN-B.MAN", "TRAIN-B.SIG", "BOOT-B.TIR", "BOOT-B.SIG", "IMAGE-B.TDL"] {
      let formatted = Formatted(wide: false)
      defer { formatted.remove() }
      formatted.makeFolder("EFI/TARWIN/TRAIN")
      carry(fixture, slot: .b, on: formatted)
      formatted.delete("EFI/TARWIN/TRAIN/\(missing)")
      let room = Room(1 << 16)
      var source = EspTrainSource(
        volume: EspBootSets(media: formatted.disk, scratch: room.memory)!, slot: .b)
      let staging = Staging(stagingSize(fixture))
      var download = TrainDownload(staging: staging.memory)!
      let step = download.advance(
        transport: &source, authority: ModelAuthority(), restoring: .b, chunk: 4096)
      guard case .refused = step else {
        Issue.record("\(missing): \(step)")
        continue
      }
      #expect(!download.isComplete)
      let world = InstallWorld(fixture)
      #expect(world.restore(download, slot: .b, repair: true) == .refused(.downloadIncomplete))
      #expect(world.untouched)
    }
  }

  @Test func aVolumeWithoutATrainFolderHoldsNoTrain() {
    let fixture = makeWholeImageFixture(slot: .b)
    let formatted = Formatted(wide: true)
    defer { formatted.remove() }
    let room = Room(1 << 16)
    var source = EspTrainSource(
      volume: EspBootSets(media: formatted.disk, scratch: room.memory)!, slot: .b)
    let staging = Staging(stagingSize(fixture))
    var download = TrainDownload(staging: staging.memory)!
    #expect(
      download.advance(
        transport: &source, authority: ModelAuthority(), restoring: .b, chunk: 4096)
        == .refused(.truncated(.manifest)))
  }

  @Test func theTrainCarriedForOneSlotIsNotTakenForTheOther() {
    let fixture = makeWholeImageFixture(slot: .a)
    let formatted = Formatted(wide: false)
    defer { formatted.remove() }
    formatted.makeFolder("EFI/TARWIN/TRAIN")
    // Slot A's objects under slot B's names.
    carry(fixture, slot: .b, on: formatted)
    let room = Room(1 << 16)
    var source = EspTrainSource(
      volume: EspBootSets(media: formatted.disk, scratch: room.memory)!, slot: .b)
    let staging = Staging(stagingSize(fixture))
    var download = TrainDownload(staging: staging.memory)!
    #expect(
      download.advance(
        transport: &source, authority: ModelAuthority(), restoring: .b, chunk: 4096)
        == .refused(.wrongSlot))
  }

  @Test func aReadTheMediaFailsIsAnInterruptionTheDownloadResumesFrom() {
    let fixture = makeWholeImageFixture(slot: .b)
    let formatted = Formatted(wide: false)
    defer { formatted.remove() }
    formatted.makeFolder("EFI/TARWIN/TRAIN")
    carry(fixture, slot: .b, on: formatted)
    let disk = formatted.disk
    let room = Room(1 << 16)
    var source = EspTrainSource(
      volume: EspBootSets(media: disk, scratch: room.memory)!, slot: .b)
    let staging = Staging(stagingSize(fixture))
    var download = TrainDownload(staging: staging.memory)!
    disk.readsBeforeFailure = 300
    let step = download.advance(
      transport: &source, authority: ModelAuthority(), restoring: .b, chunk: 4096)
    guard case .interrupted = step else {
      Issue.record("\(step)")
      return
    }
    disk.readsBeforeFailure = nil
    #expect(
      download.advance(
        transport: &source, authority: ModelAuthority(), restoring: .b, chunk: 4096) == .complete)
    #expect(Array(download.staged(.delta)) == fixture.delta)
    #expect(Array(download.staged(.bootSet)) == fixture.bootSet)
  }
}

@Suite struct SlotRepairTests {
  /// A device whose slot B holds the train whole but has used up its tries.
  func worldHolding(_ fixture: TrainFixture) -> InstallWorld {
    let world = InstallWorld(fixture)
    #expect(world.reinstall(fixture, slot: .b) == .reinstalled(slot: .b))
    world.slots = deadSlots()
    return world
  }

  @Test func recoveryTakesATrainThatIsNotNewerThanTheOneADeviceRan() {
    let fixture = makeWholeImageFixture(slot: .b)
    let staging = Staging(stagingSize(fixture))
    var download = TrainDownload(staging: staging.memory)!
    var transport = ModelTransport(fixture)
    var running = fixture.running
    running.train = fixture.decoded.train
    running.slot = .a
    #expect(
      download.advance(
        transport: &transport, authority: ModelAuthority(), running: running, holding: fixture.baseRoot,
        chunk: 4096)
        == .refused(.trainNotNewer))
    #expect(
      download.advance(
        transport: &transport, authority: ModelAuthority(), restoring: .b, chunk: 4096)
        == .complete)
  }

  @Test func aSlotThatHoldsTheTrainIsArmedAgainAndNothingOfItIsRewritten() {
    let fixture = makeWholeImageFixture(slot: .b)
    let world = worldHolding(fixture)
    let volume = world.diskB.live
    let volumeWrites = world.diskB.writes
    let staging = Staging(stagingSize(fixture))
    let download = downloaded(fixture, slot: .b, into: staging)
    #expect(world.nextBoot() == .recovery)
    #expect(
      world.restore(download, slot: .b, repair: true)
        == .repaired(slot: .b, rewrote: work(image: false, bootSet: false)))
    #expect(world.diskB.live == volume)
    #expect(world.diskB.writes == volumeWrites)
    #expect(world.nextBoot() == .slot(.b))
    #expect(world.slots.configuration?.b == SlotState(tries: 3, confirmed: false))
  }

  @Test func aVolumeWithAChangedSectorUnderAnIntactAnchorIsWrittenWhole() {
    let fixture = makeWholeImageFixture(slot: .b)
    let staging = Staging(stagingSize(fixture))
    let download = downloaded(fixture, slot: .b, into: staging)
    let sectors = fixture.delta.count / 4096
    // The first, a middle and the last sector the image put on the volume.
    for sector in [2, 2 + sectors / 2, 1 + sectors] {
      let world = worldHolding(fixture)
      world.diskB.live[sector * 4096 + 77] ^= 0x04
      world.diskB.stable = world.diskB.live
      let bootSetBefore = world.bootSets
      #expect(
        world.restore(download, slot: .b, repair: true)
          == .repaired(slot: .b, rewrote: work(image: true, bootSet: false)))
      #expect(world.holdsSystem(fixture, .b))
      #expect(world.bootSets.stored == bootSetBefore.stored)
      #expect(world.nextBoot() == .slot(.b))
    }
  }

  @Test func aDamagedBootSetIsReplacedAndTheVolumeLeftAlone() {
    let fixture = makeWholeImageFixture(slot: .b)
    let staging = Staging(stagingSize(fixture))
    let download = downloaded(fixture, slot: .b, into: staging)
    for damage in 0..<3 {
      let world = worldHolding(fixture)
      switch damage {
      case 0: world.bootSets.stored[1]![40] ^= 1
      case 1: world.bootSets.signatures[1]![3] ^= 1
      default:
        world.bootSets.stored[1] = nil
        world.bootSets.signatures[1] = nil
      }
      let writes = world.diskB.writes
      #expect(
        world.restore(download, slot: .b, repair: true)
          == .repaired(slot: .b, rewrote: work(image: false, bootSet: true)))
      #expect(world.diskB.writes == writes)
      #expect(world.bootSets.stored[1] == fixture.bootSet)
      #expect(world.bootSets.signatures[1] == fixture.bootSetSignature)
      #expect(world.nextBoot() == .slot(.b))
    }
  }

  @Test func aSlotHoldingSomethingElseIsRepairedByReinstallingIt() {
    let fixture = makeWholeImageFixture(slot: .b)
    let staging = Staging(stagingSize(fixture))
    let download = downloaded(fixture, slot: .b, into: staging)
    let world = InstallWorld(fixture)
    world.slots = deadSlots()
    #expect(
      world.restore(download, slot: .b, repair: true)
        == .repaired(slot: .b, rewrote: work(image: true, bootSet: true)))
    #expect(world.holdsSystem(fixture, .b))
    #expect(world.diskA.live == world.baseImage)
  }

  @Test func aRepairThatCannotWriteTheBootSetLeavesTheSlotOutOfTheBootOrder() {
    let fixture = makeWholeImageFixture(slot: .b)
    let staging = Staging(stagingSize(fixture))
    let download = downloaded(fixture, slot: .b, into: staging)
    let world = worldHolding(fixture)
    world.slots.configuration?.a = SlotState(tries: 3, confirmed: true)
    world.slots.configuration?.active = 1
    world.slots.configuration?.b = SlotState(tries: 1, confirmed: false)
    world.bootSets.stored[1]![0] ^= 1
    world.bootSets.failWrite = true
    #expect(
      world.restore(download, slot: .b, repair: true) == .refused(.train(.bootSetWriteFailed)))
    // The slot whose boot set does not authenticate is not what boots next.
    #expect(world.nextBoot() == .slot(.a))
    world.bootSets.failWrite = false
    #expect(
      world.restore(download, slot: .b, repair: true)
        == .repaired(slot: .b, rewrote: work(image: false, bootSet: true)))
    #expect(world.nextBoot() == .slot(.b))
  }

  @Test func onlyAKernelStartedFromTheRecoveryBootSetRepairs() {
    let fixture = makeWholeImageFixture(slot: .b)
    let staging = Staging(stagingSize(fixture))
    let download = downloaded(fixture, slot: .b, into: staging)
    for booted: UInt8 in [0, 1, 3] {
      let world = InstallWorld(fixture)
      #expect(
        world.restore(download, slot: .b, repair: true, bootedSlot: booted)
          == .refused(.notRecovery))
      #expect(world.untouched)
    }
  }
}
