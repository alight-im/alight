import TarwinArchRv64
import Testing

private func corruptedSnapshot(
  _ state: RvIMSICFileState, word: Int, value: UInt64
) -> InlineArray<68, UInt64> {
  var words = state.snapshot.words
  words[word] = value
  return words
}

@Test func imsicFileAdmissionUsesWholeBitmapWordEndpoints() throws {
  #expect(RvIMSICFileState(lastIdentity: 0) == nil)
  #expect(RvIMSICFileState(lastIdentity: 62) == nil)
  #expect(RvIMSICFileState(lastIdentity: 64) == nil)
  #expect(RvIMSICFileState(lastIdentity: 2048) == nil)
  #expect(RvIMSICFileState(lastIdentity: 63) != nil)
  #expect(RvIMSICFileState(lastIdentity: 2047) != nil)

  // Every implementable endpoint admits its first and last identity and
  // rejects both reserved zero and the first unimplemented identity.
  var last: UInt16 = 63
  while last <= 2047 {
    let file = try #require(RvIMSICFileState(lastIdentity: last))
    #expect(file.isPending(1) == false)
    #expect(file.isPending(last) == false)
    #expect(file.isPending(0) == nil)
    #expect(file.isPending(last + 1) == nil)
    if last == 2047 { break }
    last += 64
  }
}

@Test func imsicPostingCoalescesAndPrioritySelectsLowestEnabledIdentity() throws {
  var file = try #require(RvIMSICFileState(lastIdentity: 2047))
  #expect({ file.post(65) }())
  #expect({ file.post(9) }())
  #expect({ file.post(65) }())
  #expect(file.isPending(65) == true)
  #expect(file.selectedIdentity() == 0)

  #expect({ file.setEnabled(65, true) }())
  #expect(file.selectedIdentity() == 65)
  #expect({ file.setEnabled(9, true) }())
  #expect(file.selectedIdentity() == 9)
  #expect(file.topei() == (UInt64(9) << 16) | 9)
  #expect(RvIMSIC.topeiIdentity(file.topei()) == 9)

  #expect({ file.claim() == 9 }())
  #expect(file.isPending(9) == false)
  #expect(file.selectedIdentity() == 65)
  #expect({ file.claimTopei() == (UInt64(65) << 16) | 65 }())
  #expect(file.selectedIdentity() == 0)
}

@Test func imsicThresholdIsExactAndDeliveryGatesOnlyTheLine() throws {
  var file = try #require(RvIMSICFileState(lastIdentity: 2047))
  for identity: UInt16 in [1, 5, 2047] {
    #expect({ file.post(identity) }())
    #expect({ file.setEnabled(identity, true) }())
  }

  #expect({ file.setThreshold(5) }())
  #expect(file.selectedIdentity() == 1)
  #expect({ file.claim() == 1 }())
  #expect(file.selectedIdentity() == 0)
  #expect({ file.setThreshold(6) }())
  #expect(file.selectedIdentity() == 5)
  #expect(!file.lineAsserted)
  file.setDeliveryEnabled(true)
  #expect(file.lineAsserted)

  // Reading TOPEI has no side effect; writing with a zero mask also does not
  // claim. A nonzero write mask performs the architectural claim transition.
  let before = file.topei()
  #expect({ file.writeTopei(mask: 0) == before }())
  #expect(file.isPending(5) == true)
  #expect({ file.writeTopei(mask: 1) == before }())
  #expect(file.isPending(5) == false)

  #expect({ !file.setThreshold(2048) }())
  #expect(file.threshold == 6)
  #expect({ file.setThreshold(0) }())
  #expect(file.selectedIdentity() == 2047)
}

@Test func imsicInvalidHighLevelOperationsChangeNoState() throws {
  var file = try #require(RvIMSICFileState(lastIdentity: 127))
  #expect({ !file.post(0) }())
  #expect({ !file.post(128) }())
  #expect({ !file.setEnabled(0, true) }())
  #expect({ !file.setEnabled(128, true) }())
  #expect({ !file.withdraw(0) }())
  #expect({ !file.withdraw(128) }())
  #expect(file.selectedIdentity() == 0)
  #expect(file.snapshot == RvIMSICFileState(lastIdentity: 127)?.snapshot)
}

