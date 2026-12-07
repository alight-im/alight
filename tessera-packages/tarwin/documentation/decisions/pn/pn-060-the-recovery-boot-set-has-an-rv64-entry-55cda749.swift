import DocKit

/// DocKit conversion of `PN-060` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PN-060 — The recovery boot set has an rv64 entry (recovery/RecoveryBootSet/rv64/Entry.S)…", path: "tarwin/decisions/pn/pn-060-the-recovery-boot-set-has-an-rv64-entry-55cda749")
enum DecisionPN060TheRecoveryBootSetHasAn55CDA749 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The recovery boot set has an rv64 entry (`recovery/RecoveryBootSet/rv64/Entry.S`), entered by `tarboot` under §6.6: HS-mode, `satp` zero, `a1` the boot information block. Before any compiled code runs it maps the image at the virtual base `tarboot` drew under Sv48 (4 KiB pages: code read-only and executable, constants read-only, data writable and never executable) and the machine's devices and RAM at their physical addresses in 1 GiB pages, never executable once the kernel runs in the upper half; it refuses a hart that does not take Sv48, a base that is not an upper-half address, and a placement outside the RAM it maps. Every leaf has its accessed and dirty bits set. The entry, the one address the file reaches through a register and the functions it gives compiled code (the register accessors, the reset, the memory routines) begin with a landing pad of label 0, internal returns go through a link register, and the Swift is compiled with `tarboot`'s rv64 options (a landing pad at every function, no jump tables). A trap records `scause`, `sepc` and `stval` and stops the hart; `restart` is an SBI system reset (cold reboot). The UART is the machine's 16550. Everything above the entry (`Kernel.swift`, the composition, the run) is the aarch64 one.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        `tarboot`'s kernel positions for rv64 lie in the top terabyte of the address space, which Sv39 cannot name, so the entry needs Sv48 and stops where the hart has none rather than run at an address the loader did not draw. Presetting the accessed and dirty bits is required on a hart that faults instead of setting them (Svade, which `tarboot`'s machine selects) and harmless elsewhere. `tarboot` enters the kernel through a register that is not a link register, so where a chain has switched supervisor landing pads on, a kernel without a pad at its entry or at its functions traps at its first indirect call; compiling as `tarboot` does keeps one image valid on both kinds of chain. The kernel stays in HS-mode for the reason the aarch64 one stays at EL2: it runs no user mode and nothing below it.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2824, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
