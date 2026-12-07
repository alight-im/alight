import DocKit

/// DocKit conversion of `AC-047` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AC-047 — Each native Storage conformance case (storage.power-cut, storage.encryption…", path: "tarwin/decisions/ac/ac-047-each-native-storage-conformance-case-storage-power-cut-d56341e0")
enum DecisionAC047EachNativeStorageConformanceCaseStorageD56341E0 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Each native Storage conformance case (`storage.power-cut`, `storage.encryption`, `storage.qos`) uses the same strict collection-bound behavior-health shape as the other finite on-target suites: header `tarwin-storage-health` v1, the binding rows, exactly one `storage-behavior` row naming `crash-consistency-power-cut`, `encryption-paths` or `io-qos`, the exact terminator, then raw observations. The row certifies whether the case's finite observation sequence completed and whether every observation held, with `completed-failed` and `failed-incomplete` failing and `incomplete` or malformed structure unverifiable. The guest buffers raw observations so transcript text can never be mistaken for a health row.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin section 34.1 defines the Storage behaviors but not a laboratory encoding for whether a long finite sequence completed rather than stopped after an early failure. Binding one machine-readable completion row to the fresh collection, architecture and build prevents a partial transcript or a result row from substituting for execution of the required behavior, without adding performance or hardware thresholds the specification does not state.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2922, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
