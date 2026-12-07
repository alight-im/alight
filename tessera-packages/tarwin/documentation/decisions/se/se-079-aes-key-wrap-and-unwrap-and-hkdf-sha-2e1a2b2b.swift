import DocKit

/// DocKit conversion of `SE-079` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "SE-079 — AES key wrap and unwrap and HKDF-SHA-256 admit only input byte intervals disjoint from their output.", path: "tarwin/decisions/se/se-079-aes-key-wrap-and-unwrap-and-hkdf-sha-2e1a2b2b")
enum DecisionSE079AesKeyWrapAndUnwrapAnd2E1A2B2B {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        AES key wrap and unwrap and HKDF-SHA-256 admit only input byte intervals disjoint from their output. Each operation proves its wrapping or input key, wrapped or plaintext key bytes, salt, label and context disjoint from the whole output before writing its first byte; intervals that merely touch end to start remain valid. Every overlap is a write-nothing refusal, not an in-place operation. Authentication failure of an unwrap keeps its existing distinct behavior: the output it has used as a work area is erased so no unauthenticated key bytes remain.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        SE-075 fixed aliasing for sealed storage, but the same raw-buffer hazard remained in the keyring's lower-level operations. Key wrap copies its input forward into a larger output, unwrap copies ciphertext forward into its plaintext output, and HKDF rereads label and context for every expansion block after earlier output bytes have been written, so overlapped storage makes the result or even the authentication verdict depend on addresses rather than only keys and bytes. Refusing overlap keeps those operations exact without admitting copy-in-place semantics; inputs already fully consumed before output begins are checked as well so the contract does not depend on the current implementation's pass order. Tests: `testKeyWrapRefusesOverlappingKeyAndOutputBeforeWriting`, `testKeyUnwrapRefusesOverlappingWrappedInputAndOutputBeforeWriting`, `testDerivationRefusesOverlappingContextAndOutputBeforeWriting`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 207, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
