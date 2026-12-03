import TRFS
import TarwinBoot
import TarwinPanic
import TarwinPanicRecovery
import TarwinUpdate
import Testing

// Tarwin §30.3, "repair or reinstall both slots": one recovery of the
// device, slot by slot, repairing what is intact and restoring what is not.

/// What recovery carries: a train for each slot it has one for.
struct ModelSlotTrains: SlotTrainSource {
  var sources: [UInt8: ModelTrainSource] = [:]
  /// Slots asked for a train, in order, without repeats.
  var asked: [Slot] = []

  mutating func read(
    _ artifact: TrainArtifact, for slot: Slot, at offset: UInt64,
    into buffer: UnsafeMutableRawBufferPointer
  ) -> Int? {
    if asked.last != slot { asked.append(slot) }
    guard sources[slot.rawValue] != nil else { return 0 }
    return sources[slot.rawValue]!.read(artifact, at: offset, into: buffer)
  }
}

extension RestoringDevice {
  func carried(_ slots: Slot...) -> ModelSlotTrains {
    var trains = ModelSlotTrains()
    for slot in slots { trains.sources[slot.rawValue] = ModelTrainSource(train(slot)) }
    return trains
  }

  func recover(_ progress: inout DeviceRecovery, _ trains: inout ModelSlotTrains)
    -> DeviceRecoveryResult
  {
    var images = TrfsSlotImages(
      a: device.world.diskA, b: device.world.diskB, scratch: device.scratch, page: device.page,
      work: device.work)!
    var snapshots = device.world.volumes
    return recoverSlots(
      &progress, session: &session, trains: &trains, download: &download, chunk: 4096,
      authority: device.world.authority, drivers: device.world.drivers, images: &images,
      snapshots: &snapshots, bootSets: &device.world.bootSets, slots: &device.world.slots)
  }

  func recover(_ trains: inout ModelSlotTrains) -> DeviceRecoveryResult {
    var progress = DeviceRecovery()
    return recover(&progress, &trains)
  }

  /// The slots `tarboot` starts, boot after boot with none confirmed.
  func boots() -> [ProtectedBootSelection] {
    var slots = device.world.slots
    var started: [ProtectedBootSelection] = []
    for _ in 0..<(2 * RecoverySession.initialTries + 1) {
      started.append(selectProtectedBootSlot(&slots, recoveryRequested: false))
    }
    return started
  }
}

