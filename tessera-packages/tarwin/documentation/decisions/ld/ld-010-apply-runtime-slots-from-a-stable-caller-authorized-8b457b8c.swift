import DocKit

/// DocKit conversion of `LD-010` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LD-010 — Apply runtime slots from a stable, caller-authorized list in TLD1 record order…", path: "tarwin/decisions/ld/ld-010-apply-runtime-slots-from-a-stable-caller-authorized-8b457b8c")
enum DecisionLD010ApplyRuntimeSlotsFromAStable8B457B8C {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Apply runtime slots from a stable, caller-authorized list in TLD1 record order, checking every destination before writing and rejecting identifiers outside TVISA 26.11.1 section 12.2's assigned ranges. The plain applier refuses nonempty AArch64 tables; the AArch64 applier also requires the trusted type tag and stages process-key signatures.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The identifier table is normative, so reserved identifiers fail inside the loader. Resolution, per-entry ABI correctness and development-hook policy remain trusted caller responsibilities because the image format does not carry that evidence; the applier checks association and uses TVISA's storage modifier.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 533, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
