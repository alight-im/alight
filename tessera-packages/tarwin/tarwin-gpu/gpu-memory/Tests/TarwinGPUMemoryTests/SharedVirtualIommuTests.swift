import TarwinDevice
import TarwinDeviceKernel
import TarwinGPU
import TarwinGPUMemory
import TarwinMM
import TarwinObject
import XCTest

/// Backend-neutral shared-virtual process tables carried by the mock
/// translation unit.
private struct IommuMockProcessTables: Equatable {
  let process: UInt64
  let generation: UInt64
}

/// Shared observation of the mock translation unit, table provider and
/// device lane. Events keep their cross-component order, which is what the
/// retirement contract is about.
private final class IommuMockCore {
  struct Context {
    let key: SvaContextKey
    let tables: IommuMockProcessTables
    var detached = false
    var invalidated = false
  }

  var contexts: [UInt32: Context] = [:]
  var events: [String] = []
  var pins = 0, pinReleases = 0
  var pinReleaseUncertain = false
  var installContextBlocked = false
  var releaseContextBlocked = false
  var invalidatePagesBlocked = false
}

private struct IommuMockDomain {
  let id: UInt16
}

private struct IommuMockBinding {
  let requester: UInt32
  var active = false
}

/// A small in-memory translation unit. It is deliberately behavior-poor
/// for ordinary DMA, but exact for the shared-virtual facts this adapter
/// must preserve: PASID occupancy, invalidation-key equality, requester
/// fanout and once-only release.
private struct IommuMockTranslation: DmaTranslation, SvaTranslation {
  typealias Domain = IommuMockDomain
  typealias Binding = IommuMockBinding
  typealias ProcessTables = IommuMockProcessTables

  let core: IommuMockCore

  var aperture: DeviceRange { DeviceRange(base: 4096, length: 1 << 32) }
  var pageBytes: UInt64 { 4096 }
  var domainLimit: UInt16 { 8 }
  var deviceCaches: Bool { true }
  var sharedContextInvalidationScope: SvaContextInvalidationScope { .requester }

  mutating func makeDomain(id: UInt16) -> IommuMockDomain? { IommuMockDomain(id: id) }
  mutating func bind(_ domain: borrowing IommuMockDomain, requester: UInt32, deviceCache: Bool)
    -> IommuMockBinding?
  { IommuMockBinding(requester: requester) }
  mutating func activate(_ binding: inout IommuMockBinding) -> Bool {
    binding.active = true
    return true
  }
  mutating func retire(_ binding: inout IommuMockBinding) -> Bool {
    binding.active = false
    return true
  }
  mutating func leaf(_ domain: borrowing IommuMockDomain, iova: UInt64) -> DmaLeaf { .vacant }
  mutating func mapPage(
    _ domain: borrowing IommuMockDomain, iova: UInt64, frame: UInt64, access: DmaAccess,
    memoryReadable: Bool
  ) -> Bool { false }
  mutating func detach(_ domain: borrowing IommuMockDomain, iova: UInt64, frame: UInt64) -> Bool {
    false
  }
  mutating func drainDetached(
    _ domain: borrowing IommuMockDomain, iova: UInt64, frame: UInt64
  ) -> Bool { false }
  mutating func releaseDetached(
    _ domain: borrowing IommuMockDomain, iova: UInt64, frame: UInt64
  ) -> Bool { false }
  mutating func invalidateDeviceCache(requester: UInt32, address: UInt64, span: UInt8) -> Bool {
    true
  }

  func sharedPasidBits(of domain: borrowing IommuMockDomain) -> UInt8 { 8 }

  mutating func installSharedContext(
    _ domain: borrowing IommuMockDomain, pasid: UInt32, tables: IommuMockProcessTables
  ) -> SvaContextKey? {
    guard pasid != 0, core.contexts[pasid] == nil, !core.installContextBlocked else { return nil }
    let key = SvaContextKey(addressSpace: 0x5a00 + UInt64(pasid))
    core.contexts[pasid] = IommuMockCore.Context(key: key, tables: tables)
    core.events.append("install-p\(pasid)-\(tables.process)")
    return key
  }

