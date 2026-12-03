import TRFS
import TarwinBoot
import TarwinPanic
import TarwinPanicRecovery
import TarwinUpdate
import Testing

// Tarwin §30.3, "repair or reinstall both slots", against real TRFS volumes,
// `tarwin-update`'s reinstallation and `tarwin-boot`'s slot selection.

@Suite struct RepairTests {
  @Test func repairMakesAnIntactSlotTheNextBootWithoutRewritingIt() {
    let device = RecoveryWorld()
    let session = recoverySession()
    #expect(device.nextBoot() == .recovery)
    let before = device.contents

    #expect(device.repair(session, .b) == .bootsNext(slot: .b, slotStateRebuilt: false))
    #expect(device.nextBoot() == .slot(.b))
    #expect(device.contentsUnchanged(since: before))
    // Unconfirmed: the tries run out again if it does not come up.
    var slots = device.world.slots
    var boots = 0
    while selectProtectedBootSlot(&slots, recoveryRequested: false) == .slot(.b) { boots += 1 }
    #expect(boots == RecoverySession.initialTries)
    #expect(selectProtectedBootSlot(&slots, recoveryRequested: false) == .recovery)
  }

  @Test func bothSlotsAreRepairedAndTheFirstStaysAsTheFallback() {
    let device = RecoveryWorld()
    let session = recoverySession()
    #expect(device.repair(session, .a) == .bootsNext(slot: .a, slotStateRebuilt: false))
    #expect(device.repair(session, .b) == .bootsNext(slot: .b, slotStateRebuilt: false))
    var slots = device.world.slots
    var started: [ProtectedBootSelection] = []
    for _ in 0..<(2 * RecoverySession.initialTries + 1) {
      started.append(selectProtectedBootSlot(&slots, recoveryRequested: false))
    }
    #expect(started.first == .slot(.b))
    #expect(started.contains(.slot(.a)))
    #expect(started.last == .recovery)
  }

  @Test func aSectorTheMeasuredMountNeverReadsStillRefusesRepair() throws {
    let device = RecoveryWorld()
    let session = recoverySession()
    // Damage inside a file's content: the root still mounts measured.
    let at = try #require(firstIndex(of: Array(initOfTarget[4096..<4160]), in: device.world.diskB.live))
    device.world.diskB.live[at + 9] ^= 0x04
    device.world.diskB.stable = device.world.diskB.live
    #expect(withSystemMount(device.world.diskB, root: device.forB.targetRoot) { _ in true } == true)
    let before = device.contents
    let slotsBefore = device.world.slots.configuration

    #expect(device.repair(session, .b) == .refused(.session(.slotDamaged)))
    #expect(device.contentsUnchanged(since: before))
    #expect(device.world.slots.configuration == slotsBefore)
    #expect(device.nextBoot() == .recovery)

    // The damaged slot is reinstalled instead, and then repairs.
    var writable = recoverySession()
    #expect(device.reinstall(&writable, .b) == .bootsNext(slot: .b, slotStateRebuilt: false))
    #expect(device.nextBoot() == .slot(.b))
    #expect(device.scrub(.b) == .intact)
    #expect(device.repair(writable, .b) == .bootsNext(slot: .b, slotStateRebuilt: false))
  }

