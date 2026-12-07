import Foundation
import Testing
@testable import TarwinArchX64

@Suite("Intel TME and TDX KeyID evidence")
struct IntelTotalMemoryEncryptionTests {
  private func activation(keyIDBits: UInt8, locked: Bool = true, enabled: Bool = true) -> UInt64 {
    (locked ? 1 : 0) | (enabled ? 2 : 0) | UInt64(keyIDBits) << 32
  }

  private func partition(mktme: UInt32, tdx: UInt32) -> UInt64 {
    UInt64(mktme) | UInt64(tdx) << 32
  }

  @Test func activationDecodesExactArchitecturalFieldsWithoutInventingUse() {
    let raw = activation(keyIDBits: 7) | 0x25
    let decoded = X64IntelTMEActivation(msr: raw)
    #expect(decoded.rawValue == raw)
    #expect(decoded.locked)
    #expect(decoded.enabled)
    #expect(decoded.keyIDBits == 7)
    #expect(decoded.usable)
    #expect(!X64IntelTMEActivation(msr: activation(keyIDBits: 7, locked: false)).usable)
    #expect(!X64IntelTMEActivation(msr: activation(keyIDBits: 7, enabled: false)).usable)
    #expect(X64IntelTMEProcessorFeature.cpuid7ECXBit == UInt64(1) << 13)
    #expect(X64IntelMemoryEncryptionMSR.keyIDPartitioning == 0x87)
    #expect(X64IntelMemoryEncryptionMSR.tmeActivate == 0x982)
  }

  @Test func geometryReducesDataWidthAndEncodesKeyIDAboveIt() {
    guard let geometry = X64IntelMemoryEncryptionGeometry(hostAddressBits: 48, keyIDBits: 4)
    else { Issue.record("valid KeyID geometry refused"); return }
    #expect(geometry.dataAddressBits == 44)
    #expect(geometry.maximumKeyID == 15)
    #expect(geometry.keyIDMask == UInt64(15) << 44)
    let data = UInt64(0x12345000)
    let encoded = geometry.encode(dataPhysical: data, keyID: 6)
    #expect(encoded == data | (UInt64(6) << 44))
    #expect(encoded.map { geometry.keyID(encodedPhysicalField: $0) } == 6)
    #expect(geometry.encode(dataPhysical: UInt64(1) << 44, keyID: 6) == nil)
    #expect(geometry.encode(dataPhysical: data, keyID: 16) == nil)
    #expect(geometry.keyID(encodedPhysicalField: UInt64(1) << 48) == nil)
  }

  @Test func malformedGeometryAndOverlappingExtentsFailClosed() {
    #expect(X64IntelMemoryEncryptionGeometry(hostAddressBits: 31, keyIDBits: 0) == nil)
    #expect(X64IntelMemoryEncryptionGeometry(hostAddressBits: 53, keyIDBits: 0) == nil)
    #expect(X64IntelMemoryEncryptionGeometry(hostAddressBits: 48, keyIDBits: 16) == nil)
    #expect(X64IntelMemoryEncryptionGeometry(hostAddressBits: 33, keyIDBits: 2) == nil)
    guard let geometry = X64IntelMemoryEncryptionGeometry(hostAddressBits: 40, keyIDBits: 4)
    else { Issue.record("valid KeyID geometry refused"); return }
    let limit = UInt64(1) << 36
    #expect(geometry.dataExtentValid(limit - 4096, size: 4096))
    #expect(!geometry.dataExtentValid(limit - 4096, size: 8192))
    #expect(!geometry.dataExtentValid(limit, size: 4096))
    #expect(!geometry.dataExtentValid(4096, size: 8192))
    #expect(!geometry.dataExtentValid(4096, size: 0))
    #expect(!geometry.dataExtentValid(0, size: 24))
  }

  @Test func keyIDApplicationPreservesLeafMetadataAndRefusesPhysicalMismatch() {
    guard let geometry = X64IntelMemoryEncryptionGeometry(hostAddressBits: 48, keyIDBits: 4)
    else { Issue.record("valid KeyID geometry refused"); return }
    let data = UInt64(0x0040_0000)
    let leaf = x64UserPageCached(
      data, paBits: geometry.dataAddressBits, write: true, execute: false,
      cachePolicy: .writeBack)
    #expect(leaf != 0)
    guard let encoded = geometry.applyingKeyID(9, toLeaf: leaf, dataPhysical: data)
    else { Issue.record("valid KeyID leaf encoding refused"); return }
    #expect(encoded & geometry.keyIDMask == UInt64(9) << 44)
    #expect(encoded & ~geometry.keyIDMask == leaf)
    #expect(geometry.applyingKeyID(9, toLeaf: leaf, dataPhysical: data + 4096) == nil)
    #expect(geometry.applyingKeyID(9, toLeaf: leaf, dataPhysical: data + 1) == nil)
    #expect(geometry.applyingKeyID(9, toLeaf: encoded, dataPhysical: data) == nil)
    #expect(geometry.applyingKeyID(16, toLeaf: leaf, dataPhysical: data) == nil)
    #expect(geometry.applyingKeyID(0, toLeaf: leaf, dataPhysical: data) == leaf)
  }

