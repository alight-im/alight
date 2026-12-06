import DocKit

/// Conceptual documentation for job kill, terminal standing, the user-return
/// execution gate and exact-once job death publication.
@DocPage(title: "Job termination lifecycle", path: "tarwin/task/job-termination-lifecycle")
enum JobTerminationLifecycleGuide {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        `Job.kill` is a tree transition, not a request to scan for victims after the fact. `JobTable` records an irreversible kill bit on the target job, and terminal standing is inherited by every descendant. Because terminal jobs admit no new processes, threads, handles or realtime reservations, the first effective kill transition is also the only subtree condemnation sweep. Repeating the kill or killing a descendant beneath an already terminal ancestor cannot manufacture additional process deaths.
        """#)

        DocText("Terminal standing and admission").docHeading(1).tocID("terminal-standing-and-admission")

        DocText(#"""
        Terminal standing is separate from frozen standing. Freeze is reversible policy and may be latent beneath a frozen ancestor; kill is permanent. `isTerminal` and `terminalAncestor` walk only the live ancestry and report exact kill-bit evidence. `createJob`, `addProcess`, per-process thread admission, handle admission and new realtime acquisition all fail closed beneath terminal standing. Accounting for memory and CPU already consumed by condemned threads remains exact so teardown does not corrupt the job counters while members run to their safe points.
        """#)

        DocText(#"""
        The kill transition distinguishes `changed`, `latent`, `unchanged` and `missing`. Only `changed` invokes the caller's per-job condemnation closure once for every live job in the newly terminal subtree. The job table does not own process objects, so it does not pretend to know their identities; the closure is the exact composition boundary at which the process owner applies `.jobKilled` to the members it tracks. The closure is invoked in the same serialized tree mutation after terminal standing is already visible, which prevents a racing admission or user return from treating the job as runnable.
        """#)

        DocText("Kill on close").docHeading(1).tocID("kill-on-close")

        DocText(#"""
        Kill-on-close uses the same terminal machinery as explicit `Job.kill`; it is not a weaker advisory close result. When the final handle of a protected job closes, the close mutation installs the irreversible kill bit before returning `.killProcesses`. The same serialized edge runs the exactly-once subtree condemnation callback, closes later process, thread, handle and realtime admission, and makes vacant terminal jobs eligible for death publication. A close that leaves another handle open changes no terminal state. Separating the bit from the close would leave an observable window in which the job had no handles but still admitted or resumed work, so there is no close-first/kill-later representation.
        """#)

        DocText("User-return execution gate").docHeading(1).tocID("user-return-execution-gate")

        DocText(#"""
        A thread already inside the kernel when its job is killed must not execute one more user instruction before process termination reaches it. `JobFreezeController.returnToUser` therefore evaluates terminal standing before freeze standing. A runnable thread in a terminal job commits to `stoppedAtTerminalUserReturn` and receives the same scheduler stop installation as a freeze stop, but it is deliberately not linked into any thaw release index. Thaw is reversible freeze policy and can never resurrect a terminal stop.
        """#)

        DocText(#"""
        The execution composition treats both freeze-stopped and terminal-stopped locations as architecture-approved safe-point evidence. Direct thread kill and process termination end such a member in the same serialized edge and erase its thread registration there. Freeze location and terminal location never become death claimants: the process termination cause remains the first explicit exit, kill, crash, job-kill or jetsam claimant.
        """#)

        DocText("Exact-once job death").docHeading(1).tocID("exact-once-job-death")

        DocText(#"""
        A terminal job whose subtree population is zero can never gain a process again, so its Dead or TERMINATED transition is due. The table queues that transition in an intrusive FIFO rather than publishing through an optional side channel. Empty jobs enter the queue during the kill sweep; populated jobs enter when the final process detachment reaches their ancestry, nearest job first. Each fixed slot carries pending and published bits, making the transition exactly once without allocation or tombstone scans.
        """#)

        DocText(#"""
        `drainDeadJobPublications` consumes a bounded prefix of the FIFO. A job record cannot be removed or recycled while its death transition is pending, mirroring the process lifecycle rule that fixed identity storage cannot be reused beneath an in-flight publication. Draining with a no-op observer is an explicit choice to consume the transition; merely removing process population never silently loses it. `JobInfo.state` is derived from the same terminal and population truth rather than from the drain's progress: a terminal job with population is killing, and it becomes dead exactly when recursive population reaches zero even while the publication or empty child-job retirement is still catching up.
        """#)

        DocText("Scale boundary").docHeading(1).tocID("scale-boundary")

        DocText(#"""
        Killing a subtree necessarily costs the live jobs whose process memberships must be condemned; it never scans spare table capacity or unrelated jobs. Death detection after a process removal walks only that process's ancestry, using one pass to find the highest killed ancestor and one pass to queue the affected chain. Publication drain is constant work per dead job and bounded by the caller. The scale benchmark condemns and drains ten independent 128-job chains while spare capacity remains untouched.
        """#)
    }
}
