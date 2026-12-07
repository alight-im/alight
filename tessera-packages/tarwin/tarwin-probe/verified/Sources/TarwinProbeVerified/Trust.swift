import TarwinProbe
import TarwinSecurity

// Train-carried trust for verified probe loading (Tarwin §25.3 with §27.4).
// `ProbeMemoryVerificationTrust` is deliberately a hosted/test convenience;
// the kernel's load path must not carry a revocation closure. This adapter is
// the production-shaped evidence source: immutable public-key halves pinned by
// the device-key trust record, external this-device provenance, the device
// key's certificate serial, and the current train's validated canonical
// revocation member. Lookups are the revocation wire's binary searches, so
// verification cost depends on the current list's fixed entries, never on the
// number of probes attached or previously verified.

/// A `ProbeVerificationTrust` over a validated canonical train revocation
/// member. All byte buffers are caller-pinned immutable memory for the trust
/// value's life. `deviceKeySerial` is the exact positive serial content of
/// the device-key certificate in the device signer namespace; it is not read
/// from the signed probe. `thisDevice` is the secure-element/TPM provenance
/// fact established outside this adapter.
@safe
public struct ProbeRevocationVerificationTrust: ProbeVerificationTrust {
  public let ed25519Key: UnsafeRawBufferPointer
  public let mldsa65Key: UnsafeRawBufferPointer
  public let revocationWire: RevocationWireList
  public let deviceKeySerial: UnsafeRawBufferPointer
  public let thisDevice: Bool

  /// Nil when either public-key half has the wrong length or the serial is
  /// outside the canonical certificate-serial representation. Malformed trust
  /// evidence is refused at boot/composition time rather than turned into a
  /// per-attach signature error.
  public init?(
    ed25519Key: UnsafeRawBufferPointer,
    mldsa65Key: UnsafeRawBufferPointer,
    revocationWire: RevocationWireList,
    deviceKeySerial: UnsafeRawBufferPointer,
    thisDevice: Bool
  ) {
    guard ed25519Key.count == 32, mldsa65Key.count == 1952,
      (1...20).contains(deviceKeySerial.count)
    else { return nil }
    unsafe self.ed25519Key = ed25519Key
    unsafe self.mldsa65Key = mldsa65Key
    self.revocationWire = revocationWire
    unsafe self.deviceKeySerial = deviceKeySerial
    self.thisDevice = thisDevice
  }

  public func probeEd25519PublicKey() -> UnsafeRawBufferPointer { unsafe ed25519Key }
  public func probeMLDSA65PublicKey() -> UnsafeRawBufferPointer { unsafe mldsa65Key }
  public func probeDeviceKeyIsLocal() -> Bool { thisDevice }

  /// The train carried by this validated revocation member. Probe hook
  /// layouts and machine-code facts are train-private, so this immutable
  /// trust state admits only manifests of exactly that train.
  public func probeAdmissionTrain() -> ProbeTrainVersion? {
    let train = revocationWire.train
    return ProbeTrainVersion(year: train.year, month: train.month, week: train.week)
  }

  /// Whether the device-key certificate serial is revoked in the current
  /// train. Revocation is permanent and train updates are monotone, so this
  /// answer cannot go back to false while a verifier built from this trust
  /// state is in use.
  public func probeDeviceKeyRevoked() -> Bool {
    unsafe revocationWire.serialRevoked(role: .device, serial: deviceKeySerial)
  }

  /// Binary-search the exact BLAKE3 build identifier in canonical wire order.
  /// The digest is encoded byte-by-byte rather than reinterpreted, so the
  /// answer is independent of host padding and byte order.
  public func probeImageRevoked(_ identifier: ProbeBuildIdentifier) -> Bool {
    var encoded = InlineArray<32, UInt8>(repeating: 0)
    var index = 0
    while index < 32 {
      encoded[index] = identifier.byte(UInt64(index))
      index += 1
    }
    return withUnsafeBytes(of: &encoded) { bytes in
      unsafe revocationWire.buildIdentifierRevoked(bytes)
    }
  }

  /// Immutable validated wire bytes are already one publication, so the
  /// snapshot is a direct projection of that member.
  public func probeAdmissionFacts(image identifier: ProbeBuildIdentifier) -> ProbeAdmissionFacts? {
    guard let train = probeAdmissionTrain() else { return nil }
    return ProbeAdmissionFacts(
      train: train, deviceKeyRevoked: probeDeviceKeyRevoked(),
      imageRevoked: probeImageRevoked(identifier))
  }
}
