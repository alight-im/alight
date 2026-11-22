import TRFS
import TarwinBoot
import TarwinUpdate
import Testing

// The update path against real TRFS volumes: what it publishes is what the
// kernel's measured system mount accepts, and nothing else ever is.

/// What the system image holds, as read through TRFS.
struct ImageContent: Equatable {
  var initProgram: [UInt8]?
  var kept: [UInt8]?
  var old: [UInt8]?
  var empty: [UInt8]?
}

func content(_ volume: borrowing TrfsVolume<RamDisk>) -> ImageContent {
  ImageContent(
    initProgram: readFile(volume, ["bin", "init"]), kept: readFile(volume, ["lib", "kept.so"]),
    old: readFile(volume, ["lib", "old.so"]), empty: readFile(volume, ["share", "empty"]))
}

let baseContent = ImageContent(initProgram: initOfBase, kept: [1, 2, 3], old: [9], empty: nil)
let targetContent = ImageContent(initProgram: initOfTarget, kept: [1, 2, 3], old: nil, empty: [])

@Suite struct SystemVolumeTests {
  @Test func theInstalledSnapshotIsTheOneTheKernelMountsMeasured() {
    let fixture = makeFixture()
    let world = InstallWorld(fixture)
    #expect(withSystemMount(world.diskB, root: fixture.baseRoot, content) == baseContent)
    #expect(world.install(fixture) == .installed(slot: .b, path: .softReboot))

    // After a restart only durable bytes exist; TRFS mounts the signed root
    // and serves the new train's files, sharing the unchanged ones.
    let restarted = world.diskB.afterPowerCut(cacheSurvived: false, tear: false)
    #expect(withSystemMount(restarted, root: fixture.targetRoot, content) == targetContent)
    // The root of the previous train no longer authorizes this volume.
    #expect(withSystemMount(restarted, root: fixture.baseRoot, content) == nil)
    // The running slot is exactly as it was.
    #expect(withSystemMount(world.diskA, root: fixture.baseRoot, content) == baseContent)
  }

  @Test func readersOfTheOldSnapshotAreUndisturbedByAnInstallation() {
    // §29.2: applications keep running on the snapshot they started from.
    let fixture = makeFixture()
    let world = InstallWorld(fixture)
    let seen = withSystemMount(world.diskB, root: fixture.baseRoot) { mounted -> ImageContent in
      #expect(world.install(fixture) == .installed(slot: .b, path: .softReboot))
      return content(mounted)
    }
    #expect(seen == baseContent)
    #expect(withSystemMount(world.diskB, root: fixture.targetRoot, content) == targetContent)
  }

