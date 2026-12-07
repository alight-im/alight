import DocKit

/// Conceptual documentation for graceful process-stop requests and the
/// completion watches behind LibTessera `Process.watchTermination`.
@DocPage(title: "Process stop-watch lifecycle", path: "tarwin/task/process-stop-watch-lifecycle")
enum ProcessStopWatchLifecycleGuide {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        A graceful stop request is process lifecycle state separate from every death claimant. `Process.kill`, job kill, jetsam and an unhandled crash terminate the process; a shutdown stop request instead asks a live process to leave through its normal entry point so its runtime can finish. The shutdown owner may impose a later deadline and kill the process, but that later death keeps its own first-claimant cause. The stop request itself never rewrites `ProcessInfo.terminationReason` and never fabricates an exit code.
        """#)

        DocText("Level state, not a missed event").docHeading(1).tocID("level-state-not-a-missed-event")

        DocText(#"""
        LibTessera says `Process.watchTermination` posts one completion when the process is asked to stop. `ProcessStopWatchTable` treats that request as level state rather than a lossy event. The first `askToStop` transition consumes every armed watch exactly once. Repeating the request is exact evidence but creates no more completions. A watch registered after the transition is not stored only to wait forever: registration returns `completeNow`, and the port-owning composition posts its one completion immediately through the same delivery edge.
        """#)

        DocText(#"""
        Process termination before a stop request withdraws armed watches without posting them. This is not a cancellation race or a dropped notification: the process was never asked to stop, so the semantic condition of the watch never became true. Once a stop request has fired no stored watches can remain for termination to withdraw, because the request consumed each registration exactly once whether its completion was accepted or its port had already become undeliverable.
        """#)

        DocText("Registration and cancellation identity").docHeading(1).tocID("registration-and-cancellation-identity")

        DocText(#"""
        A watch is the exact `(port, key)` pair supplied by the process. The port identity must be nonzero; the key is opaque and may be zero. At most one watch may be armed for the same pair because the pair is also the cancellation identity used by `Port.cancel`. Accepting duplicates would make one cancellation unable to name which registration it withdrew while adding no observable semantic beyond the one completion the pair can represent.
        """#)

        DocText(#"""
        User-visible `Port.cancel` before the stop request withdraws the armed registration and returns its exact port/key evidence; the port owner then delivers the operation's ordinary `Cancelled` completion. That completion is cancellation evidence, never a stop notification. Cancellation after the request finds no stored watch: the registration was already consumed by the one-shot notification edge. Silent owner teardown instead uses the exact-generation watch token, so slot reuse can never make teardown cancel a later occupant.
        """#)

        DocText("Exact-generation process ownership").docHeading(1).tocID("exact-generation-process-ownership")

        DocText(#"""
        Processes enter the table at lifecycle admission and leave at process termination. Both process and watch tokens carry fixed-slot generations. A stale token is invalid forever after retirement, even when the slot is reused, and a slot whose generation space is exhausted becomes a tombstone rather than revalidating ancient evidence. This mirrors process-death publication: fixed identity storage must never let deferred lifecycle work act on a later process or watch.
        """#)

        DocText("Scale boundary").docHeading(1).tocID("scale-boundary")

        DocText(#"""
        The table is caller-pinned fixed storage. Live processes occupy one mixed-priority treap keyed by process identity; live watches occupy a second treap keyed by `(port, key)` and a doubly linked fanout chain owned by their exact process. Lookup, admission, cancellation and retirement do not scan spare capacity or unrelated processes. A stop request necessarily costs one edge per completion it posts, and its fanout walk touches only the target process's registrations. The scale benchmark performs repeated indexed lookups across 1,024 processes and then consumes 66 target registrations while unrelated watches remain indexed and cancellable.
        """#)
    }
}
