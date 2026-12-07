import Testing

@testable import TarwinHV

#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#endif

private func threadNow() -> UInt64 {
  var time = timespec()
  clock_gettime(CLOCK_THREAD_CPUTIME_ID, &time)
  return UInt64(time.tv_sec) &* 1_000_000_000 &+ UInt64(time.tv_nsec)
}

@Test func imsicIndirectBitmapAccessUsesEvenRegisterPairsAndReadOnlyZero() throws {
  var file = try #require(GuestInterruptFile(lastID: 127))
  #expect(file.readIndirect(IMSICIndirectRegister.eip0) == 0)
  #expect(file.readIndirect(IMSICIndirectRegister.eip0 + 1) == nil)
  #expect(file.readIndirect(IMSICIndirectRegister.eip0 + 4) == nil)
  #expect(file.writeIndirect(IMSICIndirectRegister.eip0 + 1, value: 1, mask: 1) == false)

  // The rv64 access at EIP0 covers architectural 32-bit registers EIP0/EIP1.
  #expect(file.writeIndirect(IMSICIndirectRegister.eie0, value: 0xffff_ffff_ffff_ffff, mask: 0xffff_ffff_ffff_ffff) == true)
  #expect(file.readIndirect(IMSICIndirectRegister.eie0) == 0xffff_ffff_ffff_fffe)
  #expect(file.writeIndirect(IMSICIndirectRegister.eip0, value: 3, mask: 3) == true)
  #expect(file.readIndirect(IMSICIndirectRegister.eip0) == 2)
  #expect(file.top() == 1)

  // EIP2/EIP3 form the next 64-bit pair and carry identity 64 as bit zero.
  #expect(file.writeIndirect(IMSICIndirectRegister.eip0 + 2, value: 1, mask: 1) == true)
  #expect(file.readIndirect(IMSICIndirectRegister.eip0 + 2) == 1)
  #expect(file.writeIndirect(IMSICIndirectRegister.eie0 + 2, value: 1, mask: 1) == true)
  #expect(file.top() == 1)
  _ = file.claim()
  #expect(file.top() == 64)
}

@Test func imsicIndirectReadModifyWriteReturnsThePreWriteBitmap() throws {
  var file = try #require(GuestInterruptFile(lastID: 127))
  #expect(file.writeIndirect(IMSICIndirectRegister.eip0, value: 6, mask: 6) == true)
  let old = file.readModifyWriteIndirect(IMSICIndirectRegister.eip0, value: 0, mask: 2)
  #expect(old == 6)
  #expect(file.readIndirect(IMSICIndirectRegister.eip0) == 4)
  #expect(file.readModifyWriteIndirect(IMSICIndirectRegister.eip0 + 1, value: 0, mask: 2) == nil)
  #expect(file.readIndirect(IMSICIndirectRegister.eip0) == 4)
}

