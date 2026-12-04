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
      window: TrainWindow(first: train(26, 11, 1)), slot: .b, kernelChanged: false, firmwareChanged: false,
      tarbootChanged: false, securityVersion: 1, bootSetSize: m.bootSetSize,
      bootSetDigest: m.bootSetDigest, bootSetSignatureSize: m.bootSetSignatureSize,
      bootSetSignatureDigest: m.bootSetSignatureDigest, kernelDigest: m.kernelDigest,
      systemCallTable: m.systemCallTable, baseRoot: m.baseRoot, targetRoot: m.targetRoot,
      deltaSize: m.deltaSize, deltaDigest: m.deltaDigest)
    #expect(first == nil)
  }

  @Test func deltaCarriesExactlyTheSectorsTheTargetAddedInVolumeOrder() {
    let fixture = makeFixture()
    var next: UInt64?
    var differing = 0
    let complete = fixture.delta.withUnsafeBytes { raw -> Bool in
      let delta = SystemDelta(raw)!
      #expect(delta.baseRoot == fixture.baseRoot)
      #expect(delta.targetRoot == fixture.targetRoot)
      next = delta.extent.baseTail
      return delta.forEachSector { index, bytes in
        #expect(index == next)
        next = index + 1
        let start = Int(index) * 4096
        if Array(bytes) != Array(fixture.targetImage[start..<(start + 4096)]) { differing += 1 }
        return true
      }
    }
    #expect(complete)
    #expect(differing == 0)
    // Everything before the first sector is the base image, untouched.
    let shared = (fixture.delta.count - systemDeltaHeaderBytes) / 4096
    let first = Int(next!) - shared
    #expect(shared > 0)
    #expect(fixture.targetImage[8192..<(first * 4096)] == fixture.baseImage[8192..<(first * 4096)])
  }

  @Test func truncatedOrExtendedDeltasAreRejectedWhole() {
    let fixture = makeFixture()
    for length in stride(from: 0, to: fixture.delta.count, by: 509) {
      let parsed = fixture.delta[0..<length].withUnsafeBytes { SystemDelta($0) != nil }
      #expect(!parsed, "accepted a delta cut to \(length) bytes")
    }
    for extra in [1, 16, 4096] {
      let extended = fixture.delta + [UInt8](repeating: 0, count: extra)
      #expect(extended.withUnsafeBytes { SystemDelta($0) == nil })
    }
  }

  @Test func aDeltaThatCannotProduceItsRootIsRejectedBeforeItIsApplied() {
    let fixture = makeFixture()
    let extent = fixture.delta.withUnsafeBytes { SystemDelta($0)!.extent }
    // A changed head record no longer hashes to the signed root.
    var head = fixture.delta
    head[systemDeltaHeaderBytes + Int(extent.targetHead - extent.baseTail) * 4096 + 9] ^= 1
    #expect(head.withUnsafeBytes { SystemDelta($0) == nil })
    // Every header field is bound: a different field describes a different
    // delta or none, never the same one.
    for offset in 0..<systemDeltaHeaderBytes {
      var copy = fixture.delta
      copy[offset] ^= 1
      let parsed = copy.withUnsafeBytes { SystemDelta($0)?.extent }
      #expect(parsed != extent, "header byte \(offset) was ignored")
    }
  }

  @Test func theWriterRefusesExtentsAReaderWouldRefuse() {
    let fixture = makeFixture()
    let extent = fixture.delta.withUnsafeBytes { SystemDelta($0)!.extent }
    func writable(_ change: (inout SystemDeltaExtent) -> Void) -> Bool {
      var changed = extent
      change(&changed)
      var storage = [UInt8](repeating: 0, count: changed.byteCount ?? fixture.delta.count)
      return storage.withUnsafeMutableBytes { SystemDeltaWriter(output: $0, extent: changed) != nil }
    }
    #expect(writable { _ in })
    #expect(!writable { e in e.baseTail = 1 })
    // An existing snapshot cannot end at the formatted volume's tail, and
    // the formatted-volume form is exact rather than any empty-looking tail.
    #expect(!writable { e in e.baseTail = 2 })
    #expect(!writable { e in e.baseRoot = .zero })
    #expect(writable { e in e.baseRoot = .zero; e.baseTail = 2 })
    #expect(!writable { e in e.targetTail = e.baseTail })
    #expect(!writable { e in e.targetHead = e.baseTail - 1 })
    #expect(!writable { e in e.targetHead = e.targetTail })
    #expect(!writable { e in e.targetRoot = .zero })
    #expect(!writable { e in e.targetRoot = e.baseRoot })
    #expect(!writable { e in e.targetTail = .max })
    // A stream is finished only when every sector is in and it reads back.
    var storage = [UInt8](repeating: 0, count: fixture.delta.count)
    storage.withUnsafeMutableBytes { output in
      var writer = SystemDeltaWriter(output: output, extent: extent)!
      #expect(!writer.finish())
      fixture.delta.withUnsafeBytes { raw in
        _ = SystemDelta(raw)!.forEachSector { _, bytes in writer.append(bytes) }
      }
      #expect(writer.finish())
      let more = writer.append(UnsafeRawBufferPointer(rebasing: output[0..<4096]))
      #expect(!more)
    }
    #expect(storage == fixture.delta)
  }
}

