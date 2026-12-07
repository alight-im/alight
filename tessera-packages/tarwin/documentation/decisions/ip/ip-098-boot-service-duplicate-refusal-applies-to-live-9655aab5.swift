import DocKit

/// DocKit conversion of `IP-098` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "IP-098 — Boot service duplicate refusal applies to live registrations; a withdrawn name may…", path: "tarwin/decisions/ip/ip-098-boot-service-duplicate-refusal-applies-to-live-9655aab5")
enum DecisionIP098BootServiceDuplicateRefusalAppliesTo9655AAB5 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Boot service duplicate refusal applies to live registrations; a withdrawn name may register again under a fresh slot generation. Wiring validation refuses reference cycles of any length (not only self-references) through the same bitmask repeated selection `startOrder` uses, so a validated wiring always orders.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Once-per-name-ever cannot be implemented in fixed storage — tombstones would have to survive slot reuse — and the spec never asks for it: withdrawal happens only on boot-fatal death attribution, so a correct boot never re-registers, while generation-checked tokens keep a stale token of a first registration from matching a second. Multi-length cycles were previously caught only when the start order failed, after validation had passed; exact validation is where the boot chain refuses malformed wirings, and the bitmask selection keeps validation and ordering one algorithm instead of two that could drift apart.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2998, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
