import DocKit

/// DocKit conversion of `ST-046` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "ST-046 — The hook sites for §27.3 block and file events are an events argument on the calls…", path: "tarwin/decisions/st/st-046-the-hook-sites-for-27-3-block-and-9d8e50e6")
enum DecisionST046TheHookSitesFor2739D8E50E6 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The hook sites for §27.3 block and file events are an `events` argument on the calls where the event becomes true. `BlockQueue.publish` and `PortBlockQueue.publish` report `BlockEvent.request` once the record is in the driver's ring (a replay is reported again, marked as one); `BlockQueue.finish` and `PortBlockQueue.receive` report `BlockEvent.completion` once a reply for an issued request of the current epoch is accepted. `FsRingSession.submit` reports `FsEvent.request` once the record is in the file-system server's ring and `FsRingSession.poll` reports `FsEvent.completion` once the reply is accepted and the request's grants are revoked. Refused publications, stale or forged replies and completions still awaiting revocation report nothing. `TrfsBlockLink.observe` carries the block events of a kernel volume to the device owner. The default observes nothing.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §27.3 lists "Block and file events: requests and completions" as a hook type but does not say where the block layer and the file-system boundary hand them over. `tarwin-probe` depends on `tarwin-object`, `tarwin-security` and `tarwin-syscall`; the storage packages stay free of that dependency, as `tarwin-sched` does (TS-100), and the kernel composition forwards each event to the device's or volume's `ProbeHookPoint` through `ProbeContext.block` / `ProbeContext.file`, whose fields the events carry. Reporting at acceptance, not at arrival, keeps a faulty driver or server from fabricating events.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1653, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
