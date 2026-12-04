import TarwinBoot
import TarwinPanic
import TarwinUpdate

// Tarwin §30.3: "The recovery boot set (section 6.5) can repair or reinstall
// both slots." `repairSlot` and `restoreSlot` each put one slot right. This
// is the recovery of the device: both slots, in an order that leaves the
// slot it booted from last as the one to boot and the other as its fallback,
// each repaired in place when it holds what its boot set signs and restored
// from its train when it does not.

/// Where recovery gets the train published for a slot: a volume it carries
/// (`EspTrainSource` per slot), a network source, or nothing at all.
public protocol SlotTrainSource {
  /// `TrainTransport.read` for the train published for `slot`: bytes of
  /// `artifact` from `offset`, zero when the artifact ends there (or there
  /// is no train for the slot), nil when the transfer was interrupted and
  /// may be tried again.
  mutating func read(
    _ artifact: TrainArtifact, for slot: TarwinBoot.BootSlot, at offset: UInt64,
    into buffer: UnsafeMutableRawBufferPointer
  ) -> Int?
}

/// Why a slot was left as recovery found it.
public struct SlotUnrecovered: Equatable, Sendable {
  /// Why repair in place refused it.
  public let repair: SlotRecoveryRefusal
  /// Why its train did not restore it.
  public let restore: SlotRestoreFailure
}

public enum SlotRestoreFailure: Equatable, Sendable {
  /// The source had no train for the slot and device, or not a whole one.
  case train(TrainDownloadRefusal)
  case refused(SlotRecoveryRefusal)
}

public enum SlotRecoveryOutcome: Equatable, Sendable {
  /// The slot held what its boot set signs. Only slot state was written.
  case repaired
  /// The slot was put right from its train; `rewrote` says what was written.
  case restored(rewrote: SlotRepairWork)
  case unrecovered(SlotUnrecovered)

  public var bootable: Bool {
    if case .unrecovered = self { return false }
    return true
  }
}

/// A recovery of both slots, which a source that stops may cut into several
/// calls. Holds what has been decided so no slot is read twice.
public struct DeviceRecovery: Equatable, Sendable {
  /// The outcome for each slot, once it has one.
  public private(set) var a: SlotRecoveryOutcome?
  public private(set) var b: SlotRecoveryOutcome?
  /// The slot recovered last, which is the one to boot when it recovers.
  var preferred: TarwinBoot.BootSlot?
  /// The slot whose train is being fetched, and why repair refused it.
  var fetching: TarwinBoot.BootSlot?
  var repairRefusal: SlotRecoveryRefusal?
  var slotStateRebuilt = false

  public init() {}

  public func outcome(_ slot: TarwinBoot.BootSlot) -> SlotRecoveryOutcome? {
    slot == .a ? a : b
  }

  mutating func settle(_ slot: TarwinBoot.BootSlot, _ outcome: SlotRecoveryOutcome) {
    if slot == .a { a = outcome } else { b = outcome }
    fetching = nil
    repairRefusal = nil
  }
}

public enum DeviceRecoveryResult: Equatable, Sendable {
  /// Both slots have an outcome. `bootsNext` is the slot `tarboot` selects
  /// next, nil when neither slot could be recovered and the device still
  /// boots recovery. `slotStateRebuilt` is set when protected slot state was
  /// unreadable or malformed and was written anew.
  case finished(
    a: SlotRecoveryOutcome, b: SlotRecoveryOutcome, bootsNext: TarwinBoot.BootSlot?,
    slotStateRebuilt: Bool)
  /// The source of `slot`'s train stopped. Nothing was written to that
  /// slot; the same call with the same `recovery` and `download` continues
  /// from `offset` and does not look again at a slot that has its outcome.
  case interrupted(slot: TarwinBoot.BootSlot, TrainArtifact, offset: UInt64)
  /// An erase is unfinished: nothing was read or written.
  case refused(RecoveryRefusal)
}

/// One slot's train out of a `SlotTrainSource`.
private struct OneSlotTransport<S: SlotTrainSource>: TrainTransport {
  var source: S
  let slot: TarwinBoot.BootSlot
  /// The edition asked for is the whole system image. A `SlotTrainSource`
  /// holds a slot's train in that edition only: recovery asks for no other
  /// (`TrainDownload.advance(transport:authority:restoring:chunk:)`), and a
  /// delta edition is one this source does not publish.
  var whole = true

  mutating func ask(for edition: TrainEdition) { whole = edition == .wholeImage }

