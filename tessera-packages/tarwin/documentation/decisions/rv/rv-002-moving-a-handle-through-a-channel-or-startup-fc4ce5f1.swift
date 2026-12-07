import DocKit

/// DocKit conversion of `RV-002` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "RV-002 — Moving a handle through a channel or startup move withdraws the local name for future…", path: "tarwin/decisions/rv/rv-002-moving-a-handle-through-a-channel-or-startup-fc4ce5f1")
enum DecisionRV002MovingAHandleThroughAChannelFC4CE5F1 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Moving a handle through a channel or startup move withdraws the local name for future admissions but does not revoke operations already admitted through it. Such an operation keeps the process, completion port and key it was admitted with; destruction still revokes the whole object population. The race boundary is exact-name revalidation inside the object operation lock immediately before publication: if close invalidation won first admission fails, and if admission published first the close's propagation scan under the same lock finds it.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §9.1 and LibTessera §3.5 impose cancellation for destruction and close but do not define transfer or the admission/close race. Transfer is consumption of the local name rather than destruction of authority, so treating it as close would make moving a handle cancel work the object is still authorized to perform; ignoring the race would let an operation admitted concurrently with close escape revocation. Revalidation at publication linearizes the operation without a global handle-table lock or an unbounded revocation journal.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 3050, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
