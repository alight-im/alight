import DocKit

/// DocKit conversion of `UP-056` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "UP-056 — The update service's TrainConnection over the network is EndpointTrainConnection in the…", path: "tarwin/decisions/up/up-056-the-update-service-s-trainconnection-over-the-network-d1efd1d5")
enum DecisionUP056TheUpdateServiceSTrainconnectionOverD1EFD1D5 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The update service's `TrainConnection` over the network is `EndpointTrainConnection` in the user-space module `TarwinUpdateNet`: one LibTessera TCP endpoint to the server, one completion port private to the connection, and one operation at a time. Every asynchronous endpoint operation is submitted with a fresh key and the call waits for exactly that successful net completion before answering, so the caller's buffer list and bytes remain in place for the kernel operation as LibTessera requires without a copying or buffering layer; a short send is reported short for `HttpTrainSource` to continue, and a successful zero-length receive is the peer's finish. A different key or kind, a split completion, a bad transfer count, a synchronous call error or a completion error closes the exchange as nil/false and keeps the structured cause in `lastError`. `close` finishes both directions and closes the endpoint and port, is idempotent, and also runs at deinitialization; reopening takes fresh handles. The type is a class because copying a value that owned the same kernel handles could close them twice; copies of the reference share one connection instead. The secure-channel decision of UP-040 is unchanged: this is the stream beneath whatever channel the update service chooses, not a TLS implementation. Measured: `endpoint train connection send and receive` at 64-byte and 16-KiB messages and `endpoint train connection open and close` in `tarwin-update-bench`. Tests: `EndpointTrainConnectionTests`.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        UP-040 left `TrainConnection` with conformers only in tests and the benchmark, while §29.1 makes the update service download over the network. LibTessera endpoints are asynchronous, but the transport contract is synchronous and its callers already hold buffers across the call; waiting inside the adapter is what makes that borrowing correct without copying megabytes of train data. A private port and fresh keys keep unrelated completions from being consumed or misread, and reference ownership prevents double-close of kernel handles.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2086, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