  mutating func detachSharedContext(_ domain: borrowing IommuMockDomain, pasid: UInt32) -> Bool {
    guard core.contexts[pasid] != nil else { return false }
    core.contexts[pasid]?.detached = true
    core.events.append("detach-p\(pasid)")
    return true
  }

  mutating func invalidateSharedContext(
    _ domain: borrowing IommuMockDomain, pasid: UInt32, key: SvaContextKey, requester: UInt32?
  ) -> Bool {
    guard let context = core.contexts[pasid], context.detached, context.key == key,
      let requester
    else { return false }
    core.contexts[pasid]?.invalidated = true
    core.events.append("invalidate-context-p\(pasid)-r\(requester)-k\(key.addressSpace)")
    return true
  }

  mutating func invalidateSharedContextPage(
    _ domain: borrowing IommuMockDomain, pasid: UInt32, key: SvaContextKey, address: UInt64
  ) -> Bool {
    guard !core.invalidatePagesBlocked, let context = core.contexts[pasid], context.key == key,
      address & 4095 == 0
    else { return false }
    core.events.append("invalidate-page-p\(pasid)-\(address)-k\(key.addressSpace)")
    return true
  }

  mutating func invalidateSharedDeviceCache(
    requester: UInt32, pasid: UInt32, address: UInt64, span: UInt8
  ) -> Bool {
    core.events.append("invalidate-atc-p\(pasid)-r\(requester)-\(address)-s\(span)")
    return true
  }

  mutating func releaseSharedContext(_ domain: borrowing IommuMockDomain, pasid: UInt32) -> Bool {
    if core.releaseContextBlocked {
      core.releaseContextBlocked = false
      core.events.append("release-context-blocked-p\(pasid)")
      return false
    }
    guard let context = core.contexts[pasid], context.detached, context.invalidated else {
      return false
    }
    core.contexts[pasid] = nil
    core.events.append("release-context-p\(pasid)")
    return true
  }
}

private struct IommuMockPins: DmaMemoryPins {
  mutating func bytes(of memory: UnsafePointer<ObjectHeader>) -> UInt64? { nil }
  mutating func pin(_ memory: UnsafePointer<ObjectHeader>, span: DmaSpan) -> UInt64 { 0 }
  mutating func frame(pin: UInt64, page: UInt64) -> UInt64? { nil }
  mutating func unpin(_ pin: UInt64) -> Bool { false }
  mutating func acquirePeerConsent(_ consent: UInt64) -> Bool { false }
  mutating func releasePeerConsent(_ consent: UInt64) -> Bool { false }
  mutating func randomWord() -> UInt64? { nil }
}

private struct IommuMockTableProvider: GpuSharedProcessTableProvider {
  typealias Tables = IommuMockProcessTables
  let core: IommuMockCore

  mutating func pinSharedProcessTables(of process: UInt64) -> IommuMockProcessTables? {
    guard process != 0 else { return nil }
    core.pins += 1
    core.events.append("pin-\(process)")
    return IommuMockProcessTables(process: process, generation: UInt64(core.pins))
  }

  mutating func releaseSharedProcessTables(
    of process: UInt64, tables: IommuMockProcessTables
  ) -> SvaCompletion {
    XCTAssertEqual(tables.process, process)
    core.events.append("release-pin-\(process)")
    if core.pinReleaseUncertain {
      core.pinReleaseUncertain = false
      return .uncertain
    }
    core.pinReleases += 1
    return .complete
  }
}

