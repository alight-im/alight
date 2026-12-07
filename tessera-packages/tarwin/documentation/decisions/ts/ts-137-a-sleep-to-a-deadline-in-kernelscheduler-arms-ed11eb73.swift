import DocKit

/// DocKit conversion of `TS-137` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TS-137 — A sleep to a deadline in KernelScheduler arms a timer on the processor the thread…", path: "tarwin/decisions/ts/ts-137-a-sleep-to-a-deadline-in-kernelscheduler-arms-ed11eb73")
enum DecisionTS137ASleepToADeadlineInED11EB73 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A sleep to a deadline in `KernelScheduler` arms a timer on the processor the thread sleeps on and records its key in the thread's scheduler record. When the timer fires the thread is woken wherever placement puts it; when something else wakes it first, the thread itself, running again, cancels its timer on the processor that holds it (`KernelSleepEnd.woken`). A cancelled timer on another processor does not get an interrupt: that processor's timer is reprogrammed at its next scheduler operation, and a wake it takes for nothing meanwhile finds no expiry. `sleep(until:)` without a tolerance takes the slack of the caller's effective scheduling class at that moment, inheritance included (`timerTolerance(forSchedulingClass:)`); `sleep(until:tolerance:)` takes the stated one. A full timer queue refuses the sleep; the thread does not sleep without a timer.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 17.2 rule 2 says slack "defaults by QoS class" without saying which waits take the default (audit open question 19): a default applies where the caller states nothing, and the class that matters is the one the thread runs at when it goes to sleep. Having the sleeper cancel keeps wake free of timer work and of any search: the key is in the thread's record, so cancelling is constant time, and a stale key is refused by the queue's generation check. Sending an interrupt to reprogram another processor's timer would cost the wake it is meant to save.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2474, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
