import DocKit

/// DocKit conversion of `AX-021` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AX-021 — An x64 user root cannot be finished until importKernelHalf has copied a frozen kernel…", path: "tarwin/decisions/ax/ax-021-an-x64-user-root-cannot-be-finished-until-47b35262")
enum DecisionAX021AnX64UserRootCannotBe47B35262 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        An x64 user root cannot be finished until `importKernelHalf` has copied a frozen kernel template's upper-half spine into it. The builder records successful import as part of the unpublished root state; a root with only valid user mappings remains unfinished rather than becoming activatable.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 13.1 puts the kernel in x64's upper half, while x64 uses one CR3 for user execution and exception entry. A process root without those entries can run user code but cannot take even its first syscall, fault or interrupt because the trap target is unmapped before software can switch roots. Making publication impossible is stronger than documenting that composition must remember the import.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1349, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
