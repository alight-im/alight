import TarwinBoot
import TarwinUpdate
import Testing

@Suite struct ManifestAndDeltaTests {
  @Test func manifestRoundTripsThroughItsEncoding() {
    let fixture = makeFixture(trains: trainSequence(52), kernelChanged: false)
    let decoded = fixture.manifest.withUnsafeBytes { TrainManifest(decoding: $0) }!
    var again = [UInt8](repeating: 0xff, count: trainManifestBytes)
    #expect(again.withUnsafeMutableBytes { decoded.encode(into: $0) })
    #expect(again == fixture.manifest)
    #expect(decoded.train == trainSequence(52)[51])
    #expect(decoded.previousTrain == trainSequence(52)[50])
    #expect(decoded.targetRoot == fixture.targetRoot)
    #expect(!decoded.kernelChanged)
    var short = [UInt8](repeating: 0, count: trainManifestBytes - 1)
    #expect(!short.withUnsafeMutableBytes { decoded.encode(into: $0) })
  }

  @Test func everySingleBitFlipOfAManifestIsRejectedOrChangesWhatItSays() {
    // No bit of the record is ignored: a flip either fails decoding or
    // re-encodes to the flipped bytes (so the signature covers real content).
    let fixture = makeFixture()
    for index in 0..<trainManifestBytes {
      for bit in [0, 3, 7] {
        var copy = fixture.manifest
        copy[index] ^= UInt8(1) << UInt8(bit)
        guard let decoded = copy.withUnsafeBytes({ TrainManifest(decoding: $0) }) else { continue }
        var again = [UInt8](repeating: 0, count: trainManifestBytes)
        #expect(again.withUnsafeMutableBytes { decoded.encode(into: $0) })
        #expect(again == copy, "byte \(index) bit \(bit) was ignored")
      }
    }
  }

  @Test func aFirstTrainCannotClaimAnUnchangedKernel() {
    let fixture = makeFixture()
    let m = fixture.decoded
    let first = TrainManifest(
      window: TrainWindow(first: train(26, 11, 1)), kernelChanged: false, firmwareChanged: false,
      tarbootChanged: false, securityVersion: 1, bootSetSize: m.bootSetSize,
      bootSetDigest: m.bootSetDigest, kernelDigest: m.kernelDigest,
      systemCallTable: m.systemCallTable, baseRoot: m.baseRoot, targetRoot: m.targetRoot,
      deltaSize: m.deltaSize, deltaDigest: m.deltaDigest)
    #expect(first == nil)
  }

  @Test func deltaYieldsItsOperationsInOrder() {
    let fixture = makeFixture()
    var seen: [String] = []
    let complete = fixture.delta.withUnsafeBytes { raw -> Bool in
      let delta = SystemDelta(raw)!
      #expect(delta.baseRoot == rootDigest(fixture.baseTree))
      #expect(delta.targetRoot == fixture.targetRoot)
      return delta.forEachOperation {
        seen.append("\($0.kind.rawValue) " + String(decoding: $0.path, as: UTF8.self))
        return true
      }
    }
    #expect(complete)
    #expect(seen == ["2 bin/init", "4 lib/old.so", "1 share", "2 share/empty", "3 etc/zone"])
  }

  @Test func truncatedOrExtendedDeltasAreRejectedWhole() {
    let fixture = makeFixture()
    for length in 0..<fixture.delta.count {
      let parsed = fixture.delta[0..<length].withUnsafeBytes { SystemDelta($0) != nil }
      #expect(!parsed, "accepted a delta cut to \(length) bytes")
    }
    let extended = fixture.delta + [UInt8](repeating: 0, count: 16)
    #expect(extended.withUnsafeBytes { SystemDelta($0) == nil })
  }

