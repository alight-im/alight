import Foundation
import ProbeBuild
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
  instructionMeters: UnsafeMutablePointer<ProbeInstructionMeters>,
  policy: ProbeKernelPolicy,
  initialTrust: VerifiedProbeBootInitialTrust? = nil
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
    instructionMetersAt: instructionMeters,
    objects: UnsafePointer(fixture.objects), koids: UnsafePointer(fixture.koids),
    resources: UnsafePointer(fixture.resources), policy: policy,
    trust: { directory in
      layout.trainLayout.trust(in: trainRegion, directory: directory, thisDevice: true)
    },
    ports: BootLayoutPorts(), initialTrust: initialTrust)
}

private final class BootObjectAllocations {
  let hookDirectory = UnsafeMutablePointer<ProbeHookDirectory>.allocate(capacity: 1)
  let probeSpace = UnsafeMutablePointer<KernelProbeSpace>.allocate(capacity: 1)
  let revocationDirectory = UnsafeMutablePointer<ProbeTrainRevocationDirectory>.allocate(capacity: 1)
  let verifier = UnsafeMutablePointer<BootVerifier>.allocate(capacity: 1)
  let backingStore = UnsafeMutablePointer<BootStore>.allocate(capacity: 1)
  let dispatcher = UnsafeMutablePointer<ProbeDispatcher>.allocate(capacity: 1)
  let instructionMeters = UnsafeMutablePointer<ProbeInstructionMeters>.allocate(capacity: 1)

  deinit {
    hookDirectory.deallocate()
    probeSpace.deallocate()
    revocationDirectory.deallocate()
    verifier.deallocate()
    backingStore.deallocate()
    dispatcher.deallocate()
    instructionMeters.deallocate()
  }

  func deinitializeInstalled() {
    instructionMeters.deinitialize(count: 1)
    dispatcher.deinitialize(count: 1)
    backingStore.deinitialize(count: 1)
    verifier.deinitialize(count: 1)
    revocationDirectory.deinitialize(count: 1)
    probeSpace.deinitialize(count: 1)
    hookDirectory.deinitialize(count: 1)
  }
}

private func withBootProbeKeyring<R>(
  keys: VerifiedDeviceKeyFixture,
  _ body: (UnsafePointer<KernelKeyring>, UInt64, UInt64) -> R
) -> R? {
  var slots = [KeyringSlot](repeating: KeyringSlot(), count: 4)
  return slots.withUnsafeMutableBufferPointer { storage in
    guard var keyring = KernelKeyring(storage: storage) else { return nil }
    var edSeed = keys.edSeed
    var mlSeed = keys.mlSeed
    guard let classical = edSeed.withUnsafeMutableBytes({
      keyring.install(material: $0, as: .signing)
    }), let postQuantum = mlSeed.withUnsafeMutableBytes({
      keyring.install(material: $0, as: .postQuantumSigning)
    }) else { return nil }
    let pinned = UnsafeMutablePointer<KernelKeyring>.allocate(capacity: 1)
    pinned.initialize(to: keyring)
    defer {
      pinned.deinitialize(count: 1)
      pinned.deallocate()
    }
    return body(UnsafePointer(pinned), classical, postQuantum)
  }
}

private func installBootWithIdentity(
  layout: BootLayout,
  storage: UnsafeMutableRawBufferPointer,
  fixture: ProbeIntegrationSpaceFixture,
  objects: BootObjectAllocations,
  keyring: UnsafePointer<KernelKeyring>,
  classical: UInt64,
  postQuantum: UInt64,
  serialBytes: [UInt8],
  trainWireBytes: [UInt8]
) -> BootObjects? {
  var keyWork = [Int32](repeating: 0, count: mldsa65SigningWorkCount)
  return keyWork.withUnsafeMutableBufferPointer { work in
    serialBytes.withUnsafeBytes { serial in
      trainWireBytes.withUnsafeBytes { train in
        let identity = VerifiedProbeBootInitialTrust(
          keyring: keyring, classical: classical, postQuantum: postQuantum,
          deviceSerial: serial, initialTrain: train,
          expectedTrain: verifiedTestTrain, keyWork: work)
        return installBootLayout(
          layout, storage: storage, fixture: fixture,
          hookDirectory: objects.hookDirectory, probeSpace: objects.probeSpace,
          revocationDirectory: objects.revocationDirectory, verifier: objects.verifier,
          backingStore: objects.backingStore, dispatcher: objects.dispatcher,
          instructionMeters: objects.instructionMeters, policy: fixture.policy,
          initialTrust: identity)
      }
    }
  }
}

