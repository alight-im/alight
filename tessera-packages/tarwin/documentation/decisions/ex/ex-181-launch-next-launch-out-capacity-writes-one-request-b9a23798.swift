import DocKit

/// DocKit conversion of `EX-181` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "EX-181 — Launch.next(launch, out, capacity) writes one request: a 128-byte header (id, parent…", path: "tarwin/decisions/ex/ex-181-launch-next-launch-out-capacity-writes-one-request-b9a23798")
enum DecisionEX181LaunchNextLaunchOutCapacityWritesB9A23798 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `Launch.next(launch, out, capacity)` writes one request: a 128-byte header (id, parent process koid, parent job koid, flags and entry count, stack size, name length, 64 name bytes) and 16-byte entries {tag u32, rights mask u32, handle u64}. `capacity` must hold the largest request (128 + 259 × 16 bytes). It returns the bytes written, 0 when nothing waits. When the Launcher's table has no room for the handles the request stays first in the queue and the call fails with `TooManyHandles`; when the record cannot be written to `out` the handles are closed, the parent's launch completes with internal error 90 and the call fails with `InvalidArgument`. Requests are taken in submission order.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        A request that cannot be delivered must neither be lost nor leave handles in a table whose owner does not know their names.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 971, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
