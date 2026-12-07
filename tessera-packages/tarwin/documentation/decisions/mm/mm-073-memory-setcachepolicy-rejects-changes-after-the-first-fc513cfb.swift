import DocKit

/// DocKit conversion of `MM-073` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-073 — Memory.setCachePolicy rejects changes after the first successful Memory.map of that…", path: "tarwin/decisions/mm/mm-073-memory-setcachepolicy-rejects-changes-after-the-first-fc513cfb")
enum DecisionMM073MemorySetcachepolicyRejectsChangesAfterTheFC513CFB {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `Memory.setCachePolicy` rejects changes after the first successful `Memory.map` of that Memory source, including Private maps; unmapping does not reopen the gate and failed maps do not close it. This supersedes the cache-policy mapping-count rule in MM-058 and MM-064.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        LibTessera §6.3 requires policy selection before the first mapping, not merely while no mapping exists. A Private map is still a successful map of the named Memory source even though its writable view is implemented by an internal clone.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 793, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
