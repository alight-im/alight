import TRFS
import TarwinBoot
import TarwinPanic
import TarwinPanicRecovery
import TarwinUpdate
import Testing

// Tarwin §30.3, "repair or reinstall both slots": a slot that repair in
// place refuses is put right from the train recovery fetches for it.

/// A train's source: the five objects of a fixture, served in pieces.
struct ModelTrainSource: TrainTransport {
  var train: TrainFixture
  /// Reads still served before the source stops; nil for a source that
  /// does not stop.
  var readsBeforeStop: Int?
  /// Bytes delivered of each artifact.
  var delivered: [UInt8: Int] = [:]
  var reads = 0

  init(_ train: TrainFixture) { self.train = train }

  /// The fixture is one edition, the whole image recovery asks for.
  mutating func ask(for edition: TrainEdition) {}

  func bytes(_ artifact: TrainArtifact) -> [UInt8] {
    switch artifact {
    case .manifest: return train.manifest
    case .signature: return train.signature
    case .bootSet: return train.bootSet
    case .bootSetSignature: return train.bootSetSignature
    case .delta: return train.delta
    }
  }

  mutating func read(
    _ artifact: TrainArtifact, at offset: UInt64, into buffer: UnsafeMutableRawBufferPointer
  ) -> Int? {
    if let left = readsBeforeStop {
      guard left > 0 else { return nil }
      readsBeforeStop = left - 1
    }
    reads += 1
    let all = bytes(artifact)
    let count = min(buffer.count, all.count - Int(offset))
    guard count > 0 else { return 0 }
    buffer.copyBytes(from: all[Int(offset)..<(Int(offset) + count)])
    delivered[artifact.rawValue, default: 0] += count
    return count
  }

  /// Whether every byte of the train was delivered exactly once.
  var deliveredEachByteOnce: Bool {
    let all: [TrainArtifact] = [.manifest, .signature, .bootSet, .bootSetSignature, .delta]
    return all.allSatisfy { delivered[$0.rawValue] == bytes($0).count }
  }
}

/// A recovery kernel with staging memory for one train.
final class RestoringDevice {
  let device: RecoveryWorld
  let staging = UnsafeMutableRawBufferPointer.allocate(byteCount: 2 << 20, alignment: 8)
  var download: TrainDownload
  var session = recoverySession()

  init(_ device: RecoveryWorld = RecoveryWorld()) {
    self.device = device
    download = TrainDownload(staging: staging)!
  }

  deinit { staging.deallocate() }

  func train(_ slot: Slot) -> TrainFixture { slot == .a ? device.forA : device.forB }

  func restore(
    _ slot: Slot, from source: inout ModelTrainSource, repair: Bool = true, chunk: Int = 4096
  ) -> SlotRestoreResult {
    var snapshots = device.world.volumes
    return restoreSlot(
      session: &session, slot: slot, fetching: &source, into: &download, chunk: chunk,
      repair: repair, authority: device.world.authority, drivers: device.world.drivers,
      snapshots: &snapshots, bootSets: &device.world.bootSets, slots: &device.world.slots)
  }

  func restore(_ slot: Slot, repair: Bool = true) -> SlotRestoreResult {
    var source = ModelTrainSource(train(slot))
    return restore(slot, from: &source, repair: repair)
  }

  func restoreFromDownload(_ slot: Slot) -> SlotRestoreResult {
    var snapshots = device.world.volumes
    return restoreSlot(
      session: &session, slot: slot, from: download, repair: true,
      authority: device.world.authority, drivers: device.world.drivers, snapshots: &snapshots,
      bootSets: &device.world.bootSets, slots: &device.world.slots)
  }

  /// Flip a bit inside a file's content of `slot`'s image: the root still
  /// mounts measured, the image is not the release's.
  func damageAFile(_ slot: Slot) throws {
    let disk = device.disk(slot)
    let at = try #require(firstIndex(of: Array(initOfTarget[4096..<4160]), in: disk.live))
    disk.live[at + 9] ^= 0x04
    disk.stable = disk.live
  }

  func work(systemImage: Bool, bootSet: Bool) -> SlotRepairWork {
    var work = SlotRepairWork()
    work.systemImage = systemImage
    work.bootSet = bootSet
    return work
  }
}

