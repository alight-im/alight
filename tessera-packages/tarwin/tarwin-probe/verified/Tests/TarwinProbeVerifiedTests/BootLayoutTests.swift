import TarwinObject
import TarwinProbe
import TarwinProbeEntries
import TarwinProbeKernel
import TarwinProbeVerified
import TarwinSecurity
import Testing

private struct BootLayoutPorts: ProbeVerifiedBackingPorts {
  func synchronizeVerifiedProbeInstructions(_ text: UnsafeMutableRawBufferPointer) -> Bool { true }
  func makeVerifiedProbeTextExecutable(_ text: UnsafeMutableRawBufferPointer) -> Bool { true }
  func makeVerifiedProbeTextWritable(_ text: UnsafeMutableRawBufferPointer) {}
  func makeVerifiedProbeVectorReadOnly(_ page: UnsafeMutableRawBufferPointer) -> Bool { true }
  func makeVerifiedProbeVectorWritable(_ page: UnsafeMutableRawBufferPointer) {}
  func pinVerifiedProbeMemory(
    object: UnsafePointer<ObjectHeader>, bytes: UInt64
  ) -> UnsafeMutableRawBufferPointer? { nil }
  func unpinVerifiedProbeMemory(
    object: UInt64, bytes: UInt64, memory: UnsafeMutableRawBufferPointer
  ) {}
  func verifiedProbeMapEntropy() -> (UInt64, UInt64) { (1, 2) }
  func verifiedProbeStackProtection() -> (guard: UInt64, failure: UInt64) { (3, 4) }
  func verifiedProbeInstructionMetersArmed(cpus: UInt64) -> Bool { true }
}

private typealias BootTrust = ProbeTrainVerificationTrust
private typealias BootLayout = VerifiedProbeBootStorageLayout<BootTrust, BootLayoutPorts>
private typealias BootVerifier = ProbeSignatureVerifier<BootTrust>
private typealias BootStore = ProbeVerifiedBackingStore<BootLayoutPorts>
private typealias BootObjects = VerifiedProbeBootObjects<BootTrust, BootLayoutPorts>

private func installBootLayout(
  _ layout: BootLayout,
  storage: UnsafeMutableRawBufferPointer,
  fixture: ProbeIntegrationSpaceFixture,
  hookDirectory: UnsafeMutablePointer<ProbeHookDirectory>,
  probeSpace: UnsafeMutablePointer<KernelProbeSpace>,
  revocationDirectory: UnsafeMutablePointer<ProbeTrainRevocationDirectory>,
  verifier: UnsafeMutablePointer<BootVerifier>,
  backingStore: UnsafeMutablePointer<BootStore>,
  dispatcher: UnsafeMutablePointer<ProbeDispatcher>,
  policy: ProbeKernelPolicy
) -> BootObjects? {
  guard let trainRegion = layout.trainStorage(in: storage) else { return nil }
  return layout.install(
    storage: storage,
    hookDirectoryAt: hookDirectory,
    probeSpaceAt: probeSpace,
    revocationDirectoryAt: revocationDirectory,
    verifierAt: verifier,
    backingStoreAt: backingStore,
    dispatcherAt: dispatcher,
    objects: UnsafePointer(fixture.objects), koids: UnsafePointer(fixture.koids),
    resources: UnsafePointer(fixture.resources), policy: policy,
    trust: { directory in
      layout.trainLayout.trust(in: trainRegion, directory: directory, thisDevice: true)
    },
    ports: BootLayoutPorts())
}

private final class BootObjectAllocations {
  let hookDirectory = UnsafeMutablePointer<ProbeHookDirectory>.allocate(capacity: 1)
  let probeSpace = UnsafeMutablePointer<KernelProbeSpace>.allocate(capacity: 1)
  let revocationDirectory = UnsafeMutablePointer<ProbeTrainRevocationDirectory>.allocate(capacity: 1)
  let verifier = UnsafeMutablePointer<BootVerifier>.allocate(capacity: 1)
  let backingStore = UnsafeMutablePointer<BootStore>.allocate(capacity: 1)
  let dispatcher = UnsafeMutablePointer<ProbeDispatcher>.allocate(capacity: 1)

