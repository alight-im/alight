import DocKit

/// DocKit conversion of `LD-159` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LD-159 — Batch closure symbol resolution is resolveLinkClosure in tarwin-loader/linking: given…", path: "tarwin/decisions/ld/ld-159-batch-closure-symbol-resolution-is-resolvelinkclosure-in-24592c46")
enum DecisionLD159BatchClosureSymbolResolutionIsResolvelinkclosure24592C46 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Batch closure symbol resolution is `resolveLinkClosure` in `tarwin-loader/linking`: given the exact dependency order produced for a closure, each image's imports resolve once against the process module table before that image itself is bound; nonempty framework names are then reserved and bound at the image's fixed load bias. A step marked already loaded must resolve to a bound module and is never rebound. Any refusal withdraws the reservations this batch made, newest first, while successful reservations are returned by image index so installation rollback can withdraw exactly the same bindings. An image with an empty relocation write set is valid linkage input; its empty set is trivially disjoint and is not passed to the nonzero-entry write-set validator.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin section 7.2 requires eager binding against images already loaded or frameworks loaded in turn, but does not state how a batch closure keeps module-table reservations atomic before the images are installed. Binding dependencies before dependents follows directly from eager loading; returning handles separates symbol resolution from later memory-install failure without leaving half-bound modules. Treating an empty write set as valid is required because an import-only or relocation-free image has no destinations to overlap. Tests: `LinkClosureResolutionTests`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 256, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
