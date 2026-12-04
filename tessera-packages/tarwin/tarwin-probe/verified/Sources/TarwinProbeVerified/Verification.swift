import Synchronization
import TarwinProbe
import TarwinProbeSecurity

// Device-key probe authentication at the kernel composition boundary
// (Tarwin §27.4 rule 2 with §25.3). The cryptographic primitive already
// proves the two signature halves; this verifier supplies what the primitive
// cannot know: where the trusted public key halves come from, whether they
// are this device's probe-role key, whether the key or exact image build is
// revoked, and which fixed verification workspace serializes concurrent
// attaches. No key bytes, image bytes or mutable workspace are copied into
// the verifier.

/// The composition's trust source for probe verification. Implementations
/// are expected to be pinned kernel objects whose answers are stable for one
/// verification; key buffers are immutable trusted device-key material, not
/// bytes taken from the signed artifact. `probeImageRevoked` is the current
/// train revocation list's lookup of the BLAKE3-256 build identifier.
public protocol ProbeVerificationTrust {
  func probeEd25519PublicKey() -> UnsafeRawBufferPointer
  func probeMLDSA65PublicKey() -> UnsafeRawBufferPointer
  func probeDeviceKeyIsLocal() -> Bool
  func probeDeviceKeyRevoked() -> Bool
  func probeImageRevoked(_ identifier: ProbeBuildIdentifier) -> Bool
}

/// A trust source over memory pinned by the caller, useful for hosted
/// compositions and tests. Production kernels normally implement
/// `ProbeVerificationTrust` over their keyring trust record and revocation
/// wire directly so no closure or heap representation is involved.
@safe public struct ProbeMemoryVerificationTrust: ProbeVerificationTrust {
  public let ed25519Key: UnsafeRawBufferPointer
  public let mldsa65Key: UnsafeRawBufferPointer
  public let thisDevice: Bool
  public let keyRevoked: Bool
  public let imageRevoked: (ProbeBuildIdentifier) -> Bool

  public init(
    ed25519Key: UnsafeRawBufferPointer,
    mldsa65Key: UnsafeRawBufferPointer,
    thisDevice: Bool,
    keyRevoked: Bool,
    imageRevoked: @escaping (ProbeBuildIdentifier) -> Bool
  ) {
    unsafe self.ed25519Key = ed25519Key
    unsafe self.mldsa65Key = mldsa65Key
    self.thisDevice = thisDevice
    self.keyRevoked = keyRevoked
    self.imageRevoked = imageRevoked
  }

  public func probeEd25519PublicKey() -> UnsafeRawBufferPointer { unsafe ed25519Key }
  public func probeMLDSA65PublicKey() -> UnsafeRawBufferPointer { unsafe mldsa65Key }
  public func probeDeviceKeyIsLocal() -> Bool { thisDevice }
  public func probeDeviceKeyRevoked() -> Bool { keyRevoked }
  public func probeImageRevoked(_ identifier: ProbeBuildIdentifier) -> Bool {
    imageRevoked(identifier)
  }
}

public enum ProbeImageVerification: Equatable, Sendable {
  case authentic(ProbeBuildIdentifier)
  /// The image or detached signature extent is malformed or larger than the
  /// fixed verification workspace, or key material has a malformed length.
  case malformedInput
  /// Another attach holds the fixed signature workspace; nothing was
  /// decided about this image.
  case busy
  /// The trusted key is not evidence of this device's probe-role key.
  case foreignDevice
  /// The device key itself is revoked in the installed trust state.
  case signerRevoked
  /// The exact BLAKE3-256 probe build is revoked by the current train's
  /// revocation list.
  case imageRevoked(ProbeBuildIdentifier)
  /// Either half of the hybrid detached signature does not verify over the
  /// canonical domain-separated input.
  case signatureInvalid

  public var authentic: Bool {
    if case .authentic = self { return true }
    return false
  }
}

