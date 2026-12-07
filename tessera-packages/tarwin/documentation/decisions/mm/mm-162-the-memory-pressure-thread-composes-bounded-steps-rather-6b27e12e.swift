import DocKit

/// DocKit conversion of `MM-162` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-162 — The memory-pressure thread composes bounded steps rather than an unbounded in-lock…", path: "tarwin/decisions/mm/mm-162-the-memory-pressure-thread-composes-bounded-steps-rather-6b27e12e")
enum DecisionMM162TheMemoryPressureThreadComposesBounded6B27E12E {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The memory-pressure thread composes bounded steps rather than an unbounded in-lock loop: free memory above the critical boundary does no work, one successful purge/compression/swap result is progress for the next scheduler step, missing backing-provider ownership is never reclamation exhaustion, and only an exhausted mechanism at or below the inclusive critical boundary consumes the victim index's current victim. Victim selection is consumed before termination so it cannot repeat; a false termination result means the process had already exited for another reason and records no jetsam event. Successful pressure and footprint-limit terminations append their exact reason to the serial ledger, with ledger exhaustion explicit. Pressure signalling stops at the first failed LibTessera delivery because a later band must not be signalled ahead of an earlier failed recipient.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §13.10 requires reclaim before jetsam, lowest-band/largest-footprint victim order, lowest-band-first pressure signals, an event for every jetsam termination, and panic when only system-critical processes remain. It does not define the kernel-thread step or process-termination boundary. Bounded composition preserves the kernel's preemptibility and no-implicit-allocation rules while making the difference between missing composition ownership and true exhaustion fail-closed rather than jetsam-triggering.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1251, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
