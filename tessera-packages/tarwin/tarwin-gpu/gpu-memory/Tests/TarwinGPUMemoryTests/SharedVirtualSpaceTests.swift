import TarwinDevice
import TarwinGPU
import TarwinGPUMemory
import TarwinMM
import TarwinObject
import XCTest

private func access(read: Bool = false, write: Bool = false, execute: Bool = false)
  -> GpuTranslationAccess
{
  GpuTranslationAccess(read: read, write: write, execute: execute)!
}
private let page = UInt64(pageBytes)

/// Tarwin §22.1 rule 3: a shared-virtual GPU address space uses the
/// process's page tables. Run over the real PASID domain of tarwin-device
/// and the real address space, object space and binding table of tarwin-mm.
final class SharedVirtualSpaceTests: XCTestCase {
  func testASpaceBindsTheProcessPageTablesAndAdmitsOnlyWhatTheProcessMapped() {
    withChargedClient { client, _, allocation in
      let host = SharedHost()
      let (writable, writableHeader) = host.object()
      let (readOnly, readOnlyHeader) = host.object()
      let (copied, copiedHeader) = host.object()
      let (code, codeHeader) = host.object(kind: .code, seal: true)
      XCTAssertNotNil(host.map(writable, at: 0))
      XCTAssertNotNil(host.map(readOnly, at: 8, .read))
      XCTAssertNotNil(host.map(copied, at: 16, private: true))
      XCTAssertNotNil(host.map(code, at: 24, .readExecute))
      guard var space = try? host.open(client) else { return XCTFail("the space was refused") }
      XCTAssertEqual(host.iommu.attached[space.pasid], host.memorySpace(client), "the IOMMU was not programmed")
      XCTAssertEqual(host.domain.pointee.binding(forProcess: client.id)?.pasid, space.pasid)
      XCTAssertEqual(space.space.kind, .sharedVirtual(pasid: space.pasid))

      func map(
        _ header: UnsafePointer<ObjectHeader>, at: Int, offset: UInt64 = 0, bytes: UInt64 = page,
        _ wanted: GpuTranslationAccess = access(read: true)
      ) -> GpuTranslation? {
        space.map(
          allocation: allocation, memory: header, address: sharedBase + UInt64(at) * page,
          allocationOffset: offset, bytes: bytes, access: wanted, userSpace: host.user.pointee,
          memory: host.memory.memory)
      }
      XCTAssertNil(map(writableHeader, at: 32), "an address the process has not mapped")
      XCTAssertNil(map(readOnlyHeader, at: 1), "a mapping of another Memory object")
      XCTAssertNil(map(writableHeader, at: 3), "a mapping that ends inside the allocation")
      XCTAssertNil(
        map(readOnlyHeader, at: 8, access(read: true, write: true)),
        "the device could write where the process cannot")
      XCTAssertNil(map(copiedHeader, at: 16), "a private copy stood in for the Memory object")
      XCTAssertNil(
        map(writableHeader, at: 1, access(execute: true)),
        "the device could fetch where the process cannot execute")
      XCTAssertEqual(space.space.count, 0)

      // The allocation starts at the object's second page, which the process
      // has at its second mapped page; its second page is admitted.
      guard let admitted = map(writableHeader, at: 1, offset: page, access(read: true, write: true))
      else { return XCTFail("the process's own mapping was refused") }
      XCTAssertEqual(admitted.gpuAddress, sharedBase + 2 * page, "not the process's address")
      XCTAssertEqual(
        admitted.backing,
        .processMapping(
          memory: writableHeader.pointee.koid, address: sharedBase + page, bytes: 2 * page))
      XCTAssertNotNil(map(readOnlyHeader, at: 8), "a read through a readable mapping")
      XCTAssertNotNil(
        map(codeHeader, at: 24, access(execute: true)),
        "a fetch through the process's executable mapping")
      XCTAssertNotNil(
        space.space.resolve(gpuAddress: sharedBase + 2 * page, bytes: page, access: access(write: true)))
      XCTAssertNil(
        space.space.resolve(gpuAddress: sharedBase, bytes: page, access: access(read: true)),
        "a mapped address that was never admitted resolved")

      // Device page requests get the process's own permissions through the
      // exact epoch of the live page-table binding.
      guard let writeRequest = host.request(pasid: space.pasid, page: 0, .deviceWrite),
        let executeRequest = host.request(pasid: space.pasid, page: 0, .execute)
      else { return XCTFail("a live binding did not authenticate its page request") }
      XCTAssertTrue(writeRequest.write)
      XCTAssertFalse(writeRequest.execute)
      XCTAssertNotEqual(writeRequest.pageTableEpoch, 0)
      XCTAssertFalse(executeRequest.write)
      XCTAssertTrue(executeRequest.execute)
      XCTAssertEqual(executeRequest.pageTableEpoch, writeRequest.pageTableEpoch)
      XCTAssertNotNil(host.service(pasid: space.pasid, page: 0, .deviceWrite))
      XCTAssertNotNil(host.service(pasid: space.pasid, page: 8, .deviceRead))
      XCTAssertNotNil(host.service(pasid: space.pasid, page: 24, .execute))
      XCTAssertNil(host.service(pasid: space.pasid, page: 0, .execute), "a fetch from a data page")
      XCTAssertNil(host.service(pasid: space.pasid, page: 8, .both), "a write to a read-only page")
      XCTAssertNil(
        host.request(pasid: space.pasid, page: 24, [.read, .write, .execute]),
        "a writable-executable request was authenticated")
      XCTAssertNil(host.service(pasid: space.pasid, page: 40, .deviceRead), "an unmapped page")
      XCTAssertNil(host.service(pasid: space.pasid + 1, page: 0, .deviceRead), "an unbound PASID")

      XCTAssertTrue(space.unmap(gpuAddress: sharedBase + 2 * page, bytes: page))
      XCTAssertNil(
        space.space.resolve(gpuAddress: sharedBase + 2 * page, bytes: page, access: access(read: true)))
      XCTAssertTrue(host.retire(&space))
    }
  }

