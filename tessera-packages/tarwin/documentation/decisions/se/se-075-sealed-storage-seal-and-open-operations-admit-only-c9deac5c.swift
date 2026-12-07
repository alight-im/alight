import DocKit

/// DocKit conversion of `SE-075` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "SE-075 — Sealed-storage seal and open operations admit only input byte intervals disjoint from…", path: "tarwin/decisions/se/se-075-sealed-storage-seal-and-open-operations-admit-only-c9deac5c")
enum DecisionSE075SealedStorageSealAndOpenOperationsC9DEAC5C {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Sealed-storage seal and open operations admit only input byte intervals disjoint from their output. `sealStorage` proves the plaintext, nonce and context disjoint from the whole canonical output before writing its first header byte; `unsealStorage` proves the whole sealed blob and expected context disjoint from the plaintext output before parsing or opening; the keyring's lower-level seal and open repeat the proof for every input they consume. Intervals that merely touch end to start are disjoint and remain valid. Every overlap is a write-nothing refusal, not an in-place operation.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Sections 9.4 and 25.7 require exact failure behavior but do not say whether cryptographic byte operations alias. Raw buffers carry no aliasing proof, and the counter-mode copy otherwise reads forward while writing: an overlapped output can destroy plaintext or ciphertext not yet consumed, making the operation depend on addresses rather than only on keys and bytes. Refusing overlap keeps the operation's behavior exact and copy-in-place semantics out of the security contract; repeating the proof in the keyring prevents a future caller of the lower-level operation from bypassing the canonical blob's check. Tests: `testSealingOverlappingInputAndOutputRefusesBeforeWriting`, `testOpeningOverlappingInputAndOutputRefusesBeforeWriting`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 233, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
