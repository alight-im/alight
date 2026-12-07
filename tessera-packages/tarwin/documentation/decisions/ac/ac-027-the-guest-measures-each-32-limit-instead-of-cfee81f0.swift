import DocKit

/// DocKit conversion of `AC-027` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AC-027 — The guest measures each §32 limit instead of asserting it: it drives the kernel…", path: "tarwin/decisions/ac/ac-027-the-guest-measures-each-32-limit-instead-of-cfee81f0")
enum DecisionAC027TheGuestMeasuresEach32LimitCFEE81F0 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The guest measures each §32 limit instead of asserting it: it drives the kernel mechanism that enforces the limit until refusal, reports the last accepted and first refused counts, and holds no expected number; the controller's sealed definitions hold the specified value and decide. The same mechanism is then driven by every processor of the machine at once (at least two), under one lock where the kernel object is single-owner, and the total, the refusal beyond it and the release are checked again.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        A guest that carries the expected constants proves nothing when one side drifts. §32 limits must hold under concurrent use, and the evidence format requires at least two actors.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2231, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
