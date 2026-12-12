import TarwinGPU
@testable import TarwinGPUMemoryObjects
import TarwinKMetal
import TarwinObject
import XCTest

/// Behavioral tests of verified-program memory lifetimes. Admission uses the
/// real context registry, program registry, charged allocation and memory
/// accountant, so rollback proves no executable program generation can exist
/// without its allocation reference.
final class KMetalProgramMemoryCompositionTests: XCTestCase {
  private func withProgramFixture(
    charge: UInt64,
    useCapacity: Int = 64,
    _ body: (
      inout GpuAllocation, GpuKMetalMemoryAllocationAdmission,
      inout GpuProgramRegistry, GpuContextProof, GpuAdapterFamily,
      inout KMetalMemoryAccountant, inout ProcessExecution, inout JobTree
    ) -> Void
  ) {
    withChargedSystemRingComposition(
      allocationBytes: compositionBytes, memoryPages: 3,
      entitlements: TarwinEntitlement.kmetal(1)!
    ) { allocation, proof, _, _, _, _, _, client, tree in
      var contextSlots = [GpuContextSlot](repeating: GpuContextSlot(), count: 1)
      contextSlots.withUnsafeMutableBufferPointer { contextSlots in
        guard var contexts = GpuContextRegistry(slots: contextSlots),
          let context = contexts.create(
            client: client, tree: tree, adapter: compositionAdapterFacts,
            operations: GpuOperationClass.compute),
          let family = GpuAdapterFamily(
            adapter: compositionAdapterFacts, family: 7, revision: 3, engines: 1)
        else { return XCTFail("program context fixture refused") }
        var programSlots = [GpuProgramSlot](repeating: GpuProgramSlot(), count: 2)
        programSlots.withUnsafeMutableBufferPointer { slots in
          guard var programs = GpuProgramRegistry(slots: slots)
          else { return XCTFail("program registry fixture refused") }
          withCompositionAccountant(useCapacity: useCapacity) { accountant in
            guard case .admitted(let admission) = GpuKMetalMemoryComposition.admit(
              allocation: allocation, backing: .system(proof), adapter: compositionAdapterFacts,
              accountant: &accountant,
              charge: charge)
            else { return XCTFail("program allocation admission refused") }
            body(&allocation, admission, &programs, context, family, &accountant, &client, &tree)
          }
        }
      }
    }
  }

  private func evidence(
    form: GpuProgramForm = .verifiedBinary,
    bytes: UInt64 = 512
  ) -> GpuProgramEvidence {
    GpuProgramEvidence(
      form: form, verifier: 91, family: 7, revision: 3, engine: 1,
      digest: GpuProgramDigest(1, 2, 3, 4), bytes: bytes, debugInformation: true)
  }

  func testProgramAdmissionPinsBinaryAllocationUntilGenerationRemoval() {
    withProgramFixture(charge: 0x9600) {
      allocation, admission, programs, context, family, accountant, client, tree in
      let result = GpuKMetalMemoryComposition.admitProgramMemory(
        registry: &programs, admission: admission, context: context,
        family: family, evidence: evidence(), allocation: allocation,
        operation: GpuOperationClass.compute, client: client, tree: tree,
        accountant: &accountant)
      guard case .admitted(let lease) = result else {
        return XCTFail("exact program memory admission refused: \(result)")
      }
      XCTAssertEqual(lease.program.allocation, allocation.id)
      XCTAssertEqual(lease.program.bytes, 512)
      XCTAssertTrue(lease.program.debugInformation)
      XCTAssertEqual(accountant.resolveUse(lease.execution)?.kind, .execution)
      XCTAssertEqual(accountant.snapshot().useCount, 1)
      XCTAssertEqual(accountant.snapshot().referencedBytes, compositionBytes)
      XCTAssertEqual(programs.count, 1)

      XCTAssertFalse(
        GpuKMetalMemoryComposition.endProgramLease(
          lease, program: lease.program, registry: programs, accountant: &accountant) && programs.count == 1,
        "this helper cannot validly end while the admitted generation still exists")
      XCTAssertEqual(accountant.snapshot().useCount, 1)
      XCTAssertTrue(programs.remove(lease.program.program, referencesDrained: { true }))
      XCTAssertTrue(
        GpuKMetalMemoryComposition.endProgramLease(
          lease, program: lease.program, registry: programs, accountant: &accountant))
      XCTAssertEqual(accountant.snapshot().useCount, 0)
      XCTAssertEqual(accountant.snapshot().referencedBytes, 0)
      XCTAssertFalse(
        GpuKMetalMemoryComposition.endProgramLease(
          lease, program: lease.program, registry: programs, accountant: &accountant),
        "a removed program generation cannot consume its execution reference twice")
    }
  }

