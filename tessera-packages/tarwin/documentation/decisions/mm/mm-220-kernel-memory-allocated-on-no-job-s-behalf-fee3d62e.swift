import DocKit

/// DocKit conversion of `MM-220` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-220 — Kernel memory allocated on no job's behalf is charged to the kernel's root job (section…", path: "tarwin/decisions/mm/mm-220-kernel-memory-allocated-on-no-job-s-behalf-fee3d62e")
enum DecisionMM220KernelMemoryAllocatedOnNoJobFEE3D62E {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Kernel memory allocated on no job's behalf is charged to the kernel's root job (section 11: "Jobs form a tree rooted at the kernel's root job"). `KernelAllocatorEnvironment` gains `kernelJob`, the root job's koid, given at construction (the composition issues that koid before it starts the heap, since the root job's own object is allocated from it), and `chargedJob()`: the job provider's answer, or `kernelJob` when the provider answers zero. The provider answers zero wherever the kernel works for itself: before the first process exists, in an interrupt handler (the interrupted thread is not whom it works for) and in a kernel thread that serves no single process, such as the pressure thread of section 13.10. The root job's record in `JobMemoryLedger` is a record of its own, the last of the ledger's storage and outside the hashed part: it exists from construction and is never removed, so charging the kernel's job is one record whatever the other jobs do and cannot fail because the ledger is full of jobs. A charge follows the allocation, not the caller: a reallocation or a free made while another job runs changes the charge of the job that carried it. With `kernelJob` zero (hosts and tests that name none) an allocation for no job fails, as before.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 14.5 says "Kernel memory is charged to the job on whose behalf it is allocated" and the entries of section 14.1 take no job; nothing says who is charged when there is none (audit open question 39). Failing such allocations would leave the kernel unable to allocate at boot, in an interrupt handler or in its own threads. Charging the interrupted thread's job would bill a process for work that is not its own and let device activity push an unrelated job to its limit. A job outside the tree would be memory no `JobInfo` reports; the root job is the one job that is the kernel's, every other job is below it, and no process's footprint (section 13.13) includes it, so no jetsam limit is moved by the kernel's own memory. Tests `kernelHeapChargesTheKernelsOwnJobWhenItActsForNone`, `jobChargeLedgerKeepsTheKernelJobThroughCrowdingAndRemoval`, `jobChargeLedgerKernelJobCostIgnoresOtherJobsAtScale`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2664, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
