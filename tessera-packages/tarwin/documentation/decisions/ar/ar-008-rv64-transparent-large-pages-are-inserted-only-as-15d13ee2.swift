import DocKit

/// DocKit conversion of `AR-008` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AR-008 — rv64 transparent large pages are inserted only as naturally aligned 2 MiB level-one or…", path: "tarwin/decisions/ar/ar-008-rv64-transparent-large-pages-are-inserted-only-as-15d13ee2")
enum DecisionAR008Rv64TransparentLargePagesAreInserted15D13EE2 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        rv64 transparent large pages are inserted only as naturally aligned 2 MiB level-one or 1 GiB level-two leaves, while 64 KiB Svnapot pages use N=1, PPN[3:0]=0b1000 and sixteen identical replicated final-level PTEs. Large insertion refuses an occupied target slot; NAPOT insertion first proves every one of the sixteen slots empty. PBMT keeps the same meanings in every leaf.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 13.2 names all three rv64 sizes but not their construction. RISC-V identifies non-final large leaves by R/W/X rather than a page-size bit, while the Svnapot architecture covers a 64 KiB extent through replicated final-level entries with the NAPOT PPN pattern. Encoding replication in the port prevents a half-covered translation, and refusing occupied slots keeps break-before-make invalidation under the memory composition rather than accidental in-place replacement.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1326, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
