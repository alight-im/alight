import DocKit

/// DocKit conversion of `LD-107` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LD-107 — Runtime-entry identifier admission and loader-write-set table enumeration unroll their…", path: "tarwin/decisions/ld/ld-107-runtime-entry-identifier-admission-and-loader-write-set-69393958")
enum DecisionLD107RuntimeEntryIdentifierAdmissionAndLoader69393958 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Runtime-entry identifier admission and loader-write-set table enumeration unroll their spec-fixed constant cases instead of iterating constant arrays. The sharing-cache diagnostic passes its node count as an in-out parameter and uses a fixed 96-deep AVL recursion bound rather than a captured variable box. The loader-core embedded compile gate covers ELF structural admission, TLD1 validation, write destinations, relocation/binding primitives, segment staging, placement/TLS reservations, protection planning and the sharing cache as one no-allocation boundary on all three kernel targets.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        TVISA.md §12.4 defines the two identifier bases, while Tarwin §§7.2 and 8.2 make record admission, image staging and sharing kernel code with no implicit allocation. Even a constant Swift array or captured scalar is a heap allocation in Embedded Swift's no-allocation mode. Unrolling fixed cases and passing validation state explicitly preserve exact behavior without changing any wire format or policy; 96 exceeds the maximum height of an AVL over every index representable in a machine word.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1459, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
