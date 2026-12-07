import DocKit

/// DocKit conversion of `AH-016` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AH-016 — Hosted memory errors (section 18.5) are reported by the hosted hardware through…", path: "tarwin/decisions/ah/ah-016-hosted-memory-errors-section-18-5-are-reported-6e5334e2")
enum DecisionAH016HostedMemoryErrorsSection1856E5334E2 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Hosted memory errors (section 18.5) are reported by the hosted hardware through `HostedMachine.injectMemoryError`: a record enters a fixed bank and an interrupt is raised, a non-maskable machine check for an uncorrected error and the ordinary error interrupt for a corrected one. A page is the host page backing a mapping. An uncorrected error poisons its page at once: checked user access to it fails on every CPU (each CPU drops its translation cache when the machine's poison epoch moves). `resolveMemoryError` states what section 18.5 requires, counting corrected errors per page against a threshold the caller passes; `retirePage` unmaps the page from every `HostedAddressSpace`, invalidates it and refuses it to later mappings. A full bank drops an arriving corrected error and lets an uncorrected one displace the oldest corrected record; losses are counted.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The hardware ports reduce their platform's error records to the same evidence and action (`rvMemoryErrorAction`, the RAS and machine-check decoders); a hosted kernel needs errors it can cause on demand. Poison at injection matches hardware, where consumption of a poisoned location faults whether or not the report was handled yet. Corrected records are the ones a kernel can afford to lose.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2024, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
