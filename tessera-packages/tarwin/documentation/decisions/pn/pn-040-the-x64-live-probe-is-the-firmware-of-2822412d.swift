import DocKit

/// DocKit conversion of `PN-040` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PN-040 — The x64 live probe is the firmware of the machine it runs on (QEMU's q35): a 2 MiB…", path: "tarwin/decisions/pn/pn-040-the-x64-live-probe-is-the-firmware-of-2822412d")
enum DecisionPN040TheX64LiveProbeIsThe2822412D {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The x64 live probe is the firmware of the machine it runs on (QEMU's `q35`): a 2 MiB image at the top of the first 4 GiB whose reset page copies the probe to RAM, rather than a payload a firmware or QEMU's loader starts. Being the firmware, it does what a kernel receives done: it places the chipset's power-management ports and configuration registers, turns off system-management interrupts, measures the time stamp counter and the local APIC timer against the event timer, starts the other CPUs with INIT and startup interrupts, and writes the Watchdog Action Table for the chipset's TCO watchdog, which `ChipsetWatchdog` then parses and drives like any other. One count of that table is 1.2 s: the TCO timer counts 0.6 s units and resets the machine the second time it runs out. The machine is run with the chipset strapped to allow that reset (`ICH9-LPC.noreboot=false`). The forced stop is an NMI sent through the local APIC; interrupts and the NMI are taken on the interrupted stack, with no interrupt stack table, since the probe never leaves ring 0 and identifies a CPU by the stack it is on.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        A warm reset must return to the probe in a time the probe can account for: the last boot checks that the watchdog's reset came one timeout after the last service, and a firmware's own boot would add seconds of machine time that are not the watchdog's. QEMU supplies no Watchdog Action Table for the TCO watchdog, and a table built by the code under test's own caller is still parsed, checked and executed by the driver, which is what the run is there to show. The strap is the hardware's own switch: with it set the chipset never resets on a watchdog timeout whatever software writes.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2804, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
