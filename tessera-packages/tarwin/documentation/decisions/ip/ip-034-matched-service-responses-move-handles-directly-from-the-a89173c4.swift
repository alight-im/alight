import DocKit

/// DocKit conversion of `IP-034` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "IP-034 — Matched service responses move handles directly from the replying process to the…", path: "tarwin/decisions/ip/ip-034-matched-service-responses-move-handles-directly-from-the-a89173c4")
enum DecisionIP034MatchedServiceResponsesMoveHandlesDirectlyA89173C4 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Matched service responses move handles directly from the replying process to the original caller rather than passing through FIFO channel grant storage. Once the response handle list validates, the handles leave the server even when the caller response array is too small, the destination table is full, or the reply is a service error; undeliverable grants are dropped exactly once. A nonzero completion error never installs result handles.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 16.1 makes validated write handles leave the sender even when the write fails, while section 5.2 says a nonzero completion error adds no result object. Since a matched asynchronous reply is consumed before entering the channel FIFO, direct move-or-drop behavior is the only way to preserve both ownership rules without kernel buffering or leaving sent handles with the server.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1411, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
