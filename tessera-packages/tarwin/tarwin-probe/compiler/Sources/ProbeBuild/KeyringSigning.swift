import ProbeAnalysis
import TarwinProbe
import TarwinSecurity

/// Build and sign one probe with the two halves of a device signing key held
/// by a kernel keyring. The key references are inputs rather than key bytes:
/// Ed25519 and ML-DSA private material never leaves `keyring`. The caller
/// chooses the probe-role device-key references, keeps `random` and `work`
/// pinned and disjoint for the whole call, and supplies either fresh random
/// bytes or the keyring API's deterministic zero input. `work` is erased by
/// the ML-DSA public-key expansion and signing operations before verification
/// reuses it for public scratch.
///
/// The ML-DSA context is empty, matching kernel probe-signature verification.
/// Before compilation the references must form one canonical
/// `DeviceSigningKeyPair`; a wrong class or duplicate half never reaches the
/// compiler. The adapter copies the two public halves out of the keyring;
/// after a canonical image and detached signature exist it verifies
/// both halves over a freshly reconstructed canonical signing input. A
/// success therefore means the compile service has already checked the exact
/// artifact it publishes, not merely that two keyring calls returned bytes.
/// Signing is synchronous and the two private-key operations are never run
/// concurrently, so the borrowed keyring and pinned work area are held for
/// exactly one compile.
public func buildAndSignProbeWithKeyring(
  source: String, kit: String, architecture: ProbeArchitecture, hook: ProbeHook,
  hookIdentifier: UInt64, maps: [ProbeMapShape] = [], train: ProbeTrainVersion,
  hardening: UInt64,
  keyring: borrowing KernelKeyring, classicalKey: UInt64, postQuantumKey: UInt64,
  random: UnsafeRawBufferPointer, work: UnsafeMutableBufferPointer<Int32>,
  swiftc: String? = nil
) -> Result<ProbeSignedBuild, ProbeBuildFailure> {
  guard let pair = keyring.deviceSigningPair(
    classical: classicalKey, postQuantum: postQuantumKey)
  else { return .failure(.signing(.signingFailed)) }
  var edPublic = [UInt8](repeating: 0, count: 32)
  var mlPublic = [UInt8](repeating: 0, count: 1952)
  let publicKeysCopied = edPublic.withUnsafeMutableBytes { output in
    keyring.copyPublicKey(of: pair.classical, into: output)
  } && mlPublic.withUnsafeMutableBytes { output in
    keyring.copyPostQuantumPublicKey(of: pair.postQuantum, into: output, work: work)
  }
  guard publicKeysCopied else { return .failure(.signing(.signingFailed)) }

  let emptyContext = UnsafeRawBufferPointer(start: nil, count: 0)
  return edPublic.withUnsafeBytes { edKey in
    mlPublic.withUnsafeBytes { mlKey in
      buildAndSignProbeWithPublicKeyVerification(
        source: source, kit: kit, architecture: architecture, hook: hook,
        hookIdentifier: hookIdentifier, maps: maps, train: train, hardening: hardening,
        ed25519Sign: { message in
          var signature = [UInt8](
            repeating: 0, count: Int(ProbeDeviceSignatureLayout.ed25519Bytes))
          let written = signature.withUnsafeMutableBytes { output in
            keyring.sign(message, with: pair.classical, into: output)
          }
          return written ? signature : nil
        },
        mldsa65Sign: { message in
          var signature = [UInt8](
            repeating: 0, count: Int(ProbeDeviceSignatureLayout.mldsa65Bytes))
          let written = signature.withUnsafeMutableBytes { output in
            keyring.signPostQuantum(
              message, context: emptyContext, with: pair.postQuantum, random: random,
              into: output, work: work)
          }
          return written ? signature : nil
        },
        ed25519PublicKey: edKey, mldsa65PublicKey: mlKey,
        verificationWork: work, swiftc: swiftc)
    }
  }
}