  @Test func partitionDividesOnlyTheNonzeroKeyIDSpaceExactly() {
    guard let exact = X64IntelKeyIDPartition(
      partitioningMSR: partition(mktme: 5, tdx: 10), keyIDBits: 4)
    else { Issue.record("exact KeyID partition refused"); return }
    #expect(exact.mktmeKeyIDCount == 5)
    #expect(exact.tdxKeyIDCount == 10)
    #expect(exact.maximumKeyID == 15)
    #expect(exact.unassignedKeyIDCount == 0)
    #expect(exact.tdxGlobalKeyID == 6)
    #expect(exact.tdxGuestKeyIDs == 7..<16)
    #expect(X64IntelKeyIDPartition(
      partitioningMSR: partition(mktme: 5, tdx: 11), keyIDBits: 4) == nil)
    #expect(X64IntelKeyIDPartition(
      partitioningMSR: partition(mktme: 0, tdx: 0), keyIDBits: 0) != nil)
    #expect(X64IntelKeyIDPartition(
      partitioningMSR: partition(mktme: 1, tdx: 0), keyIDBits: 0) == nil)
  }

  @Test func emptyAndGlobalOnlyTDXPartitionsAreEvidenceWithoutGuestCapacity() {
    guard let empty = X64IntelKeyIDPartition(
      partitioningMSR: partition(mktme: 3, tdx: 0), keyIDBits: 4),
      let globalOnly = X64IntelKeyIDPartition(
        partitioningMSR: partition(mktme: 3, tdx: 1), keyIDBits: 4)
    else { Issue.record("valid KeyID partition refused"); return }
    #expect(empty.tdxGlobalKeyID == nil)
    #expect(empty.tdxGuestKeyIDs == nil)
    #expect(empty.unassignedKeyIDCount == 12)
    #expect(globalOnly.tdxGlobalKeyID == 4)
    #expect(globalOnly.tdxGuestKeyIDs == nil)
    #expect(globalOnly.unassignedKeyIDCount == 11)
  }

  @Test func composedTDXEvidenceRequiresLockedGeometryAndAConsistentPartition() {
    let msr = activation(keyIDBits: 5)
    guard let evidence = X64IntelTDXHostKeyIDEvidence(
      activationMSR: msr,
      partitioningMSR: partition(mktme: 2, tdx: 4),
      hostAddressBits: 46)
    else { Issue.record("consistent TDX host evidence refused"); return }
    #expect(evidence.geometry.dataAddressBits == 41)
    #expect(evidence.partition.tdxGlobalKeyID == 3)
    #expect(evidence.partition.tdxGuestKeyIDs == 4..<7)
    #expect(evidence.hasGuestKeyIDCapacity)
    #expect(X64IntelTDXHostKeyIDEvidence(
      activationMSR: activation(keyIDBits: 5, locked: false),
      partitioningMSR: partition(mktme: 2, tdx: 4),
      hostAddressBits: 46) == nil)
    #expect(X64IntelTDXHostKeyIDEvidence(
      activationMSR: msr,
      partitioningMSR: partition(mktme: 30, tdx: 4),
      hostAddressBits: 46) == nil)
    #expect(X64IntelTDXHostKeyIDEvidence(
      activationMSR: msr,
      partitioningMSR: partition(mktme: 2, tdx: 4),
      hostAddressBits: 34) == nil)
  }


  @Test func guestKeyIDAllocatorVendsOnlyTheFirmwareRangeExactlyOnce() {
    guard let partition = X64IntelKeyIDPartition(
      partitioningMSR: partition(mktme: 2, tdx: 6), keyIDBits: 4)
    else { Issue.record("valid KeyID partition refused"); return }
    #expect(partition.tdxGuestKeyIDs == 4..<9)
    guard let bytes = X64TDXGuestKeyIDAllocator.bitmapBytes(guestKeyIDCount: 5)
    else { Issue.record("valid bitmap size refused"); return }
    let backing = UnsafeMutableRawBufferPointer.allocate(byteCount: bytes, alignment: 8)
    defer { backing.deallocate() }
    guard var allocator = X64TDXGuestKeyIDAllocator(backing: backing, partition: partition)
    else { Issue.record("valid KeyID allocator refused"); return }
    let first = allocator.allocate()
    let second = allocator.allocate()
    #expect(first == 4 && second == 5)
    let twoAllocated = allocator.allocatedCount
    #expect(twoAllocated == 2)
    let firstTwoMarked = allocator.allocated(4) && allocator.allocated(5)
    #expect(firstTwoMarked)
    let boundariesUnmarked = !allocator.allocated(3) && !allocator.allocated(9)
    #expect(boundariesUnmarked)
    let releaseOutOfRange = allocator.release(3)
    #expect(!releaseOutOfRange)
    let releaseAllocated = allocator.release(4)
    #expect(releaseAllocated)
    let releasedFourUnmarked = !allocator.allocated(4)
    #expect(releasedFourUnmarked)
    let doubleRelease = allocator.release(4)
    #expect(!doubleRelease)
    let recycledFour = allocator.allocate()
    #expect(recycledFour == 4)
    let finalSix = allocator.allocate()
    #expect(finalSix == 6)
    let finalSeven = allocator.allocate()
    #expect(finalSeven == 7)
    let finalEight = allocator.allocate()
    #expect(finalEight == 8)
    let finalEightMarked = allocator.allocated(8)
    #expect(finalEightMarked)
    let exhausted = allocator.allocate()
    #expect(exhausted == nil)
    let fullSmallCount = allocator.allocatedCount
    #expect(fullSmallCount == 5)
  }

  @Test func guestKeyIDAllocatorValidationAndScaleRemainArchitecturallyBounded() {
    guard let partition = X64IntelKeyIDPartition(
      partitioningMSR: partition(mktme: 0, tdx: 32_767), keyIDBits: 15)
    else { Issue.record("maximum KeyID partition refused"); return }
    guard let guestRange = partition.tdxGuestKeyIDs,
      let bytes = X64TDXGuestKeyIDAllocator.bitmapBytes(guestKeyIDCount: UInt32(guestRange.count))
    else { Issue.record("maximum guest KeyID range refused"); return }
    #expect(guestRange == 2..<32_768)
    #expect(bytes == 512 * 8)
    let short = UnsafeMutableRawBufferPointer.allocate(byteCount: bytes - 8, alignment: 8)
    defer { short.deallocate() }
    let shortAccepted = X64TDXGuestKeyIDAllocator(backing: short, partition: partition) != nil
    #expect(!shortAccepted)

    let backing = UnsafeMutableRawBufferPointer.allocate(byteCount: bytes, alignment: 8)
    defer { backing.deallocate() }
    guard var allocator = X64TDXGuestKeyIDAllocator(backing: backing, partition: partition)
    else { Issue.record("maximum KeyID allocator refused"); return }
    var checksum: UInt64 = 0
    let start = Date()
    for expected in guestRange {
      guard let allocated = allocator.allocate() else { Issue.record("guest KeyID exhausted early"); return }
      if allocated != expected { Issue.record("allocator skipped a firmware KeyID"); return }
      checksum += UInt64(allocated & 1)
    }
    let allocateElapsed = Date().timeIntervalSince(start)
    let maximumExhausted = allocator.allocate()
    #expect(maximumExhausted == nil)
    let maximumFullCount = allocator.allocatedCount
    #expect(maximumFullCount == UInt32(guestRange.count))
    #expect(checksum == 16_383)
    #expect(allocateElapsed < 1)

    let releaseStart = Date()
    for keyID in guestRange where keyID & 1 == 0 {
      if !allocator.release(keyID) { Issue.record("allocated guest KeyID release refused"); return }
    }
    var recycled: UInt32 = 0
    while allocator.allocate() != nil { recycled += 1 }
    let releaseElapsed = Date().timeIntervalSince(releaseStart)
    #expect(recycled == 16_383)
    let recycledFullCount = allocator.allocatedCount
    #expect(recycledFullCount == UInt32(guestRange.count))
    #expect(releaseElapsed < 1)
  }

  @Test func keyIDEncodingCostIsFlatAcrossTheWholeArchitecturalSpace() {
    guard let geometry = X64IntelMemoryEncryptionGeometry(hostAddressBits: 52, keyIDBits: 15)
    else { Issue.record("maximum KeyID geometry refused"); return }
    var checksum: UInt64 = 0
    var failed = false
    let start = Date()
    for keyID in UInt32(1)...32_767 {
      let data = UInt64(keyID & 0xff) << 12
      guard let encoded = geometry.encode(dataPhysical: data, keyID: keyID),
        geometry.keyID(encodedPhysicalField: encoded) == keyID
      else { failed = true; break }
      checksum += UInt64(keyID & 1)
    }
    let elapsed = Date().timeIntervalSince(start)
    #expect(!failed)
    #expect(checksum == 16_384)
    #expect(elapsed < 1)
  }
}
