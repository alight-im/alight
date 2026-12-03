import TarwinSecurity

/// Caller-owned storage for native-image authentication. Every buffer is
/// scratch: authentication never allocates and never retains one of these
/// pointers. All scratch extents must be disjoint. Certificate buffers need room
/// for the DER certificates carried by the image's chain; sizing them to the
/// canonical chain byte count is always sufficient because each decoded
/// certificate is smaller than its Base64 text. The signing-message
/// buffer must be sized for `nativeSigningMessage` on the same image.
public struct NativeImageAuthenticationWorkspace {
  public var signingMessage: UnsafeMutableRawBufferPointer
  public var identityScratch: UnsafeMutableBufferPointer<BlakeCv>
  public var ed25519LeafCertificate: UnsafeMutableRawBufferPointer
  public var mldsa65LeafCertificate: UnsafeMutableRawBufferPointer
  public var rootCertificate: UnsafeMutableRawBufferPointer
  public var ed25519LeafSubject: UnsafeMutableRawBufferPointer
  public var mldsa65LeafSubject: UnsafeMutableRawBufferPointer
  public var chainWorkA: UnsafeMutableRawBufferPointer
  public var chainWorkB: UnsafeMutableRawBufferPointer
  public var mldsaWork: UnsafeMutableBufferPointer<Int32>

  public init(
    signingMessage: UnsafeMutableRawBufferPointer,
    identityScratch: UnsafeMutableBufferPointer<BlakeCv>,
    ed25519LeafCertificate: UnsafeMutableRawBufferPointer,
    mldsa65LeafCertificate: UnsafeMutableRawBufferPointer,
    rootCertificate: UnsafeMutableRawBufferPointer,
    ed25519LeafSubject: UnsafeMutableRawBufferPointer,
    mldsa65LeafSubject: UnsafeMutableRawBufferPointer,
    chainWorkA: UnsafeMutableRawBufferPointer,
    chainWorkB: UnsafeMutableRawBufferPointer,
    mldsaWork: UnsafeMutableBufferPointer<Int32>
  ) {
    self.signingMessage = signingMessage
    self.identityScratch = identityScratch
    self.ed25519LeafCertificate = ed25519LeafCertificate
    self.mldsa65LeafCertificate = mldsa65LeafCertificate
    self.rootCertificate = rootCertificate
    self.ed25519LeafSubject = ed25519LeafSubject
    self.mldsa65LeafSubject = mldsa65LeafSubject
    self.chainWorkA = chainWorkA
    self.chainWorkB = chainWorkB
    self.mldsaWork = mldsaWork
  }
}


/// Exact fixed-storage byte sizes needed to authenticate one image. Leaf
/// subject buffers use the containing leaf certificate's decoded size because
/// a subject is never larger than its certificate; chain work buffers use the
/// largest decoded certificate in either chain. These sizes are exact wire
/// facts, not a runtime allocation policy.
public struct NativeImageAuthenticationBufferSizes {
  public let signingMessageBytes: Int
  public let ed25519LeafCertificateBytes: Int
  public let mldsa65LeafCertificateBytes: Int
  public let rootCertificateBytes: Int
  public let ed25519LeafSubjectBytes: Int
  public let mldsa65LeafSubjectBytes: Int
  public let chainWorkBytes: Int

  public init(
    signingMessageBytes: Int,
    ed25519LeafCertificateBytes: Int,
    mldsa65LeafCertificateBytes: Int,
    rootCertificateBytes: Int,
    ed25519LeafSubjectBytes: Int,
    mldsa65LeafSubjectBytes: Int,
    chainWorkBytes: Int
  ) {
    self.signingMessageBytes = signingMessageBytes
    self.ed25519LeafCertificateBytes = ed25519LeafCertificateBytes
    self.mldsa65LeafCertificateBytes = mldsa65LeafCertificateBytes
    self.rootCertificateBytes = rootCertificateBytes
    self.ed25519LeafSubjectBytes = ed25519LeafSubjectBytes
    self.mldsa65LeafSubjectBytes = mldsa65LeafSubjectBytes
    self.chainWorkBytes = chainWorkBytes
  }
}

private func decodedBase64Count(_ bytes: UnsafeRawBufferPointer, range: Range<Int>) -> Int? {
  guard let padding = canonicalBase64Padding(bytes, range) else { return nil }
  return range.count / 4 * 3 - padding
}

