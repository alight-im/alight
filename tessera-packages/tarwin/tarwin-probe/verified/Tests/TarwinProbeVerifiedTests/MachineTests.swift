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
    return state.metersArmed && cpus == 2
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
      let validAdmission = image.withUnsafeBytes { imageBytes in
        signature.withUnsafeBytes { signatureBytes in
          unsafe machine.probeImageAdmission(
            image: imageBytes, signature: signatureBytes, architecture: .x64,
            hardening: verifiedTestHardening, train: verifiedTestTrain)
        }
      }
      let refusedAdmission = image.withUnsafeBytes { imageBytes in
        tamperedSignature.withUnsafeBytes { signatureBytes in
          unsafe machine.probeImageAdmission(
            image: imageBytes, signature: signatureBytes, architecture: .x64,
            hardening: verifiedTestHardening, train: verifiedTestTrain)
        }
      }
      #expect(valid == .authentic)
      #expect(refused == .refused)
      guard case .authentic(let layout, let manifest) = validAdmission else {
        Issue.record("verified machine admission refused an authentic canonical image")
        return
      }
      #expect(manifest.train == verifiedTestTrain)
      #expect(manifest.hardening == verifiedTestHardening)
      #expect(layout.manifestLength == manifest.byteCount)
      guard case .unsigned = refusedAdmission else {
        Issue.record("verified machine admission accepted a tampered signature")
        return
      }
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
      let cpu0Armed = meters.pointee.recordArmed(cpu: 0)
      #expect(cpu0Armed)
      // Even when the low CPU really is armed, a smaller population is not a
      // prefix query: the constant-time exact evidence cannot prove that fact
      // from its total count alone and therefore fails closed.
      #expect(!machine.probeInstructionMetersArmed(cpus: 1))
      #expect(!machine.probeInstructionMetersArmed(cpus: 2))
      let cpu1Armed = meters.pointee.recordArmed(cpu: 1)
      #expect(cpu1Armed)
      #expect(machine.probeInstructionMetersArmed(cpus: 2))
      #expect(!machine.probeInstructionMetersArmed(cpus: 1))
      #expect(!machine.probeInstructionMetersArmed(cpus: 3))
      #expect(state.events.isEmpty)
    }
  }
}