@Test func verifiedBootLayoutDerivesSlotCapacityAndPlacesEveryBackingRegion() throws {
  let layout = try #require(BootLayout(
    probeSlots: 2, maximumImageBytes: 8192, hookPointCapacity: 7, cpus: 2,
    revocationCapacity: 64, deviceSerialBytes: 4))
  #expect(layout.probeSlots == 2)
  #expect(layout.hookPointCapacity == 7)
  #expect(layout.cpus == 2)
  #expect(layout.imageSlotBytes % 4096 == 0)
  #expect(UInt64(layout.imageSlotBytes) >= 8192 + ProbeDeviceSignatureLayout.bytes)
  #expect(layout.totalBytes % 4096 == 0)
  #expect(layout.probeOffset == 0)
  #expect(layout.verificationOffset >= layout.probeLayout.totalBytes)
  #expect(layout.backingOffset >= layout.verificationOffset + layout.verificationLayout.totalBytes)
  #expect(layout.dispatcherOffset >= layout.backingOffset + layout.backingLayout.totalBytes)
  #expect(layout.meterOffset >= layout.dispatcherOffset + layout.dispatcherLayout.totalBytes)
  #expect(layout.trainOffset >= layout.meterOffset + layout.meterLayout.totalBytes)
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
  #expect(layout.meterStorage(in: storage)?.count == layout.meterLayout.totalBytes)
  #expect(layout.trainStorage(in: storage)?.count == layout.trainLayout.totalBytes)

  #expect(BootLayout(
    probeSlots: 1, maximumImageBytes: 8192, hookPointCapacity: 5, cpus: 1,
    revocationCapacity: 64, deviceSerialBytes: 4) == nil)

  #expect(BootLayout(
    probeSlots: 0, maximumImageBytes: 8192, hookPointCapacity: 6, cpus: 1,
    revocationCapacity: 64, deviceSerialBytes: 4) == nil)
  #expect(BootLayout(
    probeSlots: 1, maximumImageBytes: 8192, hookPointCapacity: 6, cpus: 1,
    revocationCapacity: 64, deviceSerialBytes: 21) == nil)
}