private struct IommuMockLane: GpuSharedVirtualDeviceLane {
  let core: IommuMockCore
  mutating func stopSharedVirtualPageRequests(group: UInt64, pasid: UInt32) -> SvaCompletion {
    core.events.append("stop-\(pasid)")
    return .complete
  }
  mutating func drainSharedVirtualWrites(group: UInt64, pasid: UInt32) -> SvaCompletion {
    core.events.append("drain-\(pasid)")
    return .complete
  }
}

private struct IommuMockLegacyVtdProvider: GpuVtdProcessTableProvider {
  var pins = 0
  var releases = 0

  mutating func pinVtdProcessTables(of process: UInt64) -> VtdProcessTables? {
    guard process != 0 else { return nil }
    pins += 1
    return VtdProcessTables(table: process << 12, fiveLevel: false)
  }

  mutating func releaseVtdProcessTables(of process: UInt64, tables: VtdProcessTables) {
    XCTAssertEqual(tables.table, process << 12)
    releases += 1
  }
}

private typealias IommuMockDma = IommuDma<IommuMockTranslation, IommuMockPins>
private typealias IommuMockAdapter = GpuIommuSharedVirtualHardware<
  IommuMockTranslation, IommuMockPins, IommuMockTableProvider, IommuMockLane
>

private func mockKeys(_ capacity: Int) -> (IommuSvaKeys, UnsafeMutableRawBufferPointer) {
  let bytes = IommuSvaKeys.storageBytes(capacity: capacity)!
  let storage = UnsafeMutableRawBufferPointer(
    start: UnsafeMutableRawPointer.allocate(byteCount: bytes, alignment: 16), count: bytes)
  return (IommuSvaKeys(capacity: capacity, storage: storage)!, storage)
}

private func makeMockDma(core: IommuMockCore, group: UInt64 = sharedGroup, epoch: UInt64 = 3)
  -> IommuMockDma
{
  let records = UnsafeMutableBufferPointer<IommuGroupRecord<IommuMockTranslation>>.allocate(
    capacity: 1)
  for at in records.indices {
    records.initializeElement(at: at, to: IommuGroupRecord())
  }
  let requesterRecords = UnsafeMutableBufferPointer<
    IommuRequesterRecord<IommuMockTranslation>
  >.allocate(capacity: 2)
  for at in requesterRecords.indices {
    requesterRecords.initializeElement(at: at, to: IommuRequesterRecord())
  }
  let index = UnsafeMutableBufferPointer<Int32>.allocate(capacity: 4)
  index.initialize(repeating: -1)
  let domains = IommuDomains(
    records: records, requesters: requesterRecords, index: index)!
  var dma = IommuMockDma(
    domains: domains, unit: IommuMockTranslation(core: core), pins: IommuMockPins())
  let requesters: [UInt32] = [0x108, 0x109]
  let attached = requesters.withUnsafeBufferPointer { list in
    dma.domains.attach(
      group: group, epoch: epoch, requesters: list, deviceCaches: true, unit: &dma.unit)
  }
  XCTAssertTrue(attached)
  return dma
}

private func mockSlots(_ capacity: Int)
  -> UnsafeMutableBufferPointer<GpuSharedProcessSlot<IommuMockProcessTables>>
{
  let slots = UnsafeMutableBufferPointer<GpuSharedProcessSlot<IommuMockProcessTables>>.allocate(
    capacity: capacity)
  slots.initialize(repeating: GpuSharedProcessSlot())
  return slots
}

final class SharedVirtualIommuTests: XCTestCase {
  /// The legacy architecture-port provider shape enters the backend-neutral
  /// adapter contract without restating its table type or weakening the
  /// exact pin/release pairing.
  func testLegacyArchitectureProviderPinningVeneer() {
    var legacy = IommuMockLegacyVtdProvider()
    withUnsafeMutablePointer(to: &legacy) { legacyPointer in
      var pinning = GpuVtdProcessTablePinning(provider: legacyPointer)
      guard let tables = pinning.pinSharedProcessTables(of: 0x1_0000_00aa) else {
        return XCTFail("the legacy provider veneer dropped a pin")
      }
      XCTAssertEqual(tables.table, 0x1_0000_00aa << 12)
      XCTAssertEqual(
        pinning.releaseSharedProcessTables(of: 0x1_0000_00aa, tables: tables), .complete)
    }
    XCTAssertEqual(legacy.pins, 1)
    XCTAssertEqual(legacy.releases, 1)
  }