private func maximumDecodedCertificate(
  _ bytes: UnsafeRawBufferPointer, chain: CertificateChainJSON,
  algorithm: CertificateChainAlgorithm
) -> Int? {
  var cursor = chain.certificates(in: bytes, algorithm: algorithm)
  var maximum = 0
  var seen = false
  while let encoded = cursor.next() {
    guard let count = decodedBase64Count(bytes, range: encoded) else { return nil }
    maximum = max(maximum, count)
    seen = true
  }
  return seen ? maximum : nil
}

/// Compute the exact per-buffer sizes for one structurally inspected image.
/// The image is only read; no certificate is trusted or verified here.
public func nativeImageAuthenticationBufferSizes(
  _ bytes: UnsafeRawBufferPointer, image: InspectedImage
) -> NativeImageAuthenticationBufferSizes? {
  guard let signatureRange = image.notes.signature,
    let envelope = HybridEnvelope(bytes, descriptor: signatureRange),
    envelope.chain.lowerBound >= 0, envelope.chain.upperBound <= bytes.count
  else { return nil }
  let chainBytes = UnsafeRawBufferPointer(rebasing: bytes[envelope.chain])
  guard let chain = CertificateChainJSON(chainBytes),
    let messageBytes = nativeSigningMessageByteCount(bytes, notes: image.notes),
    let edLeafBytes = decodedBase64Count(chainBytes, range: chain.ed25519Leaf),
    let mlLeafBytes = decodedBase64Count(chainBytes, range: chain.mldsa65Leaf),
    let rootBytes = decodedBase64Count(chainBytes, range: chain.ed25519Root),
    let edMaximum = maximumDecodedCertificate(chainBytes, chain: chain, algorithm: .ed25519),
    let mlMaximum = maximumDecodedCertificate(chainBytes, chain: chain, algorithm: .mldsa65)
  else { return nil }
  return NativeImageAuthenticationBufferSizes(
    signingMessageBytes: messageBytes,
    ed25519LeafCertificateBytes: edLeafBytes,
    mldsa65LeafCertificateBytes: mlLeafBytes,
    rootCertificateBytes: rootBytes,
    ed25519LeafSubjectBytes: edLeafBytes,
    mldsa65LeafSubjectBytes: mlLeafBytes,
    chainWorkBytes: max(edMaximum, mlMaximum))
}

private func mutableScratchDisjoint(
  _ left: UnsafeMutableRawBufferPointer, _ right: UnsafeMutableRawBufferPointer
) -> Bool {
  guard let leftRange = relocationExtent(UnsafeRawPointer(left.baseAddress), left.count),
    let rightRange = relocationExtent(UnsafeRawPointer(right.baseAddress), right.count)
  else { return false }
  return !leftRange.overlaps(rightRange)
}

private func authenticationScratchDisjoint(_ workspace: NativeImageAuthenticationWorkspace) -> Bool {
  // Enumerate the fixed pairs without allocating. The certificate outputs
  // must be disjoint from one another, from the certificate validator's
  // scratch and from the signing-message output; otherwise decoding a later
  // certificate could overwrite the leaf key or trusted-root evidence decoded
  // earlier.
  let edCert = workspace.ed25519LeafCertificate
  let mlCert = workspace.mldsa65LeafCertificate
  let rootCert = workspace.rootCertificate
  let edSubject = workspace.ed25519LeafSubject
  let mlSubject = workspace.mldsa65LeafSubject
  let workA = workspace.chainWorkA
  let workB = workspace.chainWorkB
  let message = workspace.signingMessage
  let identity = UnsafeMutableRawBufferPointer(workspace.identityScratch)
  let mldsa = UnsafeMutableRawBufferPointer(workspace.mldsaWork)
  return mutableScratchDisjoint(edCert, mlCert)
    && mutableScratchDisjoint(edCert, rootCert)
    && mutableScratchDisjoint(mlCert, rootCert)
    && mutableScratchDisjoint(edCert, edSubject)
    && mutableScratchDisjoint(edCert, mlSubject)
    && mutableScratchDisjoint(edCert, workA)
    && mutableScratchDisjoint(edCert, workB)
    && mutableScratchDisjoint(mlCert, edSubject)
    && mutableScratchDisjoint(mlCert, mlSubject)
    && mutableScratchDisjoint(mlCert, workA)
    && mutableScratchDisjoint(mlCert, workB)
    && mutableScratchDisjoint(rootCert, edSubject)
    && mutableScratchDisjoint(rootCert, mlSubject)
    && mutableScratchDisjoint(rootCert, workA)
    && mutableScratchDisjoint(rootCert, workB)
    && mutableScratchDisjoint(message, edCert)
    && mutableScratchDisjoint(message, mlCert)
    && mutableScratchDisjoint(message, rootCert)
    && mutableScratchDisjoint(message, edSubject)
    && mutableScratchDisjoint(message, mlSubject)
    && mutableScratchDisjoint(message, workA)
    && mutableScratchDisjoint(message, workB)
    && mutableScratchDisjoint(identity, edCert)
    && mutableScratchDisjoint(identity, mlCert)
    && mutableScratchDisjoint(identity, rootCert)
    && mutableScratchDisjoint(identity, edSubject)
    && mutableScratchDisjoint(identity, mlSubject)
    && mutableScratchDisjoint(identity, workA)
    && mutableScratchDisjoint(identity, workB)
    && mutableScratchDisjoint(identity, message)
    && mutableScratchDisjoint(mldsa, edCert)
    && mutableScratchDisjoint(mldsa, mlCert)
    && mutableScratchDisjoint(mldsa, rootCert)
    && mutableScratchDisjoint(mldsa, edSubject)
    && mutableScratchDisjoint(mldsa, mlSubject)
    && mutableScratchDisjoint(mldsa, workA)
    && mutableScratchDisjoint(mldsa, workB)
    && mutableScratchDisjoint(mldsa, message)
    && mutableScratchDisjoint(mldsa, identity)
}

