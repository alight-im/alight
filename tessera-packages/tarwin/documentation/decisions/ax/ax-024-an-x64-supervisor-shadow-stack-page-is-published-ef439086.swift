import DocKit

/// DocKit conversion of `AX-024` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AX-024 — An x64 supervisor shadow-stack page is published only through a dedicated…", path: "tarwin/decisions/ax/ax-024-an-x64-supervisor-shadow-stack-page-is-published-ef439086")
enum DecisionAX024AnX64SupervisorShadowStackPageEF439086 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        An x64 supervisor shadow-stack page is published only through a dedicated kernel-template insertion that encodes Present, Write clear, User clear, Dirty set and NX set on one naturally aligned in-width 4 KiB physical page. It is write-back, non-global and unavailable through the ordinary kernel leaf encoder; freezing the template closes later insertion just as for other kernel mappings.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §8.3 requires a CET supervisor shadow stack beside every x64 kernel and interrupt stack, while x86 makes Write=0/Dirty=1 the architectural shadow-memory encoding. Ordinary read-only insertion differs only in Dirty and could therefore accidentally produce shadow memory if the bit were caller-controlled; a dedicated encoder removes that ambiguous permission combination without making kernel shadow pages user-accessible, executable or persistent across unrelated root switches.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1419, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
