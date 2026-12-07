import DocKit

/// DocKit conversion of `SE-052` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "SE-052 — The index mask of section 25.8 is speculationIndexMask(index, bound:) in…", path: "tarwin/decisions/se/se-052-the-index-mask-of-section-25-8-is-0442ae0a")
enum DecisionSE052TheIndexMaskOfSection250442AE0A {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision and rationale").docHeading(1).tocID("decision-and-rationale")

        DocMarkdown(#"""
        The index mask of section 25.8 is `speculationIndexMask(index, bound:)` in `tarwin-security/Sources/TarwinSecurity/SpeculativeIndex.swift`: the borrow of `index - bound`, computed with and, or, exclusive-or and subtract and spread over the word by a shift, so all ones below the bound and zero otherwise. `speculationSafeIndex` ands the index with it, for unsigned and signed indices. It is used after the ordinary bounds check and never instead of it: architecturally the result is the index, and on a mispredicted check it is zero, so the load reads entry zero of the same table. The spec names the requirement and no mechanism. A data-only computation is the one form that is the same Swift on all three ISAs and that no predictor can skip; a serializing instruction after each check costs every read, and a barrier instruction (`CSDB`, `lfence`) is per ISA and needs assembly. The mask function is never inlined, since inlined beside the check the optimizer may fold its comparison into the check's own branch and drop it. `tarwin-security/check-speculation-index-embedded.sh` disassembles it for the three targets and fails on any instruction outside a list of data operations, and on a caller that no longer calls it after its check. A table with no entry zero to read (bound zero) has nothing to protect, and the architectural check has already refused. Callers so far are the two tables in this package indexed by a caller's value: the keyring's slots (`Keyring.swift` `index(of:)`) and the resource-rights directory (`ProtectedRecords.swift` `firstWord(ofSlot:)`).
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2389, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.

        The markdown row has one populated cell after its identifier, so the conversion does not invent a boundary between decision and reason.
        """#)
    }
}