  func testRegistryRefusalRollsBackTheExecutionReference() {
    withProgramFixture(charge: 0x9601) {
      allocation, admission, programs, context, family, accountant, client, tree in
      let result = GpuKMetalMemoryComposition.admitProgramMemory(
        registry: &programs, admission: admission, context: context,
        family: family, evidence: evidence(form: .sourceText), allocation: allocation,
        operation: GpuOperationClass.compute, client: client, tree: tree,
        accountant: &accountant)
      guard case .programRefused = result else {
        return XCTFail("source text did not remain a program refusal: \(result)")
      }
      XCTAssertEqual(programs.count, 0)
      XCTAssertEqual(accountant.snapshot().useCount, 0,
        "a refused program admission cannot keep an execution reference")
    }
  }

  func testForeignAllocationCompositionPublishesNeitherProgramNorUse() {
    withProgramFixture(charge: 0x9602) {
      allocation, _, programs, context, family, accountant, client, tree in
      withChargedSystemComposition(allocationID: 261) { foreignAllocation, foreignProof, _ in
        guard case .admitted(let foreignAdmission) = GpuKMetalMemoryComposition.admit(
          allocation: foreignAllocation, backing: .system(foreignProof),
          adapter: compositionAdapterFacts, accountant: &accountant,
          charge: 0x9603)
        else { return XCTFail("foreign program allocation admission refused") }
        let result = GpuKMetalMemoryComposition.admitProgramMemory(
          registry: &programs, admission: foreignAdmission, context: context,
          family: family, evidence: evidence(), allocation: allocation,
          operation: GpuOperationClass.compute, client: client, tree: tree,
          accountant: &accountant)
        guard case .memoryRefused(.wrongComposition) = result else {
          return XCTFail("another allocation composed as program memory: \(result)")
        }
        XCTAssertEqual(programs.count, 0)
        XCTAssertEqual(accountant.snapshot().useCount, 0)
      }
    }
  }

  func testReferenceCapacityPublishesNeitherProgramNorUse() {
    withProgramFixture(charge: 0x9604, useCapacity: 1) {
      allocation, admission, programs, context, family, accountant, client, tree in
      guard let filler = accountant.beginUse(admission.ticket, kind: .firmware)
      else { return XCTFail("fixture could not occupy the reference slot") }
      let result = GpuKMetalMemoryComposition.admitProgramMemory(
        registry: &programs, admission: admission, context: context,
        family: family, evidence: evidence(), allocation: allocation,
        operation: GpuOperationClass.compute, client: client, tree: tree,
        accountant: &accountant)
      guard case .memoryRefused(.referenceCapacity) = result else {
        return XCTFail("a full reference ledger did not refuse program memory: \(result)")
      }
      XCTAssertEqual(programs.count, 0)
      XCTAssertEqual(accountant.snapshot().useCount, 1)
      XCTAssertTrue(accountant.endUse(filler))
    }
  }

