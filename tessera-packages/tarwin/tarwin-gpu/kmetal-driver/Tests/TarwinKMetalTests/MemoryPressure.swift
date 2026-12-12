import TarwinKMetal
import XCTest

private func chargeProof(
  _ allocation: UInt64, bytes: UInt64,
  backing: KMetalMemoryBacking = .system,
  protected: Bool = false,
  process: UInt64 = 5,
  adapter: UInt64 = 31,
  epoch: UInt64 = 7,
  charge: UInt64? = nil
) -> KMetalMemoryChargeProof {
  guard let proof = KMetalMemoryChargeProof(
    allocation: allocation, process: process, adapter: adapter, epoch: epoch,
    charge: charge ?? allocation &+ 0x1000, bytes: bytes,
    backing: backing, protected: protected)
  else { fatalError("bad test charge proof") }
  return proof
}

private func withMemoryAccountant(
  allocationCapacity: Int = 64,
  aliasCapacity: Int = 64,
  useCapacity: Int = 64,
  bucketCount: Int = 128,
  capacities: KMetalMemoryCapacities = KMetalMemoryCapacities(),
  _ body: (inout KMetalMemoryAccountant) -> Void
) {
  var allocationSlots = [KMetalMemoryAllocationSlot](
    repeating: KMetalMemoryAllocationSlot(), count: allocationCapacity)
  var aliasSlots = [KMetalMemoryAliasSlot](
    repeating: KMetalMemoryAliasSlot(), count: aliasCapacity)
  var useSlots = [KMetalMemoryUseSlot](
    repeating: KMetalMemoryUseSlot(), count: useCapacity)
  var buckets = [Int32](repeating: -1, count: bucketCount)
  allocationSlots.withUnsafeMutableBufferPointer { allocationSlots in
    aliasSlots.withUnsafeMutableBufferPointer { aliasSlots in
      useSlots.withUnsafeMutableBufferPointer { useSlots in
        buckets.withUnsafeMutableBufferPointer { buckets in
          guard var accountant = KMetalMemoryAccountant(
            allocations: allocationSlots, aliases: aliasSlots, uses: useSlots,
            buckets: buckets, adapter: 31, epoch: 7, capacities: capacities)
          else { return XCTFail("accountant setup refused") }
          body(&accountant)
        }
      }
    }
  }
}

/// Adapter memory pressure and unique-allocation charging (Tarwin.md
/// section 22.7 rules 1 and 2).
final class KMetalMemoryPressureTests: XCTestCase {
  func testAliasesAndUsesNeverChargeOneAllocationTwice() {
    withMemoryAccountant { accountant in
      XCTAssertEqual(accountant.snapshot().totalBytes, 0)
      guard let allocation = accountant.admit(chargeProof(11, bytes: 0x4000))
      else { return XCTFail("admission refused") }
      XCTAssertEqual(accountant.snapshot().totalBytes, 0x4000)
      XCTAssertEqual(accountant.snapshot().systemBytes, 0x4000)

      guard let firstAlias = accountant.beginAlias(allocation),
        let secondAlias = accountant.beginAlias(allocation),
        let use = accountant.beginUse(allocation, kind: .gpuTranslation)
      else { return XCTFail("reference admission refused") }
      var snapshot = accountant.snapshot()
      XCTAssertEqual(snapshot.totalBytes, 0x4000)
      XCTAssertEqual(snapshot.sharedBytes, 0x4000)
      XCTAssertEqual(snapshot.referencedBytes, 0x4000)
      XCTAssertEqual(snapshot.aliasCount, 2)
      XCTAssertEqual(snapshot.useCount, 1)
      XCTAssertTrue(accountant.contains(firstAlias))
      XCTAssertTrue(accountant.contains(use))
      XCTAssertEqual(accountant.resolveAlias(firstAlias)?.allocation, allocation)
      XCTAssertEqual(accountant.resolveAlias(secondAlias)?.allocation, allocation)

      var chargeReleaseAsked = false
      XCTAssertEqual(
        accountant.retire(allocation, chargeReleased: {
          chargeReleaseAsked = true
          return true
        }), .draining)
      XCTAssertFalse(chargeReleaseAsked, "kernel release was asked before references drained")
      XCTAssertEqual(accountant.resolve(allocation)?.retiring, true)
      XCTAssertNil(accountant.beginAlias(allocation))
      XCTAssertNil(accountant.beginUse(allocation, kind: .execution))

      XCTAssertTrue(accountant.endUse(use))
      XCTAssertTrue(accountant.endAlias(firstAlias))
      XCTAssertFalse(accountant.contains(use))
      XCTAssertFalse(accountant.contains(firstAlias))
      XCTAssertNil(accountant.resolveAlias(firstAlias))
      XCTAssertEqual(accountant.resolveAlias(secondAlias)?.allocation, allocation)
      snapshot = accountant.snapshot()
      XCTAssertEqual(snapshot.sharedBytes, 0x4000, "the remaining alias still shares one charge")
      XCTAssertEqual(snapshot.referencedBytes, 0, "the last use drained")
      XCTAssertTrue(accountant.endAlias(secondAlias))
      XCTAssertEqual(accountant.snapshot().sharedBytes, 0)

      XCTAssertEqual(accountant.retire(allocation, chargeReleased: { false }), .draining)
      XCTAssertEqual(accountant.snapshot().totalBytes, 0x4000)
      XCTAssertEqual(accountant.snapshot().retiringBytes, 0x4000)
      XCTAssertEqual(accountant.retire(allocation, chargeReleased: { true }), .released)
      XCTAssertEqual(accountant.snapshot().totalBytes, 0)
      XCTAssertNil(accountant.resolve(allocation))
      XCTAssertFalse(accountant.endAlias(firstAlias))
      XCTAssertFalse(accountant.endUse(use))
    }
  }