private func inputScratchDisjoint(
  _ input: UnsafeRawBufferPointer, _ output: UnsafeMutableRawBufferPointer
) -> Bool {
  guard let inputRange = relocationExtent(input.baseAddress, input.count),
    let outputRange = relocationExtent(UnsafeRawPointer(output.baseAddress), output.count)
  else { return false }
  return !inputRange.overlaps(outputRange)
}

private func authenticationInputDisjoint(
  _ bytes: UnsafeRawBufferPointer, _ workspace: NativeImageAuthenticationWorkspace
) -> Bool {
  inputScratchDisjoint(bytes, workspace.signingMessage)
    && inputScratchDisjoint(bytes, workspace.ed25519LeafCertificate)
    && inputScratchDisjoint(bytes, workspace.mldsa65LeafCertificate)
    && inputScratchDisjoint(bytes, workspace.rootCertificate)
    && inputScratchDisjoint(bytes, workspace.ed25519LeafSubject)
    && inputScratchDisjoint(bytes, workspace.mldsa65LeafSubject)
    && inputScratchDisjoint(bytes, workspace.chainWorkA)
    && inputScratchDisjoint(bytes, workspace.chainWorkB)
    && inputScratchDisjoint(bytes, UnsafeMutableRawBufferPointer(workspace.identityScratch))
    && inputScratchDisjoint(bytes, UnsafeMutableRawBufferPointer(workspace.mldsaWork))
}

private func decodedCertificate(
  chainBytes: UnsafeRawBufferPointer, encoded range: Range<Int>,
  into output: UnsafeMutableRawBufferPointer
) -> (bytes: UnsafeRawBufferPointer, certificate: X509Certificate, key: ChainPublicKey)? {
  guard let count = decodeCanonicalBase64(chainBytes, range: range, into: output)
  else { return nil }
  let decoded = UnsafeRawBufferPointer(rebasing: output[0..<count])
  guard let certificate = X509Certificate(decoded),
    let key = chainPublicKey(decoded, certificate: certificate)
  else { return nil }
  return (decoded, certificate, key)
}

/// Authenticate note 2 of one native image and return the trust-store class
/// of its validated signer chain. This is the composition required before
/// loader admission may mean anything: the exact native-image transcript of
/// IMAGE-WIRE.md, both Ed25519 and ML-DSA-65 image signatures, chain
/// structure and certificate signatures, certificate validity at `at`,
/// certificate serial revocation, build-identifier revocation and trust-root
/// admission are checked against the same immutable image bytes.
///
/// `trustStore` is independent platform evidence. It receives the exact DER
/// bytes of the common self-signed root after the envelope's canonical chain
/// has been decoded, and returns that root's signer class when the root is
/// anchored in the installation's trust store. Image bytes never choose the
/// class; a root the trust store does not know is not a signer. Device-local
/// scope, developer mode, installation kind, purpose, profile and finalization
/// policy remain separate execution-admission decisions.
///
/// The result is nil for malformed evidence, an untrusted or revoked chain,
/// an expired certificate, a revoked build identifier or either image
/// signature failing. There is no unsigned or single-algorithm fallback.
public func authenticateNativeImageSignature(
  _ bytes: UnsafeRawBufferPointer, image: InspectedImage,
  revocations: RevocationWireList, at: Int64,
  workspace: NativeImageAuthenticationWorkspace,
  trustStore: (UnsafeRawBufferPointer) -> LoaderSignerClass?
) -> LoaderSignerClass? {
  guard authenticationScratchDisjoint(workspace),
    authenticationInputDisjoint(bytes, workspace),
    workspace.identityScratch.count >= 54,
    let signingRoot = nativeSigningID(bytes, image: image, scratch: workspace.identityScratch)
  else { return nil }
  return authenticateNativeImageSignatureWithValidatedRoot(
    bytes, image: image, signingRoot: signingRoot,
    revocations: revocations, at: at,
    workspace: workspace, trustStore: trustStore)
}

