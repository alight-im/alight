import DocKit

/// DocKit conversion of `IM-044` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "IM-044 — Secondary processors start before the kernel heap is established.", path: "tarwin/decisions/im/im-044-secondary-processors-start-before-the-kernel-heap-is-34b93fe6")
enum DecisionIM044SecondaryProcessorsStartBeforeTheKernel34B93FE6 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Secondary processors start before the kernel heap is established. Each one decodes and publishes its own optional-feature and address-width evidence before coming online; the boot processor intersects optional features and takes the narrowest widths only after every processor runs. aarch64 memory tagging is then activated by one remote call on every processor: HCR_EL2.ATA, the tagged MAIR and TCR controls, a nonzero per-processor IRG seed drawn from an independent boot-entropy stream, synchronous kernel checking and the per-CPU exception gate. Only after every processor has taken that state is the heap established, and its backing is mapped with tagged normal-memory leaves; the heap uses tarwin-mm's IRG/STG platform. Frames are zeroed through the ordinary direct map before their tagged leaf exists and are not used through that alias afterward.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §5.1 makes an optional feature present only when every core has it, while §14.3 requires the kernel heap tagged on CPUs with MTE. Starting processors after the heap, as the transitional composition did, makes the machine-wide answer impossible before the first allocation. The boot seed is the platform entropy source the kernel is given; one derivation per purpose keeps the tag seeds independent of the layout draws. The aliasing choice avoids differing-memory-attribute reuse while retaining §7.6's randomized allocator addresses.
        """#)

        DocText("Rejected alternatives").docHeading(1).tocID("rejected-alternatives-1")

        DocMarkdown(#"""
        Starting processors before the heap without activating MTE (rejected: violates §14.3 on MTE machines); treating the boot processor's feature read as machine-wide (rejected by §5.1); using fixed tag seeds (rejected: not random).
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2287, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.

        The markdown row has more populated cells than the headed Decision and Reason columns; additional cells are preserved under descriptive headings rather than being compressed away.
        """#)
    }
}
