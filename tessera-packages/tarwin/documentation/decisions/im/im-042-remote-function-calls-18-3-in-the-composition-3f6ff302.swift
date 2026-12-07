import DocKit

/// DocKit conversion of `IM-042` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "IM-042 — Remote function calls (§18.3) in the composition: every processor that schedules owns…", path: "tarwin/decisions/im/im-042-remote-function-calls-18-3-in-the-composition-3f6ff302")
enum DecisionIM042RemoteFunctionCalls183In3F6FF302 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Remote function calls (§18.3) in the composition: every processor that schedules owns one kcore `KernelRemoteCallQueue`, drained by its remote-call interrupt (GIC SGI 1 on aarch64, IMSIC identity 2 on rv64), and one request is in flight in the machine at a time: a thread claims the sender's word, posts one call per other processor from that processor's own scheduling state, interrupts the processors whose queue was empty, runs the routine itself and returns when every call is idle again. A thread waiting to become the sender keeps its interrupts open, so it answers the sender in flight, and the sender opens its interrupts between polls of its calls, so a panicking processor's stop request and the timer still reach it. A processor is sent calls from the moment it sets its own "answers" word, with interrupts masked, after its interrupt interface is installed and before it has touched the heap's large range. A routine is a word of the composition (invalidate translations, and the probe's read), not an address; a word that names none, a call still pending when the sender posts, an interrupt that cannot be sent and a processor that has not run the routine within ten seconds are kernel faults, because the caller's request lives on its stack and a processor that keeps a withdrawn translation keeps freed memory reachable. On rv64 the large range's `KernelRangeCarrier` builds the fence request once and runs it on every hart through such a call, from the quarantine thread outside the heap's lock (MM-219); on aarch64 the port's broadcast `TLBI` needs none, and x64 runs one processor. The functions on the path (`bootRecord`, `currentProcessorIndex`, `schedulerFault`, the drain and its routines) state `@AnyContext`; the interrupt's handler states none, like the timer's and the reschedule's, because the trace rings it writes to state none. `boot-check.sh <arch> <dir> - shootdown` (variant `TARWIN_KERNEL_SHOOTDOWN_PROBE=1`, probe-only stage 9) reads an allocation above 64 KiB on every processor, frees it, waits two quarantine advances and has the other processors read it again; it passes only when that read panics and the next boot finds the record.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §18.3 names remote function calls and says rv64 without Svinval broadcast invalidates by IPI, and MM-219 leaves "every processor" to the composition's carrier; neither says how many requests may be in flight, when a starting processor joins, or what an unanswered call means. One sender keeps the per-processor call records out of every stack and makes two senders unable to wait on each other's queues while still serving them. Joining before the first touch of the large range means no earlier withdrawal can have left a translation on the processor. A routine word keeps a corrupted queue from choosing code. Failing closed on an unanswered call follows §14.4: the guard pages and freed payloads of the large range are a security boundary, and continuing would leave them readable on one processor.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2285, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
