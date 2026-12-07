import DocKit

/// DocKit conversion of `HK-003` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "HK-003 — Hosted footprint-limit enforcement happens when exact hosted-space footprint is…", path: "tarwin/decisions/hk/hk-003-hosted-footprint-limit-enforcement-happens-when-exact-f9833dd6")
enum DecisionHK003HostedFootprintLimitEnforcementHappensWhenF9833DD6 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Hosted footprint-limit enforcement happens when exact hosted-space footprint is synchronized into job accounting. A failed increase above the effective non-system-critical limit produces a `FootprintLimit` jetsam event and termination through the same kernel handler as pressure jetsam. A failed increase below that limit is not jetsam evidence: it means parent-job accounting cannot represent memory that already exists, so the hosted kernel fails closed instead of silently losing the charge. Equality to the limit is allowed.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §13.10.4 makes exceeding an application footprint limit a termination event, while §13.13 makes exact charged footprint the jetsam input. Dropping a failed `resizeFootprint` result either ignored mandatory termination or made job usage permanently false; preflight quota denial remains a syscall failure because the excess never comes into existence.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 863, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