@Suite struct BothSlotsTests {
  @Test func intactSlotsAreRepairedWithoutATrainAndTheActiveSlotBootsFirst() {
    let recovery = RestoringDevice()
    recovery.device.world.slots.configuration!.active = Slot.b.rawValue
    let before = recovery.device.contents
    var trains = recovery.carried()
    #expect(
      recovery.recover(&trains)
        == .finished(a: .repaired, b: .repaired, bootsNext: .b, slotStateRebuilt: false))
    #expect(trains.asked.isEmpty)
    #expect(recovery.device.contentsUnchanged(since: before))
    let started = recovery.boots()
    #expect(started.first == .slot(.b))
    #expect(started.contains(.slot(.a)))
    #expect(started.last == .recovery)
  }

  @Test func aDamagedSlotIsRestoredAndTheIntactOneOnlyRepaired() throws {
    let recovery = RestoringDevice()
    try recovery.damageAFile(.a)
    let volumeB = recovery.device.world.diskB.live
    var trains = recovery.carried(.a, .b)
    #expect(
      recovery.recover(&trains)
        == .finished(
          a: .restored(rewrote: recovery.work(systemImage: true, bootSet: false)), b: .repaired,
          bootsNext: .a, slotStateRebuilt: false))
    #expect(trains.asked == [.a])
    #expect(recovery.device.world.diskB.live == volumeB)
    #expect(recovery.device.scrub(.a) == .intact)
    let started = recovery.boots()
    #expect(started.first == .slot(.a))
    #expect(started.contains(.slot(.b)))
  }

  @Test func bothDamagedSlotsAreRestoredThroughOneStagingMemory() throws {
    let recovery = RestoringDevice()
    try recovery.damageAFile(.a)
    try recovery.damageAFile(.b)
    var trains = recovery.carried(.a, .b)
    guard case .finished(.restored, .restored, bootsNext: .a, _) = recovery.recover(&trains) else {
      Issue.record("both slots were not restored")
      return
    }
    #expect(trains.asked == [.b, .a])
    #expect(recovery.device.scrub(.a) == .intact)
    #expect(recovery.device.scrub(.b) == .intact)
    let started = recovery.boots()
    #expect(started.first == .slot(.a))
    #expect(started.contains(.slot(.b)))
    #expect(started.last == .recovery)
  }

  @Test func aSlotWithNoTrainIsLeftAndTheOtherBoots() throws {
    let recovery = RestoringDevice()
    try recovery.damageAFile(.a)
    let damaged = recovery.device.world.diskA.live
    var trains = recovery.carried(.b)
    let result = recovery.recover(&trains)
    guard case .finished(.unrecovered(let why), .repaired, bootsNext: .b, _) = result else {
      Issue.record("unexpected result \(result)")
      return
    }
    #expect(why.repair == .session(.slotDamaged))
    #expect(recovery.device.world.diskA.live == damaged)
    let started = recovery.boots()
    #expect(started.first == .slot(.b))
    #expect(!started.contains(.slot(.a)))
    #expect(started.last == .recovery)
  }

  @Test func whenNeitherSlotRecoversTheDeviceStillBootsRecovery() throws {
    let recovery = RestoringDevice()
    try recovery.damageAFile(.a)
    try recovery.damageAFile(.b)
    var trains = recovery.carried()
    guard case .finished(.unrecovered, .unrecovered, bootsNext: nil, _) = recovery.recover(&trains)
    else {
      Issue.record("a slot without a train was reported recovered")
      return
    }
    #expect(recovery.device.nextBoot() == .recovery)
  }

  @Test func aSourceThatStopsIsContinuedWithoutReadingASettledSlotAgain() throws {
    let recovery = RestoringDevice()
    try recovery.damageAFile(.a)
    try recovery.damageAFile(.b)
    var trains = recovery.carried(.a, .b)
    var progress = DeviceRecovery()
    var stops = 0
    var result = DeviceRecoveryResult.refused(.busy)
    var interruptedOn: [Slot] = []
    while stops < 10_000 {
      trains.sources[Slot.a.rawValue]!.readsBeforeStop = 5
      trains.sources[Slot.b.rawValue]!.readsBeforeStop = 5
      result = recovery.recover(&progress, &trains)
      guard case .interrupted(let slot, _, _) = result else { break }
      if interruptedOn.last != slot { interruptedOn.append(slot) }
      stops += 1
    }
    #expect(stops > 6)
    #expect(interruptedOn == [.b, .a])
    guard case .finished(.restored, .restored, bootsNext: .a, _) = result else {
      Issue.record("unexpected result \(result)")
      return
    }
    // Every byte of each train was asked for once, across all the stops.
    #expect(trains.sources[Slot.a.rawValue]!.deliveredEachByteOnce)
    #expect(trains.sources[Slot.b.rawValue]!.deliveredEachByteOnce)
    // A finished recovery asked again does nothing more.
    let slotsAfter = recovery.device.world.slots.writes
    #expect(recovery.recover(&progress, &trains) == result)
    #expect(recovery.device.world.slots.writes == slotsAfter)
  }

  @Test func unreadableSlotStateIsRebuiltAndBothSlotsEndInTheBootOrder() {
    let recovery = RestoringDevice()
    recovery.device.world.slots.configuration = nil
    var trains = recovery.carried()
    #expect(
      recovery.recover(&trains)
        == .finished(a: .repaired, b: .repaired, bootsNext: .a, slotStateRebuilt: true))
    let started = recovery.boots()
    #expect(started.first == .slot(.a))
    #expect(started.contains(.slot(.b)))
  }

  @Test func afterAnEraseOneSlotIsRestoredAndTheOtherThenRepairs() {
    let recovery = RestoringDevice()
    var element = ModelEraseDevice()
    element.failing = (.discardUserData, 1)
    _ = Array("correct horse".utf8).withUnsafeBytes {
      eraseDevice(session: &recovery.session, credential: $0, device: &element)
    }
    var trains = recovery.carried(.a, .b)
    let before = recovery.device.contents
    let slotsBefore = recovery.device.world.slots.configuration
    // Mid-erase: nothing is read, fetched or written.
    #expect(recovery.recover(&trains) == .refused(.busy))
    #expect(trains.asked.isEmpty)
    #expect(recovery.device.contentsUnchanged(since: before))
    #expect(recovery.device.world.slots.configuration == slotsBefore)

    #expect(continueErase(session: &recovery.session, device: &element) == .erased)
    #expect(
      recovery.recover(&trains)
        == .finished(
          a: .repaired, b: .restored(rewrote: recovery.work(systemImage: false, bootSet: false)),
          bootsNext: .a, slotStateRebuilt: false))
    #expect(trains.asked == [.b])
  }
}