@Suite struct InstallTests {
  @Test func installingATrainBuildsTheSignedSnapshotInTheInactiveSlotAndArmsIt() {
    let fixture = makeFixture()
    let world = InstallWorld(fixture)
    #expect(world.install(fixture) == .installed(slot: .b, path: .softReboot))
    #expect(world.root(of: .b) == fixture.targetRoot)
    #expect(world.diskB.stable == fixture.targetImage.replacingAnchors(of: world.diskB.stable))
    #expect(world.diskA.live == fixture.baseImage)
    #expect(world.bootSets.stored[BootSlot.b.rawValue] == fixture.bootSet)
    #expect(world.bootSets.signatures[BootSlot.b.rawValue] == fixture.bootSetSignature)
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
    fixture.retarget(.a)
    let world = InstallWorld(fixture)
    world.slots.configuration = ProtectedSlotConfiguration(
      active: 1, a: SlotState(tries: 0, confirmed: false),
      b: SlotState(tries: 3, confirmed: true), recoveryRequested: false)
    #expect(world.install(fixture) == .installed(slot: .a, path: .softReboot))
    #expect(world.root(of: .a) == fixture.targetRoot)
    #expect(world.diskB.live == fixture.baseImage)
    #expect(world.bootSets.stored[BootSlot.b.rawValue] == nil)
  }

  func refusal(
    _ change: (inout TrainFixture, InstallWorld) -> Void
  ) -> (TrainInstallResult, InstallWorld) {
    var fixture = makeFixture()
    let world = InstallWorld(fixture)
    change(&fixture, world)
    let result = world.install(fixture)
    return (result, world)
  }

  @Test func nothingIsTouchedWhenVerificationFails() {
    let cases: [(TrainInstallRefusal, (inout TrainFixture, InstallWorld) -> Void)] = [
      (.manifestSignature, { f, _ in f.signature[3] ^= 1 }),
      (.manifestSignature, { f, _ in f.manifest[40] ^= 1 }),
      (.manifestMalformed, { f, _ in f.manifest.append(0) }),
      (
        .manifestMalformed,
        { f, _ in
          f.manifest[440] = 1
          f.signature = ModelAuthority.sign(f.manifest)
        }
      ),
      (.trainNotNewer, { f, _ in f.running.train = f.decoded.train }),
      (.trainNotNewer, { f, _ in f.running.train = train(40, 1, 1) }),
      (.bootSetCorrupt, { f, _ in f.bootSet[100] ^= 0x80 }),
      (.bootSetCorrupt, { f, _ in f.bootSet.append(0) }),
      (.bootSetCorrupt, { f, _ in f.bootSetSignature[3] ^= 1 }),
      (.bootSetCorrupt, { f, _ in f.bootSetSignature.removeLast() }),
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
        // A signature the train names, over some other archive.
        .bootSetSignature,
        { f, _ in
          f.bootSetSignature = ModelAuthority.signBootSet([1, 2, 3])
          let s = f.bootSetSignature
          f.remanifest { $0.bootSetSignatureDigest = digest(s) }
        }
      ),
      (
        .bootSetMismatch,
        { f, _ in f.remanifest { $0.securityVersion += 1 } }
      ),
      // The train as published for the slot this system is running from:
      // `tarboot` would refuse its boot set in the other slot.
      (.wrongSlot, { f, _ in f.retarget(.a) }),
      (
        // A manifest for the right slot naming a boot set signed for the other.
        .bootSetMismatch,
        { f, _ in
          f.bootSet[40] = BootSlot.a.rawValue
          f.resignBootSet()
        }
      ),
      (
        .bootSetMismatch,
        { f, _ in
          f.bootSet = ModelAuthority.bootSet(
            securityVersion: 7, systemRoot: digest("another system"), body: [1, 2, 3])
          f.resignBootSet()
        }
      ),
      (
        .deltaMalformed,
        { f, _ in
          var d = f.delta
          d[d.count - 4096 + 77] ^= 1  // the head record
          f.redelta(d)
        }
      ),
      (.deltaMismatch, { f, _ in f.remanifest { $0.baseRoot = digest("unrelated") } }),
      (.slotStateUnreadable, { _, w in w.slots.configuration = nil }),
      (.updatePending, { _, w in w.slots.configuration!.active = 1 }),
      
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
    let world = InstallWorld(fixture)
    let old = RequiredDriver(identifier: 77, api: .first)
    world.drivers.drivers = [RequiredDriver(identifier: 1, api: trains[2].driverAPI), old]
    #expect(world.install(fixture) == .refused(.driverBlocks(old)))
    #expect(world.untouched)
    world.drivers.drivers.removeLast()
    #expect(world.install(fixture) == .installed(slot: .b, path: .softReboot))
  }

