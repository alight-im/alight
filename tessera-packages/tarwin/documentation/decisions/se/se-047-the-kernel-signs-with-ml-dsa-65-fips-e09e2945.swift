import DocKit

/// DocKit conversion of `SE-047` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "SE-047 — The kernel signs with ML-DSA-65 (FIPS 204, pure mode) itself.", path: "tarwin/decisions/se/se-047-the-kernel-signs-with-ml-dsa-65-fips-e09e2945")
enum DecisionSE047TheKernelSignsWithMlDsaE09E2945 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The kernel signs with ML-DSA-65 (FIPS 204, pure mode) itself. A post-quantum signing key is the keyring class `postQuantumSigning`, held as the 32-byte key generation seed; `signPostQuantum` expands the secret key into the tail of a caller-pinned work area (`mldsa65SeedSigningWorkCount` 32-bit words, about 41 KiB), signs, and erases the whole area, and `copyPostQuantumPublicKey` regenerates the 1952-byte public key. The caller supplies the 32 random bytes of hedged signing (zeros give the deterministic variant). Signing arithmetic is separate from the verifier's: unsigned residues reduced by a Barrett multiplication and masked subtraction, norm checks accumulated over every coefficient with no early exit, and the public matrix regenerated from its seed as it is used. The two secret-derived branches FIPS 204 itself defines remain: rejection sampling of the secret vectors and the restart of the signing loop; hints are computed only for a candidate that already passed every secret-dependent check. Signing reports failure after 814 restarts (FIPS 204 Appendix C). A device's hybrid signing identity is two keys, `signing` and `postQuantumSigning`, derived from one parent under the same context.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Sections 7.1 and 25.3 make every signature hybrid Ed25519 plus ML-DSA-65 and have the device key sign finalized images, probes and JIT code on the device, and section 25.7 runs key operations in the kernel, but the tree could only verify ML-DSA. Holding the seed keeps the key the same 32 bytes as every other class, so derivation and wrapping apply unchanged, at the cost of one key expansion (about a sixth of a signature) per signing; device signing is per finalized image, not per page. The verifier's arithmetic divides and exits early, which is sound only on public values (the reasoning of SE-041). Streaming the matrix keeps the work area at 36 polynomials instead of 66. Taking randomness from the caller keeps the keyring free of a dependency on the random source and lets tests match NIST's ACVP vectors for both variants.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2384, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