@Test func verifiedBootLayoutInstallsAtomicCompositionAndAdmitsSignedProbe() throws {
  let kernel = try #require(ProbeIntegrationSpaceFixture(cpus: 2, imageSlotBytes: 8192))
  let trainWire = layoutTrainWire()
  let layout = try #require(BootLayout(
    probeSlots: 1, maximumImageBytes: 8192, hookPointCapacity: 7, cpus: 2,
    revocationCapacity: trainWire.count, deviceSerialBytes: 1))
  let storage = UnsafeMutableRawBufferPointer.allocate(byteCount: layout.totalBytes, alignment: 4096)
  defer { storage.deallocate() }
  let objects = BootObjectAllocations()

  // An object location inside backing storage is a composition error even
  // though it is naturally aligned. The whole install refuses before any of
  // the seven objects is initialized.
  let insideHook = storage.baseAddress!.assumingMemoryBound(to: ProbeHookDirectory.self)
  #expect(installBootLayout(
    layout, storage: storage, fixture: kernel,
    hookDirectory: insideHook, probeSpace: objects.probeSpace,
    revocationDirectory: objects.revocationDirectory, verifier: objects.verifier,
    backingStore: objects.backingStore, dispatcher: objects.dispatcher,
    instructionMeters: objects.instructionMeters, policy: kernel.policy) == nil)
  let insideMeters = storage.baseAddress!.advanced(by: layout.meterOffset)
    .assumingMemoryBound(to: ProbeInstructionMeters.self)
  #expect(installBootLayout(
    layout, storage: storage, fixture: kernel,
    hookDirectory: objects.hookDirectory, probeSpace: objects.probeSpace,
    revocationDirectory: objects.revocationDirectory, verifier: objects.verifier,
    backingStore: objects.backingStore, dispatcher: objects.dispatcher,
    instructionMeters: insideMeters, policy: kernel.policy) == nil)

  let wrongPolicy = ProbeKernelPolicy(
    architecture: kernel.policy.architecture, hardening: kernel.policy.hardening,
    train: kernel.policy.train, cpus: 1, byteQuota: kernel.policy.byteQuota)
  #expect(installBootLayout(
    layout, storage: storage, fixture: kernel,
    hookDirectory: objects.hookDirectory, probeSpace: objects.probeSpace,
    revocationDirectory: objects.revocationDirectory, verifier: objects.verifier,
    backingStore: objects.backingStore, dispatcher: objects.dispatcher,
    instructionMeters: objects.instructionMeters, policy: wrongPolicy) == nil)

  let keys = try #require(VerifiedDeviceKeyFixture())
  let installed = try #require(withBootProbeKeyring(keys: keys) { keyring, classical, postQuantum in
    installBootWithIdentity(
      layout: layout, storage: storage, fixture: kernel, objects: objects,
      keyring: keyring, classical: classical, postQuantum: postQuantum,
      serialBytes: [9], trainWireBytes: trainWire)
  } ?? nil)
  defer { objects.deinitializeInstalled() }
  #expect(installed.probeSpace == objects.probeSpace)
  #expect(installed.integration() != nil)
  let composition = try #require(VerifiedProbeBootComposition(objects: installed))
  #expect(composition.architecture.currentFrame(cpu: 0) == nil)
  #expect(composition.architecture.recovery(programCounter: 0x1000, cpu: 0) == nil)
  let compositionMeterSource = composition.meterSource(owner: nil) { _, cpu in cpu }
  #expect(compositionMeterSource.cpus == kernel.policy.cpus)
  #expect(compositionMeterSource.hasEvidence(UnsafePointer(objects.instructionMeters)))
  let inactiveHook = UnsafeMutablePointer<ProbeHookPoint>.allocate(capacity: 1)
  defer { inactiveHook.deallocate() }
  if let hookPoint = ProbeHookPoint(identifier: 1, hook: .tracepoint) {
    inactiveHook.initialize(to: hookPoint)
    let inactive = composition.meteredHit(
      point: UnsafePointer(inactiveHook), cpu: 0, context: { nil }, owner: nil,
      reader: { _, cpu in cpu })
    guard case .inactive = inactive else {
      Issue.record("composition rebound an unarmed hit as active")
      return
    }
    inactiveHook.deinitialize(count: 1)
  }

  let trainRegion = try #require(layout.trainStorage(in: storage))
  let edDestination = try #require(layout.trainLayout.ed25519Key(in: trainRegion))
  let mlDestination = try #require(layout.trainLayout.mldsa65Key(in: trainRegion))
  let serialDestination = try #require(layout.trainLayout.deviceSerial(in: trainRegion))
  #expect(Array(edDestination) == keys.edPublic)
  #expect(Array(mlDestination) == keys.mlPublic)
  #expect(Array(serialDestination) == [9])
  let publishedTrain = objects.revocationDirectory.pointee.currentTrain()
  #expect(publishedTrain == TarwinTrainVersion(year: 26, month: 1, week: 1))

  let image = try #require(canonicalProbeImage(hookIdentifier: installed.canonicalHooks.audit))
  let signed = try #require(keys.signedWire(image: image))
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
    admitted, hook: .audit, hookIdentifier: installed.canonicalHooks.audit, mapCount: 0))
  let installedDispatcherCPUs = objects.dispatcher.pointee.cpus
  let canonicalAuditHook = objects.hookDirectory.pointee.hook(installed.canonicalHooks.audit)
  #expect(installedDispatcherCPUs == 2)
  #expect(canonicalAuditHook == .audit)
  #expect(ProbeCanonicalHookSet.adopt(from: objects.hookDirectory.pointee) == installed.canonicalHooks)
  let metersArmedBefore = objects.instructionMeters.pointee.armed(cpus: 2)
  #expect(!metersArmedBefore)
  #expect(composition.armInstructionMeters({ _ in true }) == .armed(newlyArmed: 2))
  let metersArmedAfter = objects.instructionMeters.pointee.armed(cpus: 2)
  #expect(metersArmedAfter)
  let additionalTracepoint = objects.hookDirectory.pointee.register(.tracepoint)
  #expect(additionalTracepoint == installed.canonicalHooks.audit + 1)
  #expect(ProbeCanonicalHookSet.adopt(from: objects.hookDirectory.pointee) == installed.canonicalHooks)
  let canonicalAuditPoint = objects.hookDirectory.pointee.point(installed.canonicalHooks.audit)
  #expect(canonicalAuditPoint != nil)
}

@Test func initialTrustTrainMismatchFailsBeforeBootObjectsArePublished() throws {
  let kernel = try #require(ProbeIntegrationSpaceFixture(cpus: 2, imageSlotBytes: 8192))
  let correctWire = layoutTrainWire()
  let wrongWire = layoutTrainWire(week: 2)
  let layout = try #require(BootLayout(
    probeSlots: 1, maximumImageBytes: 8192, hookPointCapacity: 7, cpus: 2,
    revocationCapacity: correctWire.count, deviceSerialBytes: 1))
  let storage = UnsafeMutableRawBufferPointer.allocate(byteCount: layout.totalBytes, alignment: 4096)
  defer { storage.deallocate() }
  let objects = BootObjectAllocations()
  let keys = try #require(VerifiedDeviceKeyFixture())

  let refused = withBootProbeKeyring(keys: keys) { keyring, classical, postQuantum in
    installBootWithIdentity(
      layout: layout, storage: storage, fixture: kernel, objects: objects,
      keyring: keyring, classical: classical, postQuantum: postQuantum,
      serialBytes: [9], trainWireBytes: wrongWire) == nil
  }
  #expect(refused == true)

  let trainRegion = try #require(layout.trainStorage(in: storage))
  let edDestination = try #require(layout.trainLayout.ed25519Key(in: trainRegion))
  let mlDestination = try #require(layout.trainLayout.mldsa65Key(in: trainRegion))
  let serialDestination = try #require(layout.trainLayout.deviceSerial(in: trainRegion))
  #expect(Array(edDestination) == [UInt8](repeating: 0, count: 32))
  #expect(Array(mlDestination) == [UInt8](repeating: 0, count: mldsa65PublicKeyByteCount))
  #expect(Array(serialDestination) == [0])
}

