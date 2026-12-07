import DocKit

/// DocKit conversion of `PN-057` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PN-057 — The recovery program is run as a kernel would run it by recovery/LiveRecoveryProbe…", path: "tarwin/decisions/pn/pn-057-the-recovery-program-is-run-as-a-kernel-8fe00eb7")
enum DecisionPN057TheRecoveryProgramIsRunAs8FE00EB7 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The recovery program is run as a kernel would run it by `recovery/LiveRecoveryProbe`: `RecoveryProgram` compiled as no-allocation Embedded Swift with the gate's modules (`recovery/embedded-modules.sh`, shared with `check-embedded.sh`), started bare on QEMU's `virt` machine (aarch64 at EL1 over a PL011, rv64 in M-mode over a 16550) and served to the real `tarwin-recover` through the machine's serial port as a Unix socket. The harness (`tarwin-recovery-bench probe-media`) loads into RAM two slot images (slot B with a damaged file), a device block (slot state, credential and attempt count, keys, user data, both slots' boot sets, a memory map) and a preserved-panic region holding a committed record; `run.sh` then asks for status, an export, a repair, a restore of slot B from its train, an erase with a wrong and then the right credential, a reinstall of both slots and a restart, and after each change saves the machine's memory through the monitor and checks it outside the machine (`probe-check`: each slot scrubbed against its train's root, keys, credential and user data kept or gone). Real are the program, the serial link and UART drivers, the TRFS volumes, tarwin-update's authentication, restoration and reinstallation, the record found through `BootDiagnosticSource`, and the wire. Models are the storage (ranges of RAM), the key chain (the bench's: a signature is the SHA-256 of what it signs), the secure element (a credential compared in memory) and the boot-set and slot-state stores (the device block).
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The gate (PN-055) proved the program links for a kernel but never ran it; the host tool had only met the program on its own host. Checking the result from saved memory, not from the program's answers, keeps the probe from vouching for itself.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2821, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