  func testEndValidatesExactProgramProofAndExecutionKind() {
    withProgramFixture(charge: 0x9605) {
      allocation, admission, programs, context, family, accountant, client, tree in
      let result = GpuKMetalMemoryComposition.admitProgramMemory(
        registry: &programs, admission: admission, context: context,
        family: family, evidence: evidence(), allocation: allocation,
        operation: GpuOperationClass.compute, client: client, tree: tree,
        accountant: &accountant)
      guard case .admitted(let lease) = result else {
        return XCTFail("exact program memory admission refused: \(result)")
      }
      guard let wrongKindUse = accountant.beginUse(admission.ticket, kind: .gpuTranslation)
      else { return XCTFail("fixture could not make a wrong-kind use") }
      let wrongKindLease = GpuKMetalProgramLease(
        program: lease.program, allocation: lease.allocation, execution: wrongKindUse)
      let secondResult = GpuKMetalMemoryComposition.admitProgramMemory(
        registry: &programs, admission: admission, context: context,
        family: family,
        evidence: GpuProgramEvidence(
          form: .verifiedBinary, verifier: 91, family: 7, revision: 3, engine: 1,
          digest: GpuProgramDigest(5, 6, 7, 8), bytes: 256),
        allocation: allocation, operation: GpuOperationClass.compute,
        client: client, tree: tree, accountant: &accountant)
      guard case .admitted(let secondLease) = secondResult else {
        return XCTFail("second program fixture refused: \(secondResult)")
      }
      XCTAssertEqual(accountant.snapshot().useCount, 3)

      XCTAssertTrue(programs.remove(lease.program.program, referencesDrained: { true }))
      XCTAssertFalse(
        GpuKMetalMemoryComposition.endProgramLease(
          wrongKindLease, program: lease.program, registry: programs, accountant: &accountant),
        "a GPU-translation ticket is not the program object's execution lifetime")
      XCTAssertFalse(
        GpuKMetalMemoryComposition.endProgramLease(
          lease, program: secondLease.program, registry: programs, accountant: &accountant),
        "another live or drained program generation is not this lease's exact proof")
      XCTAssertEqual(accountant.snapshot().useCount, 3)
      XCTAssertTrue(
        GpuKMetalMemoryComposition.endProgramLease(
          lease, program: lease.program, registry: programs, accountant: &accountant))
      XCTAssertEqual(accountant.snapshot().useCount, 2)

      XCTAssertTrue(programs.remove(secondLease.program.program, referencesDrained: { true }))
      XCTAssertTrue(
        GpuKMetalMemoryComposition.endProgramLease(
          secondLease, program: secondLease.program, registry: programs,
          accountant: &accountant))
      XCTAssertEqual(accountant.snapshot().useCount, 1)
      XCTAssertTrue(accountant.endUse(wrongKindUse))
      XCTAssertEqual(accountant.snapshot().useCount, 0)
    }
  }
}

