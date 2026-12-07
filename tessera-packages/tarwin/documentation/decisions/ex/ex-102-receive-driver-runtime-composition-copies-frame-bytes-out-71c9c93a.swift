import DocKit

/// DocKit conversion of `EX-102` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "EX-102 — Receive driver-runtime composition copies frame bytes out of a statically partitioned…", path: "tarwin/decisions/ex/ex-102-receive-driver-runtime-composition-copies-frame-bytes-out-71c9c93a")
enum DecisionEX102ReceiveDriverRuntimeCompositionCopiesFrame71C9C93A {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Receive driver-runtime composition copies frame bytes out of a statically partitioned DMA pool rather than handing pinned memory to the worker: each hardware queue owns a fixed slice of the pool, completed buffers are reposted automatically after delivery, and a synchronization failure retains the validated completion for retry without re-receiving it. Pin tokens are pool-slot identities, never device IOVAs.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §21.4 does not fix how ring delivery reaches the worker loop. Copying is the only correct first composition: the pool slot must be reusable immediately, and endpoint delivery itself copies into registered receives, so a zero-copy handoff would save nothing while coupling buffer lifetime to endpoint behavior. Static partition keeps one queue’s traffic from starving another’s buffers; re-receive rejection in the bridge means the retry path must remember validated completions, which only the composition layer spanning both calls can do.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 892, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
