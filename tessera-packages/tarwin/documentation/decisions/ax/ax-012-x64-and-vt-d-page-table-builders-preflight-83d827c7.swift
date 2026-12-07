import DocKit

/// DocKit conversion of `AX-012` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AX-012 — x64 and VT-d page-table builders preflight the complete walk and count every missing…", path: "tarwin/decisions/ax/ax-012-x64-and-vt-d-page-table-builders-preflight-83d827c7")
enum DecisionAX012X64AndVtDPageTable83D827C7 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        x64 and VT-d page-table builders preflight the complete walk and count every missing intermediate table before writing one. A failed insertion is non-mutating: it consumes no backing page, leaves no partial branch, and cannot prevent a later smaller large-page insertion in a different subtree.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §1.4 forbids placeholder or partial behavior and VT-d's domain contract explicitly says an error changes neither tables nor arena capacity. The architecture serializers own contiguous backing metadata, so capacity is knowable before mutation; preflighting is the root fix rather than a rollback that would itself write protected page tables.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1334, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
