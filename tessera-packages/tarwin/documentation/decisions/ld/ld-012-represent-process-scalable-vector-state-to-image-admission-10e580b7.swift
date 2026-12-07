import DocKit

/// DocKit conversion of `LD-012` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LD-012 — Represent process scalable-vector state to image admission as an optional fixed vscale.", path: "tarwin/decisions/ld/ld-012-represent-process-scalable-vector-state-to-image-admission-10e580b7")
enum DecisionLD012RepresentProcessScalableVectorStateTo10E580B7 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Represent process scalable-vector state to image admission as an optional fixed vscale. A mode-zero target is vector-length agnostic and admits every process state; a mode-one target admits only a process fixed at exactly its nonzero wire vscale. Process creation and the set of valid scales remain TVISA section 15.2 responsibilities.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        IMAGE-WIRE defines only the two target bytes and their mode meaning. TVISA is absent from the owned material, so the loader must not invent process-creating scaling rules; exact equality is the only check the wire mode itself supplies.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 535, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