  @Test func deltaPathsFollowTRFSNameRules() {
    let base = digest("base")
    let target = digest("target")
    func accepted(_ path: [UInt8], kind: SystemDeltaKind = .makeDirectory, payload: [UInt8] = [])
      -> Bool
    {
      var storage = [UInt8](repeating: 0, count: 16384)
      return storage.withUnsafeMutableBytes { output in
        var writer = SystemDeltaWriter(output: output, baseRoot: base, targetRoot: target)!
        return path.withUnsafeBytes { p in
          payload.withUnsafeBytes { writer.append(kind, path: p, payload: $0) }
        }
      }
    }
    #expect(accepted(Array("a/b.c/..d".utf8)))
    #expect(accepted([UInt8](repeating: 0x61, count: 255)))
    for bad in ["", "/a", "a/", "a//b", ".", "..", "a/./b", "a/../b", "a\u{1}b"] {
      #expect(!accepted(Array(bad.utf8)), "\(bad)")
    }
    #expect(!accepted([UInt8](repeating: 0x61, count: 256)))
    #expect(!accepted(Array("a".utf8), kind: .remove, payload: [1]))
    #expect(!accepted(Array("a".utf8), kind: .putLink))
    #expect(accepted(Array("a".utf8), kind: .putLink, payload: [0x62]))
    #expect(!accepted(Array("a".utf8), kind: .putLink, payload: [UInt8](repeating: 0x62, count: 4097)))
  }

  @Test func aDeltaWithAnInvalidPathIsRejectedByTheReader() {
    // Hand-encode what the writer refuses, so the reader's own check is exercised.
    let fixture = makeFixture()
    var copy = fixture.delta
    let marker = Array("share/empty".utf8)
    let at = (0..<(copy.count - marker.count)).first { Array(copy[$0..<($0 + marker.count)]) == marker }!
    copy[at + 5] = 0x2f  // "share//mpty"... an empty component
    copy[at + 6] = 0x2f
    #expect(copy.withUnsafeBytes { SystemDelta($0) == nil })
  }
}

@Suite struct InstallTests {
  @Test func installingATrainBuildsTheSignedSnapshotInTheInactiveSlotAndArmsIt() {
    let fixture = makeFixture()
    var world = InstallWorld(fixture)
    #expect(world.install(fixture) == .installed(slot: .b, path: .softReboot))
    #expect(world.snapshots.slotRoots[BootSlot.b.rawValue] == fixture.targetRoot)
    #expect(world.snapshots.retained.contains(fixture.targetTree))
    #expect(world.snapshots.retained.contains(fixture.baseTree))
    #expect(world.bootSets.stored[BootSlot.b.rawValue] == fixture.bootSet)
    #expect(world.bootSets.stored[BootSlot.a.rawValue] == nil)

    // §6.5: the slot boots next, unconfirmed, and the running slot is the fallback.
    var slots = world.slots
    let running = world.slots.configuration!.a
    #expect(selectProtectedBootSlot(&slots, recoveryRequested: false) == .slot(.b))
    #expect(slots.configuration!.a == running)
    #expect(!slots.configuration!.b.confirmed)
  }

  @Test func installTargetsWhicheverSlotIsNotRunning() {
    var fixture = makeFixture()
    fixture.running.slot = .b
    var world = InstallWorld(fixture)
    world.slots.configuration = ProtectedSlotConfiguration(
      active: 1, a: SlotState(tries: 0, confirmed: false),
      b: SlotState(tries: 3, confirmed: true), recoveryRequested: false)
    #expect(world.install(fixture) == .installed(slot: .a, path: .softReboot))
    #expect(world.snapshots.slotRoots[BootSlot.a.rawValue] == fixture.targetRoot)
    #expect(world.bootSets.stored[BootSlot.b.rawValue] == nil)
  }

  func refusal(
    _ change: (inout TrainFixture, inout InstallWorld) -> Void
  ) -> (TrainInstallResult, InstallWorld) {
    var fixture = makeFixture()
    var world = InstallWorld(fixture)
    change(&fixture, &world)
    let result = world.install(fixture)
    return (result, world)
  }

