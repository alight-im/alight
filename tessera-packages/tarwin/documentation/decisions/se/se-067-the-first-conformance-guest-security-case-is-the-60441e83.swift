import DocKit

/// DocKit conversion of `SE-067` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "SE-067 — The first conformance-guest Security case is the capability-only access predicate, run…", path: "tarwin/decisions/se/se-067-the-first-conformance-guest-security-case-is-the-60441e83")
enum DecisionSE067TheFirstConformanceGuestSecurityCase60441E83 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The first conformance-guest Security case is the capability-only access predicate, run as data-independent kernel admission logic on each machine. Its capture uses the strict `tarwin-security-health` form and records completion separately from the individual observations.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 34.1 requires the Security suite on target, but the hardware attack cases need the separate paged probe machine; the capability-only rule of section 25.1/25.9 is architecture-independent and can be judged in the existing guest without simulating handles. Keeping the case to the real predicate avoids a transcript-only proof while making clear that it is not evidence of user-page or control-flow enforcement. Conformance guest `security.capability-only`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 261, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