  @Test func everyDamagedBlockIsEitherFoundOrHoldsNothingOfTheImage() {
    let device = RecoveryWorld()
    let intact = device.world.diskA.live
    let expected = withSystemMount(device.world.diskA, root: device.forA.targetRoot, imageFiles)
    #expect(expected != nil)
    var found = 0
    for block in 0..<systemVolumeBlocks {
      var damaged = intact
      damaged[block * 4096 + 77] ^= 0x80
      device.world.diskA = RamDisk(damaged)
      switch device.scrub(.a) {
      case .damaged: found += 1
      case .intact:
        // Then everything the image holds must still read back as built.
        #expect(
          withSystemMount(device.world.diskA, root: device.forA.targetRoot, imageFiles) == expected)
      case .workExhausted: Issue.record("work memory ran out")
      }
    }
    #expect(found > 0)
  }

  @Test func aBootSetThatDoesNotVerifyIsNotRepaired() {
    let device = RecoveryWorld()
    let session = recoverySession()
    device.world.bootSets.stored[1]![50] ^= 1
    #expect(device.repair(session, .b) == .refused(.session(.signatureInvalid)))
    device.world.bootSets.stored[0] = nil
    #expect(device.repair(session, .a) == .refused(.session(.signatureInvalid)))
    #expect(device.nextBoot() == .recovery)
  }

  @Test func aBootSetBelowTheRollbackFloorIsNotRepaired() {
    let device = RecoveryWorld()
    let session = recoverySession()
    device.world.authority.floor = device.forB.decoded.securityVersion + 1
    #expect(device.repair(session, .b) == .refused(.session(.belowRollbackVersion)))
    #expect(device.nextBoot() == .recovery)
    device.world.authority.floor = device.forB.decoded.securityVersion
    #expect(device.repair(session, .b) == .bootsNext(slot: .b, slotStateRebuilt: false))
  }

  @Test func aBootSetSignedForTheOtherSlotIsNotRepaired() {
    let device = RecoveryWorld()
    let session = recoverySession()
    // Slot B holds, validly signed, what belongs in slot A.
    device.store(device.forA, .b)
    device.world.diskB = RamDisk(device.forA.targetImage)
    #expect(device.repair(session, .b) == .refused(.session(.slotDamaged)))
    #expect(device.nextBoot() == .recovery)
  }

  @Test func aSystemImageOfAnotherTrainIsNotRepaired() {
    let device = RecoveryWorld()
    let session = recoverySession()
    device.world.diskB = RamDisk(makeFixture().baseImage)
    #expect(device.repair(session, .b) == .refused(.session(.slotDamaged)))
  }

  @Test func unreadableSlotStateIsRebuiltAroundTheRepairedSlot() {
    let device = RecoveryWorld()
    let session = recoverySession()
    device.world.slots.configuration = nil
    #expect(device.nextBoot() == .recovery)
    #expect(device.repair(session, .a) == .bootsNext(slot: .a, slotStateRebuilt: true))
    // Only the repaired slot is in the boot order.
    var slots = device.world.slots
    var started: Set<UInt8> = []
    while case .slot(let slot) = selectProtectedBootSlot(&slots, recoveryRequested: false) {
      started.insert(slot.rawValue)
    }
    #expect(started == [0])
    // The other joins it once it is repaired itself.
    #expect(device.repair(session, .b) == .bootsNext(slot: .b, slotStateRebuilt: false))
    #expect(device.nextBoot() == .slot(.b))
  }

  @Test func malformedSlotStateIsRebuilt() {
    let device = RecoveryWorld()
    let session = recoverySession()
    device.world.slots.configuration = ProtectedSlotConfiguration(
      active: 9, a: SlotState(tries: 200, confirmed: true), b: SlotState(tries: 3, confirmed: true),
      recoveryRequested: false)
    #expect(device.repair(session, .b) == .bootsNext(slot: .b, slotStateRebuilt: true))
    #expect(device.nextBoot() == .slot(.b))
  }

  @Test func aSlotStateWriteThatDoesNotTakeIsReported() {
    let device = RecoveryWorld()
    let session = recoverySession()
    device.world.slots.failWrites = true
    #expect(device.repair(session, .b) == .refused(.slotStateUncertain))
    #expect(device.nextBoot() == .recovery)
  }

  @Test func scrubReportsWorkMemoryItCannotDoWithout() {
    let device = RecoveryWorld(workWords: 2)
    #expect(device.scrub(.a) == .workExhausted)
    let session = recoverySession()
    // Not knowing is not repairing.
    #expect(device.repair(session, .a) == .refused(.session(.slotDamaged)))
    #expect(device.nextBoot() == .recovery)
  }

  @Test func scrubReadsATreeOfManyDirectoriesAndLargeFiles() {
    let disk = RamDisk(blocks: 16384)
    var names = 0
    let root = withVolume(disk) { volume in
      var parents: [UInt64] = [1]
      for level in 0..<4 {
        var next: [UInt64] = []
        for parent in parents {
          for child in 0..<3 {
            let directory = volume.create(parent, name: Array("d\(child)".utf8), kind: .directory)!
            putFile(&volume, directory, "f", [UInt8](repeating: UInt8(level * 3 + child), count: 300))
            next.append(directory)
            names += 2
          }
        }
        parents = next
      }
      putFile(&volume, 1, "big", (0..<70000).map { UInt8(truncatingIfNeeded: $0 &* 5) })
      names += 1
    }
    let scratch = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 8)
    let page = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 8)
    let work = UnsafeMutableBufferPointer<UInt64>.allocate(
      capacity: systemScrubWorkWords(entries: names + 1))
    defer {
      scratch.deallocate()
      page.deallocate()
      work.deallocate()
    }
    let before = disk.live
    #expect(
      scrubSystemSnapshot(media: disk, root: root, scratch: scratch, page: page, work: work)
        == .intact)
    #expect(disk.live == before)
    // The last page of the large file, far from anything a mount reads.
    let tail: [UInt8] = (69900..<70000).map { UInt8(truncatingIfNeeded: $0 &* 5) }
    let at = firstIndex(of: tail, in: disk.live)!
    disk.live[at] ^= 1
    #expect(
      scrubSystemSnapshot(media: disk, root: root, scratch: scratch, page: page, work: work)
        == .damaged)
  }

  @Test func reinstallRebuildsUnreadableSlotStateAndBringsTheDeviceBack() {
    let device = RecoveryWorld()
    var session = recoverySession()
    device.world.slots.configuration = nil
    device.world.diskA = RamDisk(blocks: systemVolumeBlocks)
    #expect(device.reinstall(&session, .a) == .bootsNext(slot: .a, slotStateRebuilt: true))
    #expect(device.nextBoot() == .slot(.a))
    #expect(device.scrub(.a) == .intact)
  }

  @Test func aRefusedTrainLeavesADeviceWithUnreadableSlotStateInRecovery() {
    let device = RecoveryWorld()
    var session = recoverySession()
    device.world.slots.configuration = nil
    var forged = device.forA
    forged.signature[3] ^= 1
    let before = device.contents
    guard case .refused(.reinstall) = device.reinstall(&session, .a, with: forged) else {
      Issue.record("a forged train was reinstalled")
      return
    }
    #expect(device.contentsUnchanged(since: before))
    #expect(device.nextBoot() == .recovery)
  }

  @Test func nothingIsRepairedOrReinstalledDuringAnEraseAndRepairWaitsForReinstall() {
    let device = RecoveryWorld()
    var session = recoverySession()
    var element = ModelEraseDevice()
    element.failing = (.discardUserData, 1)
    let credential = Array("correct horse".utf8)
    #expect(
      credential.withUnsafeBytes { eraseDevice(session: &session, credential: $0, device: &element) }
        == .stopped(at: .discardUserData))
    let before = device.contents
    #expect(device.repair(session, .a) == .refused(.session(.busy)))
    #expect(device.reinstall(&session, .a) == .refused(.session(.busy)))
    #expect(device.contentsUnchanged(since: before))

    #expect(continueErase(session: &session, device: &element) == .erased)
    // Erased: an intact slot is still not repaired until one is reinstalled.
    #expect(device.repair(session, .a) == .refused(.session(.busy)))
    #expect(device.nextBoot() == .recovery)
    #expect(device.reinstall(&session, .a) == .bootsNext(slot: .a, slotStateRebuilt: false))
    #expect(device.nextBoot() == .slot(.a))
    #expect(device.repair(session, .b) == .bootsNext(slot: .b, slotStateRebuilt: false))
  }
}

/// Every file of the test images, as read through TRFS.
func imageFiles(_ volume: borrowing TrfsVolume<RamDisk>) -> [[UInt8]?] {
  [
    readFile(volume, ["bin", "init"]), readFile(volume, ["lib", "kept.so"]),
    readFile(volume, ["lib", "old.so"]), readFile(volume, ["share", "empty"]),
  ]
}
