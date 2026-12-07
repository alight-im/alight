import DocKit

/// DocKit conversion of `AH-037` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AH-037 — The guest and same-core rows of section 25.8 on the hosted machine (SpeculationBoundaries.swift).", path: "tarwin/decisions/ah/ah-037-the-guest-and-same-core-rows-of-section-fadaa6dc")
enum DecisionAH037TheGuestAndSameCoreRowsFADAA6DC {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The guest and same-core rows of section 25.8 on the hosted machine (`SpeculationBoundaries.swift`). `HostedProcessorModel` says whether the predictor keeps guest and host apart, whether the CPU's buffers hold stale data, whether it can clear them and whether its hardware threads leak to each other. A guest's taken branches train the CPU's predictor and its loads and stores leave data in the CPU's buffers, as host code does with `leaveDataInBuffers`; `guestSteeredHostBranchTarget` and `guestDataInBuffers` report what host code after an exit is exposed to, and the guest instructions `samplePredictor` and `sampleBuffers` what a guest finds that it did not put there itself. `admitSpeculation` resolves a `HostedGuestSpeculationControl` (flush the predictor unless the model isolates guests, clear the buffers if they hold stale data), and from then on `HostedVirtualizationUnit.enter` applies it before the first guest instruction and again after the last, counted by `guestEntryFlushCount` and `guestExitFlushCount`; a CPU whose buffers hold stale data and that cannot clear them is unsupported (`noBufferClear`). Cores are installed once (`installCores`, numbered from zero with none left out, at most eight hardware threads each; without it every CPU is its own core). `core(ofCPU:)` and `vulnerableToSiblingLeak(cpu:)` report the two facts a scheduler's core description takes; a core leaks when any of its threads' models does. `setCoreOccupant(job:)` records what the calling CPU runs (nil is idle) under its core's lock and returns false, counting in `coreSharingViolationCount`, when a sibling of a leaking core runs a different job or either job is unknown (zero); `siblingDataSampled` is the data such a sibling reads. A CPU that goes offline vacates its thread.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 25.8 asks for the vendor's flushes on VM entry and exit and for core scheduling on CPUs that leak across threads. The hosted machine has a guest execution unit (AH-012) and any number of CPUs, so without a model of those two leaks a host test could show neither that the flushes are taken at the boundary nor that a scheduler keeps two jobs off one core. The flush is the port's because the port is what crosses the boundary, as the hardware ports do in their entry paths; which thread runs where is the scheduler's, so the port only reports topology and detects the violation, with the sharing rule of SE-003 (idle shares with anything, an unknown job with nothing). Only threads of one core take that core's lock, so recording an occupant costs the same on any machine size. Stale data between two host contexts on one CPU is not exposed because section 25.8 names no mitigation for it.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2045, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
