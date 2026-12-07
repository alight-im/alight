import DocKit

/// DocKit conversion of `MM-012` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-012 — Physical memory-object creation requires an explicit use authority of MmioRange or…", path: "tarwin/decisions/mm/mm-012-physical-memory-object-creation-requires-an-explicit-use-1038e6ef")
enum DecisionMM012PhysicalMemoryObjectCreationRequiresAn1038E6EF {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Physical memory-object creation requires an explicit use authority of `MmioRange` or firmware table; the object records that use and non-physical kinds cannot carry it.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 13.3 restricts physical objects to those two clients but does not name the kernel-internal proof. An explicit bounded use value fails closed without inventing access beyond the spec.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 603, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
