import DocKit

/// DocKit conversion of `SY-033` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "SY-033 — LockOrderDepth.auditHeldDepths is the live-depth half of lock-order depth validation…", path: "tarwin/decisions/sy/sy-033-lockorderdepth-audithelddepths-is-the-live-depth-half-of-55d6ad27")
enum DecisionSY033LockorderdepthAudithelddepthsIsTheLiveDepth55D6AD27 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `LockOrderDepth.auditHeldDepths` is the live-depth half of lock-order depth validation, but only at a stopped debug checkpoint: it scans every context's current held depth in caller storage, reports the first deepest context, the number of full stacks and the total held count, and never scans the class matrix. It is not a concurrent sampler because `LockOrderValidator` deliberately keeps held stacks as unowned per-context storage.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §15.1 requires debug lock-order validation, but graph depth alone cannot say whether any context is about to hit the acquisition stack's `.depthExceeded` edge. A panic or joined-test checkpoint is the one moment the validator's lock-free per-context stacks can be read without introducing a lock or a data race; making that boundary explicit is safer than pretending the diagnostic is a hot-path concurrent snapshot.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 3002, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
