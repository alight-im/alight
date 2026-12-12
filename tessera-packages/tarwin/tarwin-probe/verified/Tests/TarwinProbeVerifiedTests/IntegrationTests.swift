import TarwinABI
import TarwinCallKernel
import TarwinObject
import TarwinProbe
import TarwinProbeEntries
import TarwinProbeKernel
import TarwinProbeVerified
import TarwinSync
import TarwinSyscall
import Testing

private let verifiedProviderCallNumber = UInt64.max - 1

/// A provider used to inspect the machine generation the verified
/// integration puts inside the composed call chain. Its result is evidence:
/// the probe-map key must have crossed both machine adapters from the pinned
/// verified backing, not a separately constructed or incomplete machine.
private struct ProviderProbe<M: ProbeCallMachine>: CallProvider {
  var machine: M

  func argumentCount(for number: UInt64) -> UInt32? {
    number == verifiedProviderCallNumber ? 0 : nil
  }

  mutating func copyUserWords(
    from address: UInt64, into destination: UnsafeMutableBufferPointer<UInt64>
  ) -> Bool { false }

  mutating func invoke(number: UInt64, words: UnsafeBufferPointer<UInt64>) -> CallResult {
    let key = machine.probeMapKey()
    return CallResult(
      status: key.0, detail: key.1,
      first: UInt64(machine.cpuSlot), second: UInt64(machine.threadSlot))
  }
}

