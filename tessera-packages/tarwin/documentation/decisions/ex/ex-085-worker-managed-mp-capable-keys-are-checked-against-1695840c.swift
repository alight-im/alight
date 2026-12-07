import DocKit

/// DocKit conversion of `EX-085` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "EX-085 — Worker-managed MP_CAPABLE keys are checked against every live session, nonterminal…", path: "tarwin/decisions/ex/ex-085-worker-managed-mp-capable-keys-are-checked-against-1695840c")
enum DecisionEX085WorkerManagedMpCapableKeysAre1695840C {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Worker-managed MP_CAPABLE keys are checked against every live session, nonterminal multipath connection and half-open listener negotiation before use. The generator may redraw at most 16 times; if no unique token results, the endpoint falls back to ordinary TCP by omitting MP_CAPABLE. This applies to passive SYN/ACK keys and to generated or explicit active-open keys. Listener input receives a pre-mutation token snapshot so collision checking never re-enters the listener being mutated.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        RFC 8684 section 3.1 requires keys to be unique across current connections, recommends checking token collisions and generating a new key, and requires regular-TCP fallback when no alternative key can be generated. A finite draw budget prevents a broken entropy source from suspending the serialized networking input path; ordinary TCP fallback is safer than sending a colliding key.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 777, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
