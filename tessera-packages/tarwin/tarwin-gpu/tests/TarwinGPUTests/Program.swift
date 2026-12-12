@testable import TarwinGPU
import TarwinObject
import XCTest

func programSlots<T>(
  _ count: Int, _ body: (UnsafeMutableBufferPointer<GpuProgramSlot>) -> T
) -> T {
  let slots = UnsafeMutableBufferPointer<GpuProgramSlot>.allocate(capacity: count)
  slots.initialize(repeating: GpuProgramSlot())
  defer {
    slots.deinitialize()
    slots.deallocate()
  }
  return body(slots)
}

func programEvidence(
  form: GpuProgramForm = .verifiedBinary, verifier: UInt64 = 12, family: UInt16 = 6,
  revision: UInt32 = 2, engine: UInt64 = 1, digest: GpuProgramDigest = .init(1, 2, 3, 4),
  bytes: UInt64 = 4096, debugInformation: Bool = false
) -> GpuProgramEvidence {
  GpuProgramEvidence(
    form: form, verifier: verifier, family: family, revision: revision, engine: engine,
    digest: digest, bytes: bytes, debugInformation: debugInformation)
}

final class GpuProgramTests: XCTestCase {
  private let both = GpuOperationClass.render | GpuOperationClass.compute

  func testOnlyAVerifiedBinaryForThisAdapterIsAdmitted() {
    protectedPresentationFixture(operations: both) {
      client, tree, _, adapter, context, _, _, _, allocation in
      programSlots(2) { storage in
        guard var programs = GpuProgramRegistry(slots: storage),
          let family = GpuAdapterFamily(adapter: adapter, family: 6, revision: 2, engines: 0b11)
        else { return XCTFail("setup rejected") }
        func admit(
          _ evidence: GpuProgramEvidence, operation: UInt64 = GpuOperationClass.compute
        ) -> GpuProgramProof? {
          programs.admit(
            context: context, family: family, evidence: evidence, allocation: allocation,
            operation: operation, client: client, tree: tree)
        }
        XCTAssertNil(admit(programEvidence(form: .sourceText)), "source text reached a driver")
        XCTAssertNil(admit(programEvidence(form: .intermediate)), "IR reached a driver")
        XCTAssertNil(admit(programEvidence(form: .unverifiedMachineCode)))
        XCTAssertNil(admit(programEvidence(verifier: 0)), "a binary nobody verified ran")
        XCTAssertNil(admit(programEvidence(digest: .init(0, 0, 0, 0))))
        XCTAssertNil(admit(programEvidence(family: 7)), "another family's binary ran")
        XCTAssertNil(admit(programEvidence(revision: 3)), "another revision's binary ran")
        XCTAssertNil(admit(programEvidence(engine: 0b100)), "an absent engine ran a program")
        XCTAssertNil(admit(programEvidence(engine: 0b11)), "a program named two engines")
        XCTAssertNil(admit(programEvidence(bytes: 1 << 20)), "a binary exceeded its allocation")
        XCTAssertNil(admit(programEvidence(bytes: 0)))
        XCTAssertNil(admit(programEvidence(), operation: both), "one program held two classes")
        XCTAssertNil(admit(programEvidence(), operation: GpuOperationClass.videoDecode))
        XCTAssertEqual(programs.count, 0)
        guard let program = admit(programEvidence(engine: 0b10)) else {
          return XCTFail("verified binary rejected")
        }
        XCTAssertEqual(program.digest, GpuProgramDigest(1, 2, 3, 4))
        XCTAssertEqual(program.allocation, allocation.id)
        XCTAssertEqual(programs.count, 1)
        XCTAssertNotNil(
          programs.proof(
            for: program.program, context: context, engine: 0b10, client: client, tree: tree))
        XCTAssertNil(
          programs.proof(
            for: program.program, context: context, engine: 0b01, client: client, tree: tree),
          "a program ran on an engine it was not verified for")
      }
    }
  }

