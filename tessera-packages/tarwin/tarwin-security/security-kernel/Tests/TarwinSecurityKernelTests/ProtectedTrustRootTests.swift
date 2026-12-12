import Foundation
import TarwinSecurity
import XCTest

@testable import TarwinSecurityKernel

/// Protected image trust roots: the hash index may choose a chain, but only
/// the exact certificate bytes in protected memory can answer positively.
final class ProtectedTrustRootTests: XCTestCase {
  private func withBytes<R>(_ bytes: [UInt8], _ body: (UnsafeRawBufferPointer) -> R) -> R {
    bytes.withUnsafeBytes { body(UnsafeRawBufferPointer($0)) }
  }

  func testTrustRootLayoutIsPageRoundedBeforeRevocationAndTables() throws {
    let trust = try XCTUnwrap(ProtectedTrustRootLayout(rootCapacity: 2))
    XCTAssertEqual(ProtectedTrustRootLayout.recordWordCount, 1032)
    XCTAssertEqual(trust.bucketCount, 2)
    XCTAssertEqual(trust.wordCount, 2 + 2 * 1032)
    XCTAssertEqual(trust.firstWord(ofSlot: 0), 2)
    XCTAssertEqual(trust.firstWord(ofSlot: 1), 1034)
    XCTAssertNil(trust.firstWord(ofSlot: 2))

    let layout = try XCTUnwrap(
      ProtectedDataLayout(
        imageCapacity: 4, processCapacity: 4, pageWordCount: 512,
        pageTablePageCount: 1, revocationPageCount: 1, trustRootCapacity: 2))
    XCTAssertEqual(layout.trustRootCapacity, 2)
    XCTAssertEqual(layout.trustFirstWord, 4 * 512)
    XCTAssertEqual(layout.trustWordCount, 5 * 512)
    XCTAssertEqual(layout.revocationFirstWord, 9 * 512)
    XCTAssertEqual(layout.revocationWordCount, 512)
    XCTAssertEqual(layout.pageTableFirstWord, 10 * 512)
    XCTAssertEqual(layout.wordCount, 11 * 512)

    let withoutTrust = try XCTUnwrap(
      ProtectedDataLayout(
        imageCapacity: 4, processCapacity: 4, pageWordCount: 512,
        pageTablePageCount: 1, revocationPageCount: 1))
    XCTAssertEqual(withoutTrust.trustRootCapacity, 0)
    XCTAssertNil(withoutTrust.trustRootLayout)
    XCTAssertEqual(withoutTrust.trustWordCount, 0)
    XCTAssertEqual(withoutTrust.revocationFirstWord, 4 * 512)
    XCTAssertEqual(withoutTrust.pageTableFirstWord, 5 * 512)
  }

  func testEnrollmentLooksUpExactCertificateBytesAcrossPages() throws {
    let fixture = try XCTUnwrap(Fixture(trustRoots: 2))
    var root = [UInt8](repeating: 0, count: 5000)
    for index in root.indices { root[index] = UInt8(truncatingIfNeeded: index * 31 + 7) }

    withBytes(root) { bytes in
      XCTAssertNil(fixture.data.trustRootClass(ofRoot: bytes))
      fixture.port.run(cpu: 0) {
        XCTAssertEqual(fixture.data.enrollTrustRoot(bytes, as: .release), .enrolled(slot: 0))
      }
      XCTAssertEqual(fixture.data.trustRootClass(ofRoot: bytes), .release)
      fixture.port.run(cpu: 0) {
        XCTAssertEqual(fixture.data.enrollTrustRoot(bytes, as: .device), .duplicate)
      }
    }

    var changed = root
    changed[4999] ^= 1
    withBytes(changed) { bytes in
      XCTAssertNil(fixture.data.trustRootClass(ofRoot: bytes))
    }
    withBytes(Array(root.dropLast())) { bytes in
      XCTAssertNil(fixture.data.trustRootClass(ofRoot: bytes))
    }
    XCTAssertEqual(fixture.port.refusedStores, 0)
    fixture.port.run(cpu: 0) {
      XCTAssertFalse(fixture.port.interruptsMasked)
      XCTAssertFalse(fixture.port.aliasOpen)
    }
  }

