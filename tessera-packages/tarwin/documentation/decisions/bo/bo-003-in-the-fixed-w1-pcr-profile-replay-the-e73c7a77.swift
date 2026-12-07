import DocKit

/// DocKit conversion of `BO-003` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "BO-003 — In the fixed W1 PCR profile, replay the complete copied log from zero; require one…", path: "tarwin/decisions/bo/bo-003-in-the-fixed-w1-pcr-profile-replay-the-e73c7a77")
enum DecisionBO003InTheFixedW1PcrProfileE73C7A77 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        In the fixed W1 PCR profile, replay the complete copied log from zero; require one archive event then one configuration event, refuse any other extending event in PCRs 8 or 9, any PCR 10 record, and a missing or duplicated successful-exit event. Compare only replayed values with one complete live TPM read.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Dedicated measurement banks cannot be distinguished from firmware use unless ambiguity fails closed.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 269, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