  /// The adapter installs through the live `IommuDma` domain, retains the
  /// exact key, invalidates live pages through unit-then-ATC ordering, and
  /// on an uncertain memory-pin release retries only that half: hardware
  /// context release is exactly once.
  func testAdapterRetainsKeyAndReleasesHardwareExactlyOnceAcrossPinRetry() {
    let core = IommuMockCore()
    var dma = makeMockDma(core: core)
    let (keys, keyStorage) = mockKeys(16)
    defer { keyStorage.baseAddress?.deallocate() }
    var provider = IommuMockTableProvider(core: core)
    var lane = IommuMockLane(core: core)
    let slots = mockSlots(16)
    defer {
      slots.deinitialize()
      slots.deallocate()
    }

    withUnsafeMutablePointer(to: &dma) { dmaPointer in
      withUnsafeMutablePointer(to: &provider) { providerPointer in
        withUnsafeMutablePointer(to: &lane) { lanePointer in
          guard var hardware = IommuMockAdapter(
            lease: GroupLease(node: 71, group: sharedGroup, process: 88, epoch: 3),
            dma: dmaPointer, keys: keys, tables: providerPointer, lane: lanePointer,
            slots: slots)
          else { return XCTFail("adapter construction refused fixed storage") }

          XCTAssertFalse(hardware.attach(group: sharedGroup + 1, pasid: 1, process: 0x1_0000_0077))
          XCTAssertEqual(core.pins, 0)
          XCTAssertTrue(keys.store(pasid: 2, key: SvaContextKey(addressSpace: 0x9999)))
          XCTAssertFalse(hardware.attach(group: sharedGroup, pasid: 2, process: 0x1_0000_0077))
          XCTAssertEqual(core.pins, 0, "unretainable key storage still pinned process tables")
          XCTAssertNil(core.contexts[2], "unretainable key storage reached the IOMMU")
          keys.clear(pasid: 2)
          core.installContextBlocked = true
          XCTAssertFalse(hardware.attach(group: sharedGroup, pasid: 1, process: 0x1_0000_0077))
          XCTAssertEqual(core.pins, 1, "install refusal still pinned the process tables once")
          XCTAssertEqual(
            core.pinReleases, 1,
            "the fresh never-installed pin was rolled back in the same operation")
          XCTAssertNil(keys.key(forPasid: 1), "install refusal retained an invalidation key")
          XCTAssertNil(core.contexts[1], "install refusal published a hardware context")
          core.installContextBlocked = false
          XCTAssertTrue(hardware.attach(group: sharedGroup, pasid: 1, process: 0x1_0000_0077))
          XCTAssertEqual(keys.key(forPasid: 1)?.addressSpace, 0x5a01)
          XCTAssertEqual(core.contexts[1]?.tables.process, 0x1_0000_0077)
          let pinReleasesBeforeRetirement = core.pinReleases

          core.events.removeAll()
          XCTAssertFalse(hardware.invalidateRange(group: sharedGroup, pasid: 2, base: 0x8000, size: 4096))
          XCTAssertFalse(hardware.invalidateRange(group: sharedGroup, pasid: 1, base: 0x8000, size: 0))
          XCTAssertFalse(hardware.invalidateRange(group: sharedGroup, pasid: 1, base: 0x8001, size: 4096))
          XCTAssertFalse(
            hardware.invalidateRange(
              group: sharedGroup, pasid: 1, base: UInt64.max - 4095, size: 8192))
          XCTAssertEqual(core.events, [])
          XCTAssertTrue(hardware.invalidateRange(group: sharedGroup, pasid: 1, base: 0x8000, size: 8192))
          XCTAssertEqual(
            core.events,
            [
              "invalidate-page-p1-32768-k23041",
              "invalidate-page-p1-36864-k23041",
              "invalidate-atc-p1-r264-32768-s1",
              "invalidate-atc-p1-r265-32768-s1",
            ],
            "every 4 KiB granule completes its unit invalidation before both offered ATCs")

          core.events.removeAll()
          XCTAssertEqual(hardware.retire(.stoppingRequests, group: sharedGroup, pasid: 1), .complete)
          XCTAssertEqual(hardware.retire(.detaching, group: sharedGroup, pasid: 1), .complete)
          XCTAssertEqual(hardware.retire(.invalidatingIotlb, group: sharedGroup, pasid: 1), .complete)
          XCTAssertEqual(hardware.retire(.invalidatingAtc, group: sharedGroup, pasid: 1), .complete)
          XCTAssertEqual(hardware.retire(.drainingWrites, group: sharedGroup, pasid: 1), .complete)

          core.releaseContextBlocked = true
          core.pinReleaseUncertain = true
          XCTAssertEqual(hardware.retire(.releasingPageTables, group: sharedGroup, pasid: 1), .uncertain)
          XCTAssertEqual(
            core.pinReleases, pinReleasesBeforeRetirement,
            "hardware uncertainty reached the memory pin")
          XCTAssertEqual(hardware.retire(.releasingPageTables, group: sharedGroup, pasid: 1), .uncertain)
          XCTAssertEqual(
            core.events.filter { $0.hasPrefix("release-context-p") }.count, 1,
            "the completed unit-side release repeated across a memory-pin retry")
          XCTAssertEqual(hardware.retire(.releasingPageTables, group: sharedGroup, pasid: 1), .complete)
          XCTAssertEqual(core.pinReleases, pinReleasesBeforeRetirement + 1)
          XCTAssertNil(keys.key(forPasid: 1))
          XCTAssertEqual(
            core.events,
            [
              "stop-1", "detach-p1", "invalidate-context-p1-r264-k23041",
              "invalidate-context-p1-r265-k23041", "invalidate-atc-p1-r264-0-s52",
              "invalidate-atc-p1-r265-0-s52", "drain-1", "release-context-blocked-p1",
              "release-context-p1", "release-pin-4294967415", "release-pin-4294967415",
            ])

          XCTAssertTrue(hardware.attach(group: sharedGroup, pasid: 1, process: 0x1_0000_0099))
          XCTAssertEqual(
            keys.key(forPasid: 1)?.addressSpace, 0x5a01,
            "a fully completed retirement made the PASID and key slot reusable")
        }
      }
    }
  }