  func testDuplicateOrOverCapacityAllocationPublishesNothing() {
    withMemoryAccountant(
      capacities: KMetalMemoryCapacities(system: 0x8000, deviceLocal: 0x1000)
    ) { accountant in
      guard let first = accountant.admit(chargeProof(21, bytes: 0x4000))
      else { return XCTFail("first admission refused") }
      XCTAssertNil(accountant.admit(chargeProof(21, bytes: 0x1000, charge: 99)))
      XCTAssertEqual(accountant.snapshot().totalBytes, 0x4000)
      XCTAssertEqual(accountant.snapshot().allocationCount, 1)

      guard let second = accountant.admit(chargeProof(22, bytes: 0x4000))
      else { return XCTFail("exact remaining capacity refused") }
      XCTAssertNil(accountant.admit(chargeProof(23, bytes: 1)))
      XCTAssertNil(accountant.admit(chargeProof(24, bytes: 0x1001, backing: .deviceLocal)))
      XCTAssertNil(accountant.admit(chargeProof(25, bytes: UInt64.max - 0x1000)))
      XCTAssertEqual(accountant.snapshot().totalBytes, 0x8000)
      XCTAssertEqual(accountant.snapshot().deviceLocalBytes, 0)

      XCTAssertEqual(accountant.retire(first, chargeReleased: { true }), .released)
      XCTAssertEqual(accountant.retire(second, chargeReleased: { true }), .released)
      XCTAssertEqual(accountant.snapshot().totalBytes, 0)
    }
  }

  func testWrongAdapterOrEpochCannotEnterThePressureLedger() {
    withMemoryAccountant { accountant in
      XCTAssertNil(accountant.admit(chargeProof(31, bytes: 0x1000, adapter: 32)))
      XCTAssertNil(accountant.admit(chargeProof(32, bytes: 0x1000, epoch: 8)))
      XCTAssertEqual(accountant.snapshot().totalBytes, 0)
      XCTAssertEqual(accountant.snapshot().allocationCount, 0)
    }
  }

  func testProtectedMemoryHasNoUnprotectedExposurePath() {
    withMemoryAccountant { accountant in
      guard let protected = accountant.admit(
        chargeProof(41, bytes: 0x2000, protected: true))
      else { return XCTFail("protected admission refused") }
      XCTAssertEqual(accountant.snapshot().protectedBytes, 0x2000)

      XCTAssertNil(accountant.beginUse(protected, kind: .capture, protectedPath: true))
      XCTAssertNil(accountant.beginUse(protected, kind: .debugging, protectedPath: true))
      XCTAssertNil(accountant.beginUse(protected, kind: .compression, protectedPath: true))
      XCTAssertNil(accountant.beginUse(protected, kind: .swap, protectedPath: true))
      XCTAssertNil(accountant.beginUse(protected, kind: .cpuMapping))
      XCTAssertNil(accountant.beginUse(protected, kind: .scanout))
      XCTAssertNil(accountant.beginUse(protected, kind: .compositor))
      XCTAssertEqual(accountant.snapshot().useCount, 0)

      guard let cpu = accountant.beginUse(protected, kind: .cpuMapping, protectedPath: true),
        let writeOnly = accountant.beginUse(
          protected, kind: .cpuMapping, cpuReadable: false),
        let scanout = accountant.beginUse(protected, kind: .scanout, protectedPath: true),
        let execution = accountant.beginUse(protected, kind: .execution)
      else { return XCTFail("protected-path use refused") }
      XCTAssertEqual(accountant.snapshot().useCount, 4)
      XCTAssertEqual(accountant.snapshot().referencedBytes, 0x2000)
      XCTAssertTrue(accountant.endUse(cpu))
      XCTAssertFalse(accountant.endUse(cpu))
      XCTAssertTrue(accountant.endUse(writeOnly))
      XCTAssertTrue(accountant.endUse(scanout))
      XCTAssertTrue(accountant.endUse(execution))
      XCTAssertEqual(accountant.snapshot().useCount, 0)
    }
  }

