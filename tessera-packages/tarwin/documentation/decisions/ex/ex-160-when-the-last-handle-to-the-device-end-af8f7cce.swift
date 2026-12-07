import DocKit

/// DocKit conversion of `EX-160` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "EX-160 — When the last handle to the device end closes, the client end raises ERROR, every…", path: "tarwin/decisions/ex/ex-160-when-the-last-handle-to-the-device-end-af8f7cce")
enum DecisionEX160WhenTheLastHandleToTheAF8F7CCE {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        When the last handle to the device end closes, the client end raises `ERROR`, every pending completion finishes with `DeviceLost`, `StreamInfo.state` reads Error and every client call answers `DeviceLost`. When the client end closes, the device end raises `ERROR`, the client's pending completions finish with `Cancelled`, and the device's calls answer `PeerClosed`. The record and the stream's references to its ring's Memory objects are released after both ends are gone and a grace period has passed (`KernelStreamSpace.reclaim`). Client signals: `WRITABLE` while a slot is in the client's hands, `READABLE` while a returned slot has not been enqueued again, `OVERRUN`, `ERROR`. Device signals: `READABLE` while `Stream.next` has something, `WRITABLE` while it holds a slot, `ERROR`.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 19.6 step 5 completes pending operations when the device has gone and LibTessera names `DeviceLost` for every stream call; the device end's last handle closing is how the kernel learns that the producer is gone for good, as opposed to restarting. The signals are what each end needs in order to wait instead of polling.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 950, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
