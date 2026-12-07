import DocKit

/// DocKit conversion of `LT-052` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LT-052 — The target probe publishes the generation page immediately after the time page with…", path: "tarwin/decisions/lt/lt-052-the-target-probe-publishes-the-generation-page-immediately-9895329f")
enum DecisionLT052TheTargetProbePublishesTheGeneration9895329F {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The target probe publishes the generation page immediately after the time page with constants independent of LibTessera's reader and has the unprivileged process read the virtual-machine generation repeatedly without entering the kernel. The same probe treats an unset realtime clock as the page's locally answered unavailable state; only CPU clocks still reach the kernel through `Time.read(clock:page:)`.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin section 31 requires the random fast path to observe the machine generation without a system call, and LT-031 defines the page but does not say how target evidence publishes it in the probe's memory-manager-less composition. Copying one independently written page into the process tests the wire format and the no-trap reader rather than restating the implementation. The realtime expectation follows LT-049: falling back to the kernel would contradict the syscall-free page contract, while CPU clocks are outside the page by definition.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2224, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
