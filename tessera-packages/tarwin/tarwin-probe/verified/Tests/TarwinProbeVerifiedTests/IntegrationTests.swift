import TarwinCallKernel
import TarwinObject
import TarwinProbe
import TarwinProbeEntries
import TarwinProbeKernel
import TarwinProbeVerified
import TarwinSync
import Testing

private struct CapacityBacking: ProbeVerifiedBacking {
  func sealVerifiedProbeText(_ text: UnsafeMutableRawBufferPointer) -> Bool { false }
  func unsealVerifiedProbeText(_ text: UnsafeMutableRawBufferPointer) {}
  func sealVerifiedProbeHelperVector(_ page: UnsafeMutableRawBufferPointer) -> Bool { false }
  func unsealVerifiedProbeHelperVector(_ page: UnsafeMutableRawBufferPointer) {}
  func pinVerifiedProbeMap(
    _ memory: UnsafePointer<ObjectHeader>, bytes: UInt64
  ) -> ProbeMapMemory? { nil }
  func unpinVerifiedProbeMap(_ token: UInt64) {}
  func verifiedProbeMapKey() -> (UInt64, UInt64) { (0, 0) }
  func verifiedProbeStackProtection() -> (guard: UInt64, failure: UInt64) { (0, 0) }
  func verifiedProbeInstructionMetersArmed(cpus: UInt64) -> Bool { false }
}

@Test func integrationCapacityIsExactAndOverflowSafe() {
  typealias Integration = VerifiedProbeKernelIntegration<ProbeMemoryVerificationTrust, CapacityBacking>
  let signature = ProbeDeviceSignatureLayout.bytes
  #expect(Integration.validImageCapacity(maximumImageBytes: 4096, imageSlotBytes: 4096 + signature))
  #expect(!Integration.validImageCapacity(maximumImageBytes: 4096, imageSlotBytes: 4095 + signature))
  #expect(!Integration.validImageCapacity(maximumImageBytes: UInt64.max, imageSlotBytes: UInt64.max))
  #expect(!Integration.validImageCapacity(maximumImageBytes: 1, imageSlotBytes: signature))
  #expect(!Integration.validImageCapacity(maximumImageBytes: 0, imageSlotBytes: UInt64.max))
}

/// The smallest real object/resource/probe-space composition sufficient for
/// integration construction. It uses the production storage layouts rather
/// than fabricating `KernelProbeSpace` bytes, so CPU-count validation is
/// tested against the same object a kernel would install.
final class ProbeIntegrationSpaceFixture {
  let policy: ProbeKernelPolicy
  let koids: UnsafeMutablePointer<KoidSource>
  let objects: UnsafeMutablePointer<KernelObjectSpace>
  let resources: UnsafeMutablePointer<ResourceDirectory>
  let hooks: UnsafeMutablePointer<ProbeHookDirectory>
  let probes: UnsafeMutablePointer<KernelProbeSpace>
  private var storage: [UnsafeMutableRawPointer] = []

  private func allocation<T: ~Copyable>(_ type: T.Type) -> UnsafeMutablePointer<T> {
    let pointer = UnsafeMutablePointer<T>.allocate(capacity: 1)
    storage.append(UnsafeMutableRawPointer(pointer))
    return pointer
  }

  private func slab<T: ~Copyable>(_ type: T.Type, _ count: Int) -> UnsafeMutableBufferPointer<T> {
    let buffer = UnsafeMutableBufferPointer<T>.allocate(capacity: count)
    storage.append(UnsafeMutableRawPointer(buffer.baseAddress!))
    return buffer
  }

  private func queue() -> UnsafePointer<AddressQueue>? {
    let buckets = slab(AddressBucket.self, 1)
    for index in buckets.indices { buckets.initializeElement(at: index, to: AddressBucket()) }
    let sleepers = slab(AddressSleeper.self, 1)
    for index in sleepers.indices { sleepers.initializeElement(at: index, to: AddressSleeper()) }
    guard let value = AddressQueue(buckets: buckets, sleepers: sleepers, pageBytes: 4096)
    else { return nil }
    let object = allocation(AddressQueue.self)
    object.initialize(to: value)
    return UnsafePointer(object)
  }