  func testCapacityWithdrawalAndReuseAreExact() throws {
    let fixture = try XCTUnwrap(Fixture(trustRoots: 2))
    let first = [UInt8](repeating: 0xA5, count: 64)
    let second = [UInt8](repeating: 0x5A, count: 64)
    let third = [UInt8](repeating: 0x11, count: 64)

    fixture.port.run(cpu: 0) {
      withBytes(first) { bytes in
        XCTAssertEqual(fixture.data.enrollTrustRoot(bytes, as: .release), .enrolled(slot: 0))
      }
      withBytes(second) { bytes in
        XCTAssertEqual(fixture.data.enrollTrustRoot(bytes, as: .developer), .enrolled(slot: 1))
      }
      withBytes(third) { bytes in
        XCTAssertEqual(fixture.data.enrollTrustRoot(bytes, as: .device), .full)
      }
    }

    let trust = try XCTUnwrap(fixture.data.layout.trustRootLayout)
    let firstSlot = try XCTUnwrap(trust.firstWord(ofSlot: 0))
    XCTAssertEqual(fixture.data.trustRootPages.load(firstSlot + 2), 1)
    withBytes(first) { bytes in
      XCTAssertEqual(fixture.data.trustRootClass(ofRoot: bytes), .release)
      fixture.port.run(cpu: 0) {
        XCTAssertEqual(fixture.data.withdrawTrustRoot(bytes), .withdrawn)
        XCTAssertEqual(fixture.data.withdrawTrustRoot(bytes), .notEnrolled)
      }
      XCTAssertNil(fixture.data.trustRootClass(ofRoot: bytes))
    }
    // Withdrawal leaves only the generation behind in the empty slot, so a
    // lock-free reader can distinguish the next root that reuses it.
    XCTAssertEqual(fixture.data.trustRootPages.load(firstSlot), 0)
    XCTAssertEqual(fixture.data.trustRootPages.load(firstSlot + 2), 1)
    withBytes(second) { bytes in
      XCTAssertEqual(fixture.data.trustRootClass(ofRoot: bytes), .developer)
    }

    fixture.port.run(cpu: 0) {
      withBytes(third) { bytes in
        XCTAssertEqual(fixture.data.enrollTrustRoot(bytes, as: .enrolledPlatform), .enrolled(slot: 0))
      }
    }
    withBytes(third) { bytes in
      XCTAssertEqual(fixture.data.trustRootClass(ofRoot: bytes), .enrolledPlatform)
    }
    XCTAssertEqual(fixture.data.trustRootPages.load(firstSlot + 2), 2)
  }

  /// Compose the dangerous lock-free interleaving exactly: the lookup has
  /// already followed the chain when withdrawal clears the all-zero bytes
  /// underneath its comparison. The generation revalidation is what keeps
  /// those cleared bytes from authenticating as the old root.
  func testLookupRevalidatesGenerationWhenWithdrawalInterleavesComparison() throws {
    let fixture = try XCTUnwrap(Fixture(trustRoots: 1))
    let root = [UInt8](repeating: 0, count: 64)
    let trust = try XCTUnwrap(fixture.data.layout.trustRootLayout)
    let firstSlot = try XCTUnwrap(trust.firstWord(ofSlot: 0))
    let firstCertificateWord = fixture.data.layout.trustFirstWord + firstSlot + 8

    withBytes(root) { bytes in
      fixture.port.run(cpu: 0) {
        XCTAssertEqual(fixture.data.enrollTrustRoot(bytes, as: .release), .enrolled(slot: 0))
      }
      var withdrew = false
      fixture.port.whileLoading = { word in
        guard word == firstCertificateWord else { return }
        fixture.port.whileLoading = nil
        fixture.port.run(cpu: 0) {
          XCTAssertEqual(fixture.data.withdrawTrustRoot(bytes), .withdrawn)
        }
        withdrew = true
      }
      XCTAssertNil(fixture.data.trustRootClass(ofRoot: bytes))
      XCTAssertTrue(withdrew)
    }
  }

  /// Withdrawal of a predecessor must not hide a later root that remains
  /// enrolled. The exact hazard is a lookup that copies the predecessor's
  /// live header before withdrawal and its erased zero chain afterwards:
  /// without coherent-incarnation validation that torn pair looks like the
  /// end of the bucket. Mutation evidence must restart the bounded walk at
  /// the bucket head, where the unlinked predecessor no longer stands between
  /// the reader and the target.
  func testLookupRestartsWhenWithdrawalTearsAPredecessorChainNode() throws {
    let fixture = try XCTUnwrap(Fixture(trustRoots: 2))
    // These distinct 64-byte certificates collide in the two-bucket fixture
    // under the store's fixed FNV-1a-shaped index hash.
    let target = [UInt8](repeating: 0x41, count: 64)
    var predecessor = [UInt8](repeating: 0x42, count: 64)
    predecessor[0] = 5
    let trust = try XCTUnwrap(fixture.data.layout.trustRootLayout)
    let predecessorFirst = try XCTUnwrap(trust.firstWord(ofSlot: 1))
    let predecessorChainWord = fixture.data.layout.trustFirstWord + predecessorFirst + 6

    withBytes(target) { targetBytes in
      withBytes(predecessor) { predecessorBytes in
        fixture.port.run(cpu: 0) {
          XCTAssertEqual(fixture.data.enrollTrustRoot(targetBytes, as: .release), .enrolled(slot: 0))
          XCTAssertEqual(
            fixture.data.enrollTrustRoot(predecessorBytes, as: .device), .enrolled(slot: 1))
        }
        XCTAssertEqual(fixture.data.trustRootPages.load(predecessorFirst + 6), 1)
        XCTAssertEqual(fixture.data.trustRootClass(ofRoot: targetBytes), .release)

        var withdrew = false
        fixture.port.whileLoading = { word in
          guard word == predecessorChainWord else { return }
          fixture.port.whileLoading = nil
          fixture.port.run(cpu: 0) {
            XCTAssertEqual(fixture.data.withdrawTrustRoot(predecessorBytes), .withdrawn)
          }
          withdrew = true
        }
        XCTAssertEqual(fixture.data.trustRootClass(ofRoot: targetBytes), .release)
        XCTAssertTrue(withdrew)
      }
    }
  }

