import DocKit

/// DocKit conversion of `OB-099` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "OB-099 — UserTraceThreadRing is the producing composition boundary of a canonical user trace…", path: "tarwin/decisions/ob/ob-099-usertracethreadring-is-the-producing-composition-boundary-4ac4436b")
enum DecisionOB099UsertracethreadringIsTheProducingCompositionBoundary4AC4436B {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `UserTraceThreadRing` is the producing composition boundary of a canonical user trace ring: after the kernel has created and mapped the ring's Memory object, the thread runtime or LibTessera composition initializes one value over the region and writes every event through it. The value binds the validated per-thread producer to the same region's tail load, slot-byte stores and release head publication, and it increments the shared header's dropped-event count exactly when an enabled valid event is refused for fullness. It owns no allocation, performs no system call and does not decide how the region is created, mapped or associated with the thread; those remain kernel composition operations.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        OB-091 defined the canonical shared-memory form and `UserTraceProducer` defined the no-syscall write policy, but every composition otherwise had to repeat the closure wiring and remember to mirror a full write into the shared dropped count. Repeating that wiring is not an interface detail: a forgotten count or mismatched tail/publish operation is invisible in a single-threaded write test yet corrupts the service's evidence. One small composition value is therefore the kernel trace package's contract boundary while leaving thread creation and mapping to the packages that own them. The behavioral test writes, drains, fills and reuses a canonical region, proves wrong-thread and disabled events do no work, and proves exactly one shared drop is counted per refused event; the scale benchmark measures the composed write on 64-record and 65,536-record rings after 20,000 records of history.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2903, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