  func testUnprotectedMemoryCannotClaimAProtectedPath() {
    withMemoryAccountant { accountant in
      guard let allocation = accountant.admit(chargeProof(51, bytes: 0x1000))
      else { return XCTFail("admission refused") }
      XCTAssertNil(accountant.beginUse(allocation, kind: .cpuMapping, protectedPath: true))
      XCTAssertNotNil(accountant.beginUse(allocation, kind: .cpuMapping))
    }
  }

  func testUseTransferIsAtomicExactAndValidDuringRetirement() {
    withMemoryAccountant(useCapacity: 1) { accountant in
      guard let allocation = accountant.admit(chargeProof(61, bytes: 0x2000)),
        let scanout = accountant.beginUse(allocation, kind: .scanout)
      else { return XCTFail("scanout fixture refused") }
      XCTAssertNil(
        accountant.transferUse(
          scanout, from: .gpuTranslation, to: .compositor, protectedPath: false),
        "the source kind is part of the exact transfer")
      XCTAssertNil(
        accountant.transferUse(
          scanout, from: .scanout, to: .scanout, protectedPath: false),
        "a same-kind rewrite is not an ownership transfer")
      XCTAssertNil(
        accountant.transferUse(
          scanout, from: .scanout, to: .compositor, protectedPath: true),
        "unprotected memory cannot gain protection evidence in a transfer")
      XCTAssertEqual(accountant.resolveUse(scanout)?.kind, .scanout)
      XCTAssertEqual(accountant.snapshot().useCount, 1)

      XCTAssertEqual(accountant.retire(allocation, chargeReleased: { true }), .draining)
      guard let compositor = accountant.transferUse(
        scanout, from: .scanout, to: .compositor, protectedPath: false)
      else { return XCTFail("retirement blocked an already referenced ownership handoff") }
      XCTAssertFalse(accountant.contains(scanout),
        "the source generation is stale in the same serialized mutation")
      XCTAssertEqual(accountant.resolveUse(compositor)?.kind, .compositor)
      XCTAssertEqual(accountant.resolveUse(compositor)?.allocation, allocation)
      XCTAssertEqual(accountant.snapshot().useCount, 1)
      XCTAssertEqual(accountant.snapshot().referencedBytes, 0x2000)
      XCTAssertFalse(accountant.endUse(scanout),
        "the stale source ticket cannot consume the replacement")
      XCTAssertTrue(accountant.endUse(compositor))
      XCTAssertEqual(accountant.retire(allocation, chargeReleased: { true }), .released)
    }
  }

  func testPressureLifecycleCostDoesNotGrowWithLiveAllocationsOrHistory() {
    let allocationCapacity = 4096
    var allocationSlots = [KMetalMemoryAllocationSlot](
      repeating: KMetalMemoryAllocationSlot(), count: allocationCapacity)
    var aliasSlots = [KMetalMemoryAliasSlot](
      repeating: KMetalMemoryAliasSlot(), count: allocationCapacity)
    var useSlots = [KMetalMemoryUseSlot](
      repeating: KMetalMemoryUseSlot(), count: allocationCapacity)
    var buckets = [Int32](repeating: -1, count: 8192)
    allocationSlots.withUnsafeMutableBufferPointer { allocationSlots in
      aliasSlots.withUnsafeMutableBufferPointer { aliasSlots in
        useSlots.withUnsafeMutableBufferPointer { useSlots in
          buckets.withUnsafeMutableBufferPointer { buckets in
            guard var accountant = KMetalMemoryAccountant(
              allocations: allocationSlots, aliases: aliasSlots, uses: useSlots,
              buckets: buckets, adapter: 31, epoch: 7,
              capacities: KMetalMemoryCapacities())
            else { return XCTFail("accountant setup refused") }
            var live: [KMetalMemoryAllocationTicket] = []
            var nextAllocation: UInt64 = 0x1000
            for _ in 0..<2048 {
              guard let ticket = accountant.admit(chargeProof(nextAllocation, bytes: 16))
              else { return XCTFail("initial admission refused") }
              live.append(ticket)
              nextAllocation &+= 1
            }
            flat("kmetal memory pressure lifecycle", iterations: 40_000, batch: 4000) { iteration in
              let position = iteration % live.count
              let old = live[position]
              guard let alias = accountant.beginAlias(old),
                let use = accountant.beginUse(old, kind: .dmaTranslation),
                accountant.endUse(use),
                accountant.endAlias(alias),
                accountant.retire(old, chargeReleased: { true }) == .released,
                let replacement = accountant.admit(chargeProof(nextAllocation, bytes: 16))
              else { return false }
              live[position] = replacement
              nextAllocation &+= 1
              return true
            }
            let snapshot = accountant.snapshot()
            XCTAssertEqual(snapshot.allocationCount, 2048)
            XCTAssertEqual(snapshot.totalBytes, 2048 * 16)
          }
        }
      }
    }
  }
}
