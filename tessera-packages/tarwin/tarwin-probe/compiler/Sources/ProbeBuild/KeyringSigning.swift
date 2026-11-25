import ProbeAnalysis
import TarwinProbe
import TarwinSecurity

/// Build and sign one probe with the two halves of a device signing key held
/// by a kernel keyring. The key references are inputs rather than key bytes:
/// Ed25519 and ML-DSA private material never leaves `keyring`. The caller
/// chooses the probe-role device-key references, keeps `random` and `work`
/// pinned and disjoint for the whole call, and supplies either fresh random
/// bytes or the keyring API's deterministic zero input. `work` is erased by
/// the ML-DSA operation before this returns.
///
/// The ML-DSA context is empty, matching kernel probe-signature verification.
/// Signing is synchronous and the two operations are never run concurrently,
/// so the borrowed keyring and pinned work area are held for exactly one
/// compile.
public func buildAndSignProbeWithKeyring(
  source: String, kit: String, architecture: ProbeArchitecture, hook: ProbeHook,
  hookIdentifier: UInt64, maps: [ProbeMapShape] = [], train: ProbeTrainVersion,
  hardening: UInt64,
  keyring: borrowing KernelKeyring, classicalKey: UInt64, postQuantumKey: UInt64,
  random: UnsafeRawBufferPointer, work: UnsafeMutableBufferPointer<Int32>,
  swiftc: String? = nil
) -> Result<ProbeSignedBuild, ProbeBuildFailure> {
  let emptyContext = UnsafeRawBufferPointer(start: nil, count: 0)
  return buildAndSignProbe(
    source: source, kit: kit, architecture: architecture, hook: hook,
    hookIdentifier: hookIdentifier, maps: maps, train: train, hardening: hardening,
    ed25519Sign: { message in
      var signature = [UInt8](
        repeating: 0, count: Int(ProbeDeviceSignatureLayout.ed25519Bytes))
      let written = signature.withUnsafeMutableBytes { output in
        keyring.sign(message, with: classicalKey, into: output)
      }
      return written ? signature : nil
    },
    mldsa65Sign: { message in
      var signature = [UInt8](
        repeating: 0, count: Int(ProbeDeviceSignatureLayout.mldsa65Bytes))
      let written = signature.withUnsafeMutableBytes { output in
        keyring.signPostQuantum(
          message, context: emptyContext, with: postQuantumKey, random: random,
          into: output, work: work)
      }
      return written ? signature : nil
    },
    swiftc: swiftc)
}