  init?(cpus: UInt64, imageSlotBytes: Int) {
    guard cpus != 0, cpus <= UInt64(Int.max) else { return nil }
    policy = ProbeKernelPolicy(
      architecture: .x64, hardening: ProbeHardeningPolicy.minimumWord(for: .x64),
      train: verifiedTestTrain, cpus: cpus, byteQuota: 4096)
    koids = allocation(KoidSource.self)
    koids.initialize(to: KoidSource())
    objects = allocation(KernelObjectSpace.self)
    resources = allocation(ResourceDirectory.self)
    hooks = allocation(ProbeHookDirectory.self)
    probes = allocation(KernelProbeSpace.self)

    guard let addressWaits = queue(), let objectWaits = queue() else { return nil }
    let readers = slab(EpochReaderSlot.self, Int(cpus))
    for index in readers.indices { readers.initializeElement(at: index, to: EpochReaderSlot()) }
    guard let objectSpace = KernelObjectSpace(
      koids: UnsafePointer(koids), readers: readers,
      addressWaits: addressWaits, objectWaits: objectWaits,
      eventSlots: slab(EventSlot.self, 1), eventHeaders: slab(ObjectHeader.self, 2),
      eventRecords: slab(EventEndpoints.self, 1), eventIndex: slab(Int.self, 1),
      waitPins: slab(WaitPin.self, 1), pinIndex: slab(Int.self, 1))
    else { return nil }
    objects.initialize(to: objectSpace)

    let resourceSlots = slab(ResourceSlot.self, TarwinResourceKind.kindCount)
    resourceSlots.initialize(repeating: ResourceSlot())
    guard let directory = ResourceDirectory(slots: resourceSlots) else { return nil }
    resources.initialize(to: directory)
    let probeResource = allocation(ObjectHeader.self)
    guard let resourceHeader = ObjectHeader(
      source: koids.pointee, ownerJob: 1, kind: TarwinKind.resource,
      maximumRights: ResourceDirectory.maximumRights)
    else { return nil }
    probeResource.initialize(to: resourceHeader)
    guard resources.pointee.register(probeResource.pointee, kind: .probe) == .created
    else { return nil }
    resources.pointee.seal()

    guard let layout = ProbeKernelStorageLayout(
      probeSlots: 1, imageSlotBytes: imageSlotBytes, hookPointCapacity: 1)
    else { return nil }
    let backing = UnsafeMutableRawBufferPointer.allocate(
      byteCount: layout.totalBytes, alignment: 4096)
    storage.append(backing.baseAddress!)
    guard layout.install(
      storage: backing, hookDirectoryAt: hooks, probeSpaceAt: probes,
      objects: UnsafePointer(objects), koids: UnsafePointer(koids),
      resources: UnsafePointer(resources), policy: policy)
    else { return nil }
  }

  deinit {
    for pointer in storage { pointer.deallocate() }
  }
}

private func withIntegrationVerifier<R>(
  _ keys: VerifiedDeviceKeyFixture,
  _ body: (UnsafeMutablePointer<ProbeSignatureVerifier<ProbeMemoryVerificationTrust>>) -> R
) -> R {
  keys.edPublic.withUnsafeBytes { ed in
    keys.mlPublic.withUnsafeBytes { ml in
      let trust = ProbeMemoryVerificationTrust(
        ed25519Key: ed, mldsa65Key: ml, thisDevice: true,
        keyRevoked: false, admissionTrain: verifiedTestTrain, imageRevoked: { _ in false })
      guard let layout = ProbeVerificationStorageLayout<ProbeMemoryVerificationTrust>(
        maximumImageBytes: 4096)
      else { preconditionFailure("verification layout must be representable") }
      let backing = UnsafeMutableRawBufferPointer.allocate(byteCount: layout.totalBytes, alignment: 16)
      let verifierStorage = UnsafeMutablePointer<ProbeSignatureVerifier<ProbeMemoryVerificationTrust>>.allocate(
        capacity: 1)
      let initialized = layout.install(storage: backing, verifierAt: verifierStorage, trust: trust) != nil
      defer {
        if initialized { verifierStorage.deinitialize(count: 1) }
        verifierStorage.deallocate()
        backing.deallocate()
      }
      precondition(initialized)
      return body(verifierStorage)
    }
  }
}