  func testRetirementFollowsTheHardwareAndHoldsAdmittedRangesUntilWritesDrained() {
    withChargedClient { client, _, allocation in
      let host = SharedHost()
      let (object, header) = host.object()
      XCTAssertNotNil(host.map(object, at: 0))
      guard var space = try? host.open(client) else { return XCTFail("the space was refused") }
      let pasid = space.pasid
      func map() -> GpuTranslation? {
        space.map(
          allocation: allocation, memory: header, address: sharedBase, allocationOffset: 0,
          bytes: page, access: access(read: true), userSpace: host.user.pointee,
          memory: host.memory.memory)
      }
      XCTAssertNotNil(map())
      guard let staleRequest = host.request(pasid: pasid, page: 0, .deviceRead)
      else { return XCTFail("the live binding did not authenticate a page request") }

      host.iommu.stall = .drainingWrites
      XCTAssertFalse(host.retire(&space))
      XCTAssertEqual(
        host.iommu.steps,
        [.stoppingRequests, .detaching, .invalidatingIotlb, .invalidatingAtc, .drainingWrites])
      XCTAssertEqual(space.pending, .drainWrites)
      XCTAssertEqual(space.space.count, 1, "the range left before the device's writes drained")
      XCTAssertNil(
        space.space.resolve(gpuAddress: sharedBase, bytes: page, access: access(read: true)),
        "a retiring space resolved a command address")
      XCTAssertNil(map(), "a retiring space admitted a range")
      XCTAssertNil(host.service(pasid: pasid, page: 0, .deviceRead), "a retiring PASID was served")
      do {
        _ = try host.open(client, context: 45)
        XCTFail("a process was bound twice to one device")
      } catch { XCTAssertEqual(error as? GpuSharedVirtualRefusal, .alreadyBound) }
      XCTAssertNil(host.domain.pointee.freePasid().flatMap { $0 == pasid ? $0 : nil })
      XCTAssertNil(
        host.table.pointee.bind(device: sharedGroup, pasid: pasid, process: 77),
        "the memory manager's binding left before the page tables were released")

      // Still stalled: only the stalled step is asked again.
      XCTAssertFalse(host.retire(&space))
      XCTAssertEqual(host.iommu.steps.count, 6)
      XCTAssertEqual(host.iommu.steps.last, .drainingWrites)

      host.iommu.stall = nil
      XCTAssertTrue(host.retire(&space))
      XCTAssertEqual(
        Array(host.iommu.steps.suffix(2)), [.drainingWrites, .releasingPageTables])
      XCTAssertEqual(host.iommu.steps.count, 8, "a finished step was repeated")
      XCTAssertTrue(space.retired)
      XCTAssertEqual(space.space.count, 0)
      XCTAssertTrue(host.domain.pointee.isEmpty)
      XCTAssertNil(host.iommu.attached[pasid])
      XCTAssertTrue(host.retire(&space))
      XCTAssertEqual(host.iommu.steps.count, 8)

      // The PASID and the memory manager's binding are free again.
      guard var again = try? host.open(client, context: 46) else {
        return XCTFail("the process could not bind again after retirement")
      }
      XCTAssertEqual(again.pasid, pasid)
      XCTAssertNil(
        host.table.pointee.service(staleRequest, space: host.user.pointee),
        "a request of the retired page-table epoch became valid again after rebind")
      guard let replacement = host.request(pasid: pasid, page: 0, .deviceRead)
      else { return XCTFail("the replacement binding did not authenticate a page request") }
      XCTAssertNotEqual(replacement.pageTableEpoch, staleRequest.pageTableEpoch)
      XCTAssertNotNil(host.table.pointee.service(replacement, space: host.user.pointee))
      XCTAssertTrue(host.retire(&again))
    }
  }


