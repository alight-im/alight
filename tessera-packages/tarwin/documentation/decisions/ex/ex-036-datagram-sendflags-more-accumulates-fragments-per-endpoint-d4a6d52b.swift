import DocKit

/// DocKit conversion of `EX-036` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "EX-036 — Datagram SendFlags.More accumulates fragments per endpoint into one datagram.", path: "tarwin/decisions/ex/ex-036-datagram-sendflags-more-accumulates-fragments-per-endpoint-d4a6d52b")
enum DecisionEX036DatagramSendflagsMoreAccumulatesFragmentsPerD4A6D52B {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Datagram SendFlags.More accumulates fragments per endpoint into one datagram. The first fragment fixes the destination; a different destination or cumulative overflow rejects without mutating the accumulation, and the first fragment without More emits the combined payload. A corked send completion acknowledges accepted fragment bytes, not wire emission. Close drops unemitted corked bytes. In sendMany, the call-wide More flag processes records in order under the same one-destination rule; a failed first record completes with its error, while a later failure ends an already accepted prefix.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §15.2 names More as cork but does not define datagram boundaries, destination changes, overflow or close lifecycle. Socket cork semantics supply the single-datagram meaning; rejection is safer than silently splitting one caller-declared packet.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 718, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
