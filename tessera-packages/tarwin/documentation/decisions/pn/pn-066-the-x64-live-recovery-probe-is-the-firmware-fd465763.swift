import DocKit

/// DocKit conversion of `PN-066` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PN-066 — The x64 live recovery probe is the firmware of QEMU's q35 machine: a 4 MiB ROM ending…", path: "tarwin/decisions/pn/pn-066-the-x64-live-recovery-probe-is-the-firmware-fd465763")
enum DecisionPN066TheX64LiveRecoveryProbeIsFD465763 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The x64 live recovery probe is the firmware of QEMU's q35 machine: a 4 MiB ROM ending at 4 GiB whose reset page enters protected mode, copies the probe's linked image into RAM at 1 MiB, and enters long mode with the first 4 GiB identity-mapped. The program is polled and takes no interrupts; its serial link is the machine's ISA 16550 at port 0x3f8, and `restart` is the chipset's reset-control port. The composition's RAM begins at 16 MiB and ends where the machine's 1 GiB ends, so low memory, the probe image, the null page and addresses beyond the machine are outside the device layout.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        PN-057 puts recovery's closed serial-program run on aarch64 and rv64; x64 needs the same evidence. x64 has no firmware-independent `-kernel` handoff for such an image, and recovery must not depend on boot services after reset, so the probe is the firmware, as the x64 panic probe is (PN-040). The 16 MiB origin keeps the harness's device layout clear of the ROM-copy destination and of low-memory holes while remaining inside the gigabyte the emulated machine has.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 3037, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