/// Authentication outcome with its cause. `signatureInvalid` is the exact
/// `TIR-RT-0401` admission cause: the image's own signature evidence does not
/// verify against the installation's trust store. Caller evidence that cannot
/// support a decision (overlapping or undersized workspace) has no assigned
/// runtime cause and is `invalid`.
enum NativeImageAuthenticationResult {
  case authenticated(LoaderSignerClass)
  case invalid
  case signatureInvalid
}

private func authenticationWorkspaceSufficient(
  _ workspace: NativeImageAuthenticationWorkspace, _ sizes: NativeImageAuthenticationBufferSizes
) -> Bool {
  workspace.signingMessage.count >= sizes.signingMessageBytes
    && workspace.ed25519LeafCertificate.count >= sizes.ed25519LeafCertificateBytes
    && workspace.mldsa65LeafCertificate.count >= sizes.mldsa65LeafCertificateBytes
    && workspace.rootCertificate.count >= sizes.rootCertificateBytes
    && workspace.ed25519LeafSubject.count >= sizes.ed25519LeafSubjectBytes
    && workspace.mldsa65LeafSubject.count >= sizes.mldsa65LeafSubjectBytes
    && workspace.chainWorkA.count >= sizes.chainWorkBytes
    && workspace.chainWorkB.count >= sizes.chainWorkBytes
}

/// Authentication after the exact canonical signing root for these immutable
/// bytes has already been computed by structural validation. This module-local
/// entry point avoids a second whole-image hash in complete execution admission;
/// it still compares note 1 with that root and performs every cryptographic
/// and revocation check itself.
///
/// Workspace sufficiency is decided before any image evidence is judged, from
/// the exact sizes the image's chain requires, so a short caller buffer is
/// never reported as a bad signature.
func nativeImageAuthentication(
  _ bytes: UnsafeRawBufferPointer, image: InspectedImage, signingRoot: BlakeCv,
  revocations: RevocationWireList, at: Int64,
  workspace: NativeImageAuthenticationWorkspace,
  trustStore: (UnsafeRawBufferPointer) -> LoaderSignerClass?
) -> NativeImageAuthenticationResult {
  guard authenticationScratchDisjoint(workspace),
    authenticationInputDisjoint(bytes, workspace),
    workspace.mldsaWork.count >= 2048,
    workspace.identityScratch.count >= 54
  else { return .invalid }
  guard let sizes = nativeImageAuthenticationBufferSizes(bytes, image: image)
  else { return .signatureInvalid }
  guard authenticationWorkspaceSufficient(workspace, sizes) else { return .invalid }
  guard
    let buildID = image.notes.buildID,
    DigestView(bytes: bytes, zeros: 0..<0, omit: 0..<0).cv(
      buildID.lowerBound, buildID.upperBound).matches(signingRoot),
    !nativeImageBuildIdentifierRevoked(bytes, note: buildID, revocations: revocations),
    let signatureRange = image.notes.signature,
    let envelope = HybridEnvelope(bytes, descriptor: signatureRange),
    envelope.chain.lowerBound >= 0, envelope.chain.upperBound <= bytes.count
  else { return .signatureInvalid }
  let chainBytes = UnsafeRawBufferPointer(rebasing: bytes[envelope.chain])
  guard let chain = CertificateChainJSON(chainBytes),
    let root = decodedCertificate(
      chainBytes: chainBytes, encoded: chain.ed25519Root, into: workspace.rootCertificate),
    let signerClass = trustStore(root.bytes)
  else { return .signatureInvalid }

  guard
    validateCertificateChainSignaturesWithRevocations(
      chainBytes,
      ed25519LeafSubject: workspace.ed25519LeafSubject,
      mldsa65LeafSubject: workspace.mldsa65LeafSubject,
      workA: workspace.chainWorkA,
      workB: workspace.chainWorkB,
      signerRole: loaderSigningRole(signerClass),
      revocations: revocations,
      at: at,
      verify: { obligation in
        verifyCertificateSignature(obligation, mldsaWork: workspace.mldsaWork)
      })
  else { return .signatureInvalid }

  guard
    let edLeaf = decodedCertificate(
      chainBytes: chainBytes, encoded: chain.ed25519Leaf,
      into: workspace.ed25519LeafCertificate),
    case .ed25519(let edKeyRange) = edLeaf.key,
    let mlLeaf = decodedCertificate(
      chainBytes: chainBytes, encoded: chain.mldsa65Leaf,
      into: workspace.mldsa65LeafCertificate),
    case .mldsa65(let mlKeyRange) = mlLeaf.key,
    edKeyRange.lowerBound >= 0, edKeyRange.upperBound <= edLeaf.bytes.count,
    mlKeyRange.lowerBound >= 0, mlKeyRange.upperBound <= mlLeaf.bytes.count,
    let messageCount = nativeSigningMessage(
      bytes, notes: image.notes, into: workspace.signingMessage)
  else { return .signatureInvalid }

  let message = UnsafeRawBufferPointer(
    start: workspace.signingMessage.baseAddress, count: messageCount)
  let envelopeBytes = UnsafeRawBufferPointer(rebasing: bytes[signatureRange])
  let edKey = UnsafeRawBufferPointer(rebasing: edLeaf.bytes[edKeyRange])
  let mlKey = UnsafeRawBufferPointer(rebasing: mlLeaf.bytes[mlKeyRange])
  guard
    hybridSignatureVerification(
      message: message, envelope: envelopeBytes,
      ed25519Key: edKey, mldsa65Key: mlKey,
      work: workspace.mldsaWork) == .valid
  else { return .signatureInvalid }
  return .authenticated(signerClass)
}

