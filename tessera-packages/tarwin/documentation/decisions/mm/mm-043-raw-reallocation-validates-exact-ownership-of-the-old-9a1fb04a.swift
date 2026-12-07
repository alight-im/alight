import DocKit

/// DocKit conversion of `MM-043` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-043 — Raw reallocation validates exact ownership of the old backing before allocating its replacement.", path: "tarwin/decisions/mm/mm-043-raw-reallocation-validates-exact-ownership-of-the-old-9a1fb04a")
enum DecisionMM043RawReallocationValidatesExactOwnershipOf9A1FB04A {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Raw reallocation validates exact ownership of the old backing before allocating its replacement. A backing mismatch is an allocation failure with the original object and job charge untouched, never a leaked replacement followed by a failed old free.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §14.1 includes `reallocate` among the allocator entries. Because replacement allocation can itself succeed in the wrong backing supplied by an integrator, ownership must be proved before allocation to preserve the operation's failure-is-original-untouched contract.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 634, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