  func testMemoryAndObjectProcessIdentitiesStaySeparate() {
    withChargedClient { client, _, _ in
      let host = SharedHost()
      do {
        _ = try host.open(client, memorySpace: 0)
        XCTFail("a zero memory-space identity was bound")
      } catch { XCTAssertEqual(error as? GpuSharedVirtualRefusal, .invalid) }
      XCTAssertTrue(host.domain.pointee.isEmpty)
      XCTAssertTrue(host.iommu.attached.isEmpty)

      let (object, _) = host.object()
      XCTAssertNotNil(host.map(object, at: 0))
      guard let space = try? host.open(client) else { return XCTFail("the space was refused") }
      XCTAssertEqual(space.memorySpace, host.memorySpace(client))
      XCTAssertNotEqual(space.memorySpace, client.id)
      guard let request = host.request(pasid: space.pasid, page: 0, .deviceRead)
      else { return XCTFail("the binding did not authenticate a page request") }
      XCTAssertEqual(request.process, host.memorySpace(client))
      XCTAssertNotEqual(request.process, client.id)
      XCTAssertNotNil(host.table.pointee.service(request, space: host.user.pointee))

      // The same hardware tuple is not a memory binding of the object-process
      // identity: a request restated in that namespace never receives an epoch.
      guard
        let wire = SvaPageRequest(
          pasid: space.pasid, address: sharedBase, access: .deviceRead, last: true,
          page: UInt64(pageBytes))
      else { return XCTFail() }
      XCTAssertNil(
        GpuSharedVirtualSpace.pageRequest(
          wire, kind: .pageRequestInterface, domain: host.domain.pointee,
          bindings: host.table.pointee, memorySpace: { $0 }))
      XCTAssertNotNil(
        space.pageRequest(
          wire, kind: .pageRequestInterface, domain: host.domain.pointee,
          bindings: host.table.pointee))
    }
  }

  func testBindingAuthenticatesExactLiveLeaseAndConsentBeforeAttach() {
    withChargedClient { client, _, _ in
      let host = SharedHost()
      func refusal(
        proof: SvaConsentProof, liveLease: GroupLease? = nil,
        validConsent: SvaConsentProof? = nil
      ) -> GpuSharedVirtualRefusal? {
        do {
          _ = try host.open(
            client, consent: proof, liveLease: liveLease, validConsent: validConsent)
          return nil
        } catch { return error }
      }
      func nothingBound(_ message: String) {
        XCTAssertTrue(host.domain.pointee.isEmpty, message)
        XCTAssertTrue(host.iommu.attached.isEmpty, message)
        guard let probe = host.table.pointee.bind(device: sharedGroup, pasid: 1, process: host.memorySpace(client))
        else { return XCTFail(message) }
        XCTAssertTrue(host.table.pointee.unbind(probe) { _, _, _ in true })
      }

      let wrongProcess = host.consent(process: client.id + 1)
      XCTAssertEqual(refusal(proof: wrongProcess), .invalid)
      nothingBound("a consent for another process left a binding")

      let foreign = host.consent(process: client.id, group: sharedGroup + 1)
      XCTAssertEqual(refusal(proof: foreign), .consentOutsideDomain)
      nothingBound("a consent outside the domain left a binding")

      let staleProof = host.consent(process: client.id)
      let replacementLease = GroupLease(
        node: host.lease.node, group: host.lease.group, process: host.lease.process,
        epoch: host.lease.epoch + 1)
      XCTAssertEqual(refusal(proof: staleProof, liveLease: replacementLease), .leaseNotLive)
      nothingBound("a stale lease left a binding")

      let presented = host.consent(process: client.id)
      let managerCopy = host.consent(process: client.id)
      XCTAssertEqual(refusal(proof: presented, validConsent: managerCopy), .consentInvalid)
      nothingBound("a forged consent left a binding")
    }
  }

