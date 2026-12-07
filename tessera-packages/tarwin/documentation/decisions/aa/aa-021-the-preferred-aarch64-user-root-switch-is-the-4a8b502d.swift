import DocKit

/// DocKit conversion of `AA-021` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AA-021 — The preferred aarch64 user-root switch is the configured ASID-aware form: the caller…", path: "tarwin/decisions/aa/aa-021-the-preferred-aarch64-user-root-switch-is-the-4a8b502d")
enum DecisionAA021ThePreferredAarch64UserRootSwitch4A8B502D {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The preferred aarch64 user-root switch is the configured ASID-aware form: the caller supplies the exact machine-wide TCR, optional TCR2, PIR/PIRE0 and MAIR witnesses, and the assembly fails before TTBR0 changes unless EL2/VHE host state, all DAIF masks, PAN, SPSEL=1, the live TTBR1 witness and high-half execution/vector/per-CPU state are present. The older two-argument switch entries remain only for early boot probes and compatibility composition.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 18.3 requires safe address-space switching but does not define how the architecture boundary knows that the translation regime has the meaning used to construct page descriptors. Comparing complete machine-wide witnesses at the final irreversible publication point prevents firmware leftovers or a composition ordering error from silently reinterpreting every page; retaining the older boundary avoids breaking probes that run before the full translation configuration exists.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1481, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
