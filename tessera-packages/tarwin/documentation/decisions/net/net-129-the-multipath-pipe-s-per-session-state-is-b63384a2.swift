import DocKit

/// DocKit conversion of `NET-129` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "NET-129 — The multipath pipe's per-session state is fixed owner memory.", path: "tarwin/decisions/net/net-129-the-multipath-pipe-s-per-session-state-is-b63384a2")
enum DecisionNET129TheMultipathPipeSPerSessionB63384A2 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The multipath pipe's per-session state is fixed owner memory. `MpPipe` freezes the growing creation/test `MpSession` into `MpPipeSession` over `MpSessionTable` words: keys, role, checksum decision, nonce draws, withdrawal history and the subflow/target/observed/advertised records are fixed at pipe creation, with four records for every subflow the integrity registry can admit. `MpPipeSessionStore` is the intermediate hosted owner; capacity exhaustion is exact refusal evidence rather than lazy growth, while array-shaped queries remain only a hosted reading surface over the same words.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        NET-122 through NET-128 converted the pipe's data and control planes, but a growing session object still let wire-driven joins and address history allocate behind the fixed-memory contract. Freezing at session birth preserves the wire state exactly while making every later admission memory geometry; a session that cannot fit never becomes a pipe. Tests: `MpSessionTable` behavior, pipe integration and allocation-free compilation for the three kernel targets.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 7, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