@Test func initialTrustRequiresTheCanonicalDeviceSigningPair() throws {
  let kernel = try #require(ProbeIntegrationSpaceFixture(cpus: 2, imageSlotBytes: 8192))
  let trainWire = layoutTrainWire()
  let layout = try #require(BootLayout(
    probeSlots: 1, maximumImageBytes: 8192, hookPointCapacity: 7, cpus: 2,
    revocationCapacity: trainWire.count, deviceSerialBytes: 1))
  let storage = UnsafeMutableRawBufferPointer.allocate(byteCount: layout.totalBytes, alignment: 4096)
  defer { storage.deallocate() }
  let objects = BootObjectAllocations()
  let keys = try #require(VerifiedDeviceKeyFixture())

  let refused = withBootProbeKeyring(keys: keys) { keyring, classical, _ in
    installBootWithIdentity(
      layout: layout, storage: storage, fixture: kernel, objects: objects,
      keyring: keyring, classical: classical, postQuantum: classical,
      serialBytes: [9], trainWireBytes: trainWire) == nil
  }
  #expect(refused == true)
}

@Test func compilerSignedOutputAdmitsThroughTheAtomicBootComposition() throws {
  let kernel = try #require(ProbeIntegrationSpaceFixture(cpus: 2, imageSlotBytes: 8192))
  let trainWire = layoutTrainWire()
  let layout = try #require(BootLayout(
    probeSlots: 1, maximumImageBytes: 8192, hookPointCapacity: 7, cpus: 2,
    revocationCapacity: trainWire.count, deviceSerialBytes: 1))
  let storage = UnsafeMutableRawBufferPointer.allocate(byteCount: layout.totalBytes, alignment: 4096)
  defer { storage.deallocate() }
  let objects = BootObjectAllocations()
  let keys = try #require(VerifiedDeviceKeyFixture())
  let probePackage = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    .deletingLastPathComponent()
  let compiler = probePackage.appendingPathComponent("compiler")
  let source = compiler.appendingPathComponent("tests/ProbeFrontendTests/Fixtures/observe.swift").path
  let kit = compiler.appendingPathComponent("kit/ProbeKit.swift").path

  var compiled: ProbeSignedBuild?
  var compilerUnavailable = false
  let installed = try #require(withBootProbeKeyring(keys: keys) { keyring, classical, postQuantum in
    guard let boot = installBootWithIdentity(
      layout: layout, storage: storage, fixture: kernel, objects: objects,
      keyring: keyring, classical: classical, postQuantum: postQuantum,
      serialBytes: [9], trainWireBytes: trainWire)
    else { return nil as BootObjects? }
    let random = [UInt8](repeating: 0, count: 32)
    var keyWork = [Int32](repeating: 0, count: mldsa65SeedSigningWorkCount)
    let build = random.withUnsafeBytes { randomness in
      keyWork.withUnsafeMutableBufferPointer { work in
        buildAndSignProbeWithKeyring(
          source: source, kit: kit, architecture: .x64, hook: .audit,
          hookIdentifier: boot.canonicalHooks.audit,
          train: verifiedTestTrain, hardening: verifiedTestHardening,
          keyring: keyring.pointee, classicalKey: classical, postQuantumKey: postQuantum,
          random: randomness, work: work)
      }
    }
    switch build {
    case .success(let signed): compiled = signed
    case .failure(.compiler): compilerUnavailable = true
    case .failure(let failure):
      Issue.record("compiler/keyring pipeline failed before admission: \(failure)")
    }
    return boot
  } ?? nil)
  defer { objects.deinitializeInstalled() }
  if compilerUnavailable { return }
  let signed = try #require(compiled)
  #expect(signed.image.count <= 8192)
  let wire = try #require(signed.attachWire)
  let admission = wire.withUnsafeBytes {
    admitVerifiedProbeAttachWire(
      $0, verifier: objects.verifier.pointee, architecture: .x64,
      hardening: verifiedTestHardening, train: verifiedTestTrain)
  }
  guard case .admitted(let admitted) = admission else {
    Issue.record("boot composition refused real compiler output: \(admission)")
    return
  }
  #expect(verifiedProbeImageMatchesAttachment(
    admitted, hook: .audit, hookIdentifier: installed.canonicalHooks.audit, mapCount: 0))
}
