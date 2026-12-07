import DocKit

/// DocKit conversion of `LD-042` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LD-042 — Carry exact early RIDL link outcomes at the binding boundary: once both native images…", path: "tarwin/decisions/ld/ld-042-carry-exact-early-ridl-link-outcomes-at-the-97801921")
enum DecisionLD042CarryExactEarlyRidlLinkOutcomes97801921 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Carry exact early RIDL link outcomes at the binding boundary: once both native images and their single import record are structurally valid, failure to satisfy the required module, ABI/UUID, symbol, metadata or export produces `linkFailure`, the `TIR-RT-0200` admission cause. Malformed native-image evidence, malformed import-record framing and violations of the restricted early boot-pair shape remain generic invalid results. The optional binding wrapper is preserved and composes through the same result boundary.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §7.2 requires eager import binding to perform the RIDL link check with `TIR-RT-0200`. A nil-only result loses that mandated cause or forces callers to reconstruct it later, while treating malformed image evidence as a link refusal would misreport the input; separating invalid evidence from genuine link failure preserves exact admission evidence without changing existing binding consumers.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1022, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