private struct CapacityBacking: ProbeVerifiedBacking {
  func sealVerifiedProbeText(_ text: UnsafeMutableRawBufferPointer) -> Bool { false }
  func unsealVerifiedProbeText(_ text: UnsafeMutableRawBufferPointer) {}
  func sealVerifiedProbeHelperVector(_ page: UnsafeMutableRawBufferPointer) -> Bool { false }
  func unsealVerifiedProbeHelperVector(_ page: UnsafeMutableRawBufferPointer) {}
  func pinVerifiedProbeMap(
    _ memory: UnsafePointer<ObjectHeader>, bytes: UInt64
  ) -> ProbeMapMemory? { nil }
  func unpinVerifiedProbeMap(_ token: UInt64) {}
  func verifiedProbeMapKey() -> (UInt64, UInt64) { (19, 23) }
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
  private var storage: [UnsafeMutableRawPointer]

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
    var initialStorage: [UnsafeMutableRawPointer] = []
    let koidStorage = UnsafeMutablePointer<KoidSource>.allocate(capacity: 1)
    initialStorage.append(UnsafeMutableRawPointer(koidStorage))
    let objectStorage = UnsafeMutablePointer<KernelObjectSpace>.allocate(capacity: 1)
    initialStorage.append(UnsafeMutableRawPointer(objectStorage))
    let resourceStorage = UnsafeMutablePointer<ResourceDirectory>.allocate(capacity: 1)
    initialStorage.append(UnsafeMutableRawPointer(resourceStorage))
    let hookStorage = UnsafeMutablePointer<ProbeHookDirectory>.allocate(capacity: 1)
    initialStorage.append(UnsafeMutableRawPointer(hookStorage))
    let probeStorage = UnsafeMutablePointer<KernelProbeSpace>.allocate(capacity: 1)
    initialStorage.append(UnsafeMutableRawPointer(probeStorage))
    koids = koidStorage
    objects = objectStorage
    resources = resourceStorage
    hooks = hookStorage
    probes = probeStorage
    storage = initialStorage
    koids.initialize(to: KoidSource())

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
        maximumImageBytes: 8192)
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
  let imageSlotBytes = 16_384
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
  let imageSlotBytes = 16_384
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

      if let integration = exact {
        let counterReads = UnsafeMutablePointer<UInt64>.allocate(capacity: 1)
        counterReads.initialize(to: 0)
        defer {
          counterReads.deinitialize(count: 1)
          counterReads.deallocate()
        }
        let source = ProbeInstructionMeterSource(
          evidence: UnsafePointer(meters), owner: UnsafeRawPointer(counterReads)
        ) { owner, cpu in
          let reads = UnsafeMutableRawPointer(mutating: owner!).assumingMemoryBound(to: UInt64.self)
          reads.pointee += 1
          return 1_000 + cpu
        }
        let pointObject = UnsafeMutablePointer<ProbeHookPoint>.allocate(capacity: 1)
        defer { pointObject.deallocate() }
        guard let hookPoint = ProbeHookPoint(identifier: 1, hook: .tracepoint) else {
          Issue.record("hook point fixture refused")
          return
        }
        pointObject.initialize(to: hookPoint)
        defer { pointObject.deinitialize(count: 1) }
        let point = UnsafePointer(pointObject)
        var contextReads = 0
        let countingContext: () -> ProbeContext? = {
          contextReads += 1
          return nil
        }
        let inactive = integration.meteredHit(
          point: point, cpu: 0,
          context: countingContext, meterSource: source)
        guard case .inactive = inactive else {
          Issue.record("unarmed metered hit was not inactive")
          return
        }
        #expect(contextReads == 0)
        #expect(counterReads.pointee == 0)
        #expect(
          integration.meteredFilterPacket(
            point: point, cpu: 0, context: { nil }, meterSource: source,
            packet: .none, redirectEndpointValid: { _ in true }) == .pass)
        #expect(
          integration.meteredFilterEndpoint(
            point: point, cpu: 0, context: { nil }, meterSource: source,
            packet: .none))
        integration.meteredObserve(
          point: point, cpu: 0, context: { nil }, meterSource: source)
        #expect(counterReads.pointee == 0)

        // Armed publication cannot compensate for missing meter evidence.
        // The image token is deliberately invalid: reaching it is a test
        // failure by crash, while the required fail-closed behavior returns
        // before entry.
        let claimed = point.pointee.claim(image: 0x1000)
        #expect(claimed)
        let armed = point.pointee.arm(image: 0x1000, worstCaseCost: 1)
        #expect(armed)
        let unmetered = integration.meteredHit(
          point: point, cpu: 0, context: countingContext, meterSource: source)
        guard case .budgetExceeded = unmetered else {
          Issue.record("an unmetered armed hit reached the image")
          return
        }
        #expect(point.pointee.failureCount == 1)
        #expect(
          integration.meteredFilterPacket(
            point: point, cpu: 0, context: countingContext, meterSource: source,
            packet: .none, redirectEndpointValid: { _ in true }) == .drop)
        #expect(
          !integration.meteredFilterEndpoint(
            point: point, cpu: 0, context: countingContext, meterSource: source,
            packet: .none))
        integration.meteredObserve(
          point: point, cpu: 0, context: countingContext, meterSource: source)
        #expect(counterReads.pointee == 0)
        #expect(contextReads == 0)
        #expect(point.pointee.failureCount == 4)
        let drained = point.pointee.unpublishAndDrain(image: 0x1000)
        #expect(drained)

        // Arm the high CPU first. The population count is nonzero but cannot
        // identify which CPU published, so the production source must still
        // withhold admission until CPU 0 is armed as well.
        #expect(!source.admissionArmed)
        let highMeterArmed = meters.pointee.recordArmed(cpu: 1)
        #expect(highMeterArmed)
        #expect(!source.admissionArmed)
        let lowMeterArmed = meters.pointee.recordArmed(cpu: 0)
        #expect(lowMeterArmed)
        #expect(source.admissionArmed)
        let inactiveWithMeters = integration.meteredHit(
          point: point, cpu: 0, context: { nil }, meterSource: source)
        guard case .inactive = inactiveWithMeters else {
          Issue.record("unarmed metered hit with armed counters was not inactive")
          return
        }
        // The unarmed fast path does not sample the hardware counter.
        #expect(counterReads.pointee == 0)

        let wrongPopulation = ProbeInstructionMeterSource(
          evidence: UnsafePointer(smallMeters), owner: UnsafeRawPointer(counterReads)
        ) { owner, cpu in
          let reads = UnsafeMutableRawPointer(mutating: owner!).assumingMemoryBound(to: UInt64.self)
          reads.pointee += 1
          return cpu
        }
        #expect(wrongPopulation.cpus != integration.probes.pointee.policy.cpus)

        // Population and hit-CPU evidence failures use the same failure
        // counter once the point is hit-facing. Neither reaches the reader:
        // the population answer is a boot fact and an out-of-population CPU
        // has no counter to sample.
        let claimedAgain = point.pointee.claim(image: 0x1000)
        #expect(claimedAgain)
        let armedAgain = point.pointee.arm(image: 0x1000, worstCaseCost: 1)
        #expect(armedAgain)
        let wrongPopulationHit = integration.meteredHit(
          point: point, cpu: 0, context: countingContext, meterSource: wrongPopulation)
        guard case .budgetExceeded = wrongPopulationHit else {
          Issue.record("a wrong-population metered hit reached the image")
          return
        }
        #expect(point.pointee.failureCount == 5)
        let foreignCPUHit = integration.meteredHit(
          point: point, cpu: 2, context: countingContext, meterSource: source)
        guard case .budgetExceeded = foreignCPUHit else {
          Issue.record("an out-of-population metered hit reached the image")
          return
        }
        #expect(point.pointee.failureCount == 6)
        #expect(counterReads.pointee == 0)
        #expect(contextReads == 0)
        let drainedAgain = point.pointee.unpublishAndDrain(image: 0x1000)
        #expect(drainedAgain)
      }
    }
  }
}

