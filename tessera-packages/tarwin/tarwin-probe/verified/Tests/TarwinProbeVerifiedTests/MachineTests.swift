import TarwinCallKernel
import TarwinObject
import TarwinObjectCalls
import TarwinProbe
import TarwinProbeKernel
import TarwinProbeVerified
import TarwinSync
import TarwinSyncCalls
import TarwinSyscall
import Testing

private struct MachineCopy: UserCopyPrimitive {
  func loadUserByte(from address: UInt64) -> UInt8? { nil }
  func storeUserByte(_ value: UInt8, to address: UInt64) -> Bool { false }
  func loadUserBytes(from address: UInt64, into destination: UnsafeMutableRawBufferPointer) -> Bool {
    false
  }
  func storeUserBytes(_ source: UnsafeRawBufferPointer, to address: UInt64) -> Bool { false }
}

private struct MachineWord: PinnedWaitWord {
  var physical: WaitAddress { WaitAddress(frame: 0, offset: 0) }
  func load() -> UInt64? { nil }
}

/// The verified machine only forwards ordinary call-machine behavior. This
/// minimal conformer keeps the probe-specific tests focused on the adapter's
/// added behavior rather than on a second copy of the kernel host fixture.
private struct MachineBase: CallMachine {
  typealias Copy = MachineCopy
  typealias Word = MachineWord

  var copy: MachineCopy { MachineCopy() }
  var userRange: Range<UInt64> { 0..<0 }
  var cpuSlot: Int { 0 }
  var threadSlot: Int { 0 }

  func withWaitWord<R>(_ address: UInt64, width: UInt32, _ body: (MachineWord) -> R) -> R? { nil }
  func critical<R>(_ body: () -> R) -> R { body() }
  func monotonic() -> UInt64 { 0 }
  func liveOwner32(encodedWord: UInt32) -> UInt64 { 0 }
  func schedule(_ event: AddressChange, deadline: UInt64) {}
  func park(_ ticket: SleepTicket) -> WaitEnd { .cancelled }
  func destroy(_ header: UnsafePointer<ObjectHeader>) {}
  func objectInfo(
    _ object: UnsafePointer<ObjectHeader>, version: UInt32, address: UInt64,
    bytesAvailable: UInt64
  ) -> ObjectInfoOutcome { .unsupported }
  func lastHandleClosed(koid: UInt64, kind: UInt32) {}
  func invalidated(process: UInt64, name: UInt64) {}
  func signalsChanged(_ object: UnsafePointer<ObjectHeader>) {}
  func kick(process: UnsafeMutablePointer<ProcessCallState>) {}
  func stop(thread: UInt64, of process: UnsafeMutablePointer<ProcessCallState>) {}
  func exitCurrentThread(code: Int64) {}
  func terminated(process: UnsafeMutablePointer<ProcessCallState>) {}
  func prepareThread(
    _ thread: UnsafePointer<ObjectHeader>, launch: ThreadLaunch,
    of process: UnsafeMutablePointer<ProcessCallState>
  ) -> ThreadPreparation { .invalidArgument }
  func discardThread(_ thread: UInt64, of process: UnsafeMutablePointer<ProcessCallState>) {}
  func started(thread: UInt64, of process: UnsafeMutablePointer<ProcessCallState>) {}
  func apply(
    _ policy: ThreadPolicy, toThread thread: UInt64,
    of process: UnsafeMutablePointer<ProcessCallState>
  ) -> ThreadApplyResult { .unsupported }
}

private final class MachineBackingState {
  var events: [String] = []
  var failTextSeal = false
  var metersArmed = true
}

private struct MachineBacking: ProbeVerifiedBacking {
  let state: MachineBackingState

  func sealVerifiedProbeText(_ text: UnsafeMutableRawBufferPointer) -> Bool {
    state.events.append("text-seal:\(text.count)")
    return !state.failTextSeal
  }
  func unsealVerifiedProbeText(_ text: UnsafeMutableRawBufferPointer) {
    state.events.append("text-unseal:\(text.count)")
  }
  func sealVerifiedProbeHelperVector(_ page: UnsafeMutableRawBufferPointer) -> Bool {
    state.events.append("vector-seal:\(page.count)")
    return true
  }
  func unsealVerifiedProbeHelperVector(_ page: UnsafeMutableRawBufferPointer) {
    state.events.append("vector-unseal:\(page.count)")
  }
  func pinVerifiedProbeMap(_ memory: UnsafePointer<ObjectHeader>, bytes: UInt64) -> ProbeMapMemory? {
    nil
  }
  func unpinVerifiedProbeMap(_ token: UInt64) {
    state.events.append("unpin:\(token)")
  }
  func verifiedProbeMapKey() -> (UInt64, UInt64) { (17, 23) }
  func verifiedProbeStackProtection() -> (guard: UInt64, failure: UInt64) {
    (guard: 0x1122_3344_5566_7700, failure: 0x9000)
  }
  func verifiedProbeInstructionMetersArmed(cpus: UInt64) -> Bool {
    state.events.append("meters:\(cpus)")
    return state.metersArmed
  }
}