  func testAdmissionNeedsAChargedAllocationAndTheLiveEpoch() {
    protectedPresentationFixture(operations: both) {
      client, tree, _, adapter, context, _, _, _, allocation in
      programSlots(1) { storage in
        guard var programs = GpuProgramRegistry(slots: storage),
          let family = GpuAdapterFamily(adapter: adapter, family: 6, revision: 2, engines: 1),
          let newer = GpuAdapterFacts(
            adapter: 44, device: 55, slotEpoch: 78,
            supportedOperations: GpuOperationClass.compute, capabilities: 0, replacing: false),
          let newerFamily = GpuAdapterFamily(adapter: newer, family: 6, revision: 2, engines: 1)
        else { return XCTFail("setup rejected") }
        let uncharged = GpuAllocation(id: 99, bytes: 8192, backing: .system)!
        XCTAssertNil(
          programs.admit(
            context: context, family: family, evidence: programEvidence(),
            allocation: uncharged, operation: GpuOperationClass.compute, client: client,
            tree: tree), "an uncharged binary was admitted")
        XCTAssertNil(
          programs.admit(
            context: context, family: newerFamily, evidence: programEvidence(),
            allocation: allocation, operation: GpuOperationClass.compute, client: client,
            tree: tree), "family facts of another epoch admitted a program")
        XCTAssertNil(GpuAdapterFamily(adapter: adapter, family: 0, revision: 2, engines: 1))
        XCTAssertNil(GpuAdapterFamily(adapter: adapter, family: 6, revision: 2, engines: 0))
        XCTAssertNotNil(
          programs.admit(
            context: context, family: family, evidence: programEvidence(),
            allocation: allocation, operation: GpuOperationClass.compute, client: client,
            tree: tree))
        XCTAssertNil(
          programs.admit(
            context: context, family: family, evidence: programEvidence(),
            allocation: allocation, operation: GpuOperationClass.compute, client: client,
            tree: tree), "capacity was exceeded")
      }
    }
  }

  func testUseFollowsLiveEntitlementsAndRemovalIsDrainGated() {
    guard let render = TarwinEntitlement.kmetal(0), let compute = TarwinEntitlement.kmetal(1)
    else { return XCTFail() }
    protectedPresentationFixture(operations: both, entitlements: render | compute) {
      client, tree, child, adapter, context, _, _, _, allocation in
      programSlots(1) { storage in
        guard var programs = GpuProgramRegistry(slots: storage),
          let family = GpuAdapterFamily(adapter: adapter, family: 6, revision: 2, engines: 1),
          let program = programs.admit(
            context: context, family: family, evidence: programEvidence(),
            allocation: allocation, operation: GpuOperationClass.compute, client: client,
            tree: tree)
        else { return XCTFail("setup rejected") }
        XCTAssertTrue(programs.contains(program.program))
        XCTAssertFalse(programs.remove(program.program, referencesDrained: { false }))
        XCTAssertTrue(programs.contains(program.program),
          "a refused drain leaves the exact generation live")
        XCTAssertNotNil(
          programs.proof(
            for: program.program, context: context, engine: 1, client: client, tree: tree))
        var narrowed = tree.policy(child)!
        narrowed.entitlements = render
        XCTAssertTrue(tree.tighten(child, to: narrowed))
        XCTAssertNil(
          programs.proof(
            for: program.program, context: context, engine: 1, client: client, tree: tree),
          "a revoked compute entitlement still ran a program")
        XCTAssertNil(
          programs.admit(
            context: context, family: family, evidence: programEvidence(),
            allocation: allocation, operation: GpuOperationClass.compute, client: client,
            tree: tree))
        XCTAssertTrue(programs.remove(program.program, referencesDrained: { true }))
        XCTAssertFalse(programs.contains(program.program),
          "a drained generation is no longer live removal evidence")
        XCTAssertFalse(programs.remove(program.program, referencesDrained: { true }))
        guard
          let again = programs.admit(
            context: context, family: family, evidence: programEvidence(),
            allocation: allocation, operation: GpuOperationClass.render, client: client,
            tree: tree)
        else { return XCTFail("slot reuse rejected") }
        XCTAssertNotEqual(again.program, program.program)
        XCTAssertNil(
          programs.proof(
            for: program.program, context: context, engine: 1, client: client, tree: tree),
          "a removed program resolved")
      }
    }
  }

