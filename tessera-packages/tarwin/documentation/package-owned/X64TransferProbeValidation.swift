import DocKit

/// Operator and validation contract converted from `tessera-packages/tarwin/tarboot/tests/X64TransferProbe/README.md`.
///
/// The conversion preserves the source prose, tables, links and command blocks as DocKit markdown nodes and
/// represents lower-level headings as typed DocKit headings. The first markdown heading is represented by the
/// page title. No source statement is intentionally summarised or dropped. The markdown original is retained as
/// source evidence while the remaining package-owned markdown inventory is reconciled.
@DocPage(title: "x64 transfer probe", path: "tarwin/validation/x64-transfer-probe")
enum X64TransferProbeValidation {
    static let content: [DocNode] = DocContentBuilder.build {
        DocMarkdown(#"""
        The part of the x64 `tarboot` application that runs after CPU admission,
        run on a real x64 machine model (Tarwin.md section 6.6; decision BO-069).
        QEMU emulates no CPU that section 5.1 admits, so the application itself
        stops at TARWIN-B0004 there. This probe is a UEFI application built from
        the application's own `uefi/x64/Machine.swift` and `uefi/x64/Entry.S`. It:

        1. has firmware run the processor read on every application processor;
        2. reserves the identity-map tables and the switch routine, exits boot
           services through `FirmwareBootServices.finish`;
        3. resets every other processor, enters tarboot's identity map with
           firmware's global translations evicted, checks the state with
           TarwinBoot's `x64KernelEntryStateValid`;
        4. enters a stand-in kernel through `tarboot_enter_kernel`, which reports
           the registers it was entered with.

        `run.sh <work directory> [<processors>] [<cpu model>]` builds and runs it;
        `check.py` then compares the console with the machine's own state read from
        QEMU's monitor: one processor running on the probe's map, every other one
        at its reset vector. `PROBE_FIVE_LEVEL=1` starts the switch from five-level
        paging. Needs `EDK2_CODE`, `EDK2_VARS`, qemu-system-x86_64 (or `QEMU`),
        mtools, python3, openssl and the toolchain `uefi/build.sh` uses.
        """#)

        // tarwin-operator-conversion-source-end
    }
}
