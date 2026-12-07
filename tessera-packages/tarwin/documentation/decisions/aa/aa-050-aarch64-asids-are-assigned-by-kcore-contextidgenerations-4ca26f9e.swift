import DocKit

/// DocKit conversion of `AA-050` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AA-050 — aarch64 ASIDs are assigned by kcore ContextIDGenerations (KC-025) with capacity…", path: "tarwin/decisions/aa/aa-050-aarch64-asids-are-assigned-by-kcore-contextidgenerations-4ca26f9e")
enum DecisionAA050Aarch64AsidsAreAssignedByKcore4CA26F9E {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        aarch64 ASIDs are assigned by kcore `ContextIDGenerations` (KC-025) with capacity `armASIDCapacity(bits:)`, the full 8- or 16-bit space of the machine. `armAssignASID(_:from:cpu:)` returns the ASID the calling CPU installs and, when the allocator reports a flush owed, first runs `tarwin_aarch64_tlbi_local_all` (`dsb nshst; tlbi vmalle1; dsb nsh; isb`: under VHE this drops the CPU's own EL2&0 stage-one entries, not broadcast). The scheduler's root switch is `switchArmUserRoot(_:host:context:identifiers:cpu:asidBits:configuration:)`: it refuses an allocator sized for another ASID width, assigns, and installs through the fully witnessed configured switch, which writes the ASID to TTBR0_EL2[63:48]. `tests/LiveTranslationProbe/run.sh` switches two roots that map one address to different frames under distinct ASIDs on QEMU, runs more address spaces than the machine has ASIDs, and checks each root still reads its own frame under its new-generation ASID.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 18.3 requires ASIDs to avoid flushes on switches. A local, non-broadcast invalidation is enough at a generation change because every CPU pays its own before it installs an identifier of the new generation, and stage-two and EL1 guest entries are not touched by `vmalle1` executed at EL2 with HCR_EL2.{E2H,TGE} set. QEMU does not keep translations across an ASID change, so the probe proves the installed values and the reads, not the absence of a flush.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2375, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