@Test func verifiedCallProviderUsesOneMachineGenerationForAttachRoutingAndLifecycle() throws {
  let keys = try #require(VerifiedDeviceKeyFixture())
  let imageSlotBytes = 16_384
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

  let image = try #require(canonicalProbeImage())
  let wire = try #require(keys.signedWire(image: image))
  withIntegrationVerifier(keys) { verifier in
    var backingStore = CapacityBacking()
    withUnsafePointer(to: &backingStore) { backing in
      typealias Integration = VerifiedProbeKernelIntegration<
        ProbeMemoryVerificationTrust, CapacityBacking>
      guard let integration = Integration(
        probes: UnsafePointer(fixture.probes), verifier: verifier,
        backing: backing, dispatcher: UnsafePointer(dispatcher))
      else {
        Issue.record("exact integration refused")
        return
      }

      // The provider chain never uses this process object in the test: the
      // invoked number belongs to ProviderProbe, while Probe.attach is only
      // type/routing evidence. Keeping the storage allocated but uninitialized
      // avoids a second task-space fixture merely to satisfy the context's
      // pinned-pointer type.
      let processMemory = UnsafeMutableRawPointer.allocate(
        byteCount: MemoryLayout<ProcessCallState>.size,
        alignment: MemoryLayout<ProcessCallState>.alignment)
      defer { processMemory.deallocate() }
      let process = processMemory.assumingMemoryBound(to: ProcessCallState.self)
      var provider = integration.callProvider(base: MachineBase()) { machine in
        let calls = KernelCallContext(
          space: UnsafePointer(fixture.objects), process: process, machine: machine)
        return (calls, ProviderProbe(machine: machine))
      }

      #expect(provider.argumentCount(for: TarwinCall.probeAttach) == 8)
      #expect(provider.argumentCount(for: verifiedProviderCallNumber) == 0)
      #expect(provider.argumentCount(for: TarwinCall.processExit) == nil)

      let probeSpace = UnsafePointer(fixture.probes)
      #expect(provider.machine.probes == probeSpace)
      #expect(provider.machine.base.verifier == verifier)
      #expect(provider.wrapped.first.context.calls.machine.base.verifier == verifier)
      #expect(provider.wrapped.first.context.calls.machine.probes == probeSpace)
      #expect(provider.wrapped.second.machine.base.verifier == verifier)
      #expect(provider.wrapped.second.machine.probes == probeSpace)

      let signature = Array(wire[image.count...])
      let forwardedAdmission = image.withUnsafeBytes { imageBytes in
        signature.withUnsafeBytes { signatureBytes in
          unsafe provider.machine.probeImageAdmission(
            image: imageBytes, signature: signatureBytes, architecture: .x64,
            hardening: verifiedTestHardening, train: verifiedTestTrain)
        }
      }
      guard case .authentic = forwardedAdmission else {
        Issue.record("lifecycle-routing machine demoted verified admission to its fallback")
        return
      }

      let result = [UInt64]().withUnsafeBufferPointer {
        provider.invoke(number: verifiedProviderCallNumber, words: $0)
      }
      #expect(result.status == 19)
      #expect(result.detail == 23)
    }
  }
}
