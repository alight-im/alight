import DocKit

/// DocKit conversion of `TS-025` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TS-025 — JobPolicy carries a realtimeLimitPpb cap on the total deadline-class reservation its…", path: "tarwin/decisions/ts/ts-025-jobpolicy-carries-a-realtimelimitppb-cap-on-the-total-4c7ff852")
enum DecisionTS025JobpolicyCarriesARealtimelimitppbCapOn4C7FF852 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        JobPolicy carries a realtimeLimitPpb cap on the total deadline-class reservation its processes may hold, in the same parts per billion of one core as reservationPpb. The cap is inherited as a ceiling: a child cannot exceed its parent, and realtimeLimitPpb(for:) reports the tightest cap along the ancestry for admission composition. The default is UInt64.max, which is a loose ceiling rather than a distinct unlimited mode.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §12.3 permits but does not require the cap and does not fix its unit or inheritance. Same-unit ppb keeps it directly composable with the admission arithmetic in canAdmit; ceiling inheritance matches the job policy model where children can only tighten; no upper bound is validated because a cluster-wide cap can legitimately exceed one core of utilization.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 835, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
