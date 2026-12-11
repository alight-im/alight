// Canonical device-signing-key custody and sealed-code signing composition
// (Tarwin.md sections 25.3 and 25.7). The device key is a pair of kernel key
// objects: the Ed25519 half and the ML-DSA-65 half are independent keyring
// entries, never exported, and every compile-service seal is signed through
// this one boundary rather than by callers reassembling the transcript and
// composite operation differently.

/// The two keyring references of one device signing key.
///
/// The references are opaque generation-checked keyring handles, not key
/// material. They may be copied as evidence of the pair, but copying them
/// copies no authority the object layer did not already grant: destruction or
/// locking either half in the keyring invalidates the pair immediately.
public struct DeviceSigningKeyPair: Equatable, Sendable {
  public let classical: UInt64
  public let postQuantum: UInt64

  public init?(classical: UInt64, postQuantum: UInt64) {
    guard classical != 0, postQuantum != 0, classical != postQuantum else { return nil }
    self.classical = classical
    self.postQuantum = postQuantum
  }

  /// Whether both halves are presently usable keyring keys of exactly their
  /// required classes. This is evidence for one immediate operation, not a
  /// durable permission: destruction or relocking can invalidate it before a
  /// later use.
  public func usable(in keyring: borrowing KernelKeyring) -> Bool {
    keyring.usable(classical) && keyring.keyClass(of: classical) == .signing
      && keyring.usable(postQuantum)
      && keyring.keyClass(of: postQuantum) == .postQuantumSigning
  }
}

extension KernelKeyring {
  /// Generate both halves of a device signing key inside the keyring.
  ///
  /// `fill` is the kernel random source and is invoked once per half, with
  /// bytes written directly into keyring storage. If the second half cannot
  /// be generated the first is destroyed before this returns nil: a partial
  /// device key is never left behind for a later composition to mistake for
  /// the device's signing identity.
  public mutating func generateDeviceSigningKeys(
    fill: (UnsafeMutableRawBufferPointer) -> Bool
  ) -> DeviceSigningKeyPair? {
    guard let classical = generate(as: .signing, fill: fill) else { return nil }
    guard let postQuantum = generate(as: .postQuantumSigning, fill: fill) else {
      _ = destroy(classical)
      return nil
    }
    guard let pair = DeviceSigningKeyPair(
      classical: classical, postQuantum: postQuantum)
    else {
      _ = destroy(classical)
      _ = destroy(postQuantum)
      return nil
    }
    return pair
  }

  /// Validate and name one device signing pair. Nil when either reference is
  /// absent, locked, destroyed or a key of another class. The returned value
  /// is only a pair of references; it is revalidated at each operation.
  public func deviceSigningPair(
    classical: UInt64, postQuantum: UInt64
  ) -> DeviceSigningKeyPair? {
    guard let pair = DeviceSigningKeyPair(
      classical: classical, postQuantum: postQuantum), pair.usable(in: self)
    else { return nil }
    return pair
  }

  /// Whether `pair` currently names the complete device signing key in this
  /// keyring.
  public func usableDeviceSigningPair(_ pair: DeviceSigningKeyPair) -> Bool {
    pair.usable(in: self)
  }
}

/// Whether the canonical sealed-code transcript and signature output can be
/// used together as operation storage. The transcript is read while the
/// signature is produced, so overlap would make the signed bytes depend on
/// addresses rather than only on the code measurement and device key.
private func sealedCodeOperationStorageDisjoint(
  transcript: UnsafeMutableRawBufferPointer,
  signature: UnsafeMutableRawBufferPointer,
  random: UnsafeRawBufferPointer,
  work: UnsafeMutableBufferPointer<Int32>
) -> Bool {
  return outputDisjoint(from: random, into: transcript)
    && outputDisjoint(from: random, into: signature)
    && outputDisjoint(from: UnsafeRawBufferPointer(transcript), into: signature)
    && memoryMutableBufferDisjoint(work, from: random)
    && memoryMutableBufferDisjoint(work, into: transcript)
    && memoryMutableBufferDisjoint(work, into: signature)
}

