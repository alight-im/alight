import DocKit

/// DocKit conversion of `PW-127` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PW-127 — The conformance guest gains power.connected-standby: 200 connected-standby cycles over…", path: "tarwin/decisions/pw/pw-127-the-conformance-guest-gains-power-connected-standby-200-41efcde6")
enum DecisionPW127TheConformanceGuestGainsPowerConnected41EFCDE6 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The conformance guest gains `power.connected-standby`: 200 connected-standby cycles over the same machine `SuspendPlatform` as the endurance case, admitted only with a live periodic maintenance wake. The strict capture is one `tarwin-power-health` record whose `power-behavior` row is `connected-standby`; raw observations follow its terminator. The trace must show deep-idle re-entry after each maintenance wake, one final exit to Running, standby idle residency covering every planned interval, and one counted maintenance wake per cycle. The same health envelope now wraps `power.wake` as `wake-sources` and `power.thermal` as `thermal-policy`.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 34.1 names the Power suite without a laboratory encoding for connected standby, and section 26.1 defines it as one state spanning periodic maintenance wake-ups. Two hundred cycles exercise every transition and accounting rule without duplicating the 10,000-cycle endurance measurement of `power.10000-cycles`. Writing the health row only after the body returns preserves the difference between a wrong observation and a case that stopped early; the existing wake and thermal cases had the same finite-shape requirement, so they share the one envelope rather than carrying three spellings.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2987, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
