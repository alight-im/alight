import Foundation
import TarwinGPU
import TarwinGPUMemoryObjects
import TarwinKMetal
import TarwinObject
import XCTest

private let firmwareCompositionBytes = UInt64(4096)

private func firmwareCompositionEvidence(
  bytes: UInt64 = firmwareCompositionBytes
) -> KMetalFirmwareEvidence {
  KMetalFirmwareEvidence(
    form: .verifiedImage, verifier: 91, family: 7,
    hardwareRevision: 3, firmwareRevision: 19, interface: 5,
    digest: KMetalFirmwareDigest(1, 2, 3, 4), bytes: bytes)
}

private func firmwareCompositionMemory(
  allocation: UInt64 = 141,
  bytes: UInt64 = firmwareCompositionBytes,
  slotEpoch: UInt64 = compositionEpoch,
  address: UInt64 = 0x20_0000
) -> KMetalFirmwareMemoryProof {
  KMetalFirmwareMemoryProof(
    allocation: allocation, translation: 81, address: address,
    offset: 0, bytes: bytes, access: KMetalBufferAccess.deviceRead,
    slotEpoch: slotEpoch, frozen: true)
}

private func firmwareCompositionBacking(
  allocation: UInt64 = 141,
  backing: GpuBacking = .firmwareResident,
  bytes: UInt64 = firmwareCompositionBytes,
  address: UInt64 = 0x20_0000
) -> GpuKMetalFirmwareImageBacking? {
  GpuKMetalFirmwareImageBacking(
    memory: firmwareCompositionMemory(
      allocation: allocation, bytes: bytes, address: address),
    backing: backing, device: compositionDevice)
}

private func occupyOnlyUseSlot(_ accountant: inout KMetalMemoryAccountant) {
  guard let proof = KMetalMemoryChargeProof(
    allocation: 900, process: 901, adapter: compositionAdapter, epoch: compositionEpoch,
    charge: 902, bytes: 64, backing: .system),
    let ticket = accountant.admit(proof),
    accountant.beginUse(ticket, kind: .execution, cpuReadable: false) != nil
  else { return XCTFail("use-slot fixture refused") }
}

private func withFirmwareCompositionController(
  capacity: Int = 8,
  _ body: (inout KMetalFirmwareController) -> Void
) {
  var imageSlots = [KMetalFirmwareImageSlot](repeating: KMetalFirmwareImageSlot(), count: capacity)
  imageSlots.withUnsafeMutableBufferPointer { slots in
    guard let adapter = KMetalFirmwareAdapter(
      adapter: compositionAdapter, family: 7, hardwareRevision: 3,
      epoch: compositionEpoch, preservesExecutionState: false),
      var firmware = KMetalFirmwareController(
        slots: slots, adapter: adapter, initialPhase: .stopped)
    else { return XCTFail("firmware controller setup refused") }
    body(&firmware)
  }
}

private func withChargedFirmwareAllocation(
  backing: GpuBacking = .firmwareResident,
  _ body: (inout GpuAllocation) -> Void
) {
  gpuMemoryAccounting { client, driver, tree in
    guard case .installed(let name) = driver.install(client.header, rights: 0) else {
      return XCTFail("driver handle refused")
    }
    let noRetire: (UnsafePointer<ObjectHeader>) -> Void = { _ in XCTFail() }
    var footprint = GpuFootprint(member: client.member, limit: .max, objectLimit: 2)
    var allocation = GpuAllocation(id: 141, bytes: firmwareCompositionBytes, backing: backing)!
    XCTAssertTrue(
      footprint.charge(
        &allocation, client: client, name: name, driver: driver.reader,
        nonGpu: client.member.fixedFootprint, tree: tree, retire: noRetire))
    body(&allocation)
  }
}