extension KernelKeyring {
  /// Write and sign the canonical compile-service seal transcript in one
  /// write-nothing operation using raw backend pair custody. Fixed-object
  /// compositions use `writeAndSignSealedCodeObjectTranscript` as the
  /// production custody boundary; this lower form remains for bootstrap and
  /// legacy custody transitions.
  ///
  /// The pair is validated, all storage is proved isolated, the random input
  /// is exactly the hedged-signing length and the ML-DSA work area is large
  /// enough before the first transcript byte is written. Once those proofs
  /// pass, transcript construction cannot fail. The hybrid signature itself
  /// is then the one cryptographic operation; a refusal writes neither the
  /// transcript nor the signature. Intervals that merely touch end to start
  /// remain valid.
  public func writeAndSignSealedCodeTranscript(
    kind: SealedCodeKind, architecture: CpuArchitecture, train: TarwinTrainVersion,
    pageBytes: UInt32, pageCount: UInt64, digest: Measurement256,
    pair: DeviceSigningKeyPair, random: UnsafeRawBufferPointer,
    transcript: UnsafeMutableRawBufferPointer,
    signature: UnsafeMutableRawBufferPointer,
    work: UnsafeMutableBufferPointer<Int32>
  ) -> Bool {
    guard usableDeviceSigningPair(pair), random.count == 32,
      transcript.count == sealedCodeTranscriptByteCount,
      signature.count == deviceSignatureByteCount,
      work.count >= mldsa65SeedSigningWorkCount,
      sealedCodeOperationStorageDisjoint(
        transcript: transcript, signature: signature, random: random, work: work),
      storageIsDisjoint(from: random),
      storageIsDisjoint(from: UnsafeRawBufferPointer(transcript)),
      storageIsDisjoint(from: UnsafeRawBufferPointer(signature)),
      storageIsDisjoint(fromWork: work),
      writeSealedCodeTranscript(
        kind: kind, architecture: architecture, train: train, pageBytes: pageBytes,
        pageCount: pageCount, digest: digest, into: transcript)
    else { return false }
    return signAsDevice(
      UnsafeRawBufferPointer(transcript), classical: pair.classical,
      postQuantum: pair.postQuantum, random: random, into: signature, work: work)
  }

  /// Write and sign the canonical compile-service seal transcript through
  /// fixed key-object custody.
  ///
  /// All memory-shape facts independent of object state are proved before
  /// object lookup, so malformed public operation storage cannot be used as
  /// an object-existence oracle. The fixed table then resolves both
  /// generation-checked object references and narrowed rights, admitting
  /// Ed25519 signing for the classical half and ML-DSA-65 signing for the
  /// post-quantum half before transcript construction. The capability-checked
  /// keyring operation repeats those exact admissions at the signing edge;
  /// no raw backend reference is supplied by the caller. False writes no
  /// signature and writes no transcript when the refusal occurs before
  /// construction, which is every malformed-shape, object-custody or rights
  /// refusal.
  public func writeAndSignSealedCodeObjectTranscript(
    kind: SealedCodeKind, architecture: CpuArchitecture, train: TarwinTrainVersion,
    pageBytes: UInt32, pageCount: UInt64, digest: Measurement256,
    objects: borrowing KernelKeyObjectTable,
    classicalObjectReference: UInt64, classicalRights: UInt64,
    postQuantumObjectReference: UInt64, postQuantumRights: UInt64,
    random: UnsafeRawBufferPointer,
    transcript: UnsafeMutableRawBufferPointer,
    signature: UnsafeMutableRawBufferPointer,
    work: UnsafeMutableBufferPointer<Int32>
  ) -> Bool {
    guard random.count == 32,
      transcript.count == sealedCodeTranscriptByteCount,
      signature.count == deviceSignatureByteCount,
      work.count >= mldsa65SeedSigningWorkCount,
      sealedCodeOperationStorageDisjoint(
        transcript: transcript, signature: signature, random: random, work: work),
      storageIsDisjoint(from: random),
      storageIsDisjoint(from: UnsafeRawBufferPointer(transcript)),
      storageIsDisjoint(from: UnsafeRawBufferPointer(signature)),
      storageIsDisjoint(fromWork: work)
    else { return false }
    guard objects.admission(
      objectReference: classicalObjectReference, rights: classicalRights,
      use: .signEd25519, keyring: self) == .admitted,
      objects.admission(
        objectReference: postQuantumObjectReference, rights: postQuantumRights,
        use: .signMLDSA65, keyring: self) == .admitted,
      let classical = objects.capability(
        objectReference: classicalObjectReference, rights: classicalRights,
        keyring: self),
      let postQuantum = objects.capability(
        objectReference: postQuantumObjectReference, rights: postQuantumRights,
        keyring: self),
      writeSealedCodeTranscript(
        kind: kind, architecture: architecture, train: train, pageBytes: pageBytes,
        pageCount: pageCount, digest: digest, into: transcript)
    else { return false }
    return signAsDevice(
      UnsafeRawBufferPointer(transcript), classical: classical,
      postQuantum: postQuantum, random: random, into: signature, work: work)
  }

