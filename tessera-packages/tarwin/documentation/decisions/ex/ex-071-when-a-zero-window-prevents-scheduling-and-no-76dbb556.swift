import DocKit

/// DocKit conversion of `EX-071` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "EX-071 — When a zero window prevents scheduling and no TCP flight already probes it, the session…", path: "tarwin/decisions/ex/ex-071-when-a-zero-window-prevents-scheduling-and-no-76dbb556")
enum DecisionEX071WhenAZeroWindowPreventsScheduling76DBB556 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        When a zero window prevents scheduling and no TCP flight already probes it, the session assigns one byte to that subflow's persist queue. The initial MP_CAPABLE mapping remains reserved for the first subflow until that byte is actually published. While persist is active, only its deadline drives retransmission; the ordinary flight and loss-probe deadlines resume when the window opens.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        RFC 9293 requires zero-window probing when data is pending. A one-byte mapping preserves exact DSS accounting without admitting repeated new bytes into a closed window, and a dormant retransmission deadline must not cause a busy loop while the persist timer owns probing.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 763, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
