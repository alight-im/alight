import DocKit

/// DocKit conversion of `AC-010` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AC-010 — Capture SHA-256 digests are produced by the platform's standard shasum on macOS or…", path: "tarwin/decisions/ac/ac-010-capture-sha-256-digests-are-produced-by-the-0b9b210d")
enum DecisionAC010CaptureSha256DigestsAreProduced0B9B210D {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Capture SHA-256 digests are produced by the platform's standard `shasum` on macOS or `sha256sum` elsewhere, discovered as an executable through the controller's `PATH` and invoked directly with a minimal environment. No fixed `/usr/bin` or other machine layout is part of the harness; absence of the tool makes the collection unverifiable rather than silently skipping integrity sealing.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The receipt format needs a portable digest implementation, but hard-coding one machine's tool location would make the controller machine-specific and could pick a different binary than the lab audited. `PATH` discovery keeps the operator-visible tool contract portable while direct exec preserves the no-shell rule.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 489, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