  func testInspectionProofAdmitsOnlyLiveDebuggableProgramsToExactInspectors() {
    guard let render = TarwinEntitlement.kmetal(0) else { return XCTFail() }
    protectedPresentationFixture(operations: both) {
      client, tree, child, adapter, context, _, _, _, allocation in
      programSlots(2) { storage in
        guard var programs = GpuProgramRegistry(slots: storage),
          let family = GpuAdapterFamily(adapter: adapter, family: 6, revision: 2, engines: 1),
          let stripped = programs.admit(
            context: context, family: family, evidence: programEvidence(),
            allocation: allocation, operation: GpuOperationClass.compute, client: client,
            tree: tree),
          let debuggable = programs.admit(
            context: context, family: family,
            evidence: programEvidence(
              digest: .init(5, 6, 7, 8), debugInformation: true),
            allocation: allocation, operation: GpuOperationClass.compute, client: client,
            tree: tree)
        else { return XCTFail("setup rejected") }
        let owner = GpuInspector.owner(context.process)
        XCTAssertNil(
          programs.inspectionProof(for: stripped.program, context: context, inspector: owner),
          "a binary without debug information resolved for inspection")
        guard
          let proof = programs.inspectionProof(
            for: debuggable.program, context: context, inspector: owner)
        else { return XCTFail("owner inspection of a debuggable program rejected") }
        XCTAssertEqual(proof.program, debuggable.program)
        XCTAssertTrue(proof.debugInformation)
        XCTAssertNotNil(
          programs.inspectionProof(
            for: debuggable.program, context: context,
            inspector: .tool(target: context.process, rights: TarwinRights.inspect)))
        XCTAssertNil(
          programs.inspectionProof(
            for: debuggable.program, context: context,
            inspector: .tool(target: context.process, rights: TarwinRights.read)),
          "a handle without inspect rights resolved a debug session")
        XCTAssertNil(
          programs.inspectionProof(
            for: 0, context: context, inspector: owner),
          "a program ticket outside the registry resolved")
        let wrongEpoch = GpuContextProof(
          process: context.process, context: context.context, adapter: context.adapter,
          device: context.device, slotEpoch: context.slotEpoch + 1,
          operations: context.operations,
          effectiveEntitlements: context.effectiveEntitlements)
        XCTAssertNil(
          programs.inspectionProof(
            for: debuggable.program, context: wrongEpoch, inspector: owner),
          "a stale device epoch resolved a program for inspection")
        var narrowed = tree.policy(child)!
        narrowed.entitlements = render
        XCTAssertTrue(tree.tighten(child, to: narrowed))
        XCTAssertNil(
          programs.proof(
            for: debuggable.program, context: context, engine: 1, client: client, tree: tree),
          "a narrowed compute entitlement still executed the program")
        XCTAssertNotNil(
          programs.inspectionProof(for: debuggable.program, context: context, inspector: owner),
          "inspection wrongly required the program's execution entitlement")
        XCTAssertTrue(programs.remove(debuggable.program, referencesDrained: { true }))
        XCTAssertNil(
          programs.inspectionProof(for: debuggable.program, context: context, inspector: owner),
          "a removed program remained inspectable")
      }
    }
  }

  func testProgramBinaryIsNeverWritableWhereItExecutes() {
    guard let access = GpuProgramRegistry.translationAccess else { return XCTFail() }
    XCTAssertTrue(access.execute)
    XCTAssertFalse(access.write)
  }
}