extension KMetalProgramMemoryCompositionTests {
  func testDeviceLocalProgramAdmissionUsesTheExactApertureAllocation() {
    gpuMemoryAccounting(entitlements: TarwinEntitlement.kmetal(1)!) { client, driver, tree in
      guard case .installed(let name) = driver.install(client.header, rights: 0)
      else { return XCTFail() }
      let noRetire: (UnsafePointer<ObjectHeader>) -> Void = { _ in XCTFail() }
      var footprint = GpuFootprint(member: client.member, limit: .max, objectLimit: 2)
      var allocation = GpuAllocation(id: 281, bytes: compositionBytes, backing: .deviceLocal)!
      XCTAssertTrue(
        footprint.charge(
          &allocation, client: client, name: name, driver: driver.reader,
          nonGpu: client.member.fixedFootprint, tree: tree, retire: noRetire))
      let harness = GpuMemoryObjectsHarness(objects: 8, frames: 32, physicalPages: 8...15)
      let deviceStorage = UnsafeMutableBufferPointer<DeviceMemoryRecord>.allocate(capacity: 4)
      deviceStorage.initialize(repeating: DeviceMemoryRecord())
      defer {
        deviceStorage.deinitialize()
        deviceStorage.deallocate()
      }
      let apertureBase = UInt64(8 * testPageBytes)
      guard let aperture = GpuMemoryAperture(
        deviceBase: apertureBase, deviceBytes: UInt64(8 * testPageBytes),
        cpuBase: apertureBase, cpuBytes: UInt64(8 * testPageBytes),
        pageBytes: UInt64(testPageBytes)),
        var table = DeviceMemoryTable(
          storage: deviceStorage, aperture: aperture, device: compositionDevice)
      else { return XCTFail("device aperture fixture refused") }
      guard let object = GpuDeviceMemoryObjects.createRegistered(
        objects: harness.memory.objects, table: &table,
        base: apertureBase, bytes: compositionBytes, cpuVisible: false)
      else { return XCTFail("device memory object was not registered") }
      let memory = harness.publish(object)
      defer { harness.releaseHeader(memory) }
      guard let proof = GpuDeviceMemoryObjects.bind(
        allocation: &allocation, memoryObject: object, memory: memory,
        composition: harness.memory, table: &table,
        base: apertureBase, slotEpoch: compositionEpoch)
      else { return XCTFail("device memory object did not bind") }

      var contextSlots = [GpuContextSlot](repeating: GpuContextSlot(), count: 1)
      contextSlots.withUnsafeMutableBufferPointer { contextSlots in
        guard var contexts = GpuContextRegistry(slots: contextSlots),
          let context = contexts.create(
            client: client, tree: tree, adapter: compositionAdapterFacts,
            operations: GpuOperationClass.compute),
          let family = GpuAdapterFamily(
            adapter: compositionAdapterFacts, family: 7, revision: 3, engines: 1)
        else { return XCTFail("device-local program context fixture refused") }
        var programSlots = [GpuProgramSlot](repeating: GpuProgramSlot(), count: 1)
        programSlots.withUnsafeMutableBufferPointer { slots in
          guard var programs = GpuProgramRegistry(slots: slots)
          else { return XCTFail("device-local program registry fixture refused") }
          withCompositionAccountant { accountant in
            guard case .admitted(let admission) = GpuKMetalMemoryComposition.admit(
              allocation: allocation, backing: .deviceLocal(proof),
              adapter: compositionAdapterFacts, accountant: &accountant,
              charge: 0x9606)
            else { return XCTFail("device-local program allocation admission refused") }
            let result = GpuKMetalMemoryComposition.admitProgramMemory(
              registry: &programs, admission: admission, context: context,
              family: family,
              evidence: GpuProgramEvidence(
                form: .verifiedBinary, verifier: 91, family: 7, revision: 3,
                engine: 1, digest: GpuProgramDigest(9, 10, 11, 12), bytes: 1024),
              allocation: allocation, operation: GpuOperationClass.compute,
              client: client, tree: tree, accountant: &accountant)
            guard case .admitted(let lease) = result else {
              return XCTFail("device-local program memory admission refused: \(result)")
            }
            XCTAssertEqual(lease.program.allocation, allocation.id)
            XCTAssertEqual(accountant.resolveUse(lease.execution)?.kind, .execution)
            XCTAssertEqual(accountant.snapshot().useCount, 1)
            XCTAssertEqual(accountant.snapshot().referencedBytes, compositionBytes)
            XCTAssertTrue(programs.remove(lease.program.program, referencesDrained: { true }))
            XCTAssertTrue(
              GpuKMetalMemoryComposition.endProgramLease(
                lease, program: lease.program, registry: programs,
                accountant: &accountant))
            XCTAssertEqual(accountant.snapshot().useCount, 0)
            XCTAssertEqual(accountant.snapshot().referencedBytes, 0)
          }
        }
      }
    }
  }
}