@Suite struct RestoreTests {
  @Test func aSlotRepairRefusesIsRestoredFromItsTrainAndThenRepairs() throws {
    let recovery = RestoringDevice()
    try recovery.damageAFile(.b)
    #expect(recovery.device.repair(recovery.session, .b) == .refused(.session(.slotDamaged)))
    let bootSetBefore = recovery.device.contents.bootSets

    #expect(
      recovery.restore(.b)
        == .restored(
          slot: .b, rewrote: recovery.work(systemImage: true, bootSet: false),
          slotStateRebuilt: false))
    #expect(recovery.device.nextBoot() == .slot(.b))
    #expect(recovery.device.scrub(.b) == .intact)
    #expect(recovery.device.contents.bootSets == bootSetBefore)
    #expect(
      recovery.device.repair(recovery.session, .b) == .bootsNext(slot: .b, slotStateRebuilt: false))
  }

  @Test func aLostBootSetIsWrittenBackAndTheIntactVolumeIsLeftAlone() {
    let recovery = RestoringDevice()
    recovery.device.world.bootSets.stored[Slot.a.rawValue] = nil
    #expect(recovery.device.repair(recovery.session, .a) == .refused(.session(.signatureInvalid)))
    let volumeBefore = recovery.device.world.diskA.live

    #expect(
      recovery.restore(.a)
        == .restored(
          slot: .a, rewrote: recovery.work(systemImage: false, bootSet: true),
          slotStateRebuilt: false))
    #expect(recovery.device.world.diskA.live == volumeBefore)
    #expect(recovery.device.world.bootSets.stored[Slot.a.rawValue] == recovery.device.forA.bootSet)
    #expect(recovery.device.nextBoot() == .slot(.a))
  }

  @Test func aSlotThatHoldsItsTrainIsOnlyArmed() {
    let recovery = RestoringDevice()
    let before = recovery.device.contents
    #expect(
      recovery.restore(.b)
        == .restored(
          slot: .b, rewrote: recovery.work(systemImage: false, bootSet: false),
          slotStateRebuilt: false))
    #expect(recovery.device.contentsUnchanged(since: before))
    #expect(recovery.device.nextBoot() == .slot(.b))
  }

  @Test func withoutRepairEverythingIsWritten() throws {
    let recovery = RestoringDevice()
    try recovery.damageAFile(.b)
    recovery.device.world.bootSets.stored[Slot.b.rawValue] = [1, 2, 3]
    #expect(
      recovery.restore(.b, repair: false)
        == .restored(
          slot: .b, rewrote: recovery.work(systemImage: true, bootSet: true),
          slotStateRebuilt: false))
    #expect(recovery.device.scrub(.b) == .intact)
    #expect(recovery.device.world.bootSets.stored[Slot.b.rawValue] == recovery.device.forB.bootSet)
    #expect(recovery.device.nextBoot() == .slot(.b))
  }

  @Test func bothSlotsAreRestoredAndTheFirstStaysAsTheFallback() throws {
    let recovery = RestoringDevice()
    try recovery.damageAFile(.a)
    try recovery.damageAFile(.b)
    guard case .restored = recovery.restore(.a) else {
      Issue.record("slot A was not restored")
      return
    }
    // The staging memory still holds slot A's train.
    var forB = ModelTrainSource(recovery.train(.b))
    #expect(recovery.restore(.b, from: &forB) == .trainRefused(.wrongSlot))
    #expect(forB.reads == 0)
    recovery.download.restart()
    guard case .restored = recovery.restore(.b, from: &forB) else {
      Issue.record("slot B was not restored")
      return
    }
    var slots = recovery.device.world.slots
    var started: [ProtectedBootSelection] = []
    for _ in 0..<(2 * RecoverySession.initialTries + 1) {
      started.append(selectProtectedBootSlot(&slots, recoveryRequested: false))
    }
    #expect(started.first == .slot(.b))
    #expect(started.contains(.slot(.a)))
    #expect(started.last == .recovery)
  }

  @Test func aSourceThatStopsWritesNothingAndIsContinuedWithoutAskingTwice() throws {
    let recovery = RestoringDevice()
    try recovery.damageAFile(.b)
    let before = recovery.device.contents
    let slotsBefore = recovery.device.world.slots.configuration
    var source = ModelTrainSource(recovery.train(.b))
    var stops = 0
    var result = SlotRestoreResult.refused(.slotStateUncertain)
    // The source gives out every seven reads.
    while true {
      source.readsBeforeStop = 7
      result = recovery.restore(.b, from: &source)
      guard case .interrupted = result else { break }
      stops += 1
      #expect(recovery.device.contentsUnchanged(since: before))
      #expect(recovery.device.world.slots.configuration == slotsBefore)
      guard stops < 10_000 else { break }
    }
    #expect(stops > 3)
    #expect(
      result
        == .restored(
          slot: .b, rewrote: recovery.work(systemImage: true, bootSet: false),
          slotStateRebuilt: false))
    #expect(source.deliveredEachByteOnce)
    #expect(recovery.device.scrub(.b) == .intact)
  }

  @Test func bytesThatAreNotTheSignedTrainsNeverReachTheSlot() throws {
    let recovery = RestoringDevice()
    try recovery.damageAFile(.b)
    let before = recovery.device.contents
    let slotsBefore = recovery.device.world.slots.configuration

    var tampered = ModelTrainSource(recovery.train(.b))
    tampered.train.delta[tampered.train.delta.count / 2] ^= 0x01
    #expect(recovery.restore(.b, from: &tampered) == .trainRefused(.corrupt(.delta)))

    recovery.download.restart()
    var unsigned = ModelTrainSource(recovery.train(.b))
    unsigned.train.manifest[40] ^= 0x01
    #expect(recovery.restore(.b, from: &unsigned) == .trainRefused(.manifestSignature))

    recovery.download.restart()
    var other = ModelTrainSource(recovery.train(.a))
    #expect(recovery.restore(.b, from: &other) == .trainRefused(.wrongSlot))

    #expect(recovery.device.contentsUnchanged(since: before))
    #expect(recovery.device.world.slots.configuration == slotsBefore)
    #expect(recovery.device.nextBoot() == .recovery)

    // The source that has the train still restores the slot.
    recovery.download.restart()
    guard case .restored = recovery.restore(.b) else {
      Issue.record("the slot was not restored")
      return
    }
  }

  @Test func aTrainBelowTheRollbackFloorRestoresNothing() throws {
    let recovery = RestoringDevice()
    try recovery.damageAFile(.b)
    recovery.device.world.authority.floor = recovery.device.forB.decoded.securityVersion + 1
    let before = recovery.device.contents
    if case .restored = recovery.restore(.b) { Issue.record("a train below the floor was installed") }
    #expect(recovery.device.contentsUnchanged(since: before))
    #expect(recovery.device.nextBoot() == .recovery)
  }

  @Test func unreadableSlotStateIsRebuiltAroundTheRestoredSlot() throws {
    let recovery = RestoringDevice()
    try recovery.damageAFile(.b)
    recovery.device.world.slots.configuration = nil
    #expect(
      recovery.restore(.b)
        == .restored(
          slot: .b, rewrote: recovery.work(systemImage: true, bootSet: false),
          slotStateRebuilt: true))
    // Slot A was not looked at: it is out of the boot order.
    var slots = recovery.device.world.slots
    var started: [ProtectedBootSelection] = []
    for _ in 0..<(RecoverySession.initialTries + 1) {
      started.append(selectProtectedBootSlot(&slots, recoveryRequested: false))
    }
    #expect(started.first == .slot(.b))
    #expect(!started.contains(.slot(.a)))
    #expect(started.last == .recovery)
  }

  @Test func anIncompleteDownloadWritesNothingEvenToUnreadableSlotState() {
    let recovery = RestoringDevice()
    recovery.device.world.slots.configuration = nil
    var source = ModelTrainSource(recovery.train(.b))
    source.readsBeforeStop = 3
    guard case .interrupted = recovery.restore(.b, from: &source) else {
      Issue.record("the source did not stop")
      return
    }
    #expect(recovery.restoreFromDownload(.b) == .refused(.reinstall(.downloadIncomplete)))
    #expect(recovery.device.world.slots.writes == 0)
    #expect(recovery.device.world.slots.configuration == nil)
  }

  @Test func nothingIsFetchedOrRestoredDuringAnEraseAndRestoringEndsTheWaitForReinstall() throws {
    let recovery = RestoringDevice()
    var element = ModelEraseDevice()
    element.failing = (.removeCredential, 1)
    _ = Array("correct horse".utf8).withUnsafeBytes {
      eraseDevice(session: &recovery.session, credential: $0, device: &element)
    }
    #expect(recovery.session.pendingEraseStep != nil)
    let before = recovery.device.contents
    var source = ModelTrainSource(recovery.train(.b))
    #expect(recovery.restore(.b, from: &source) == .refused(.session(.busy)))
    #expect(source.reads == 0)
    #expect(recovery.device.contentsUnchanged(since: before))

    #expect(continueErase(session: &recovery.session, device: &element) == .erased)
    // Erased: repair in place waits until a slot holds a train again.
    #expect(recovery.device.repair(recovery.session, .a) == .refused(.session(.busy)))
    guard case .restored = recovery.restore(.b, from: &source) else {
      Issue.record("the slot was not restored after the erase")
      return
    }
    #expect(recovery.device.nextBoot() == .slot(.b))
    #expect(
      recovery.device.repair(recovery.session, .a) == .bootsNext(slot: .a, slotStateRebuilt: false))
  }
}