@Test func integrationRequiresTheDispatcherForExactlyThePolicyCPUs() throws {
  let keys = try #require(VerifiedDeviceKeyFixture())
  let imageSlotBytes = 8192
  guard let fixture = ProbeIntegrationSpaceFixture(cpus: 2, imageSlotBytes: imageSlotBytes)
  else {
    Issue.record("probe-space fixture refused")
    return
  }
  let layout = try #require(ProbeDispatcherStorageLayout(cpus: 2))
  let executionBacking = UnsafeMutableRawBufferPointer.allocate(
    byteCount: layout.totalBytes, alignment: 4096)
  defer { executionBacking.deallocate() }
  let executionObject = UnsafeMutablePointer<ProbeDispatcher>.allocate(capacity: 1)
  defer { executionObject.deallocate() }
  let execution = try #require(layout.install(storage: executionBacking, dispatcherAt: executionObject))
  defer { executionObject.deinitialize(count: 1) }

  withIntegrationVerifier(keys) { verifier in
    var backingStore = CapacityBacking()
    withUnsafePointer(to: &backingStore) { backing in
      typealias Integration = VerifiedProbeKernelIntegration<
        ProbeMemoryVerificationTrust, CapacityBacking>
      let integration = Integration(
        probes: UnsafePointer(fixture.probes), verifier: verifier,
        backing: backing, dispatcher: UnsafePointer(execution))
      guard let integration else {
        Issue.record("exact dispatcher integration refused")
        return
      }
      #expect(integration.currentFrame(cpu: 0) == nil)
      #expect(integration.trapResume(programCounter: 0x1000, cpu: 0) == nil)

      // Forwarding through integration preserves the hook point's fast-path
      // publication rule: with no image published the hit is inactive and the
      // context and meter are not evaluated at all.
      let pointObject = UnsafeMutablePointer<ProbeHookPoint>.allocate(capacity: 1)
      defer { pointObject.deallocate() }
      guard let hookPoint = ProbeHookPoint(identifier: 1, hook: .tracepoint) else {
        Issue.record("hook point fixture refused")
        return
      }
      pointObject.initialize(to: hookPoint)
      defer { pointObject.deinitialize(count: 1) }
      var contextReads = 0
      var meterReads = 0
      let hit = integration.hit(
        point: UnsafePointer(pointObject), cpu: 0,
        context: {
          contextReads += 1
          return nil
        }, meter: {
          meterReads += 1
          return 0
        })
      guard case .inactive = hit else {
        Issue.record("unpublished hook hit was not inactive")
        return
      }
      #expect(contextReads == 0)
      #expect(meterReads == 0)

      // A dispatcher for only one CPU cannot execute hooks on the second CPU
      // whose instruction meter the probe policy requires. The composition is
      // refused before any system call or hook site consumes it.
      let smallLayout = ProbeDispatcherStorageLayout(cpus: 1)
      #expect(smallLayout != nil)
      if let smallLayout {
        let smallBacking = UnsafeMutableRawBufferPointer.allocate(
          byteCount: smallLayout.totalBytes, alignment: 4096)
        defer { smallBacking.deallocate() }
        let smallObject = UnsafeMutablePointer<ProbeDispatcher>.allocate(capacity: 1)
        defer { smallObject.deallocate() }
        if let small = smallLayout.install(storage: smallBacking, dispatcherAt: smallObject) {
          defer { smallObject.deinitialize(count: 1) }
          let refused = Integration(
            probes: UnsafePointer(fixture.probes), verifier: verifier,
            backing: backing, dispatcher: UnsafePointer(small))
          #expect(refused == nil)
        } else {
          Issue.record("one-CPU execution dispatcher refused")
        }
      }
    }
  }
}

@Test func integrationRequiresMetersForExactlyThePolicyCPUs() throws {
  let keys = try #require(VerifiedDeviceKeyFixture())
  let imageSlotBytes = 8192
  guard let fixture = ProbeIntegrationSpaceFixture(cpus: 2, imageSlotBytes: imageSlotBytes)
  else {
    Issue.record("probe-space fixture refused")
    return
  }
  let dispatcherLayout = try #require(ProbeDispatcherStorageLayout(cpus: 2))
  let dispatcherBacking = UnsafeMutableRawBufferPointer.allocate(
    byteCount: dispatcherLayout.totalBytes, alignment: 4096)
  defer { dispatcherBacking.deallocate() }
  let dispatcherObject = UnsafeMutablePointer<ProbeDispatcher>.allocate(capacity: 1)
  defer { dispatcherObject.deallocate() }
  let dispatcher = try #require(
    dispatcherLayout.install(storage: dispatcherBacking, dispatcherAt: dispatcherObject))
  defer { dispatcherObject.deinitialize(count: 1) }

  let meterLayout = try #require(ProbeInstructionMeterStorageLayout(cpus: 2))
  let meterBacking = UnsafeMutableRawBufferPointer.allocate(
    byteCount: meterLayout.totalBytes, alignment: 4096)
  defer { meterBacking.deallocate() }
  let meterObject = UnsafeMutablePointer<ProbeInstructionMeters>.allocate(capacity: 1)
  defer { meterObject.deallocate() }
  let meters = try #require(meterLayout.install(storage: meterBacking, metersAt: meterObject))
  defer { meterObject.deinitialize(count: 1) }

  let smallMeterLayout = try #require(ProbeInstructionMeterStorageLayout(cpus: 1))
  let smallMeterBacking = UnsafeMutableRawBufferPointer.allocate(
    byteCount: smallMeterLayout.totalBytes, alignment: 4096)
  defer { smallMeterBacking.deallocate() }
  let smallMeterObject = UnsafeMutablePointer<ProbeInstructionMeters>.allocate(capacity: 1)
  defer { smallMeterObject.deallocate() }
  let smallMeters = try #require(
    smallMeterLayout.install(storage: smallMeterBacking, metersAt: smallMeterObject))
  defer { smallMeterObject.deinitialize(count: 1) }

  withIntegrationVerifier(keys) { verifier in
    var backingStore = CapacityBacking()
    withUnsafePointer(to: &backingStore) { backing in
      typealias Integration = VerifiedProbeKernelIntegration<
        ProbeMemoryVerificationTrust, CapacityBacking>
      let exact = Integration(
        probes: UnsafePointer(fixture.probes), verifier: verifier,
        backing: backing, dispatcher: UnsafePointer(dispatcher),
        instructionMeters: UnsafePointer(meters))
      let mismatched = Integration(
        probes: UnsafePointer(fixture.probes), verifier: verifier,
        backing: backing, dispatcher: UnsafePointer(dispatcher),
        instructionMeters: UnsafePointer(smallMeters))
      #expect(exact != nil)
      #expect(mismatched == nil)
    }
  }
}