/// Firmware-image memory composition joins image lifetime to unique process
/// charging and pressure references (Tarwin.md sections 22.5 and 22.7).
final class KMetalFirmwareMemoryCompositionTests: XCTestCase {
  func testFirmwareImageBytesCountOnceUntilStartTranslationAndChargeDrain() {
    withChargedFirmwareAllocation { allocation in
      withCompositionAccountant { accountant in
        withFirmwareCompositionController { firmware in
          guard let backing = firmwareCompositionBacking() else { return XCTFail() }
          let admission = GpuKMetalFirmwareMemoryComposition.admitFirmwareImage(
            allocation: allocation, backing: backing,
            evidence: firmwareCompositionEvidence(), adapter: compositionAdapterFacts,
            accountant: &accountant, firmware: &firmware, charge: 0x9100)
          guard case .admitted(let lease) = admission else {
            return XCTFail("exact firmware memory composition refused: \(admission)")
          }
          XCTAssertEqual(firmware.imageCount, 1)
          var snapshot = accountant.snapshot()
          XCTAssertEqual(snapshot.totalBytes, firmwareCompositionBytes)
          XCTAssertEqual(snapshot.firmwareResidentBytes, firmwareCompositionBytes)
          XCTAssertEqual(snapshot.systemBytes, 0)
          XCTAssertEqual(snapshot.deviceLocalBytes, 0)
          XCTAssertEqual(snapshot.useCount, 1,
            "one image admission is one reference, not a second allocation charge")

          guard let start = GpuKMetalFirmwareMemoryComposition.beginFirmwareStart(
            lease, accountant: &accountant, firmware: &firmware)
          else { return XCTFail("firmware start composition refused") }
          XCTAssertEqual(accountant.snapshot().useCount, 2)
          XCTAssertEqual(
            firmware.complete(start.transaction, evidence: .completed(.running)), .accepted)
          XCTAssertFalse(
            GpuKMetalFirmwareMemoryComposition.firmwareStartReferenceDrained(
              start, image: lease, accountant: &accountant, firmware: &firmware),
            "an active image is not positive drain evidence")
          guard let stop = firmware.beginStop() else { return XCTFail("stop refused") }
          XCTAssertEqual(firmware.complete(stop, evidence: .completed(.stopped)), .accepted)
          XCTAssertTrue(
            GpuKMetalFirmwareMemoryComposition.firmwareStartReferenceDrained(
              start, image: lease, accountant: &accountant, firmware: &firmware))
          XCTAssertFalse(
            GpuKMetalFirmwareMemoryComposition.firmwareStartReferenceDrained(
              start, image: lease, accountant: &accountant, firmware: &firmware),
            "one exact start reference cannot be drained twice")
          XCTAssertEqual(accountant.snapshot().useCount, 1)

          XCTAssertEqual(
            GpuKMetalFirmwareMemoryComposition.retireFirmwareImage(
              lease, accountant: &accountant, firmware: &firmware,
              translationDrained: { false }),
            .draining)
          XCTAssertEqual(accountant.snapshot().useCount, 1)
          XCTAssertEqual(accountant.snapshot().totalBytes, firmwareCompositionBytes)
          XCTAssertEqual(
            GpuKMetalFirmwareMemoryComposition.retireFirmwareImage(
              lease, accountant: &accountant, firmware: &firmware,
              translationDrained: { true }),
            .released)
          snapshot = accountant.snapshot()
          XCTAssertEqual(snapshot.useCount, 0)
          XCTAssertEqual(snapshot.totalBytes, firmwareCompositionBytes,
            "image retirement ends the reference; only charge release retires bytes")
          XCTAssertEqual(firmware.imageCount, 0)

          XCTAssertEqual(
            GpuKMetalFirmwareMemoryComposition.retireFirmwareAllocation(
              lease, accountant: &accountant, chargeReleased: { false }),
            .draining)
          XCTAssertEqual(accountant.snapshot().retiringBytes, firmwareCompositionBytes)
          XCTAssertEqual(
            GpuKMetalFirmwareMemoryComposition.retireFirmwareAllocation(
              lease, accountant: &accountant, chargeReleased: { true }),
            .released)
          XCTAssertEqual(accountant.snapshot().totalBytes, 0)
        }
      }
    }
  }

