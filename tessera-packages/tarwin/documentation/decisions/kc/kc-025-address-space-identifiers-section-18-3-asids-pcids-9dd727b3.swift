import DocKit

/// DocKit conversion of `KC-025` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "KC-025 — Address-space identifiers (section 18.3: ASIDs, PCIDs) come from kcore…", path: "tarwin/decisions/kc/kc-025-address-space-identifiers-section-18-3-asids-pcids-9dd727b3")
enum DecisionKC025AddressSpaceIdentifiersSection1839DD727B3 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Address-space identifiers (section 18.3: ASIDs, PCIDs) come from kcore `ContextIDGenerations`, a generation allocator shared by the architectures. Each address space holds one `KernelContextID` word, `generation << 16 | identifier`, zero before its first run; each CPU holds a `ContextIDProcessorState` in its per-CPU block. `assign(_:cpu:pause:)`, called by the switching CPU with interrupts masked, takes two loads and one compare-exchange when the address space already holds an identifier of the current generation, and reports no flush. Otherwise it takes the allocator's spin lock, once per address space per generation, and hands out the next free identifier from a bitmap whose cursor only moves forward within a generation. When none is free a new generation starts: the identifier each CPU is running (or was last running) stays with its address space, marked in a second "kept" bitmap so only those identifiers ever cost a scan of the CPUs, and every CPU is made to owe one local flush, which `assign` reports the next time that CPU switches (`localFlushDone` pays it early when the CPU dropped its translations for another reason). Nothing is broadcast and no identifier is released when an address space dies. The capacity must exceed the CPU count, so a new generation always has a free identifier; generations are 47 bits and the allocator stops the kernel rather than wrap.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The spec requires identifiers so that switches avoid flushes and leaves the allocation scheme open. Per-address-space release needs a broadcast invalidation by identifier at every teardown and bounds live address spaces by the identifier width; generations bound neither, cost one local flush per CPU per 2^width new address spaces, and keep the switch itself free of shared writes. The amortized slow-path work is measured by `switchCostDoesNotFollowTheNumberOfAddressSpaces` (under 1.2 bitmap words per switch at 70,000, 280,000 and 1,120,000 address spaces over 65,536 identifiers; none within a generation), and a model TLB over random and concurrent switches never sees an identifier reach another address space's cached translations.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1681, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
