import DocKit

/// DocKit conversion of `AH-013` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AH-013 — A lazy unit (SVE, SME, AMX) is used on a hosted CPU through useExtendedUnit, which…", path: "tarwin/decisions/ah/ah-013-a-lazy-unit-sve-sme-amx-is-used-8e5f6437")
enum DecisionAH013ALazyUnitSveSmeAmx8E5F6437 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A lazy unit (SVE, SME, AMX) is used on a hosted CPU through `useExtendedUnit`, which stands for the instruction that touches the unit: the first use by the loaded thread enables the unit with zeroed state, adds it to the thread's switch mask for good and reports the trap to the caller's handler; a switch saves and restores only the units in the incoming or outgoing thread's mask and clears a unit the incoming thread never used. The hosted CPU owns sixteen kernel floating-point nesting frames.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 12.10 item 3 fixes first-use trapping and the per-thread mask but not hosted mechanics. Clearing an unused unit on restore gives the isolation that leaving the unit disabled gives on hardware. Sixteen frames exceed the scheduler's nesting depth, so the port is never the limit.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2021, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