  /// At the `GpuSharedVirtualSpace` boundary the PCIe gate is consulted
  /// before authority consumes consent evidence and again against the
  /// domain-chosen PASID. Enablement for a stale lease or a narrower PASID
  /// width never reaches a process-table pin or the IOMMU.
  func testGpuSharedVirtualSpaceRequiresExactEnablementAndPasidWidth() {
    withChargedClient { process, _, _ in
      let host = SharedHost(pasids: 16)
      let core = IommuMockCore()
      var dma = makeMockDma(core: core)
      let (keys, keyStorage) = mockKeys(16)
      defer { keyStorage.baseAddress?.deallocate() }
      var provider = IommuMockTableProvider(core: core)
      var lane = IommuMockLane(core: core)
      let slots = mockSlots(16)
      defer {
        slots.deinitialize()
        slots.deallocate()
      }
      let gatePointer = UnsafeMutablePointer<SvaEnablementGate>.allocate(capacity: 1)
      gatePointer.initialize(to: SvaEnablementGate(capacity: 4)!)
      let gate = UnsafePointer(gatePointer)

      withUnsafeMutablePointer(to: &dma) { dmaPointer in
        withUnsafeMutablePointer(to: &provider) { providerPointer in
          withUnsafeMutablePointer(to: &lane) { lanePointer in
            guard var hardware = IommuMockAdapter(
              lease: host.lease, dma: dmaPointer, keys: keys, tables: providerPointer,
              lane: lanePointer, slots: slots)
            else { return XCTFail("adapter construction refused fixed storage") }

            let absentProof = host.consent(process: process.id)
            do {
              _ = try GpuSharedVirtualSpace(
                process: process, memorySpace: host.memorySpace(process), consent: absentProof,
                validateLease: { $0 == host.lease }, validateConsent: { $0 == absentProof },
                context: 44, device: 55, slotEpoch: host.lease.epoch, geometry: host.geometry,
                storage: host.records(), domain: &host.domain.pointee, bindings: host.table.pointee,
                hardware: &hardware, sharedVirtualEnablement: gate)
              XCTFail("a function without SVA enablement bound process page tables")
            } catch {
              XCTAssertEqual(error as? GpuSharedVirtualRefusal, .deviceSvaNotEnabled)
            }
            XCTAssertEqual(core.pins, 0)
            XCTAssertTrue(core.contexts.isEmpty)

            let stale = GroupLease(
              node: host.lease.node, group: host.lease.group, process: host.lease.process,
              epoch: host.lease.epoch + 1)
            XCTAssertTrue(gatePointer.pointee.enable(
              lease: stale, translationUnitShift: 12, pasidWidthBits: 8))
            let staleProof = host.consent(process: process.id)
            do {
              _ = try GpuSharedVirtualSpace(
                process: process, memorySpace: host.memorySpace(process), consent: staleProof,
                validateLease: { $0 == host.lease }, validateConsent: { $0 == staleProof },
                context: 44, device: 55, slotEpoch: host.lease.epoch, geometry: host.geometry,
                storage: host.records(), domain: &host.domain.pointee, bindings: host.table.pointee,
                hardware: &hardware, sharedVirtualEnablement: gate)
              XCTFail("a lease replacement inherited the dead instance's enablement")
            } catch {
              XCTAssertEqual(error as? GpuSharedVirtualRefusal, .deviceSvaNotEnabled)
            }
            XCTAssertEqual(core.pins, 0)
            XCTAssertTrue(core.contexts.isEmpty)
            XCTAssertEqual(
              host.domain.pointee.binding(forProcess: process.id), nil,
              "the gate failure happened before consent authority was consumed")
          }
        }
      }
      gatePointer.deinitialize(count: 1)
      gatePointer.deallocate()
    }
  }

