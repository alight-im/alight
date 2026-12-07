import DocKit

/// DocKit conversion of `ST-086` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "ST-086 — tarwin/trfs/journal is a separate layer-5 package for the storage-protocol half of TRFS crash consistency.", path: "tarwin/decisions/st/st-086-tarwin-trfs-journal-is-a-separate-layer-5-adce590e")
enum DecisionST086TarwinTrfsJournalIsASeparateADCE590E {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `tarwin/trfs/journal` is a separate layer-5 package for the storage-protocol half of TRFS crash consistency. It treats the append-only transaction plus alternating anchors as TRFS v1's journal (the format has no separate write-ahead log): exact anchor codec/recovery, append-flush-durable-anchor publication, writer fencing, high-water committed-sector admission and deterministic power-cut injection. Namespace records, file data authentication and encryption remain in `trfs`; the journal verifies only the head through the caller's authenticated-read callback.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin section 20.3 sends TRFS to TRFS.md, whose Publication rules fix crash behavior but do not name a package boundary for conformance and kernel composition. Keeping the protocol half independent lets power-cut and committed-sector semantics be tested without depending on the whole namespace implementation, while the head callback prevents the journal from weakening record authentication or choosing media policy. Tests: `TRFSJournalTests` cover every publication boundary, torn anchors, uncertain durable writes, backward high-water marks, uncommitted-tail rewrite and reserved-extent lease admission; `TRFSJournalScaleBenchmarkTests` shows recovery reads exactly two anchors and admission does not scan history.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 259, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