  /// Copy the device public signing identity through fixed key-object
  /// custody. Memory shape is proved before object lookup; the table then
  /// resolves both objects and admits exact public-key read rights, and the
  /// keyring repeats capability admission at the operation boundary. False
  /// writes no output byte.
  public func copyDeviceObjectPublicKey(
    objects: borrowing KernelKeyObjectTable,
    classicalObjectReference: UInt64, classicalRights: UInt64,
    postQuantumObjectReference: UInt64, postQuantumRights: UInt64,
    into output: UnsafeMutableRawBufferPointer,
    work: UnsafeMutableBufferPointer<Int32>
  ) -> Bool {
    guard devicePublicKeyOperationShapeValid(keyring: self, output: output, work: work)
    else { return false }
    guard objects.admission(
      objectReference: classicalObjectReference, rights: classicalRights,
      use: .readEd25519PublicKey, keyring: self) == .admitted,
      objects.admission(
        objectReference: postQuantumObjectReference, rights: postQuantumRights,
        use: .readMLDSA65PublicKey, keyring: self) == .admitted,
      let classical = objects.capability(
        objectReference: classicalObjectReference, rights: classicalRights,
        keyring: self),
      let postQuantum = objects.capability(
        objectReference: postQuantumObjectReference, rights: postQuantumRights,
        keyring: self)
    else { return false }
    return copyDevicePublicKey(
      classical: classical, postQuantum: postQuantum, into: output, work: work)
  }
}

/// Verify a device signature against the canonical compile-service seal
/// transcript reconstructed from the claimed seal fields.
///
/// Verification never trusts a transcript supplied beside the signature: the
/// fields are the evidence, and the canonical transcript is rebuilt locally
/// so a producer cannot sign one set of facts while presenting another.
/// `work` is verification scratch and must be disjoint from the public key
/// and signature inputs; false means the signature is not proof of exactly
/// those seal facts under exactly that device identity.
public func sealedCodeDeviceSignatureValid(
  kind: SealedCodeKind, architecture: CpuArchitecture, train: TarwinTrainVersion,
  pageBytes: UInt32, pageCount: UInt64, digest: Measurement256,
  publicKey: UnsafeRawBufferPointer, signature: UnsafeRawBufferPointer,
  work: UnsafeMutableBufferPointer<Int32>
) -> Bool {
  guard publicKey.count == devicePublicKeyByteCount,
    signature.count == deviceSignatureByteCount,
    work.count >= mldsa65VerificationWorkCount,
    memoryMutableBufferDisjoint(work, from: publicKey),
    memoryMutableBufferDisjoint(work, from: signature)
  else { return false }
  var transcript = InlineArray<64, UInt8>(repeating: 0)
  return withUnsafeMutableBytes(of: &transcript) { transcriptBytes in
    guard writeSealedCodeTranscript(
      kind: kind, architecture: architecture, train: train, pageBytes: pageBytes,
      pageCount: pageCount, digest: digest, into: transcriptBytes)
    else { return false }
    return deviceSignatureValid(
      publicKey: publicKey, message: UnsafeRawBufferPointer(transcriptBytes),
      signature: signature, work: work)
  }
}

extension SealedCodeObject {
  /// Seal this Code object using the canonical device-signature evidence.
  ///
  /// This is the production composition of the object's state machine and the
  /// device key proof. The object still owns freezing, writable/executable
  /// mapping accounting and the single transition into `sealed`; this method
  /// only supplies the verification half. The verifier reconstructs the
  /// transcript from the object's immutable kind, architecture, page geometry,
  /// train and measured digest, so the signature is evidence for those facts
  /// rather than merely for an opaque byte string supplied by the producer.
  /// A verification failure leaves the object unsealed through the underlying
  /// `seal` transition and never makes it executable.
  public mutating func sealWithDeviceSignature(
    by proof: CompileServiceRoleProof, role: CompileServiceRole,
    train: TarwinTrainVersion, digest measured: Measurement256,
    publicKey: UnsafeRawBufferPointer, signature: UnsafeRawBufferPointer,
    work: UnsafeMutableBufferPointer<Int32>
  ) -> SealedCodeSealResult {
    let objectKind = kind
    let objectArchitecture = architecture
    let objectPageBytes = pageBytes
    let objectPageCount = pageCount
    return seal(by: proof, role: role, train: train, digest: measured) { _ in
      sealedCodeDeviceSignatureValid(
        kind: objectKind, architecture: objectArchitecture, train: train,
        pageBytes: objectPageBytes, pageCount: objectPageCount, digest: measured,
        publicKey: publicKey, signature: signature, work: work)
    }
  }
}