  @Test func nothingIsTouchedWhenVerificationFails() {
    let cases: [(TrainInstallRefusal, (inout TrainFixture, inout InstallWorld) -> Void)] = [
      (.manifestSignature, { f, _ in f.signature[3] ^= 1 }),
      (.manifestSignature, { f, _ in f.manifest[40] ^= 1 }),
      (.manifestMalformed, { f, _ in f.manifest.append(0) }),
      (
        .manifestMalformed,
        { f, _ in
          f.manifest[400] = 1
          f.signature = ModelAuthority.sign(f.manifest)
        }
      ),
      (.trainNotNewer, { f, _ in f.running.train = f.decoded.train }),
      (.trainNotNewer, { f, _ in f.running.train = train(40, 1, 1) }),
      (.bootSetCorrupt, { f, _ in f.bootSet[100] ^= 0x80 }),
      (.bootSetCorrupt, { f, _ in f.bootSet.append(0) }),
      (.bootSetRollback, { _, w in w.authority.floor = 8 }),
      (.deltaCorrupt, { f, _ in f.delta[f.delta.count - 9] ^= 1 }),
      (
        .bootSetSignature,
        { f, _ in
          f.bootSet[f.bootSet.count - 1] ^= 1
          let b = f.bootSet
          f.remanifest { $0.bootSetDigest = digest(b) }
        }
      ),
      (
        .bootSetMismatch,
        { f, _ in f.remanifest { $0.securityVersion += 1 } }
      ),
      (
        .bootSetMismatch,
        { f, _ in
          f.bootSet = ModelAuthority.bootSet(
            securityVersion: 7, systemRoot: digest("another system"), body: [1, 2, 3])
          let b = f.bootSet
          f.remanifest {
            $0.bootSetDigest = digest(b)
            $0.bootSetSize = UInt64(b.count)
          }
        }
      ),
      (
        .deltaMalformed,
        { f, _ in
          f.delta[80] = 9
          let d = f.delta
          f.remanifest { $0.deltaDigest = digest(d) }
        }
      ),
      (
        .deltaMismatch,
        { f, _ in
          f.delta = encodeDelta(
            base: digest("unrelated"), target: f.targetRoot,
            steps: [DeltaStep(kind: .makeDirectory, path: "x")])
          let d = f.delta
          f.remanifest {
            $0.deltaDigest = digest(d)
            $0.deltaSize = UInt64(d.count)
          }
        }
      ),
      (.slotStateUnreadable, { _, w in w.slots.configuration = nil }),
      (.updatePending, { _, w in w.slots.configuration!.active = 1 }),
      (.baseSnapshotMissing, { _, w in w.snapshots.retained = [] }),
    ]
    for (index, (expected, change)) in cases.enumerated() {
      let (result, world) = refusal(change)
      #expect(result == .refused(expected), "case \(index)")
      #expect(world.untouched, "case \(index) changed the system")
    }
  }

  @Test func rollbackAndSignatureRefusalsCarryTheirBootDiagnostics() {
    let (rollback, _) = refusal { _, w in w.authority.floor = 100 }
    let (signature, _) = refusal { f, _ in
      f.bootSet[50] ^= 1
      let b = f.bootSet
      f.remanifest { $0.bootSetDigest = digest(b) }
    }
    guard case .refused(let first) = rollback, case .refused(let second) = signature else {
      Issue.record("expected refusals")
      return
    }
    // The same numbers TarwinBoot's selection reports for B0002 and B0001.
    #expect(first.bootDiagnostic == bootSetError(true, version: 1, floor: 2))
    #expect(second.bootDiagnostic == bootSetError(false, version: 1, floor: 0))
    #expect(TrainInstallRefusal.deltaCorrupt.bootDiagnostic == 0)
  }

  @Test func aTrainWhoseDriverWindowExcludesARequiredDriverNamesThatDriver() {
    let trains = Array(trainSequence(52).suffix(3))  // well past twelve months from 26.11
    var fixture = makeFixture(trains: trains)
    fixture.running.train = trains[1]
    var world = InstallWorld(fixture)
    let old = RequiredDriver(identifier: 77, api: .first)
    world.drivers.drivers = [RequiredDriver(identifier: 1, api: trains[2].driverAPI), old]
    #expect(world.install(fixture) == .refused(.driverBlocks(old)))
    #expect(world.untouched)
    world.drivers.drivers.removeLast()
    #expect(world.install(fixture) == .installed(slot: .b, path: .softReboot))
  }