  @Test func aFailureWhileBuildingTheSnapshotLeavesTheSlotUnarmed() {
    /// The slot still holds the running train's image and nothing selects it.
    func unarmed(_ world: InstallWorld) -> Bool {
      if world.diskB.dead { world.diskB = world.diskB.afterPowerCut(cacheSurvived: true, tear: true) }
      return world.root(of: .b) == makeFixture().baseRoot && world.bootSets.stored.isEmpty
        && world.slots.writes == 0 && world.diskA.live == world.baseImage
    }
    let (apply, afterApply) = refusal { _, w in w.diskB.operationsBeforeCut = 2 }
    #expect(apply == .refused(.deltaApplyFailed))
    #expect(unarmed(afterApply))

    // The media did not keep what was written: the head no longer hashes to
    // the signed root, so it is never published.
    let (root, afterRoot) = refusal { f, w in
      w.diskB.corruptsSector = f.delta.withUnsafeBytes { SystemDelta($0)!.extent.targetHead }
    }
    #expect(root == .refused(.snapshotRootMismatch))
    #expect(unarmed(afterRoot))

    let (publish, afterPublish) = refusal { f, w in
      // Every sector and the flush succeed; the anchor write does not.
      w.diskB.operationsBeforeCut = (f.delta.count - systemDeltaHeaderBytes) / 4096 + 1
    }
    #expect(publish == .refused(.snapshotPublishFailed))
    #expect(afterPublish.bootSets.stored.isEmpty && afterPublish.slots.writes == 0)

    let (write, afterWrite) = refusal { _, w in w.bootSets.failWrite = true }
    #expect(write == .refused(.bootSetWriteFailed))
    #expect(afterWrite.slots.writes == 0)

    let (readBack, afterReadBack) = refusal { _, w in w.bootSets.corruptOnWrite = true }
    #expect(readBack == .refused(.bootSetWriteFailed))
    let (signatureBack, afterSignatureBack) = refusal { _, w in
      w.bootSets.corruptSignatureOnWrite = true
    }
    #expect(signatureBack == .refused(.bootSetWriteFailed))
    #expect(afterSignatureBack.slots.writes == 0)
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

  @Test func anUnchangedKernelActivatesLiveFromItsExactKernelAndTable() {
    let f = makeFixture(kernelChanged: false)
    #expect(updatePath(manifest: f.decoded, running: f.running) == .liveActivation)

    // Two trains behind the train can still be running exactly this
    // kernel and table; their digests, not the train label's place in the
    // chain, decide that. The update then has no kernel to replace.
    var skipped = f.running
    skipped.train = trainSequence(3)[0]
    #expect(updatePath(manifest: f.decoded, running: skipped) == .liveActivation)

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
    f.running.kernelTrain = all[8]
    #expect(updatePath(manifest: f.decoded, running: f.running) == .softReboot)
    f.running.train = all[7]
    f.running.kernelTrain = all[7]
    #expect(updatePath(manifest: f.decoded, running: f.running) == .fullReboot)
    f.running.train = all[58]
    f.running.kernelTrain = all[58]
    f.running.softRebootAvailable = false
    #expect(updatePath(manifest: f.decoded, running: f.running) == .fullReboot)
  }
}
