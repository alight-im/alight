import DocKit

/// DocKit conversion of `MM-029` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-029 — File-kind memory objects bind one immutable file object and exact byte size at creation.", path: "tarwin/decisions/mm/mm-029-file-kind-memory-objects-bind-one-immutable-file-509d18be")
enum DecisionMM029FileKindMemoryObjectsBindOne509D18BE {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        File-kind memory objects bind one immutable file object and exact byte size at creation. Their faults and backing-transparent operations require caller-supplied pager pin, atomic upgrade and unpin closures: without them they fail closed; shared writable publication requires the pager's writable lease, and clones are private file mappings whose write faults copy the cache page into anonymous memory.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §13.3 binds file object pages to the §20.3 pager and includes private file mappings under clone. A pagerless demand-zero file object silently fabricates file content, while release-plus-repin write upgrading would violate lease lifetime before unmapping/TLB invalidation.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 620, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