private func withMachineVerifier<R>(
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
      let backing = UnsafeMutableRawBufferPointer.allocate(
        byteCount: layout.totalBytes, alignment: 16)
      let storage = UnsafeMutablePointer<ProbeSignatureVerifier<ProbeMemoryVerificationTrust>>.allocate(
        capacity: 1)
      let initialized = layout.install(storage: backing, verifierAt: storage, trust: trust) != nil
      defer {
        if initialized { storage.deinitialize(count: 1) }
        storage.deallocate()
        backing.deallocate()
      }
      precondition(initialized)
      return body(storage)
    }
  }
}

@Test func verifiedMachineAuthenticatesOnlyTheHybridSignedImage() throws {
  let keys = try #require(VerifiedDeviceKeyFixture())
  let image = try #require(canonicalProbeImage())
  let wire = try #require(keys.signedWire(image: image))
  let signature = Array(wire[image.count...])

  withMachineVerifier(keys) { verifier in
    var backingStore = MachineBacking(state: MachineBackingState())
    withUnsafePointer(to: &backingStore) { backing in
      let machine = unsafe VerifiedProbeMachine(
        base: MachineBase(), verifier: verifier, backing: backing)
      let valid = image.withUnsafeBytes { imageBytes in
        signature.withUnsafeBytes { signatureBytes in
          unsafe machine.probeImageStanding(image: imageBytes, signature: signatureBytes)
        }
      }
      var tamperedSignature = signature
      tamperedSignature[0] ^= 1
      let refused = image.withUnsafeBytes { imageBytes in
        tamperedSignature.withUnsafeBytes { signatureBytes in
          unsafe machine.probeImageStanding(image: imageBytes, signature: signatureBytes)
        }
      }
      #expect(valid == .authentic)
      #expect(refused == .refused)
    }
  }
}

@Test func verifiedMachineSealsVectorAndTextAtomicallyAndReversesBoth() throws {
  let keys = try #require(VerifiedDeviceKeyFixture())
  withMachineVerifier(keys) { verifier in
    let state = MachineBackingState()
    var backingStore = MachineBacking(state: state)
    withUnsafePointer(to: &backingStore) { backing in
      let machine = unsafe VerifiedProbeMachine(
        base: MachineBase(), verifier: verifier, backing: backing)
      let memory = UnsafeMutableRawBufferPointer.allocate(byteCount: 8192, alignment: 4096)
      defer { memory.deallocate() }
      let text = UnsafeMutableRawBufferPointer(start: memory.baseAddress! + 4096, count: 16)

      state.failTextSeal = true
      let failed = unsafe machine.sealProbeText(text)
      state.failTextSeal = false
      let sealed = unsafe machine.sealProbeText(text)
      unsafe machine.unsealProbeText(text)
      let key = machine.probeMapKey()
      let twoArmed = machine.probeInstructionMetersArmed(cpus: 2)
      machine.unpinProbeMap(77)

      #expect(!failed)
      #expect(sealed)
      #expect(key == (17, 23))
      #expect(twoArmed)
      #expect(state.events == [
        "vector-seal:4096", "text-seal:16", "vector-unseal:4096",
        "vector-seal:4096", "text-seal:16", "text-unseal:16", "vector-unseal:4096",
        "meters:2", "unpin:77",
      ])
    }
  }
}

@Test func verifiedMachinePrefersExactPerCPUMeterEvidenceOverTheBackingAnswer() throws {
  let keys = try #require(VerifiedDeviceKeyFixture())
  let layout = try #require(ProbeInstructionMeterStorageLayout(cpus: 2))
  let meterBacking = UnsafeMutableRawBufferPointer.allocate(
    byteCount: layout.totalBytes, alignment: 4096)
  defer { meterBacking.deallocate() }
  let meterObject = UnsafeMutablePointer<ProbeInstructionMeters>.allocate(capacity: 1)
  defer { meterObject.deallocate() }
  let meters = try #require(layout.install(storage: meterBacking, metersAt: meterObject))
  defer { meterObject.deinitialize(count: 1) }

  withMachineVerifier(keys) { verifier in
    let state = MachineBackingState()
    state.metersArmed = true
    var backingStore = MachineBacking(state: state)
    withUnsafePointer(to: &backingStore) { backing in
      let machine = unsafe VerifiedProbeMachine(
        base: MachineBase(), verifier: verifier, backing: backing,
        instructionMeters: UnsafePointer(meters))

      // Even an advisory backing answer of true cannot substitute for exact
      // per-CPU evidence. The state event list proves the backing method was
      // not consulted once exact evidence was supplied.
      #expect(!machine.probeInstructionMetersArmed(cpus: 2))
      #expect(meters.pointee.recordArmed(cpu: 0))
      #expect(machine.probeInstructionMetersArmed(cpus: 1))
      #expect(!machine.probeInstructionMetersArmed(cpus: 2))
      #expect(meters.pointee.recordArmed(cpu: 1))
      #expect(machine.probeInstructionMetersArmed(cpus: 2))
      #expect(!machine.probeInstructionMetersArmed(cpus: 3))
      #expect(state.events.isEmpty)
    }
  }
}