  /// A one-bit enablement admits only PASID 1. When another binding already
  /// occupies PASID 1, the selected PASID 2 is refused before the memory
  /// manager binds or the process tables are pinned.
  func testPasidWidthIsEnforcedAgainstTheDomainSelectedPasid() {
    withChargedClient { process, _, _ in
      let host = SharedHost(pasids: 16)
      XCTAssertTrue(host.occupyDomain(process: 9_999), "the width test needs PASID 1 occupied")
      let core = IommuMockCore()
      var dma = makeMockDma(core: core)
      let (keys, keyStorage) = mockKeys(16)
      defer { keyStorage.baseAddress?.deallocate() }
      var provider = IommuMockTableProvider(core: core)
      var lane = IommuMockLane(core: core)
      let slots = mockSlots(16)
      defer {
        slots.deinitialize()
        slots.deallocate()
      }
      let gatePointer = UnsafeMutablePointer<SvaEnablementGate>.allocate(capacity: 1)
      gatePointer.initialize(to: SvaEnablementGate(capacity: 4)!)
      XCTAssertTrue(gatePointer.pointee.enable(
        lease: host.lease, translationUnitShift: 12, pasidWidthBits: 1))
      let gate = UnsafePointer(gatePointer)

      withUnsafeMutablePointer(to: &dma) { dmaPointer in
        withUnsafeMutablePointer(to: &provider) { providerPointer in
          withUnsafeMutablePointer(to: &lane) { lanePointer in
            guard var hardware = IommuMockAdapter(
              lease: host.lease, dma: dmaPointer, keys: keys, tables: providerPointer,
              lane: lanePointer, slots: slots)
            else { return XCTFail("adapter construction refused fixed storage") }
            let proof = host.consent(process: process.id)
            do {
              _ = try GpuSharedVirtualSpace(
                process: process, memorySpace: host.memorySpace(process), consent: proof,
                validateLease: { $0 == host.lease }, validateConsent: { $0 == proof },
                context: 44, device: 55, slotEpoch: host.lease.epoch, geometry: host.geometry,
                storage: host.records(), domain: &host.domain.pointee, bindings: host.table.pointee,
                hardware: &hardware, sharedVirtualEnablement: gate)
              XCTFail("PASID 2 passed a one-bit PASID enablement")
            } catch {
              XCTAssertEqual(error as? GpuSharedVirtualRefusal, .attachFailed)
            }
            XCTAssertEqual(core.pins, 0, "width refusal pinned process tables")
            XCTAssertTrue(core.contexts.isEmpty, "width refusal reached the IOMMU")
            XCTAssertNil(
              host.table.pointee.pageTableEpoch(
                device: sharedGroup, pasid: 2, process: host.memorySpace(process)),
              "width refusal left a memory-manager binding")
          }
        }
      }
      gatePointer.deinitialize(count: 1)
      gatePointer.deallocate()
    }
  }

