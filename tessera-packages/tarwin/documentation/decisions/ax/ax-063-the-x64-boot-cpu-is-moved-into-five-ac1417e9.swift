import DocKit

/// DocKit conversion of `AX-063` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AX-063 — The x64 boot CPU is moved into five-level paging by the kernel when the CPU has it…", path: "tarwin/decisions/ax/ax-063-the-x64-boot-cpu-is-moved-into-five-ac1417e9")
enum DecisionAX063TheX64BootCpuIsMovedAC1417E9 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The x64 boot CPU is moved into five-level paging by the kernel when the CPU has it (`CPUID.(07H,0):ECX[16]`) and the loader left it in four-level mode, which tarboot does (BO-007). `CR4.LA57` cannot change while paging is on, so the CPU leaves long mode for a few instructions on one page below 4 GiB. The page is a copy of the relocation-free template `tarwin_x64_five_level_switch_start` in `Entry.S`, published by `x64PublishFiveLevelSwitch` (`X64FiveLevelSwitch.encode` writes the five-level root, continuation, stack top, argument, the two far pointers and the descriptor-table base, all relative to where the copy lies). Two roots map the page at its own address, read-execute: a four-level hop root (`X64TransitionTranslation` finished with `finishFiveLevelHop(switchPage:)`: the page and the pages of `tarwin_x64_enter_five_level`, no kernel half) and the five-level transition root of AX-047, whose upper half is the five-level kernel template. `tarwin_x64_enter_five_level(hop, page)` refuses with nothing changed unless interrupts are off, both values are page aligned, the page is below 4 GiB, `CR4.PCIDE` and `CR4.LA57` are clear, no supervisor shadow stack is active and the CPU has five-level paging and NX; it then sets `EFER.NXE` and `CR4.PGE`, loads the hop root and jumps to the page. The page loads its own descriptor table, far-jumps to a 32-bit code segment, clears `CR0.PG`, sets `CR4.LA57`, loads the five-level root (a 32-bit load, so the root is below 4 GiB), sets `CR0.PG`, far-jumps to a 64-bit code segment, loads the published stack and jumps to the continuation in the five-level kernel half. The page uses no stack and stores nothing to itself: its descriptors have their accessed bits set, and each far target begins with `endbr32` or `endbr64`. The continuation runs on the page's descriptor table and must load the kernel's GDT and IDT and reload every segment register before `x64RetireTransitionRoot`. The switch runs before the shadow stack is activated (`tarwin_x64_activate_shadow_stack`); indirect-branch tracking may already be on. Application processors are unaffected: the classic trampoline loads the boot CPU's `CR4`, so they enter five-level paging directly (AX-023), and the ACPI wakeup path still halts a CPU whose firmware paging mode is not the kernel's, so on a machine that uses that mechanism the composition keeps the firmware's mode.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 5.1 lists LA57 as used when present and section 13 gives a 2^56 address space with it; the table writers, canonical checks and AP trampoline already took an `la57` flag, but no code could put the boot CPU into that mode, so every x64 kernel ran four-level. The architecture allows the change only with paging off, which requires protected mode at an address below 4 GiB under an identity mapping; a hop root is needed because the loader's map (section 6.6: "an identity map of the loaded images and the boot information block") is not required to cover a page the kernel picks, and it cannot share the kernel half because a four-level root cannot point at five-level tables. A separate page rather than the routine's own image pages keeps the kernel image free to load above 4 GiB. Registers lose their upper halves across the mode change, so the 64-bit values are published in the page. A shadow stack pointer is not preserved through compatibility mode, hence the refusal. `tarwin-arch-x64/tests/FiveLevelPagingProbe/run.sh` runs the switch on QEMU with an image linked at `0xff00000000000000`, which four-level paging cannot translate, and the refusal on a CPU model without LA57.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2691, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
