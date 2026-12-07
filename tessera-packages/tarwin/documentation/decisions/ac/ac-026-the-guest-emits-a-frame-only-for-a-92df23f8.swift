import DocKit

/// DocKit conversion of `AC-026` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AC-026 — The guest emits a frame only for a planned case it implements, in plan order, and ends…", path: "tarwin/decisions/ac/ac-026-the-guest-emits-a-frame-only-for-a-92df23f8")
enum DecisionAC026TheGuestEmitsAFrameOnly92DF23F8 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The guest emits a frame only for a planned case it implements, in plan order, and ends `incomplete` whenever a planned key got no frame; an unexpected trap inside a case ends that case as `fail` with the trap registers as its capture.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Safest first: a key without a case must be NOT VERIFIED, never a synthesized pass or a blanket fail that hides which obligation is unmet.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2230, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
