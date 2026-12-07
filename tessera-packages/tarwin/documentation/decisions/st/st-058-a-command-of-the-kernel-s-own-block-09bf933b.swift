import DocKit

/// DocKit conversion of `ST-058` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "ST-058 — A command of the kernel's own block client is queued at the class of the thread that issued it.", path: "tarwin/decisions/st/st-058-a-command-of-the-kernel-s-own-block-09bf933b")
enum DecisionST058ACommandOfTheKernelS09BF933B {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A command of the kernel's own block client is queued at the class of the thread that issued it. `IoQos(threadQos:ioCeiling:)` (`tarwin-block/Sources/TarwinBlock/Issuer.swift`) maps the six thread QoS numbers of the ABI (0 `Background` … 5 `Deadline`) one to one onto the I/O classes after lowering the thread's effective class to its job's `ioRank`, which is read on the same 0–5 scale (larger is more urgent; above 5 is 5). The device owner's `TrfsBlockLink.issuer()` reports that class for the running thread and `TrfsBlockIO` stamps it on every transfer and flush; where no thread exists the link's own class is used. `TrfsBlockChannel` (superseding the one-command rule of ST-043) holds a caller-pinned table of submissions, one 16-byte vector-list element each, found by command ID through a chained hash: `begin` grants and enqueues, `pump` accepts posted completions and publishes whatever the scheduler issues next for every submitter, `absorb` applies a restart (all unfinished commands regranted and replayed in acceptance order) or a removal (all end `removed`), `end` retires the spans; `run` is these around `link.wait`, which gives up the channel's serialization while the thread sleeps. A full table is `busy` and `run` waits; it is never an I/O error. The channel serves one hardware queue at a time.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §20.2 says "queued by the issuing thread's QoS" and §11.1 gives a job an "I/O ceiling: the highest I/O priority" without a scale for it or a rule for kernel I/O done on a thread's behalf. One scale for both avoids a second ordering that could disagree with thread QoS. With one command outstanding per device the scheduler had nothing to reorder, so a `UserInteractive` page-in could wait behind every queued `Background` write of another volume or of swap on the same device; with all submitters' commands in the scheduler the section's bypass, throttle and one-in-flight target apply to kernel I/O exactly as to port clients. The boosted (effective) class is used because under priority inheritance (§12.5) the work belongs to the waiter. Sleeping threads are woken through the link because the channel has no scheduler dependency (§36.1 keeps `trfs` free of one it does not need) and the device owner already owns the wait.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1665, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
