import DocKit

/// DocKit conversion of `IP-100` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "IP-100 — A synchronous IPC operation that may park or donate its scheduling context prepares its…", path: "tarwin/decisions/ip/ip-100-a-synchronous-ipc-operation-that-may-park-or-1153cba5")
enum DecisionIP100ASynchronousIpcOperationThatMay1153CBA5 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A synchronous IPC operation that may park or donate its scheduling context prepares its eligible outbound §16.1 capture through `largeMessageWithPrecapture` before the operation, with the prepared token consumed exactly once by the first matching capture and released after the operation if no send consumed it. The prepared transfer value is operation-scoped even when the context copies it: copies share the frame-owned consumption state for exactly that operation, while the persistent context keeps only the base transfer owner written back afterward.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 16.4 service calls can park or direct-switch inside one public operation, so the whole operation cannot run under the memory manager's sleeping mutex. Capture is the outbound memory operation that can revoke translations, allocate backing and copy fallback bytes; doing it beforehand preserves the memory-before-IPC lock order without holding that mutex across the wait. A capture can be wasted when a rechecked queue is full or authorization fails, but correctness requires capture before the final atomic queue commit because the queue state can change after any precheck. Reads and releases of already queued messages remain separate serialized pieces for the service implementation to phase. Tests: `TarwinIPCLargeTests` exact-once consumption, copy-shared consumption, unused-capture release and ineligibility behavior.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 3024, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
