import DocKit

/// DocKit conversion of `IM-010` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "IM-010 — An image is signed in two steps that never see a private key…", path: "tarwin/decisions/im/im-010-an-image-is-signed-in-two-steps-that-318253b4")
enum DecisionIM010AnImageIsSignedInTwo318253B4 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        An image is signed in two steps that never see a private key (`TarwinImageLink/ImageSignature.swift`, tool `tarwin-image-sign`): `message` appends note 2 (the hybrid `TSG1` envelope holding the signer's chain document and zeroed signature fields) to the unloaded note stream, recomputes the build identifier and writes the exact transcript the loader verifies; `attach` repeats that deterministically and writes the two signatures made over the message elsewhere (Ed25519 64 bytes, ML-DSA-65 3309 bytes). The chain document is opaque bytes supplied by the caller. Both steps check the result with `TarwinLoader`'s inspector.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 7.3 fixes what is signed, not how a producer gets the signature in. Signing keys live in HSMs or in a development identity's key files, so the producer must be able to hand out a message and take signatures back; `sign-fixture sign-image` covers only its relocation-free W0 fixture and cannot sign what `tarwin-image-link` emits. Computing the message with the loader's own transcript function, and testing it against tarboot's verifier, keeps producer and verifiers from drifting.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2253, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