@Test func imsicIndirectBitmapWritesFollowRv64RegisterPairRules() throws {
  var file = try #require(RvIMSICFileState(lastIdentity: 127))
  #expect({ file.writeIndirect(UInt64(RvIMSIC.enableSelectBase), value: UInt64.max, mask: UInt64.max) }())
  // Pair zero is identities 0...63. Identity zero remains read-only zero.
  #expect(file.readIndirect(UInt64(RvIMSIC.enableSelectBase)) == UInt64.max - 1)
  #expect(file.isEnabled(1) == true)
  #expect(file.isEnabled(63) == true)
  #expect(file.isEnabled(64) == false)

  #expect({ file.writeIndirect(
    UInt64(RvIMSIC.enableSelectBase) + 2, value: UInt64.max, mask: UInt64.max) }())
  #expect(file.isEnabled(64) == true)
  #expect(file.isEnabled(127) == true)
  // Odd halves and pairs beyond the configured file are invalid and untouched.
  #expect({ !file.writeIndirect(
    UInt64(RvIMSIC.enableSelectBase) + 1, value: UInt64.max, mask: UInt64.max) }())
  #expect({ !file.writeIndirect(
    UInt64(RvIMSIC.enableSelectBase) + 4, value: UInt64.max, mask: UInt64.max) }())

  // A masked read-modify-write publishes the old pair value and changes only
  // the requested bits.
  let old = file.readModifyWriteIndirect(
    UInt64(RvIMSIC.enableSelectBase), value: 0, mask: 0x6)
  #expect(old == UInt64.max - 1)
  #expect(file.isEnabled(1) == false)
  #expect(file.isEnabled(2) == false)
  #expect(file.isEnabled(3) == true)
}

@Test func imsicIndirectDeliveryThresholdAndPendingAccesses() throws {
  var file = try #require(RvIMSICFileState(lastIdentity: 63))
  #expect({ file.writeIndirect(UInt64(RvIMSIC.deliverySelect), value: 1, mask: 1) }())
  #expect(file.readIndirect(UInt64(RvIMSIC.deliverySelect)) == 1)
  // Upper write-mask bits are reserved and do not manufacture delivery state.
  #expect({ file.writeIndirect(UInt64(RvIMSIC.deliverySelect), value: 0, mask: UInt64.max << 1) }())
  #expect(file.readIndirect(UInt64(RvIMSIC.deliverySelect)) == 1)

  #expect({ file.writeIndirect(UInt64(RvIMSIC.thresholdSelect), value: 2047, mask: 0xff) }())
  #expect(file.readIndirect(UInt64(RvIMSIC.thresholdSelect)) == 0xff)
  #expect({ file.writeIndirect(UInt64(RvIMSIC.thresholdSelect), value: 2047, mask: 0x700) }())
  #expect(file.readIndirect(UInt64(RvIMSIC.thresholdSelect)) == 0x7ff)

  #expect({ file.writeIndirect(UInt64(RvIMSIC.pendingSelectBase), value: 6, mask: 6) }())
  #expect(file.isPending(1) == true)
  #expect(file.isPending(2) == true)
  #expect(file.readIndirect(UInt64(RvIMSIC.pendingSelectBase)) == 6)
  let old = file.readModifyWriteIndirect(
    UInt64(RvIMSIC.pendingSelectBase), value: 0, mask: 2)
  #expect(old == 6)
  #expect(file.readIndirect(UInt64(RvIMSIC.pendingSelectBase)) == 4)
  #expect(file.readIndirect(0x71) == nil)
  #expect(file.readIndirect(0x100) == nil)
}

