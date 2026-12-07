import DocKit

/// Operator and validation contract converted from `tessera-packages/tarwin/tarboot/tests/RV64TransferProbe/README.md`.
///
/// The conversion preserves the source prose, tables, links and command blocks as DocKit markdown nodes and
/// represents lower-level headings as typed DocKit headings. The first markdown heading is represented by the
/// page title. No source statement is intentionally summarised or dropped. The markdown original is retained as
/// source evidence while the remaining package-owned markdown inventory is reconciled.
@DocPage(title: "rv64 transfer probe", path: "tarwin/validation/rv64-transfer-probe")
enum RV64TransferProbeValidation {
    static let content: [DocNode] = DocContentBuilder.build {
        DocMarkdown(#"""
        The part of the rv64 `tarboot` application between its section 5.2 facts
        and the kernel's first instruction, run on a real rv64 machine model under
        UEFI (Tarwin.md sections 5.1 and 6.6; decision BO-071). The EDK II build
        QEMU ships for RISC-V has no Secure Boot and no TPM driver, so the
        application itself stops at TARWIN-B0004 there. This probe is a UEFI
        application built from the application's own `uefi/rv64/Machine.swift`,
        `uefi/rv64/Entry.S` and `uefi/rv64/application.ld`. It:

        1. reads the hart inventory from firmware's MADT and reduces every hart's
           RHCT entry to the discovery snapshot section 5.1 is judged on, starting
           each other hart through SBI HSM for its own `vlenb` and its own record
           of landing pads and shadow stacks in supervisor mode (decision BO-076)
           and waiting until it is stopped again;
        2. exits boot services through `FirmwareBootServices.finish` and leaves
           firmware's translation;
        3. takes the hold of the other harts from SBI HSM and checks the state with
           TarwinBoot's `rv64KernelEntryStateValid`;
        4. enters a stand-in kernel through `tarboot_enter_kernel`, which reports
           the registers it was entered with and powers the machine off.

        It prints each hart's evidence and the first section 5.1 requirement the
        hart misses, without refusing on it: QEMU's `max` CPU is below RVA23S64.

        `run.sh <work directory> [<harts>] [<cpu model>]` builds and runs it;
        `check.py` judges the console. `TARBOOT_SBI` names the SBI firmware image;
        the check expects every hart to report both integrity features as ones its
        firmware will grant, which OpenSBI does from 1.7, or with
        `PROBE_INTEGRITY=unavailable` as ones nothing can switch on, which is the
        answer under older firmware. Needs `EDK2_CODE`, `EDK2_VARS`,
        qemu-system-riscv64 (or `QEMU`), mtools, python3, openssl and the toolchain
        `uefi/build.sh` uses.
        """#)

        // tarwin-operator-conversion-source-end
    }
}
