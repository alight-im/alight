import DocKit

/// DocKit conversion of `AH-053` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AH-053 — Tarwin as a guest on the hosted machine (GuestPlatform.swift). installHypervisor…", path: "tarwin/decisions/ah/ah-053-tarwin-as-a-guest-on-the-hosted-machine-667182ae")
enum DecisionAH053TarwinAsAGuestOnThe667182AE {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Tarwin as a guest on the hosted machine (`GuestPlatform.swift`). `installHypervisor` (before any CPU is online) makes the machine a guest of a hypervisor with a signature of at most twelve printable bytes and the facilities it offers (clock, steal time, kick, yield); a machine never given one is bare metal and every paravirtual call on it reports absence. The hypervisor's side is `hypervisorPreempt`/`hypervisorSchedule` for one CPU and `pauseGuest`/`resumeGuest` for the machine. A preempted or paused CPU stops at its next delivery point (unmask, poll, the start or end of a wait), as interrupts do (AH-002), and executes no kernel code until scheduled; a reset ends any hold. Stolen time is guest time during which a CPU was preempted and runnable: a CPU preempted while it waits steals nothing until an interrupt, a kick or its comparator or wake alarm makes it runnable, from the moment that was due. Each CPU enables its steal record when it comes online; the total continues across offline periods. A whole-machine pause is not stolen time: guest time (the counter less every pause), the paravirtual clock and the watchdog stand still, the counter itself counts on, and each CPU sees the pause once through `acknowledgeGuestPause`. A kick is remembered until the target's `waitForKick` consumes it. A directed yield schedules a preempted target only when the hypervisor honours directed yields; otherwise it is counted and nothing more.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 23.7 requires hypervisor detection, the paravirtual clock, steal-time accounting and paravirtual spin and yield hints, and names no interface; the record formats are tarwin-hv's (HV-019). Scheduler and lock code that consumes them (a holder-preempted check before spinning, steal subtracted from run time, the watchdog not firing over a pause) can only be tested on the host if the host can take a CPU away at a chosen time and account for it deterministically, hence a manual-counter model with holds at delivery points. Idle time is not stolen because the hardware interfaces charge steal only to a runnable virtual CPU. A kick that is not remembered would be lost in the window between a waiter's last check and its wait.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2061, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