@Test func imsicSnapshotRoundTripsTheCompleteArchitecturalState() throws {
  var file = try #require(RvIMSICFileState(lastIdentity: 191))
  for identity: UInt16 in [1, 63, 64, 127, 190, 191] {
    #expect({ file.post(identity) }())
    if identity != 190 { #expect({ file.setEnabled(identity, true) }()) }
  }
  file.setDeliveryEnabled(true)
  #expect({ file.setThreshold(128) }())

  let snapshot = file.snapshot
  #expect(snapshot.words.count == RvIMSICFileSnapshotLayout.wordCount)
  #expect(RvIMSICFileSnapshot(words: snapshot.words) == snapshot)
  let restored = snapshot.restore()
  #expect(restored == file)
  #expect(restored.selectedIdentity() == 1)
  #expect(restored.isPending(190) == true)
  #expect(restored.isEnabled(190) == false)
  #expect(restored.lineAsserted)
}

@Test func imsicSnapshotValidationRejectsMalformedStateWithoutPartialRestore() throws {
  var file = try #require(RvIMSICFileState(lastIdentity: 127))
  #expect({ file.post(7) }())
  #expect({ file.setEnabled(7, true) }())
  let valid = file.snapshot

  let cases: [(Int, UInt64)] = [
    (RvIMSICFileSnapshotLayout.version, 0),
    (RvIMSICFileSnapshotLayout.version, 2),
    (RvIMSICFileSnapshotLayout.lastIdentity, 0),
    (RvIMSICFileSnapshotLayout.lastIdentity, 62),
    (RvIMSICFileSnapshotLayout.lastIdentity, 64),
    (RvIMSICFileSnapshotLayout.lastIdentity, 2048),
    (RvIMSICFileSnapshotLayout.lastIdentity, UInt64(UInt16.max) + 1),
    (RvIMSICFileSnapshotLayout.delivery, 2),
    (RvIMSICFileSnapshotLayout.threshold, 2048),
    (RvIMSICFileSnapshotLayout.pendingBase, 1),
    (RvIMSICFileSnapshotLayout.enabledBase, 1),
    (RvIMSICFileSnapshotLayout.pendingBase + 2, 1),
    (RvIMSICFileSnapshotLayout.enabledBase + 2, UInt64.max),
  ]
  for (word, value) in cases {
    #expect(RvIMSICFileSnapshot(words: corruptedSnapshot(file, word: word, value: value)) == nil)
  }
  #expect(RvIMSICFileSnapshot(words: valid.words) == valid)
}

@Test func imsicSnapshotCanRepresentEveryArchitecturalIdentityEndpoint() throws {
  var last: UInt16 = 63
  while last <= 2047 {
    var file = try #require(RvIMSICFileState(lastIdentity: last))
    #expect({ file.post(last) }())
    #expect({ file.setEnabled(last, true) }())
    let restored = file.snapshot.restore()
    #expect(restored.lastIdentity == last)
    #expect(restored.selectedIdentity() == last)
    #expect(restored.topei() == (UInt64(last) << 16) | UInt64(last))
    if last == 2047 { break }
    last += 64
  }
}

@Test func imsicSelectionAndSnapshotCostIsFixedAtMaximumIdentityCount() throws {
  var file = try #require(RvIMSICFileState(lastIdentity: 2047))
  file.setDeliveryEnabled(true)
  // Populate every bitmap bank. Selection still has the architecture's fixed
  // 32-word upper bound; it must not scale with operation history.
  var identity: UInt16 = 1
  while identity <= 2047 {
    #expect({ file.post(identity) }())
    if identity == 2047 {
      #expect({ file.setEnabled(identity, true) }())
      break
    }
    identity += 1
  }

  let clock = ContinuousClock()
  func rounds(_ count: Int) -> Duration {
    clock.measure {
      for _ in 0..<count {
        _ = file.selectedIdentity()
        _ = file.topei()
        _ = file.snapshot
      }
    }
  }
  let early = rounds(300)
  for round in 1...2_000 {
    let identity = UInt16(round)
    _ = file.withdraw(identity)
    _ = file.post(identity)
  }
  let late = rounds(300)
  print("rv64 IMSIC selection+snapshot of a maximum file: \(early / 300) early, \(late / 300) after bitmap churn")
  #expect(late < early * 8 + .milliseconds(5))
}
