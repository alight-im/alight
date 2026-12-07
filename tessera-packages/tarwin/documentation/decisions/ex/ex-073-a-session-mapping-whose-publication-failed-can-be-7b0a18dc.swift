import DocKit

/// DocKit conversion of `EX-073` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "EX-073 — A session mapping whose publication failed can be shortened to the current writable…", path: "tarwin/decisions/ex/ex-073-a-session-mapping-whose-publication-failed-can-be-7b0a18dc")
enum DecisionEX073ASessionMappingWhosePublicationFailed7B0A18DC {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A session mapping whose publication failed can be shortened to the current writable allowance before retry; its unsent tail returns to the scheduling queue and any DATA_FIN remains on the tail. The subflow's unissued mapping is shortened with it. Session data reserves sufficient MTU space for its DSS option and drops optional SACK blocks when needed to carry that option.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        RFC 8684 binds a mapping once it is sent, not while egress rejects it. Reassigning only unpublished bytes preserves wire identity while making progress after window or PMTU decreases. TCP options consume packet space and must not make a mapped data segment exceed the path MTU or omit its DSS.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 765, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