  func testMalformedInputAndOverlapRefuseBeforeAnyWrite() throws {
    let fixture = try XCTUnwrap(Fixture(trustRoots: 1))
    let noStorage = try XCTUnwrap(Fixture())
    let root = [UInt8](repeating: 1, count: 16)
    let empty = UnsafeRawBufferPointer(start: nil, count: 0)

    fixture.port.run(cpu: 0) {
      XCTAssertEqual(fixture.data.enrollTrustRoot(empty, as: .release), .malformedCertificate)
    }
    noStorage.port.run(cpu: 0) {
      withBytes(root) { bytes in
        XCTAssertEqual(noStorage.data.enrollTrustRoot(bytes, as: .release), .noStorage)
        XCTAssertEqual(noStorage.data.withdrawTrustRoot(bytes), .notEnrolled)
      }
    }

    let oversized = [UInt8](
      repeating: 2, count: ProtectedTrustRootLayout.maximumCertificateByteCount + 1)
    withBytes(oversized) { bytes in
      fixture.port.run(cpu: 0) {
        XCTAssertEqual(fixture.data.enrollTrustRoot(bytes, as: .release), .certificateTooLarge)
        XCTAssertEqual(fixture.data.withdrawTrustRoot(bytes), .certificateTooLarge)
      }
    }

    let run = try XCTUnwrap(fixture.port.protectedRunBytes)
    let overlapping = UnsafeRawBufferPointer(
      start: run.baseAddress?.advanced(by: 64), count: 16)
    fixture.port.run(cpu: 0) {
      XCTAssertEqual(
        fixture.data.enrollTrustRoot(overlapping, as: .release), .inputOverlapsProtectedRun)
      XCTAssertEqual(
        fixture.data.enrollTrustRoot(fixture.inputOverlappingControlMemory, as: .release),
        .inputOverlapsControlMemory)
      XCTAssertEqual(
        fixture.data.withdrawTrustRoot(fixture.inputOverlappingControlMemory),
        .inputOverlapsControlMemory)
    }
  }

  func testCorruptMetadataFailsClosedAndBlocksEnrollment() throws {
    let fixture = try XCTUnwrap(Fixture(trustRoots: 2))
    let root = [UInt8](repeating: 0x33, count: 64)
    let other = [UInt8](repeating: 0x44, count: 64)
    let layout = fixture.data.layout
    let trust = try XCTUnwrap(layout.trustRootLayout)
    let first = try XCTUnwrap(trust.firstWord(ofSlot: 0))

    fixture.port.run(cpu: 0) {
      withBytes(root) { bytes in
        XCTAssertEqual(fixture.data.enrollTrustRoot(bytes, as: .release), .enrolled(slot: 0))
      }
    }
    withBytes(root) { bytes in
      XCTAssertEqual(fixture.data.trustRootClass(ofRoot: bytes), .release)
    }

    // A nonzero reserved word is not a complete canonical record. The exact
    // bytes must not authenticate, and the corrupt slot must not be reused.
    fixture.port.forceStore(layout.trustFirstWord + first + 3, 1)
    withBytes(root) { bytes in
      XCTAssertNil(fixture.data.trustRootClass(ofRoot: bytes))
      fixture.port.run(cpu: 0) {
        XCTAssertEqual(fixture.data.enrollTrustRoot(bytes, as: .release), .corruptStore)
        withBytes(other) { otherBytes in
          XCTAssertEqual(fixture.data.enrollTrustRoot(otherBytes, as: .device), .corruptStore)
          XCTAssertEqual(fixture.data.withdrawTrustRoot(otherBytes), .corruptStore)
        }
      }
    }
  }
}
