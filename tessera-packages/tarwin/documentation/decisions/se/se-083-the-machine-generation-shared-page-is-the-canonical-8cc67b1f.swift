import DocKit

/// DocKit conversion of `SE-083` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "SE-083 — The machine generation shared page is the canonical four-word atomic publication of…", path: "tarwin/decisions/se/se-083-the-machine-generation-shared-page-is-the-canonical-8cc67b1f")
enum DecisionSE083TheMachineGenerationSharedPageIs8CC67B1F {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The machine generation shared page is the canonical four-word atomic publication of `tarwin-security/random/Sources/TarwinRandomCore/GenerationPage.swift`: sequence, version header, generation-low and generation-high, all 64-bit words at the start of one naturally aligned 4 KiB or 16 KiB page. The sequence is zero before first publication, odd while one replacement is open, and even and nonzero exactly when header and generation words are complete; publication exhaustion never wraps or admits one more replacement. Both generation words zero are physical hardware, while every other pair is the generation identity without provenance because the process needs only identity equality with the seed returned by the private Random.fill trap. Restore uses separate invalidate and publish operations so the whole window before fresh entropy exists has no answer; readers use one bounded coherent read and answer nothing for malformed versions, open replacement or persistent interference.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 10.4 row Random (TW-042) requires a read-only machine-generation page checked by every process before a draw, while section 31 requires restored virtual machines to produce no output until fresh entropy is mixed, but neither fixes the page's atomic publication state machine or the bounded failure behavior. Without ordered multiword publication a user thread can accept a torn mixture of two generations and keep a stream a restored snapshot also possesses; an unbounded reader can also be turned into a user-mode spin by interference. Tests: `GenerationPageTests`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 171, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
