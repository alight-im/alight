import DocKit

/// DocKit conversion of `RC-003` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the DocKit pipeline renders this tree end-to-end.
@DocPage(title: "RC-003 — Aging epochs run in units of pressure-thread passes, not time: every pass at or below…", path: "tarwin/decisions/rc/rc-003-aging-epochs-run-in-units-of-pressure-thread-acd6b3ee")
enum DecisionRC003AgingEpochsRunInUnitsOfACD6B3EE {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Aging epochs run in units of pressure-thread passes, not time: every pass at or below critical, every second pass under warning, every fourth otherwise (`epochStride`, `AgingClock`). The clock carries its phase across stride changes so a machine hovering at a watermark boundary ages steadily instead of alternating halvings.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Halving ages is what makes cold pages findable; under no pressure nothing needs finding. The pressure thread already runs faster as pressure rises, so a time-based cadence would double-count the urgency.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2941, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row is the canonical source until the DocKit pipeline renders the converted tree end-to-end.
        """#)
    }
}