func authenticateNativeImageSignatureWithValidatedRoot(
  _ bytes: UnsafeRawBufferPointer, image: InspectedImage, signingRoot: BlakeCv,
  revocations: RevocationWireList, at: Int64,
  workspace: NativeImageAuthenticationWorkspace,
  trustStore: (UnsafeRawBufferPointer) -> LoaderSignerClass?
) -> LoaderSignerClass? {
  guard
    case .authenticated(let signerClass) = nativeImageAuthentication(
      bytes, image: image, signingRoot: signingRoot, revocations: revocations, at: at,
      workspace: workspace, trustStore: trustStore)
  else { return nil }
  return signerClass
}

/// Complete native-image execution admission: structural and target validation,
/// canonical build-identity recomputation, hybrid signature and certificate-chain
/// authentication, immutable train revocation, finalization evidence and the
/// §25.3 signer acceptance matrix. This function deliberately does not accept a
/// caller-supplied signer class. The class comes only from the independent trust
/// store after the image's exact common root has been decoded, so a caller cannot
/// authenticate one chain and then apply another chain's authority.
///
/// Successful execution still requires the separate executable-producer,
/// loader-record, paging and W^X installation steps. Returning an inspected image
/// means only that these bytes are authentic and admissible for execution policy.
public func inspectAuthenticatedSigningCandidateForExecution(
  _ bytes: UnsafeRawBufferPointer, machine: UInt16, addressLimit: UInt64, finalized: Bool,
  requiresEntry: Bool, architectureBaselineSupported: Bool,
  trustedFeatures: UnsafeRawBufferPointer, processVScale: UInt8?,
  authorizedEntitlements: UnsafeRawBufferPointer,
  currentTrain: LoaderTrainVersion, revocations: RevocationWireList, at: Int64,
  signerContext: LoaderSignerContext,
  finalizationEvidence: LoaderFinalizationEvidence?,
  scratch: UnsafeMutableBufferPointer<BlakeCv>,
  authenticationWorkspace: NativeImageAuthenticationWorkspace,
  trustStore: (UnsafeRawBufferPointer) -> LoaderSignerClass?
) -> InspectedImage? {
  guard
    case .admitted(let image, _) = nativeImageExecutionAdmission(
      bytes, machine: machine, addressLimit: addressLimit, finalized: finalized,
      requiresEntry: requiresEntry, architectureBaselineSupported: architectureBaselineSupported,
      trustedFeatures: trustedFeatures, processVScale: processVScale,
      authorizedEntitlements: authorizedEntitlements,
      currentTrain: currentTrain, revocations: revocations, at: at,
      signerContext: signerContext, finalizationEvidence: finalizationEvidence,
      scratch: scratch, authenticationWorkspace: authenticationWorkspace,
      trustStore: trustStore)
  else { return nil }
  return image
}