  // Invariant: the train source is asked only inside the artifact and staging buffer bounds it reported.
  mutating func read(
    _ artifact: TrainArtifact, at offset: UInt64, into buffer: UnsafeMutableRawBufferPointer
  ) -> Int? {
    // An edition that is not published has a manifest that ends at offset
    // zero; the boot set's objects are the same in every edition.
    if !whole, artifact != .bootSet, artifact != .bootSetSignature { return 0 }
    return unsafe source.read(artifact, for: slot, at: offset, into: buffer)
  }
}

/// Recover both slots (§30.3).
///
/// The slot protected slot state names active is recovered last, so it ends
/// as the slot to boot with the other as its fallback; when that state
/// cannot be read, slot A is. A slot that fails leaves the other's recovery
/// standing: the device boots whichever slot recovered, and recovery again
/// only when neither did.
///
/// Each slot is first repaired in place (`repairSlot`), which writes nothing
/// but slot state. A slot repair refuses is restored from the train `trains`
/// has for it (`restoreSlot`), keeping what the slot already holds of that
/// train and writing the rest; `download` is the staging memory, used for
/// one slot's train at a time, and `chunk` the most bytes asked of the
/// source at once. After an erase no slot is repaired in place until one
/// holds a train again, so the first slot is restored and the second, if it
/// is intact, only repaired.
///
/// Nothing is done in the middle of an erase. Repair that cannot write slot
/// state ends the slot there: a restoration would build on the same store.
public func recoverSlots<
  T: SlotTrainSource, A: TrainAuthority, D: RequiredDriverInventory, I: SlotSystemInspector,
  S: SystemVolumeInspector, B: BootSetStore, P: ProtectedSlotStore
>(
  _ recovery: inout DeviceRecovery, session: inout RecoverySession,
  trains: inout T, download: inout TrainDownload, chunk: Int,
  authority: A, drivers: D, images: inout I, snapshots: inout S, bootSets: inout B,
  slots: inout P
) -> DeviceRecoveryResult {
  guard session.pendingEraseStep == nil else { return .refused(.busy) }
  let last: TarwinBoot.BootSlot
  if let decided = recovery.preferred {
    last = decided
  } else {
    last = wellFormed(slots.read()).flatMap { TarwinBoot.BootSlot(rawValue: $0.active) } ?? .a
    recovery.preferred = last
  }

  for turn in 0..<2 {
    let slot = turn == 0 ? otherSlot(last) : last
    guard recovery.outcome(slot) == nil else { continue }
    if recovery.fetching != slot {
      switch repairSlot(
        session: session, slot: slot, authority: authority, images: &images,
        bootSets: &bootSets, slots: &slots)
      {
      case .bootsNext(_, let rebuilt):
        recovery.slotStateRebuilt = recovery.slotStateRebuilt || rebuilt
        recovery.settle(slot, .repaired)
        continue
      case .refused(.slotStateUncertain):
        recovery.settle(
          slot,
          .unrecovered(
            SlotUnrecovered(repair: .slotStateUncertain, restore: .refused(.slotStateUncertain))))
        continue
      case .refused(let refusal):
        recovery.repairRefusal = refusal
      }
      // The staging memory may hold the other slot's train, or one a source
      // was refused for.
      download.restart()
      recovery.fetching = slot
    }
    let repairRefusal = recovery.repairRefusal ?? .session(.slotDamaged)

    var transport = OneSlotTransport(source: trains, slot: slot)
    let restored = restoreSlot(
      session: &session, slot: slot, fetching: &transport, into: &download, chunk: chunk,
      repair: true, authority: authority, drivers: drivers, snapshots: &snapshots,
      bootSets: &bootSets, slots: &slots)
    trains = transport.source
    switch restored {
    case .interrupted(let artifact, let offset):
      return .interrupted(slot: slot, artifact, offset: offset)
    case .restored(_, let rewrote, let rebuilt):
      recovery.slotStateRebuilt = recovery.slotStateRebuilt || rebuilt
      recovery.settle(slot, .restored(rewrote: rewrote))
    case .trainRefused(let refusal):
      recovery.settle(
        slot, .unrecovered(SlotUnrecovered(repair: repairRefusal, restore: .train(refusal))))
    case .refused(let refusal):
      recovery.settle(
        slot, .unrecovered(SlotUnrecovered(repair: repairRefusal, restore: .refused(refusal))))
    }
  }

  guard let a = recovery.a, let b = recovery.b else { return .refused(.busy) }
  let next: TarwinBoot.BootSlot?
  if recovery.outcome(last)?.bootable == true {
    next = last
  } else if recovery.outcome(otherSlot(last))?.bootable == true {
    next = otherSlot(last)
  } else {
    next = nil
  }
  return .finished(a: a, b: b, bootsNext: next, slotStateRebuilt: recovery.slotStateRebuilt)
}