  /// The machine composition can register this adapter behind the fixed
  /// invalidation table without closure capture, after which the memory
  /// hook shape reaches the same retained-key invalidation path.
  func testRegisteredAdapterInvalidatesThroughCompositionTable() {
    let core = IommuMockCore()
    var dma = makeMockDma(core: core, epoch: 4)
    let (keys, keyStorage) = mockKeys(16)
    defer { keyStorage.baseAddress?.deallocate() }
    var provider = IommuMockTableProvider(core: core)
    var lane = IommuMockLane(core: core)
    let slots = mockSlots(16)
    defer {
      slots.deinitialize()
      slots.deallocate()
    }
    let entries = UnsafeMutableBufferPointer<GpuSharedVirtualInvalidationEntry>.allocate(
      capacity: 2)
    defer { entries.deallocate() }
    let invalidation = GpuSharedVirtualInvalidation(entries: entries)

    withUnsafeMutablePointer(to: &dma) { dmaPointer in
      withUnsafeMutablePointer(to: &provider) { providerPointer in
        withUnsafeMutablePointer(to: &lane) { lanePointer in
          guard var hardware = IommuMockAdapter(
            lease: GroupLease(node: 9, group: sharedGroup, process: 0x1_0000_0001, epoch: 4),
            dma: dmaPointer, keys: keys, tables: providerPointer,
            lane: lanePointer, slots: slots)
          else { return XCTFail("adapter construction refused fixed storage") }
          XCTAssertTrue(hardware.attach(group: sharedGroup, pasid: 3, process: 0x1_0000_0088))
          core.events.removeAll()

          withUnsafeMutablePointer(to: &hardware) { hardwarePointer in
            let invalidate: GpuSharedVirtualInvalidate = { raw, group, pasid, base, size in
              unsafe raw.assumingMemoryBound(to: IommuMockAdapter.self).pointee.invalidateRange(
                group: group, pasid: pasid, base: base, size: size)
            }
            XCTAssertTrue(invalidation.register(
              group: sharedGroup, context: UnsafeMutableRawPointer(hardwarePointer),
              invalidate: invalidate))
            XCTAssertTrue(invalidation.invalidate(
              device: sharedGroup, pasid: 3, base: 0x8000, size: 0x2000))
          }
          XCTAssertEqual(
            core.events,
            [
              "invalidate-page-p3-32768-k23043",
              "invalidate-page-p3-36864-k23043",
              "invalidate-atc-p3-r264-32768-s1",
              "invalidate-atc-p3-r265-32768-s1",
            ])
        }
      }
    }
  }

