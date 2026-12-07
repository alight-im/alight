import DocKit

/// DocKit conversion of `FZ-043` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "FZ-043 — The net-filter-chain target treats hook-token attachment as a state machine under a hostile operation script.", path: "tarwin/decisions/fz/fz-043-the-net-filter-chain-target-treats-hook-token-743c7093")
enum DecisionFZ043TheNetFilterChainTargetTreats743C7093 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The `net-filter-chain` target treats hook-token attachment as a state machine under a hostile operation script. Inputs are attach/detach operations for ingress or egress carrying either raw 64-bit tokens or shaped dense tokens, including reuse of currently live tokens, zero, cross-direction duplicates, missing identities and enough unique attachments to cross the owner-fixed bound. An independent oracle predicts every acceptance and both directional counts, then drains live identities in attachment order to prove no hidden state survives the generation.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Sections 21.3 and 27.3 make attachment order and generation lifetime part of the packet-filter contract, but do not expose the token lattice as a user syscall. The harness therefore exercises the worker composition interface directly while keeping authority decisions in tarwin-probe, exactly as the implementation boundary specifies. Scripts are capped at twice the attachment bound plus two operations because that is exactly enough to fill the bound, attempt one further attachment, drain every live hook and test one repeated detach; token values remain full-width hostile input in raw mode. Tests `NetFilterChainFuzzTests`; target `tarwin-fuzz --target net-filter-chain`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2891, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