  deinit {
    hookDirectory.deallocate()
    probeSpace.deallocate()
    revocationDirectory.deallocate()
    verifier.deallocate()
    backingStore.deallocate()
    dispatcher.deallocate()
  }

  func deinitializeInstalled() {
    dispatcher.deinitialize(count: 1)
    backingStore.deinitialize(count: 1)
    verifier.deinitialize(count: 1)
    revocationDirectory.deinitialize(count: 1)
    probeSpace.deinitialize(count: 1)
    hookDirectory.deinitialize(count: 1)
  }
}

@Test func verifiedBootLayoutDerivesSlotCapacityAndPlacesEveryBackingRegion() throws {
  let layout = try #require(BootLayout(
    probeSlots: 2, maximumImageBytes: 8192, hookPointCapacity: 3, cpus: 2,
    revocationCapacity: 64, deviceSerialBytes: 4))
  #expect(layout.probeSlots == 2)
  #expect(layout.hookPointCapacity == 3)
  #expect(layout.cpus == 2)
  #expect(layout.imageSlotBytes % 4096 == 0)
  #expect(UInt64(layout.imageSlotBytes) >= 8192 + ProbeDeviceSignatureLayout.bytes)
  #expect(layout.totalBytes % 4096 == 0)
  #expect(layout.probeOffset == 0)
  #expect(layout.verificationOffset >= layout.probeLayout.totalBytes)
  #expect(layout.backingOffset >= layout.verificationOffset + layout.verificationLayout.totalBytes)
  #expect(layout.dispatcherOffset >= layout.backingOffset + layout.backingLayout.totalBytes)
  #expect(layout.trainOffset >= layout.dispatcherOffset + layout.dispatcherLayout.totalBytes)
  #expect(layout.totalBytes >= layout.trainOffset + layout.trainLayout.totalBytes)

  let storage = UnsafeMutableRawBufferPointer.allocate(byteCount: layout.totalBytes, alignment: 4096)
  defer { storage.deallocate() }
  #expect(layout.valid(storage: storage))
  #expect(!layout.valid(storage: UnsafeMutableRawBufferPointer(
    start: storage.baseAddress!.advanced(by: 1), count: layout.totalBytes)))
  #expect(!layout.valid(storage: UnsafeMutableRawBufferPointer(
    start: storage.baseAddress, count: layout.totalBytes - 1)))
  #expect(layout.probeStorage(in: storage)?.count == layout.probeLayout.totalBytes)
  #expect(layout.verificationStorage(in: storage)?.count == layout.verificationLayout.totalBytes)
  #expect(layout.backingStorage(in: storage)?.count == layout.backingLayout.totalBytes)
  #expect(layout.dispatcherStorage(in: storage)?.count == layout.dispatcherLayout.totalBytes)
  #expect(layout.trainStorage(in: storage)?.count == layout.trainLayout.totalBytes)

  #expect(BootLayout(
    probeSlots: 0, maximumImageBytes: 8192, hookPointCapacity: 1, cpus: 1,
    revocationCapacity: 64, deviceSerialBytes: 4) == nil)
  #expect(BootLayout(
    probeSlots: 1, maximumImageBytes: 8192, hookPointCapacity: 1, cpus: 1,
    revocationCapacity: 64, deviceSerialBytes: 21) == nil)
}