/// One kernel's fixed probe-signature verification workspace. The verifier
/// is noncopyable because copying it would copy the appearance of ownership
/// of that workspace; kernel composition pins one beside the probe space at
/// boot and passes its address to per-call machine values.
///
/// The workspace is deliberately held with compare-and-swap rather than a
/// sleeping lock: verification is bounded, attach failure is allowed to
/// report `busy`, and the system-call hot path never sleeps behind another
/// CPU's cryptographic work.
@safe
public struct ProbeSignatureVerifier<Trust: ProbeVerificationTrust>: ~Copyable {
  public let maximumImageBytes: UInt64
  public let trust: Trust
  let scratch: UnsafeMutableRawBufferPointer
  let work: UnsafeMutableBufferPointer<Int32>
  let state = Atomic<UInt64>(0)

  /// Bytes of scratch needed for images up to `imageBytes`, the exact
  /// canonical domain/length/image signing input.
  public static func scratchBytes(imageBytes: UInt64) -> UInt64? {
    probeSigningInputBytes(imageBytes)
  }

  /// `scratch` and `work` are pinned kernel memory disjoint from every image,
  /// signature and key buffer. They must stay untouched by everything else
  /// for the verifier's life. Nil when they cannot hold one largest image or
  /// the trust source's keys are not the hybrid device key sizes.
  public init?(
    trust: Trust, maximumImageBytes: UInt64,
    scratch: UnsafeMutableRawBufferPointer,
    work: UnsafeMutableBufferPointer<Int32>
  ) {
    guard maximumImageBytes != 0, maximumImageBytes <= UInt64(Int.max),
      let scratchBytes = Self.scratchBytes(imageBytes: maximumImageBytes),
      scratchBytes <= UInt64(Int.max),
      UInt64(scratch.count) >= scratchBytes,
      work.count >= 2048,
      unsafe trust.probeEd25519PublicKey().count == 32,
      unsafe trust.probeMLDSA65PublicKey().count == 1952
    else { return nil }
    self.trust = trust
    self.maximumImageBytes = maximumImageBytes
    unsafe self.scratch = scratch
    unsafe self.work = work
  }

  /// Verify the detached hybrid device-key signature over exactly `image`.
  /// The image bytes are read only from the caller's immutable pinned buffer;
  /// the canonical signing-input copy is built in the fixed scratch and never
  /// escapes. Revocation is evaluated against the image's BLAKE3-256 build
  /// identifier before either cryptographic primitive runs.
  public func verify(
    image: UnsafeRawBufferPointer, signature: UnsafeRawBufferPointer
  ) -> ProbeImageVerification {
    guard state.compareExchange(expected: 0, desired: 1, ordering: .sequentiallyConsistent)
      .exchanged
    else { return .busy }
    defer { state.store(0, ordering: .sequentiallyConsistent) }

    guard UInt64(image.count) <= maximumImageBytes,
      UInt64(signature.count) == ProbeDeviceSignatureLayout.bytes,
      unsafe trust.probeEd25519PublicKey().count == 32,
      unsafe trust.probeMLDSA65PublicKey().count == 1952
    else { return .malformedInput }

    var digestScratch = ProbeBlake3Scratch()
    guard let identifier = unsafe probeBlake3(image, scratch: &digestScratch)
    else { return .malformedInput }
    if trust.probeDeviceKeyRevoked() { return .signerRevoked }
    if trust.probeImageRevoked(identifier) { return .imageRevoked(identifier) }

    // Revocation has already been evaluated with finer granularity here, so
    // the primitive's revocation input is false. Its policy input remains the
    // independent secure-element/TPM provenance answer of the trust source.
    let result = unsafe verifyProbeDeviceImageSignature(
      imageLength: UInt64(image.count),
      imageByte: { unsafe image[Int($0)] },
      signature: signature,
      ed25519Key: trust.probeEd25519PublicKey(),
      mldsa65Key: trust.probeMLDSA65PublicKey(),
      thisDevice: trust.probeDeviceKeyIsLocal(),
      revoked: false,
      scratch: scratch,
      work: work)
    switch result {
    case .valid: return .authentic(identifier)
    case .invalid: return .malformedInput
    case .policyRejected: return .foreignDevice
    case .signatureInvalid: return .signatureInvalid
    }
  }
}
