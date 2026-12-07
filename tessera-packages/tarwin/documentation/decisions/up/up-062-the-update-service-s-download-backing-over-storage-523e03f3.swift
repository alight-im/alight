import DocKit

/// DocKit conversion of `UP-062` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "UP-062 — The update service's download backing over storage is FileTrainDownloadBacking in the…", path: "tarwin/decisions/up/up-062-the-update-service-s-download-backing-over-storage-523e03f3")
enum DecisionUP062TheUpdateServiceSDownloadBacking523E03F3 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The update service's download backing over storage is `FileTrainDownloadBacking` in the user-space module `TarwinUpdateFiles`: one already open LibTessera File handle, one completion port private to the backing, and one operation at a time. Every asynchronous file operation is submitted with a fresh key and the call waits for exactly that successful I/O completion before answering, so the caller's buffer list and bytes remain in place for the kernel operation as LibTessera requires without a copying or buffering layer. Reads and writes are exact: zero bytes is exact, but a nonzero short transfer, a synchronous refusal, a completion error, a wrong key or kind, a split completion or a bad transfer count is false and leaves the structured cause in `lastError`. `flush` is `File.sync` with `.all`, because a journal acknowledgement covers metadata as well as data. Construction consumes the file handle; `close` closes it and the private port, is idempotent, and runs at deinitialization. The adapter deliberately does not create, truncate, resize or place the file: those are policy of the update service that owns the data volume, while the backing supplies the exact positional I/O the journal format assumes. The type is a class because copying a value that owned the same kernel handles could close them twice; copies of the reference share one backing instead. Measured: `file train download backing write, read and flush` at 64-byte and 16-KiB operations in `tarwin-update-bench`. Tests: `FileDownloadBackingTests`.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        UP-054 defined the journal against byte storage but left that storage with conformers only in tests and the benchmark, while §29.1 makes the service keep a resumable download on its data volume. LibTessera file operations are asynchronous, but `TrainDownloadBacking` is synchronous and its callers already hold buffers across the call; waiting inside the adapter is what makes that borrowing correct without copying megabytes of train data. A private port and fresh keys keep unrelated completions from being consumed or misread, and reference ownership prevents double-close of kernel handles.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2146, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