@Test func verifiedBootLayoutInstallsAtomicCompositionAndAdmitsSignedProbe() throws {
  let kernel = try #require(ProbeIntegrationSpaceFixture(cpus: 2, imageSlotBytes: 8192))
  let trainWire = layoutTrainWire()
  let layout = try #require(BootLayout(
    probeSlots: 1, maximumImageBytes: 8192, hookPointCapacity: 2, cpus: 2,
    revocationCapacity: trainWire.count, deviceSerialBytes: 1))
  let storage = UnsafeMutableRawBufferPointer.allocate(byteCount: layout.totalBytes, alignment: 4096)
  defer { storage.deallocate() }
  let objects = BootObjectAllocations()

  // An object location inside backing storage is a composition error even
  // though it is naturally aligned. The whole install refuses before any of
  // the six objects is initialized.
  let insideHook = storage.baseAddress!.assumingMemoryBound(to: ProbeHookDirectory.self)
  #expect(installBootLayout(
    layout, storage: storage, fixture: kernel,
    hookDirectory: insideHook, probeSpace: objects.probeSpace,
    revocationDirectory: objects.revocationDirectory, verifier: objects.verifier,
    backingStore: objects.backingStore, dispatcher: objects.dispatcher,
    policy: kernel.policy) == nil)

  let wrongPolicy = ProbeKernelPolicy(
    architecture: kernel.policy.architecture, hardening: kernel.policy.hardening,
    train: kernel.policy.train, cpus: 1, byteQuota: kernel.policy.byteQuota)
  #expect(installBootLayout(
    layout, storage: storage, fixture: kernel,
    hookDirectory: objects.hookDirectory, probeSpace: objects.probeSpace,
    revocationDirectory: objects.revocationDirectory, verifier: objects.verifier,
    backingStore: objects.backingStore, dispatcher: objects.dispatcher,
    policy: wrongPolicy) == nil)

  let installed = try #require(installBootLayout(
    layout, storage: storage, fixture: kernel,
    hookDirectory: objects.hookDirectory, probeSpace: objects.probeSpace,
    revocationDirectory: objects.revocationDirectory, verifier: objects.verifier,
    backingStore: objects.backingStore, dispatcher: objects.dispatcher,
    policy: kernel.policy))
  defer { objects.deinitializeInstalled() }
  #expect(installed.probeSpace == objects.probeSpace)
  #expect(installed.integration() != nil)

  let trainRegion = try #require(layout.trainStorage(in: storage))
  let keys = try #require(VerifiedDeviceKeyFixture())
  let edDestination = try #require(layout.trainLayout.ed25519Key(in: trainRegion))
  let mlDestination = try #require(layout.trainLayout.mldsa65Key(in: trainRegion))
  keys.edPublic.withUnsafeBytes { key in
    edDestination.copyMemory(from: key)
  }
  keys.mlPublic.withUnsafeBytes { key in
    mlDestination.copyMemory(from: key)
  }
  ([9] as [UInt8]).withUnsafeBytes { serial in
    #expect(layout.trainLayout.installDeviceSerial(in: trainRegion, serial: serial))
  }

  let image = try #require(canonicalProbeImage())
  let signed = try #require(keys.signedWire(image: image))
  let beforeTrain = signed.withUnsafeBytes {
    admitVerifiedProbeAttachWire(
      $0, verifier: objects.verifier.pointee, architecture: .x64,
      hardening: verifiedTestHardening, train: verifiedTestTrain)
  }
  #expect(beforeTrain == .trainUnavailable)

  trainWire.withUnsafeBytes { update in
    #expect(objects.revocationDirectory.pointee.install(update) == .installed(
      TarwinTrainVersion(year: 26, month: 1, week: 1)!))
  }
  let afterTrain = signed.withUnsafeBytes {
    admitVerifiedProbeAttachWire(
      $0, verifier: objects.verifier.pointee, architecture: .x64,
      hardening: verifiedTestHardening, train: verifiedTestTrain)
  }
  guard case .admitted(let admitted) = afterTrain else {
    Issue.record("complete boot composition refused a signed probe: \(afterTrain)")
    return
  }
  #expect(verifiedProbeImageMatchesAttachment(
    admitted, hook: .audit, hookIdentifier: 5, mapCount: 0))
  #expect(objects.dispatcher.pointee.cpus == 2)
  #expect(objects.hookDirectory.pointee.register(.tracepoint) == 1)
  #expect(objects.hookDirectory.pointee.point(1) != nil)
}