  @Test func aPowerCutAtAnyPointLeavesAMountableSlotAndARetrySucceeds() {
    let fixture = makeFixture()
    let sectors = (fixture.delta.count - systemDeltaHeaderBytes) / 4096
    // Every sector write, the flush, the anchor write and its flush.
    let operations = sectors + 3
    var published = 0
    for cut in 0..<operations {
      for (cacheSurvived, tear) in [(false, false), (false, true), (true, true)] {
        let world = InstallWorld(fixture)
        world.diskB.operationsBeforeCut = cut
        guard case .refused = world.install(fixture) else {
          Issue.record("cut \(cut) reported an installation")
          continue
        }
        #expect(world.bootSets.stored.isEmpty && world.slots.writes == 0)
        world.diskB = world.diskB.afterPowerCut(cacheSurvived: cacheSurvived, tear: tear)

        // The slot mounts exactly one of the two signed roots, never a mix.
        let asBase = withSystemMount(world.diskB, root: fixture.baseRoot, content)
        let asTarget = withSystemMount(world.diskB, root: fixture.targetRoot, content)
        if asTarget != nil {
          #expect(asBase == nil && asTarget == targetContent, "cut \(cut)")
          published += 1
        } else {
          #expect(asBase == baseContent, "cut \(cut)")
        }
        #expect(world.install(fixture) == .installed(slot: .b, path: .softReboot), "cut \(cut)")
        #expect(
          withSystemMount(world.diskB, root: fixture.targetRoot, content) == targetContent,
          "cut \(cut)")
      }
    }
    // Only a cut after the anchor reached the media can have published.
    #expect(published >= 1 && published <= 3)
  }

  @Test func anInstallationInterruptedAfterPublishingResumesWithoutRewriting() {
    let fixture = makeFixture()
    let world = InstallWorld(fixture)
    world.bootSets.failWrite = true
    #expect(world.install(fixture) == .refused(.bootSetWriteFailed))
    #expect(world.root(of: .b) == fixture.targetRoot)
    let image = world.diskB.live
    world.diskB.writes = 0
    world.bootSets.failWrite = false
    #expect(world.install(fixture) == .installed(slot: .b, path: .softReboot))
    #expect(world.diskB.writes == 0 && world.diskB.live == image)
  }

  @Test func aSlotIsNeverArmedOnASnapshotThatIsNotDurable() {
    let fixture = makeFixture()
    let world = InstallWorld(fixture)
    // The anchor reaches the device's cache; the flush after it fails.
    let sectors = (fixture.delta.count - systemDeltaHeaderBytes) / 4096
    // Let the flush of the sectors succeed and fail the one after the anchor.
    world.diskB.failsFlushAfterWrites = sectors + 1
    #expect(world.install(fixture) == .refused(.snapshotPublishFailed))
    #expect(world.slots.writes == 0)
    #expect(world.root(of: .b) == fixture.targetRoot)
    // Still not durable: the retry must not arm either.
    world.diskB.flushFailures = 1
    #expect(world.install(fixture) == .refused(.baseSnapshotMissing))
    #expect(world.slots.writes == 0 && world.bootSets.stored.isEmpty)
    // Once the device keeps it, the installation completes, and what a
    // power cut would leave is the armed train.
    #expect(world.install(fixture) == .installed(slot: .b, path: .softReboot))
    let restarted = world.diskB.afterPowerCut(cacheSurvived: false, tear: false)
    #expect(withSystemMount(restarted, root: fixture.targetRoot, content) == targetContent)
  }

  @Test func aSlotThatDoesNotHoldTheDeltasBaseIsRefusedUntouched() {
    let fixture = makeFixture()
    func refused(_ prepare: (InstallWorld) -> Void) -> Bool {
      let world = InstallWorld(fixture)
      prepare(world)
      let before = world.diskB.live
      return world.install(fixture) == .refused(.baseSnapshotMissing) && world.diskB.live == before
        && world.diskA.live == fixture.baseImage && world.bootSets.stored.isEmpty
        && world.slots.writes == 0
    }
    // Another snapshot.
    #expect(
      refused { world in
        withVolume(world.diskB) { v in putFile(&v, 1, "stray", [1]) }
      })
    // The same files reached by another history: the records sit elsewhere.
    #expect(
      refused { world in
        world.diskB = RamDisk(blocks: systemVolumeBlocks)
        withVolume(world.diskB) { v in
          putFile(&v, 1, "scratch", [1])
          precondition(v.unlinkFile(1, name: Array("scratch".utf8)))
          populateBase(&v)
        }
      })
    // A blank, a formatted and a too-small volume.
    #expect(refused { w in w.diskB = RamDisk(blocks: systemVolumeBlocks) })
    #expect(
      refused { world in
        world.diskB = RamDisk(blocks: systemVolumeBlocks)
        withVolume(world.diskB)
      })
    #expect(
      refused { world in
        let extent = fixture.delta.withUnsafeBytes { SystemDelta($0)!.extent }
        world.diskB = RamDisk(blocks: Int(extent.targetTail) - 1)
        withVolume(world.diskB, populateBase)
      })
    // Damaged anchors and a damaged head record.
    #expect(refused { w in w.diskB.live[0] ^= 1; w.diskB.live[4096] ^= 1 })
    #expect(
      refused { world in
        let head = world.volumes.state(of: .b)!.head
        world.diskB.live[Int(head) * 4096 + 300] ^= 1
      })
  }

  @Test func aWholeImageInstallsOntoAFormattedVolume() {
    var fixture = makeFixture()
    let blank = RamDisk(blocks: systemVolumeBlocks)
    #expect(withVolume(blank) == .zero)
    let whole = packDelta(base: blank, target: RamDisk(fixture.targetImage))!
    fixture.redelta(whole, base: .zero)
    let world = InstallWorld(fixture)
    #expect(world.install(fixture) == .refused(.baseSnapshotMissing))
    world.diskB = RamDisk(blank.live)
    #expect(world.install(fixture) == .installed(slot: .b, path: .softReboot))
    #expect(withSystemMount(world.diskB, root: fixture.targetRoot, content) == targetContent)
  }

  @Test func successiveTrainsStackOnOneVolumeAndTheVolumeStaysWritableByTRFS() {
    // Three images, each the previous one with sectors appended.
    let first = RamDisk(blocks: systemVolumeBlocks)
    let rootOne = withVolume(first, populateBase)
    let second = RamDisk(first.live)
    let rootTwo = withVolume(second, populateTarget)
    let third = RamDisk(second.live)
    let rootThree = withVolume(third) { putFile(&$0, 1, "notes", Array("third".utf8)) }
    let device = RamDisk(first.live)
    let scratch = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 8)
    defer { scratch.deallocate() }
    var volumes = TrfsSlotVolumes(a: RamDisk(first.live), b: device, scratch: scratch)!

    func apply(_ delta: [UInt8], _ volumes: inout TrfsSlotVolumes<RamDisk>) -> Digest256? {
      delta.withUnsafeBytes { raw -> Digest256? in
        let delta = SystemDelta(raw)!
        guard volumes.begin(slot: .b, extent: delta.extent) == .append,
          delta.forEachSector({ volumes.write(sector: $0, $1) }), let root = volumes.seal(),
          volumes.publish()
        else { return nil }
        return root
      }
    }
    let toTwo = packDelta(base: first, target: second)!
    let toThree = packDelta(base: second, target: third)!
    // A delta for a later base does not apply early.
    #expect(apply(toThree, &volumes) == nil)
    #expect(apply(toTwo, &volumes) == rootTwo)
    #expect(apply(toTwo, &volumes) == nil)
    #expect(apply(toThree, &volumes) == rootThree)
    #expect(rootOne != rootTwo && rootTwo != rootThree)
    // Byte for byte the image the release pipeline built, anchors aside.
    #expect(device.stable == third.live.replacingAnchors(of: device.stable))
    #expect(
      withSystemMount(device, root: rootThree) { readFile($0, ["notes"]) } == Array("third".utf8))
    // TRFS itself accepts the published anchors as its own and can go on.
    let rootFour = withVolume(device) { putFile(&$0, 1, "more", [4]) }
    #expect(withSystemMount(device, root: rootFour) { readFile($0, ["more"]) } == [4])
  }

  @Test func nothingIsPublishedOutOfOrderOrOutsideTheDelta() {
    let fixture = makeFixture()
    let world = InstallWorld(fixture)
    var volumes = world.volumes
    let page = [UInt8](repeating: 1, count: 4096)
    fixture.delta.withUnsafeBytes { raw in
      let delta = SystemDelta(raw)!
      let extent = delta.extent
      page.withUnsafeBytes { page in
        // Not begun.
        #expect(volumes.write(sector: extent.baseTail, page) == false)
        #expect(volumes.seal() == nil)
        #expect(volumes.publish() == false)
        #expect(volumes.begin(slot: .b, extent: extent) == .append)
        // Published sectors, the anchors and sectors past the delta are out of reach.
        for sector in [0, 1, 2, extent.baseTail - 1, extent.targetTail, .max] {
          #expect(volumes.write(sector: sector, page) == false)
        }
        #expect(volumes.write(sector: extent.baseTail, UnsafeRawBufferPointer(rebasing: page[0..<512])) == false)
        // Not sealed.
        #expect(volumes.publish() == false)
        let written = delta.forEachSector { volumes.write(sector: $0, $1) }
        #expect(written)
        #expect(volumes.seal() == extent.targetRoot)
        // Sealed: no more sectors.
        #expect(volumes.write(sector: extent.baseTail, page) == false)
        volumes.discard()
        #expect(volumes.publish() == false)
      }
    }
    #expect(world.root(of: .b) == fixture.baseRoot)
    #expect(world.diskA.live == fixture.baseImage)
  }

  @Test func volumeSelectionAgreesWithTRFSOnDamagedAnchors() {
    // Parity with the reference: for any damage to the anchor sectors, the
    // update path finds a published snapshot exactly when TRFS mounts one,
    // and it is the same one.
    let fixture = makeFixture()
    var seed: UInt64 = 0x9e37_79b9_7f4a_7c15
    func random(_ bound: Int) -> Int {
      seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
      return Int((seed >> 33) % UInt64(bound))
    }
    let scratch = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 8)
    defer { scratch.deallocate() }
    var refused = 0
    var images = [fixture.baseImage, fixture.targetImage]
    // Volumes whose two anchors are both valid generations.
    let twice = RamDisk(fixture.baseImage)
    withVolume(twice) { putFile(&$0, 1, "second", [2]) }
    images.append(twice.live)
    for image in images {
      for round in 0..<400 {
        var damaged = image
        switch round % 4 {
        case 0: damaged[random(8192)] ^= UInt8(1) << UInt8(random(8))
        case 1: for i in 0..<4096 { damaged[(round % 8 < 4 ? 0 : 4096) + i] = 0 }
        case 2:
          // A well-hashed anchor that says something else.
          let at = (round % 8 < 4 ? 0 : 4096)
          damaged[at + [8, 16, 24, 32, 40, 80][random(6)]] ^= UInt8(1 + random(255))
          let hash = bytes(of: digest(Array(damaged[at..<(at + 4064)])))
          for i in 0..<32 { damaged[at + 4064 + i] = hash[i] }
        default: break
        }
        let disk = RamDisk(damaged)
        let ours = systemVolumeState(disk, scratch: scratch)
        var volume = TrfsVolume(media: RamDisk(damaged), scratch: scratch)!
        let theirs = volume.mount() ? digest256(volume.snapshot!.digest) : nil
        #expect(ours?.root == theirs, "round \(round)")
        if ours == nil { refused += 1 }
      }
    }
    #expect(refused > 50)
  }
}

@Suite struct DeltaPackerTests {
  @Test func theTargetMustBeTheBaseWithSectorsAppended() {
    let fixture = makeFixture()
    let base = RamDisk(fixture.baseImage)
    let target = RamDisk(fixture.targetImage)
    #expect(packDelta(base: base, target: target) == fixture.delta)
    // Nothing to deliver, the wrong direction, an unrelated volume.
    #expect(packDelta(base: base, target: base) == nil)
    #expect(packDelta(base: target, target: base) == nil)
    #expect(packDelta(base: base, target: RamDisk(blocks: systemVolumeBlocks)) == nil)
    // A sector of the base changed underneath the target.
    var edited = fixture.targetImage
    edited[2 * 4096 + 100] ^= 1
    #expect(packDelta(base: base, target: RamDisk(edited)) == nil)
    // An image built separately holds the same files at other sectors.
    let other = RamDisk(blocks: systemVolumeBlocks)
    withVolume(other) {
      putFile(&$0, 1, "first", [1])
      populateBase(&$0)
      populateTarget(&$0)
    }
    #expect(packDelta(base: base, target: other) == nil)
    // Unreadable media.
    target.dead = true
    #expect(packDelta(base: base, target: target) == nil)
  }
}