  func testARefusalLeavesNothingBound() {
    withChargedClient { client, sibling, _ in
      let host = SharedHost(bindings: 1, pasids: 2)
      func refusal(
        storage: UnsafeMutableBufferPointer<GpuTranslationRecord>? = nil,
        _ process: ProcessKey? = nil
      ) -> GpuSharedVirtualRefusal? {
        do {
          _ = try host.open(process ?? client, storage: storage)
          return nil
        } catch { return error }
      }
      func nothingBound(_ message: String) {
        XCTAssertTrue(host.domain.pointee.isEmpty, message)
        XCTAssertTrue(host.iommu.attached.isEmpty, message)
        guard let free = host.table.pointee.bind(device: sharedGroup, pasid: 1, process: host.memorySpace(client))
        else { return XCTFail(message) }
        XCTAssertTrue(host.table.pointee.unbind(free) { _, _, _ in true })
      }
      // A space needs record storage.
      let none = UnsafeMutableBufferPointer<GpuTranslationRecord>(start: nil, count: 0)
      XCTAssertEqual(refusal(storage: none), .invalid)
      nothingBound("an invalid space left a binding")

      host.iommu.refuseAttach = true
      XCTAssertEqual(refusal(), .attachFailed)
      nothingBound("a refused attach left a binding")
      host.iommu.refuseAttach = false

      // The memory manager has one binding record, and another device's
      // PASID holds it.
      guard let held = host.table.pointee.bind(device: 1234, pasid: 5, process: 99) else {
        return XCTFail()
      }
      XCTAssertEqual(refusal(), .attachFailed)
      XCTAssertTrue(host.domain.pointee.isEmpty)
      XCTAssertTrue(host.iommu.attached.isEmpty, "the IOMMU was programmed without a binding")
      XCTAssertTrue(host.table.pointee.unbind(held) { _, _, _ in true })

      // Every PASID of the domain is taken.
      for other in [UInt64(1001), UInt64(1002)] {
        XCTAssertTrue(host.occupyDomain(process: other))
      }
      XCTAssertEqual(refusal(), .capacity)
      XCTAssertEqual(refusal(sibling), .capacity)
      // Even at capacity, consent authority is decided first: a stale lease
      // or forged consent never degenerates into a capacity answer.
      let stale = host.consent(process: client.id)
      let replacementLease = GroupLease(
        node: host.lease.node, group: host.lease.group, process: host.lease.process,
        epoch: host.lease.epoch + 1)
      do {
        _ = try host.open(client, consent: stale, liveLease: replacementLease)
        XCTFail("a stale lease was admitted at capacity")
      } catch { XCTAssertEqual(error as? GpuSharedVirtualRefusal, .leaseNotLive) }
      let presented = host.consent(process: client.id)
      let managerCopy = host.consent(process: client.id)
      do {
        _ = try host.open(client, consent: presented, validConsent: managerCopy)
        XCTFail("a forged consent was admitted at capacity")
      } catch { XCTAssertEqual(error as? GpuSharedVirtualRefusal, .consentInvalid) }
      XCTAssertNil(host.domain.pointee.binding(forProcess: client.id))
      XCTAssertTrue(host.iommu.steps.isEmpty)
    }
  }

  func testAPasidTheDomainRetiredWithItsSlotOnlyWithdrawsTheRest() {
    withChargedClient { client, _, allocation in
      let host = SharedHost()
      let (object, header) = host.object()
      XCTAssertNotNil(host.map(object, at: 0))
      guard var space = try? host.open(client) else { return XCTFail("the space was refused") }
      XCTAssertNotNil(
        space.map(
          allocation: allocation, memory: header, address: sharedBase, allocationOffset: 0,
          bytes: page, access: access(read: true), userSpace: host.user.pointee,
          memory: host.memory.memory))
      // The slot's revocation retires every PASID of the domain.
      let done: (UInt64, UInt32) -> SvaCompletion = { _, _ in .complete }
      XCTAssertTrue(
        host.domain.pointee.retireAll(
          stopRequests: done, detach: done, invalidateIotlb: done, invalidateAtc: done,
          drainWrites: done, releasePageTables: done))
      XCTAssertNil(host.service(pasid: space.pasid, page: 0, .deviceRead))

      XCTAssertTrue(host.retire(&space))
      XCTAssertTrue(host.iommu.steps.isEmpty, "a retired PASID was retired again")
      XCTAssertTrue(space.retired)
      XCTAssertEqual(space.space.count, 0)
      XCTAssertNotNil(
        host.table.pointee.bind(device: sharedGroup, pasid: space.pasid, process: host.memorySpace(client)),
        "the memory manager still held the binding")
    }
  }
}