  /// A correctly enabled exact lease composes end to end: the memory
  /// binding, process-table pin and IOMMU context all appear at the chosen
  /// PASID, and one high-level retirement executes every mandatory step and
  /// releases the pin once.
  func testGatedCompositionBindsAndRetiresEndToEnd() {
    withChargedClient { process, _, _ in
      let host = SharedHost(pasids: 16)
      let core = IommuMockCore()
      var dma = makeMockDma(core: core)
      let (keys, keyStorage) = mockKeys(16)
      defer { keyStorage.baseAddress?.deallocate() }
      var provider = IommuMockTableProvider(core: core)
      var lane = IommuMockLane(core: core)
      let slots = mockSlots(16)
      defer {
        slots.deinitialize()
        slots.deallocate()
      }
      let gatePointer = UnsafeMutablePointer<SvaEnablementGate>.allocate(capacity: 1)
      gatePointer.initialize(to: SvaEnablementGate(capacity: 4)!)
      XCTAssertTrue(gatePointer.pointee.enable(
        lease: host.lease, translationUnitShift: 12, pasidWidthBits: 8))
      let gate = UnsafePointer(gatePointer)

      withUnsafeMutablePointer(to: &dma) { dmaPointer in
        withUnsafeMutablePointer(to: &provider) { providerPointer in
          withUnsafeMutablePointer(to: &lane) { lanePointer in
            guard var hardware = IommuMockAdapter(
              lease: host.lease, dma: dmaPointer, keys: keys, tables: providerPointer,
              lane: lanePointer, slots: slots)
            else { return XCTFail("adapter construction refused fixed storage") }
            let proof = host.consent(process: process.id)
            var space: GpuSharedVirtualSpace
            do {
              space = try GpuSharedVirtualSpace(
                process: process, memorySpace: host.memorySpace(process), consent: proof,
                validateLease: { $0 == host.lease }, validateConsent: { $0 == proof },
                context: 44, device: 55, slotEpoch: host.lease.epoch, geometry: host.geometry,
                storage: host.records(), domain: &host.domain.pointee, bindings: host.table.pointee,
                hardware: &hardware, sharedVirtualEnablement: gate)
            } catch {
              return XCTFail("enabled exact consent was refused: \(error)")
            }
            XCTAssertEqual(space.pasid, 1)
            XCTAssertEqual(core.pins, 1)
            XCTAssertEqual(keys.key(forPasid: 1)?.addressSpace, 0x5a01)
            XCTAssertNotNil(
              host.table.pointee.pageTableEpoch(
                device: sharedGroup, pasid: 1, process: host.memorySpace(process)))

            core.events.removeAll()
            XCTAssertTrue(space.retire(
              domain: &host.domain.pointee, bindings: host.table.pointee, hardware: &hardware))
            XCTAssertTrue(space.retired)
            XCTAssertEqual(core.pinReleases, 1)
            XCTAssertNil(keys.key(forPasid: 1))
            XCTAssertNil(
              host.table.pointee.pageTableEpoch(
                device: sharedGroup, pasid: 1, process: host.memorySpace(process)))
            XCTAssertEqual(
              core.events,
              [
                "stop-1", "detach-p1", "invalidate-context-p1-r264-k23041",
                "invalidate-context-p1-r265-k23041", "invalidate-atc-p1-r264-0-s52",
                "invalidate-atc-p1-r265-0-s52", "drain-1", "release-context-p1",
                "release-pin-\(host.memorySpace(process))",
              ],
              "the space retirement joined the domain order, unit fanout and memory pin exactly")
          }
        }
      }
      gatePointer.deinitialize(count: 1)
      gatePointer.deallocate()
    }
  }
}
