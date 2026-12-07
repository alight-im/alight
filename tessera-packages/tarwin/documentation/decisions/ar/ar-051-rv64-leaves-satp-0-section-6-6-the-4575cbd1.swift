import DocKit

/// DocKit conversion of `AR-051` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AR-051 — rv64 leaves satp = 0 (section 6.6) the way x64 leaves the loader's identity map (AX-047).", path: "tarwin/decisions/ar/ar-051-rv64-leaves-satp-0-section-6-6-the-4575cbd1")
enum DecisionAR051Rv64LeavesSatp0Section64575CBD1 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        rv64 leaves satp = 0 (section 6.6) the way x64 leaves the loader's identity map (AX-047). `RvTransitionTranslation` builds a root whose lower half identity-maps only the pages of `tarwin_rv64_enter_translation`, read-execute and not global, and whose upper half is the frozen kernel template's. The routine refuses, with nothing changed, unless interrupts are masked, satp is zero, the mode is Sv48 or Sv57, and the continuation and a 16-byte aligned stack are in the upper half; it writes satp, reads it back (a hart without the mode keeps the old value, and the routine then restores zero and refuses), fences every address, moves to the new stack and jumps to the continuation with ra and fp zero. `tarwin_rv64_retire_transition_root` installs the kernel root and fences everything, and refuses unless the transition root is live and its own code, the stack, the return address and stvec are all in the upper half. `RvKernelTranslation.insertDirectMap` maps the section 13.14 direct map read-write, non-executable and global with 1 GiB leaves where both addresses are 1 GiB aligned and 2 MiB leaves elsewhere; it never covers the root's own table reservation and proves alignment, occupancy and table capacity for the whole extent before the first store. The fence primitives now name register x0 for "every address" and "every address space": `tarwin_rv64_sfence_vma(va, asid, every_asid)` picks among the four instruction forms, `tarwin_rv64_hfence_gvma` uses `hfence.gvma x0, rs2` for a zero address, and `tarwin_rv64_sinval_vma` brackets the invalidation with `sfence.w.inval` and `sfence.inval.ir`. `invalidateRv64GlobalTranslations` is the rs2 = x0 form. `tests/LiveTranslationProbe` runs all of it on QEMU with the package's Swift compiled as kernel code, and `tests/check-stack-depth.sh` holds that image to the section 8.3 budget.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 6.6 enters the kernel untranslated at physical addresses while the kernel is linked in the upper half, so the instruction after the satp write must be mapped at the address it already has; mapping only the trampoline keeps the identity window as small as it can be, and retiring it leaves no lower-half kernel translation (section 13.14). The privileged architecture selects "all" by the register number x0, not by a register value: `sfence.vma a0, a1` with a0 = 0 fenced only page zero, and any rs2 register leaves global translations cached, so a whole-address-space or kernel-half invalidation did not do what `rvSfenceVmaOperands` documents. Svinval defines `sinval.vma` as having effect only between the two bracketing fences.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2395, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
