import DocKit

/// DocKit conversion of `AX-047` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AX-047 — The x64 boot CPU moves onto the kernel's own tables through a transition root, as…", path: "tarwin/decisions/ax/ax-047-the-x64-boot-cpu-moves-onto-the-kernel-f984dd9f")
enum DecisionAX047TheX64BootCpuMovesOntoF984DD9F {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The x64 boot CPU moves onto the kernel's own tables through a transition root, as aarch64 does (decision AA-044). `X64TransitionTranslation` is a root whose lower half identity-maps only the pages of `tarwin_x64_enter_translation` (read-execute, not global) and whose upper half is the frozen kernel template's top-level entries. `tarwin_x64_enter_translation` refuses with nothing changed unless interrupts are off, the root is page aligned, `CR4.PCIDE` is clear, the continuation and stack are upper-half addresses, the stack is 16-byte aligned and the CPU has NX; it then sets `EFER.NXE` and `CR4.PGE`, loads `CR3`, loads the stack and jumps. `tarwin_x64_retire_transition_root` loads the kernel root only when its own code, the stack, the return address, the GDT and the IDT are all in the upper half, so nothing the CPU needs next is left on the identity mapping. `X64KernelTranslation.insertDirectMap` maps an extent with 1 GiB leaves where the addresses allow and the CPU has them and 2 MiB leaves elsewhere, writable, non-executable and global, refuses an extent that covers the root's own table pages, and counts the tables the whole extent needs before storing anything.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 6.6 hands the kernel a loader identity map and section 13.14 requires the kernel's own tables with a non-executable direct map; the spec does not say how the running CPU gets from one to the other. The instruction after the `CR3` load must be mapped at the same address in both, and an identity mapping of one routine is the smallest such overlap. `EFER.NXE` must be set before a root with NX bits is loaded or those bits are reserved and fault. Tables are not in the direct map so a stray kernel write through it cannot edit them. Counting first keeps a refused extent from leaving half a direct map behind. `tarwin-arch-x64/tests/LiveTranslationProbe` executes all of it on QEMU.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2369, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