  func testReferenceCapacityFailureRollsBackBothNeverPublishedAdmissions() {
    withChargedFirmwareAllocation { allocation in
      withCompositionAccountant(useCapacity: 1) { accountant in
        withFirmwareCompositionController { firmware in
          occupyOnlyUseSlot(&accountant)
          guard let backing = firmwareCompositionBacking() else { return XCTFail() }
          let admission = GpuKMetalFirmwareMemoryComposition.admitFirmwareImage(
            allocation: allocation, backing: backing,
            evidence: firmwareCompositionEvidence(), adapter: compositionAdapterFacts,
            accountant: &accountant, firmware: &firmware, charge: 0x9101)
          guard case .refused(.referenceCapacity) = admission else {
            return XCTFail("occupied use storage admitted a second reference: \(admission)")
          }
          XCTAssertEqual(firmware.imageCount, 0,
            "the never-published firmware admission was rolled back")
          let snapshot = accountant.snapshot()
          XCTAssertEqual(snapshot.allocationCount, 1)
          XCTAssertEqual(snapshot.totalBytes, 64)
          XCTAssertEqual(snapshot.useCount, 1)
        }
      }
    }
  }

  func testMismatchedResidenceAndForeignEpochChangeNeitherOwner() {
    withChargedFirmwareAllocation { allocation in
      withCompositionAccountant { accountant in
        withFirmwareCompositionController { firmware in
          XCTAssertNil(
            firmwareCompositionBacking(address: UInt64.max - firmwareCompositionBytes + 1),
            "a wrapping device-address extent became firmware memory backing")
          guard let wrongResidence = firmwareCompositionBacking(backing: .system),
            let backing = firmwareCompositionBacking()
          else { return XCTFail() }
          XCTAssertEqual(
            GpuKMetalFirmwareMemoryComposition.admitFirmwareImage(
              allocation: allocation, backing: wrongResidence,
              evidence: firmwareCompositionEvidence(), adapter: compositionAdapterFacts,
              accountant: &accountant, firmware: &firmware, charge: 0x9102),
            .refused(.allocationMismatch))
          let foreignEpoch = GpuAdapterFacts(
            adapter: compositionAdapter, device: compositionDevice,
            slotEpoch: compositionEpoch + 1, supportedOperations: GpuOperationClass.compute,
            capabilities: 0, replacing: false)!
          XCTAssertEqual(
            GpuKMetalFirmwareMemoryComposition.admitFirmwareImage(
              allocation: allocation, backing: backing,
              evidence: firmwareCompositionEvidence(), adapter: foreignEpoch,
              accountant: &accountant, firmware: &firmware, charge: 0x9103),
            .refused(.compositionMismatch))
          XCTAssertEqual(firmware.imageCount, 0)
          XCTAssertEqual(accountant.snapshot().allocationCount, 0)
          XCTAssertEqual(accountant.snapshot().totalBytes, 0)
        }
      }
    }
  }

  func testAdmissionRollbackCostDoesNotGrowWithRetiredHistory() {
    func nanoseconds() -> UInt64 {
      var time = timespec()
      clock_gettime(CLOCK_MONOTONIC, &time)
      return UInt64(time.tv_sec) &* 1_000_000_000 &+ UInt64(time.tv_nsec)
    }
    withChargedFirmwareAllocation { allocation in
      withCompositionAccountant(useCapacity: 1) { accountant in
        withFirmwareCompositionController { firmware in
          occupyOnlyUseSlot(&accountant)
          guard let backing = firmwareCompositionBacking() else { return XCTFail() }
          var batchTimes: [UInt64] = []
          var refused = 0
          for _ in 0..<10 {
            let started = nanoseconds()
            for _ in 0..<500 {
              let admission = GpuKMetalFirmwareMemoryComposition.admitFirmwareImage(
                allocation: allocation, backing: backing,
                evidence: firmwareCompositionEvidence(), adapter: compositionAdapterFacts,
                accountant: &accountant, firmware: &firmware, charge: 0x9104)
              guard case .refused(.referenceCapacity) = admission else {
                return XCTFail("rollback benchmark admitted unexpectedly: \(admission)")
              }
              refused += 1
            }
            batchTimes.append(nanoseconds() - started)
          }
          XCTAssertEqual(refused, 5000)
          XCTAssertEqual(firmware.imageCount, 0)
          XCTAssertEqual(accountant.snapshot().allocationCount, 1)
          print("firmware memory admission rollback times (ns per 500): \(batchTimes)")
          if let first = batchTimes.first, let last = batchTimes.last {
            XCTAssertLessThan(last, first * 4 + 20_000,
              "generation-indexed rollback scanned retired firmware or allocation history")
          }
        }
      }
    }
  }
}
