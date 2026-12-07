import DocKit

/// DocKit conversion of `AR-055` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AR-055 — rv64 ASIDs are assigned by kcore ContextIDGenerations (KC-025) with capacity…", path: "tarwin/decisions/ar/ar-055-rv64-asids-are-assigned-by-kcore-contextidgenerations-kc-d90cc72c")
enum DecisionAR055Rv64AsidsAreAssignedByKcoreD90CC72C {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        rv64 ASIDs are assigned by kcore `ContextIDGenerations` (KC-025) with capacity `rvASIDCapacity(bits:)`, two to the ASIDLEN that `rv64ProbeASIDBits` finds by writing every ASID bit of satp and reading it back (satp is restored and everything cached is fenced out), and first identifier `rvFirstUserASID` (1): ASID 0 stays with the kernel root, the transition root and machines without ASIDs. The scheduler's root switch is `switchRv64UserRoot(…context:identifiers:cpu:epoch:processor:asidBits:)` in `AddressSpaceID.swift`, with the same epoch protocol as x64 (AX-051): `RvTranslationEpoch` per address space, `RvProcessorASIDs` per hart; when the record does not hold the current epoch the switch runs `sfence.vma x0, asid` before it writes satp, and when the allocator reports a flush owed it runs `sfence.vma x0, x0` and clears the record. A machine whose harts implement no ASIDs, or too few for the allocator (it needs more identifiers than harts), switches with `switchRv64UserRootUntagged`, which installs the root under ASID 0 and fences ASID 0's non-global translations. `tests/LiveTranslationProbe/run.sh` runs both forms on QEMU: two roots mapping one address to different frames under distinct ASIDs, an edit not sent to the hart, and more address spaces than ASIDs.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 18.3 requires ASIDs to avoid flushes on switches; `sfence.vma` and `sinval.vma` reach only the executing hart, so the reasoning of AX-051 applies. A satp write invalidates nothing by itself, so the untagged form must fence. The record is one word per ASID per hart (512 KiB at 16 bits). The ASID's fence precedes the satp write so no stale translation of the incoming address space is ever usable. QEMU drops every translation on a satp write, so the probe proves the installed values and the reads, not that a kept translation survives; the keep decision itself is tested on the host (`AddressSpaceIDTests`) and, for the same logic on x64, on a hardware CPU.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2434, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
