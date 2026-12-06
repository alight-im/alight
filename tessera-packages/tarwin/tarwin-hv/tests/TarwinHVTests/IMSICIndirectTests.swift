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
  #expect(file.writeTopEI(mask: 0) == (UInt64(9) << 16) | 9)
  #expect(file.top() == 9)
  #expect(file.writeTopEI(mask: 1) == (UInt64(9) << 16) | 9)
  #expect(file.topEI() == 0)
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
  #expect(file.claim() == 0)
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