  @Test func aFailureWhileBuildingTheSnapshotLeavesTheSlotUnarmed() {
    let (apply, afterApply) = refusal { _, w in w.snapshots.failApplyAfter = 2 }
    #expect(apply == .refused(.deltaApplyFailed))
    #expect(afterApply.untouched && afterApply.snapshots.discards == 1)

    // TRFS built something other than what the train signed.
    let (root, afterRoot) = refusal { f, w in
      w.snapshots.retained = [f.baseTree.merging(["stray": .directory]) { a, _ in a }]
      let base = rootDigest(w.snapshots.retained[0])
      let target = f.targetRoot
      f.delta = encodeDelta(
        base: base, target: target, steps: [DeltaStep(kind: .makeDirectory, path: "share")])
      let d = f.delta
      f.remanifest {
        $0.baseRoot = base
        $0.deltaDigest = digest(d)
        $0.deltaSize = UInt64(d.count)
      }
    }
    #expect(root == .refused(.snapshotRootMismatch))
    #expect(afterRoot.untouched && afterRoot.snapshots.discards == 1)

    let (publish, afterPublish) = refusal { _, w in w.snapshots.failPublish = true }
    #expect(publish == .refused(.snapshotPublishFailed))
    #expect(afterPublish.untouched)

    let (write, afterWrite) = refusal { _, w in w.bootSets.failWrite = true }
    #expect(write == .refused(.bootSetWriteFailed))
    #expect(afterWrite.slots.writes == 0)

    let (readBack, afterReadBack) = refusal { _, w in w.bootSets.corruptOnWrite = true }
    #expect(readBack == .refused(.bootSetWriteFailed))
    #expect(afterReadBack.slots.writes == 0)

    let (arm, afterArm) = refusal { _, w in w.slots.failWrites = true }
    #expect(arm == .refused(.slotArmUncertain))
    #expect(afterArm.slots.configuration == bootedFromA().configuration)
  }
}

@Suite struct UpdatePathTests {
  @Test func firmwareOrTarbootChangesAlwaysRebootThroughFirmware() {
    for (firmware, tarboot) in [(true, false), (false, true), (true, true)] {
      for kernel in [true, false] {
        let f = makeFixture(
          kernelChanged: kernel, firmwareChanged: firmware, tarbootChanged: tarboot)
        #expect(updatePath(manifest: f.decoded, running: f.running) == .fullReboot)
      }
    }
  }

  @Test func anUnchangedKernelActivatesLiveOnlyFromThePreviousTrainsExactKernel() {
    let f = makeFixture(kernelChanged: false)
    #expect(updatePath(manifest: f.decoded, running: f.running) == .liveActivation)

    // Two trains behind: "unchanged from the previous train" says nothing about this kernel.
    var skipped = f.running
    skipped.train = trainSequence(3)[0]
    #expect(updatePath(manifest: f.decoded, running: skipped) == .softReboot)

    var otherKernel = f.running
    otherKernel.kernelDigest = digest("a debug kernel")
    #expect(updatePath(manifest: f.decoded, running: otherKernel) == .softReboot)

    var otherTable = f.running
    otherTable.systemCallTable = digest("another table")
    #expect(updatePath(manifest: f.decoded, running: otherTable) == .softReboot)
  }

  @Test func softRebootNeedsTheNewKernelToAcceptTheRunningTrainsBootBlock() {
    let all = trainSequence(60)
    var f = makeFixture(trains: Array(all[8..<60]))
    #expect(updatePath(manifest: f.decoded, running: f.running) == .softReboot)
    f.running.train = all[8]
    #expect(updatePath(manifest: f.decoded, running: f.running) == .softReboot)
    f.running.train = all[7]
    #expect(updatePath(manifest: f.decoded, running: f.running) == .fullReboot)
    f.running.train = all[58]
    f.running.softRebootAvailable = false
    #expect(updatePath(manifest: f.decoded, running: f.running) == .fullReboot)
  }
}