@Test func imsicIndirectControlWritesRespectMasksAndTopeiUsesPreWriteValue() throws {
  var file = try #require(GuestInterruptFile(lastID: 2047))
  #expect(!file.lineAsserted)
  #expect(file.post(9) == true)
  #expect(file.setEnabled(9, true) == true)

  // TOPI is observable even while delivery is disabled; EIDELIVERY only
  // controls the external line.
  #expect(file.writeIndirect(IMSICIndirectRegister.eidelivery, value: 0, mask: 1) == true)
  #expect(file.topEI() == (UInt64(9) << 16) | 9)
  #expect(!file.lineAsserted)
  #expect(file.writeIndirect(IMSICIndirectRegister.eidelivery, value: 1, mask: 1) == true)
  #expect(file.lineAsserted)

  // Bits outside the mask are untouched; bits above the architectural
  // identity field cannot be set in EITHRESHOLD.
  #expect(file.writeIndirect(IMSICIndirectRegister.eithreshold, value: UInt64.max, mask: UInt64.max) == true)
  #expect(file.threshold == 2047)
  #expect(file.writeIndirect(IMSICIndirectRegister.eithreshold, value: 0, mask: 0) == true)
  #expect(file.threshold == 2047)
  #expect(file.writeIndirect(IMSICIndirectRegister.eithreshold, value: 9, mask: 0x7ff) == true)
  #expect(file.threshold == 9)
  #expect(!file.lineAsserted)
  #expect(file.writeIndirect(IMSICIndirectRegister.eithreshold, value: 0, mask: 0x7ff) == true)
  #expect(file.lineAsserted)

  // A zero-mask TOPEI access is a read: no claim side effect. A nonzero
  // mask claims even when the write payload is zero, matching the AIA CSR
  // contract and QEMU's behavior.
  let writeNoClaim = file.writeTopEI(mask: 0)
  #expect(writeNoClaim == (UInt64(9) << 16) | 9)
  #expect(file.top() == 9)
  let writeClaim = file.writeTopEI(mask: 1)
  #expect(writeClaim == (UInt64(9) << 16) | 9)
  #expect(file.topEI() == 0)
}

@Test func imsicInterruptFileStateRoundTripPreservesArchitecturalBehavior() throws {
  var source = try #require(GuestInterruptFile(lastID: 127))
  let mut1 = source.post(5)
  #expect(mut1)
  let mut2 = source.post(64)
  #expect(mut2)
  let mut3 = source.setEnabled(5, true)
  #expect(mut3)
  let mut4 = source.setEnabled(64, true)
  #expect(mut4)
  let mut5 = source.writeIndirect(IMSICIndirectRegister.eidelivery, value: 1, mask: 1)
  #expect(mut5)
  let mut6 = source.writeIndirect(IMSICIndirectRegister.eithreshold, value: 100, mask: 0x7ff)
  #expect(mut6)
  let snapshot = source.capture()

  var restored = try #require(GuestInterruptFile(lastID: 127))
  let mut7 = restored.restore(snapshot)
  #expect(mut7)
  #expect(restored.capture() == snapshot)
  #expect(restored.readIndirect(IMSICIndirectRegister.eip0) == source.readIndirect(IMSICIndirectRegister.eip0))
  #expect(restored.readIndirect(IMSICIndirectRegister.eip0 + 2) == source.readIndirect(IMSICIndirectRegister.eip0 + 2))
  #expect(restored.top() == source.top())
  #expect(restored.lineAsserted == source.lineAsserted)
  let mut8 = restored.claim() == source.claim()
  #expect(mut8)
}

@Test func imsicInterruptFileRestoreRefusesMalformedImagesAtomically() throws {
  var file = try #require(GuestInterruptFile(lastID: 127))
  let mut9 = file.post(5)
  #expect(mut9)
  let mut10 = file.setEnabled(5, true)
  #expect(mut10)
  let mut11 = file.writeIndirect(IMSICIndirectRegister.eidelivery, value: 1, mask: 1)
  #expect(mut11)
  let before = file.capture()

  func refusing(_ mutate: (inout RVInterruptFileState) -> Void) -> RVInterruptFileState {
    var image = before
    mutate(&image)
    let mut12 = file.restore(image)
    #expect(!mut12)
    #expect(file.capture() == before)
    return image
  }

  _ = refusing { $0.words[RVInterruptFileState.lastIdentityWord] = 63 }
  _ = refusing { $0.words[RVInterruptFileState.deliveryWord] = 2 }
  _ = refusing { $0.words[RVInterruptFileState.thresholdWord] = 2048 }
  _ = refusing { $0.words[RVInterruptFileState.pendingWordBase] |= 1 }
  _ = refusing { $0.words[RVInterruptFileState.enabledWordBase] |= 1 }
  _ = refusing { $0.words[RVInterruptFileState.pendingWordBase + 1] |= UInt64(1) << 63 }
  _ = refusing { $0.words[RVInterruptFileState.enabledWordBase + 2] = 1 }

  // A valid image of a differently sized file is not resizable metadata:
  // it belongs to another machine configuration and is refused unchanged.
  var small = try #require(GuestInterruptFile(lastID: 63))
  let mut13 = small.restore(before)
  #expect(!mut13)
  let empty = try #require(GuestInterruptFile(lastID: 63))
  #expect(small.capture() == empty.capture())
}

