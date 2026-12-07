import DocKit

/// DocKit conversion of `QE-019` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "QE-019 — The section 6.3 wrong-slot machine scenario reuses the owner harness's valid signed…", path: "tarwin/decisions/qe/qe-019-the-section-6-3-wrong-slot-machine-scenario-75764496")
enum DecisionQE019TheSection63WrongSlot75764496 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The section 6.3 wrong-slot machine scenario reuses the owner harness's valid signed slot-B set unchanged, once as slot A and once as slot B. The signature, rollback version, native-image admission, measurement and kernel are all valid for B, so refusal in A followed by successful entry from B isolates the slot binding itself; the raw payload prints the exact mismatch, while the UEFI chain's generic authenticated-set refusal is sufficient because the same artifact then boots in B.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 6.3 requires refusal of a boot set whose signed configuration names another slot, and section 6.5 makes that refusal a failed attempt of the selected slot, but tarboot's owner scenarios did not construct the case. Reusing one already valid artifact avoids a new signer or kernel and makes the later B boot the control that rules out an unrelated defect.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2739, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
