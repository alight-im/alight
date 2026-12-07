import DocKit

/// DocKit conversion of `SE-015` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "SE-015 — Ed25519 verification is strict RFC 8032 with canonical decoding: field encodings must…", path: "tarwin/decisions/se/se-015-ed25519-verification-is-strict-rfc-8032-with-canonical-779117e2")
enum DecisionSE015Ed25519VerificationIsStrictRfc8032779117E2 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Ed25519 verification is strict RFC 8032 with canonical decoding: field encodings must be below p, scalar s must be below L, and the zero-x-plus-sign-one encoding rejects. Because verification inputs (key, signature, message) are all public, the implementation is not constant-time; because Tarwin never verifies a secret-dependent Ed25519 value in the kernel, no secret-dependent timing channel exists. Verification cost is fixed per image, never per page and never growing with train history.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 25.3 requires hybrid Ed25519 and ML-DSA-65 verification but does not pick a decoding discipline. RFC 8032 strict decoding is the narrowest reading that rejects non-canonical forgeries without inventing acceptance; small-order rejection beyond the RFC is unnecessary because a small-order public key cannot forge a signature for a message an attacker does not already control under the hybrid bind, and the ML-DSA-65 half must also verify.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 513, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
