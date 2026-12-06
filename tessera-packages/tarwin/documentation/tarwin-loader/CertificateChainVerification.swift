import DocKit

/// Conceptual documentation for certificate-chain cryptographic verification
/// underneath Tarwin native-image and revocation admission.
@DocPage(title: "Tarwin certificate chain verification", path: "tarwin/loader/certificate-chain-verification")
enum TarwinCertificateChainVerificationGuide {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        Tarwin image trust is not a comparison of convenient key bytes. A signed image carries canonical certificate-chain JSON, and the loader must prove the structure, validity, purpose, revocation state and cryptographic signatures of that chain before the chain's leaf keys are allowed to authenticate the image transcript. Cryptographic verification is therefore one obligation inside admission, never a trust decision by itself.
        """#)

        DocText("The chain is evidence before it is cryptography").docHeading(1).tocID("chain-evidence")

        DocText(#"""
        Chain validation first decodes exact DER certificates in canonical JSON order. Every nonroot certificate is signed over its complete encoded TBSCertificate by the next certificate, and the root's self-signature is verified rather than assumed. Validity is judged at independently trusted time, certificate extensions constrain certification authority and purpose, and caller policy can reject any certificate before a signature primitive runs.
        """#)

        DocText(#"""
        This ordering closes two different substitution failures. A structurally valid chain whose signatures do not verify cannot authorize an image, while a perfectly valid signature on the wrong certificate shape cannot become authority merely because the arithmetic agrees. The loader keeps those proofs separate and composes them explicitly.
        """#)

        DocText("Algorithm families").docHeading(1).tocID("algorithm-families")

        DocText(#"""
        Ed25519 uses the pure RFC 8032 verification equation. ML-DSA-65 uses pure FIPS 204 verification with the empty context. RSA certificates use the exact digest family encoded by the certificate AlgorithmIdentifier: PKCS#1 v1.5 requires the exact DigestInfo padding shape, while RSA-PSS uses MGF1 with the matching digest, digest-length salt, exact zero-bit handling and the required trailer byte. ECDSA uses strict DER scalar encodings and proves that the issuer public key is a point on the admitted P-256 or P-384 curve before evaluating the verification equation.
        """#)

        DocText(#"""
        RSA and ECDSA are not compatibility fallbacks around the hybrid image signature. They are certificate-chain algorithms admitted by the certificate profile for issuer signatures. The image payload itself remains hybrid Ed25519 plus ML-DSA-65. Consequently the loader cannot reject a conforming chain merely because one issuer certificate uses RSA or ECDSA, and it cannot accept such a chain without performing the real primitive.
        """#)

        DocText("Fixed memory and failure shape").docHeading(1).tocID("fixed-memory")

        DocText(#"""
        The primitives operate on public immutable byte strings and fixed inline arithmetic storage. RSA moduli are bounded at 8192 bits, ECDSA uses fixed four- or six-word field arithmetic, and digest state is streaming storage owned by the verifier. No operation allocates, scans unrelated certificate history or trusts cache state. Malformed encodings, wrong digest bytes, off-curve keys, bad scalar encodings, incorrect padding and signature arithmetic disagreement are all the same negative verification outcome at this layer.
        """#)

        DocText(#"""
        A false answer is not a diagnosis exposed to the image producer. The chain validator stops at the first failed obligation and admits nothing. A true answer means only that this one certificate-signature obligation is cryptographically consistent; signer policy, leaf-key pinning, train admission, target support, entitlement policy and revocation still have their own independent gates before execution.
        """#)

        DocText("Parity evidence").docHeading(1).tocID("parity-evidence")

        DocText(#"""
        The implementation is tested against known digest vectors, RSA public-key recovery, malformed PKCS#1 padding, an RSA-PSS encoded-message vector, every admitted RSA digest/padding combination, OpenSSL-generated certificate chains exercising 2048-bit through 8192-bit RSA moduli, P-256 and P-384 chains, wrong-digest and off-curve ECDSA input, mixed-depth RSA/ECDSA certificate chains and altered certificate bytes. Those are behavioral parity proofs of verification and refusal, not assertions of implementation constants.
        """#)
    }
}