@Test func imsicInterruptFileStateTransferCostDoesNotGrowWithInterruptHistory() throws {
  var file = try #require(GuestInterruptFile(lastID: 2047))
  let batch = 1_000
  var times: [UInt64] = []
  var checksum: UInt64 = 0
  for round in 0..<8 {
    // Populate a different dense prefix before each batch. Capture and
    // restore always traverse the architectural bitmap-word bound, never
    // the history accumulated by prior rounds.
    for identity in 1...512 where identity % (round + 2) == 0 {
      let mut14 = file.post(UInt16(identity))
      #expect(mut14)
      let mut15 = file.setEnabled(UInt16(identity), true)
      #expect(mut15)
    }
    let start = threadNow()
    for _ in 0..<batch {
      let image = file.capture()
      checksum &+= image.words[RVInterruptFileState.pendingWordBase]
      let mut16 = file.restore(image)
      #expect(mut16)
    }
    times.append(threadNow() - start)
  }
  print("imsic state transfer batch times (ns per \(batch)): \(times)")
  #expect(checksum != 0)
  let early = times[..<4].sorted()[1]
  let late = times[4...].sorted()[1]
  #expect(late <= max(early * 3, 20_000_000))
}

@Test func imsicResetRetainsPendingEdgesButDropsEnablementAndDelivery() throws {
  var file = try #require(GuestInterruptFile(lastID: 511))
  #expect(file.post(33) == true)
  #expect(file.setEnabled(33, true) == true)
  #expect(file.writeIndirect(IMSICIndirectRegister.eidelivery, value: 1, mask: 1) == true)
  #expect(file.writeIndirect(IMSICIndirectRegister.eithreshold, value: 200, mask: 0x7ff) == true)
  #expect(file.lineAsserted)

  file.reset()
  #expect(!file.delivery && file.threshold == 0)
  #expect(!file.lineAsserted)
  #expect(file.readIndirect(IMSICIndirectRegister.eip0) == UInt64(1) << 33)
  #expect(file.readIndirect(IMSICIndirectRegister.eie0) == 0)
  let claimedNone = file.claim()
  #expect(claimedNone == 0)
  #expect(file.setEnabled(33, true) == true)
  #expect(file.top() == 33)
}

/// Interrupt-file lookup cost is bounded by the architectural 32 bitmap
/// words. It must not become a scan over guest interrupt history or machine
/// size; a million posts and claims leave the same batch cost profile.
@Test func imsicFileCostDoesNotGrowWithInterruptHistory() throws {
  var file = try #require(GuestInterruptFile(lastID: 2047))
  #expect(file.writeIndirect(IMSICIndirectRegister.eie0 + 62, value: UInt64.max, mask: UInt64.max) == true)
  #expect(file.writeIndirect(IMSICIndirectRegister.eidelivery, value: 1, mask: 1) == true)
  let batch = 20_000
  var times: [UInt64] = []
  var claims: UInt64 = 0
  for _ in 0..<10 {
    let start = threadNow()
    for i in 0..<batch {
      if !file.post(2047) {
        Issue.record("maximum interrupt identity was refused")
        break
      }
      claims &+= UInt64(file.claim())
      file.threshold = UInt16(i & 7)
    }
    times.append(threadNow() - start)
  }
  print("imsic interrupt-file batch times (ns per \(batch)): \(times)")
  #expect(claims != 0)
  let early = times[..<5].sorted()[2]
  let late = times[5...].sorted()[2]
  #expect(late <= max(early * 2, 2_000_000))
}
