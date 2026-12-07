import ProbeAnalysis
import TarwinProbe
import TarwinSecurity

/// Build and sign one probe with the two halves of a device signing key held
/// by a kernel keyring. The key references are inputs rather than key bytes:
/// Ed25519 and ML-DSA private material never leaves `keyring`. The caller
/// chooses the probe-role device-key references, keeps `random` and `work`
/// pinned and disjoint for the whole call (`work` has the keyring device operation's `mldsa65SeedSigningWorkCount` extent), and supplies either fresh random
/// bytes or the keyring API's deterministic zero input.
///
/// This adapter uses tarwin-security's canonical composite operations rather
/// than reassembling key custody in the probe compiler: the references must
/// form one `DeviceSigningKeyPair`, the public identity is copied with
/// `copyDevicePublicKey`, and the canonical probe signing input is signed by
/// one `signAsDevice` operation. The ML-DSA context is empty, matching kernel
/// probe-signature verification. After a canonical image and detached
/// signature exist the complete compile tuple is verified against the copied
/// public identity before success; a wrong reference, corrupted operation or
/// mismatched key half is never a signed artifact. Signing is synchronous and
/// the operation is never run concurrently, so the borrowed keyring and pinned
/// work area are held for exactly one compile.
public func buildAndSignProbeWithKeyring(
  source: String, kit: String, architecture: ProbeArchitecture, hook: ProbeHook,
  hookIdentifier: UInt64, maps: [ProbeMapShape] = [], train: ProbeTrainVersion,
  hardening: UInt64,
  keyring: borrowing KernelKeyring, classicalKey: UInt64, postQuantumKey: UInt64,
  random: UnsafeRawBufferPointer, work: UnsafeMutableBufferPointer<Int32>,
  swiftc: String? = nil, backend: String? = nil
) -> Result<ProbeSignedBuild, ProbeBuildFailure> {
  guard ProbeDeviceSignatureLayout.bytes == UInt64(deviceSignatureByteCount),
    random.count == 32, work.count >= mldsa65SeedSigningWorkCount,
    let pair = keyring.deviceSigningPair(
      classical: classicalKey, postQuantum: postQuantumKey)
  else { return .failure(.signing(.signingFailed)) }

  var publicIdentity = [UInt8](repeating: 0, count: devicePublicKeyByteCount)
  let publicKeysCopied = publicIdentity.withUnsafeMutableBytes { output in
    keyring.copyDevicePublicKey(
      classical: pair.classical, postQuantum: pair.postQuantum, into: output, work: work)
  }
  guard publicKeysCopied else { return .failure(.signing(.signingFailed)) }

  return publicIdentity.withUnsafeBytes { identity in
    let edKey = UnsafeRawBufferPointer(rebasing: identity[0..<32])
    let mlKey = UnsafeRawBufferPointer(rebasing: identity[32..<devicePublicKeyByteCount])
    return buildAndSignProbeWithHybridDeviceSigner(
      source: source, kit: kit, architecture: architecture, hook: hook,
      hookIdentifier: hookIdentifier, maps: maps, train: train, hardening: hardening,
      hybridSign: { message, signature in
        keyring.signAsDevice(
          message, classical: pair.classical, postQuantum: pair.postQuantum,
          random: random, into: signature, work: work)
      },
      ed25519PublicKey: edKey, mldsa65PublicKey: mlKey,
      verificationWork: work, swiftc: swiftc, backend: backend)
  }
}
