import DocKit

/// DocKit conversion of `SE-058` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "SE-058 — On the hosted machine the kernel's protected data is HostedProtectedData…", path: "tarwin/decisions/se/se-058-on-the-hosted-machine-the-kernel-s-protected-c820a846")
enum DecisionSE058OnTheHostedMachineTheKernelC820A846 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        On the hosted machine the kernel's protected data is `HostedProtectedData` (`tarwin-security/hosted`, package `TarwinSecurityHosted`): one `HostedProtectedMemory` holding the code-signing table, the entitlement table and the resource directory (SE-056, SE-057), each starting on a host page, with `HostedProtectedRecordPages` as the tables' `ProtectedRecordPages` (read through the read-only view, stored through the calling CPU's alias). Each CPU has its own `GatedWriter`. Stores from different CPUs are ordered by one spin lock taken with interrupts masked, so a store's decision (which slot is free, what a record held before narrowing) is made from words no other CPU is changing; reads take no lock, relying on the SE-049 store order. A store attempted by a thread that executes for no CPU of the machine is refused with `aliasOpenFailed`. When an alias cannot be closed the CPU is left masked, as `GatedWriter` leaves it, the lock is released and every later store on any CPU is refused with `aliasCloseFailed`; the kernel must panic. A page-in gets its image's record through `withImageRecord`, whose pages take the lock only for the length of a store, so page verification runs outside it.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 25.2.1 gives the mechanism per CPU and is silent on how CPUs are ordered; a per-record lock would not cover the free chains, and a lock held across page verification would stall every other load. One lock is enough because a store is one record and a few words (benchmark `testOperationCostDoesNotGrowWithTheTables`).
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2436, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
