import DocKit

/// Conceptual documentation for the once-only process termination contract:
/// the six death claimants, first-cause attribution and the ordered effect
/// sequence of section 11.5.
@DocPage(title: "Process termination contract", path: "tarwin/task/process-termination-contract")
enum ProcessTerminationContractGuide {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        Section 11.5 gives a process exactly six ways to die: its last thread exits, it calls `Process.exit`, it is killed through a `Process` or `Job` handle with Manage, it suffers an unhandled crash, its job is killed beneath it, or jetsam claims it. `ProcessTerminationContract` is the once-only owner of that edge. There is no priority order among the claimants because there cannot be one: exit, kill, crash, job kill and memory pressure genuinely race on a live machine, and the specification requires exactly one attributed death. Whichever cause is accepted first owns every termination effect; every later cause is refused before it can rewrite the attribution, the exit code or the resource accounting.
        """#)

        DocText("The claimant carries its evidence").docHeading(1).tocID("the-claimant-carries-its-evidence")

        DocText(#"""
        A claim is not a bare enumeration value. `Process.exit` carries the exact caller-supplied code; a crash carries the TIR runtime code or other fault code the crash report records; the final thread's voluntary exit carries that thread's own code. Kills and jetsam carry zero because no user exit path ran. The resource summary — handles to close, memory to release, observers to notify and the job whose accounting must be updated — is membership evidence rather than a caller-chosen ledger: a summary naming another job is refused before any state mutates, because a cross-job summary would close, release or debit another job's resources in the same atomic edge. A `.jobKilled` claim additionally requires the job table to already carry that exact job's irreversible terminal standing, so a caller cannot invent job-kill death merely by naming the cause.
        """#)

        DocText(#"""
        `lastThreadExited` is deliberately not a valid external claim. It is derived by the thread-end accounting edge itself: each pre-claim thread end debits exactly one live member, and the debit that removes the last one publishes the death with the ending thread's code. Manufacturing the same cause from outside would create a second path to the one attribution. Kill authority without Manage is refused before any effect exists, and thread creation is closed the moment any claimant wins, so membership can never grow again underneath a dying process.
        """#)

        DocText("Effects commit in mandated order").docHeading(1).tocID("effects-commit-in-mandated-order")

        DocText(#"""
        Section 11.5 orders the effects: handles are closed, memory is released, observers are notified with `TERMINATED`, and the job's accounting is updated. The contract commits them in exactly that order and nowhere else. Each step runs for the count recorded at the death edge, and a refusal stops the sequence before every later effect — retrying resumes at the refused step rather than repeating or skipping the earlier ones. This is what makes teardown exact under resource pressure: a memory owner that cannot complete a release synchronously does not force observers or job accounting to run early, and never loses the ordering when it is retried.
        """#)

        DocText(#"""
        The ordered effects do not even begin while execution can still use the resources they withdraw. User memory and handles remain live execution resources until every running member has reached its terminal safe point, so the composition reports exact pre-close evidence — how many active threads remain — instead of a partially begun close. A process whose claimant has won but whose effects are still committing is therefore in a deliberate transitional state: at the execution boundary it is already dying, yet the public object-information state is not terminated until observer notification and job accounting have committed, because those are the edges the rest of the system uses to learn that the process is gone.
        """#)

        DocText("Information follows the commit boundaries").docHeading(1).tocID("information-follows-the-commit-boundaries")

        DocText(#"""
        Because the object and memory owners treat successful closure and release as the terminal edge itself, they have no later publication in which a final zero could arrive. The lifecycle therefore derives the information consequence at the same commit boundary: the close commit zeroes the reported handle count and the release commit zeroes resident and mapped bytes even when no owner publication ever arrives. Once a boundary has passed, stale level state cannot resurrect the resource — a late handle-count or memory publication is refused rather than reviving resources of a dead process. Exit code and termination reason are fixed at the first claimant and never rewritten, while the public reason vocabulary deliberately collapses the richer internal causes: voluntary exit and last-thread exit are both `.exited`, and jetsam is exposed as `.outOfMemory`.
        """#)

        DocText("Evidence boundary").docHeading(1).tocID("evidence-boundary")

        DocText(#"""
        Host tests cover every claimant and the first-wins race, cross-job summary refusal, job-kill proof, unauthorized kill refusal, derived last-thread death with exact codes, ordered commit with refusal-resume behavior, pre-close quiescence evidence and information zeroing at each commit boundary. The contract does not itself close handles, unmap memory or deliver observer signals; those owners consume the ordered effects, and the lifecycle composition supplies the exact ordering and evidence they must preserve.
        """#)
    }
}
