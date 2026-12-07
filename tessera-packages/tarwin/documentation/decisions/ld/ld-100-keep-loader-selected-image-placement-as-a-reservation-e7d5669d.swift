import DocKit

/// DocKit conversion of `LD-100` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LD-100 — Keep loader-selected image placement as a reservation proof through the W1 address plan…", path: "tarwin/decisions/ld/ld-100-keep-loader-selected-image-placement-as-a-reservation-e7d5669d")
enum DecisionLD100KeepLoaderSelectedImagePlacementAsE7D5669D {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Keep loader-selected image placement as a reservation proof through the W1 address plan rather than reducing it to a bare address range. Installation APIs require the loader-issued proof and recheck its machine, span, alignment and load-segment congruence against the exact authenticated image; callers may read the public range but cannot fabricate a proof for an arbitrary base.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §7.4 requires image address randomization and exact load placement but not the internal handoff between selection and mapping. A bare range would let later code assert placement without evidence, while an unforgeable loader value preserves the caller-owned-map boundary and makes installation a linking-time composition exercise.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1452, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
