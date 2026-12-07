import DocKit

/// DocKit conversion of `EX-150` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "EX-150 — What a wait lends its owner is the waiter's class. tarwin-syscall/wait-donation…", path: "tarwin/decisions/ex/ex-150-what-a-wait-lends-its-owner-is-the-2d866e00")
enum DecisionEX150WhatAWaitLendsItsOwner2D866E00 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        What a wait lends its owner is the waiter's class. `tarwin-syscall/wait-donation` (`TarwinWaitDonation`) holds the kernel's one `WaitPropagation` graph behind a spin lock (class 23, inside a wait table's bucket lock, outside the scheduler's) and `WaitDonation.apply(_:thread:scheduler:)` turns each `AddressChange` a `CallMachine.schedule` receives into the graph's edge: `.block` with an owner begins one, `.ready` ends it, `.move` ends the one to the owner of the word left and begins one to the owner the target names. Every thread whose inherited class changed, down the chain of owners that themselves wait, is given to `DonationScheduler.lend` (`SchedulerHeart.propagateQoS` on its CPU), with nil when nothing above its own class reaches it. `begin`, `end` and `classChanged` serve the kernel mutex, the port and a synchronous call through the same graph, so a loan crosses waits of different kinds. A deadline thread's reservation is not lent through a wait: it lends the interactive class, and a deadline owner is lent nothing. A thread that no longer exists is carried at the lowest class so that a loan passing through it still reaches the owners beyond. A wait with no owner (a 64-bit word, an object wait, a sleep) takes no lock of the join.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 15.2 says the waiter's scheduling context is propagated and section 12.5 lists more in a context than the class; the scheduler's graph carries classes ("deadline donation uses the synchronous-IPC scheduling context instead") and a reservation lent to an arbitrary lock owner would let any thread that holds a word run on admitted realtime budget, which section 12.5 gives only to the server of a synchronous call. The join is its own package because neither `tarwin-sync` nor the call providers depend on the scheduler. The thread a wait slot belongs to is kept beside the graph, written when the wait blocks under its bucket lock, because `.move` and `.ready` name a ticket and may be delivered on another thread.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 940, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
