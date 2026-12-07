import DocKit

/// DocKit conversion of `AC-045` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AC-045 — The guest's System calls cases also compose System.info and Thread.spawn…", path: "tarwin/decisions/ac/ac-045-the-guest-s-system-calls-cases-also-compose-d513caa2")
enum DecisionAC045TheGuestSSystemCallsCasesD513CAA2 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The guest's System calls cases also compose `System.info` and `Thread.spawn` (`SystemInfoCalls`, `ThreadSpawnCalls`) over the task context. The image's kernel publishes one `PublishedSystemInfo` page when its call world is built, holding the facts of that image (architecture, 4 KiB pages, one processor, the limits its pools are sized to, a 16 KiB default stack). Its machine reserves a spawned thread's region first-fit from a 256 KiB arena of the user block that follows the 8 KiB data mapping, zero-fills the stack and control block, charges them against 64 KiB of stack memory (a guard costs none) and gives the region back when the thread has stopped, was refused or its process terminated; a region that fits no gap is `invalidArgument` and one over the stack memory is `outOfMemory`. A started thread's launch state must lie on the region the machine reserved for it when it has one, and inside the data mapping otherwise. `Process.create` and `Process.start` stay `not-composed`: they need an executable Node object the image does not have.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Sections 10, 11.1, 11.3 and 34.1 and LibTessera 20.3 define the calls, not the address space of a conformance image with no memory manager under its user block. A real arena with first-fit placement and a separate memory charge makes both of `Thread.spawn`'s resource refusals, the placement of several regions and their release observable through the call, with the kernel's own layout, admission and quota code under test.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2246, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
