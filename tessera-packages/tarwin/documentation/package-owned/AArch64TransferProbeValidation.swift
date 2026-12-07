import DocKit

/// Operator and validation contract converted from `tessera-packages/tarwin/tarboot/tests/AArch64TransferProbe/README.md`.
///
/// The conversion preserves the source prose, tables, links and command blocks as DocKit markdown nodes and
/// represents lower-level headings as typed DocKit headings. The first markdown heading is represented by the
/// page title. No source statement is intentionally summarised or dropped. The markdown original is retained as
/// source evidence while the remaining package-owned markdown inventory is reconciled.
@DocPage(title: "aarch64 transfer probe", path: "tarwin/validation/aarch64-transfer-probe")
enum AArch64TransferProbeValidation {
    static let content: [DocNode] = DocContentBuilder.build {
        DocMarkdown(#"""
        The part of the aarch64 `tarboot` application between firmware's processor
        inventory and the kernel's first instruction, run on a real aarch64 machine
        model under UEFI (Tarwin.md sections 5.1 and 6.6; decision BO-057). EDK II on
        QEMU is below Tarwin's firmware floor, so the application itself stops at
        TARWIN-B0004 there. This probe is a UEFI application built from the
        application's own `uefi/aarch64/Machine.swift` and `uefi/aarch64/Entry.S`. It:

        1. reads the processor inventory from firmware's tables and reduces every
           CPU's identification registers on that CPU itself, starting each other CPU
           through PSCI for the read and waiting until PSCI reports it off again;
        2. exits boot services, leaves firmware's translation and confirms through
           fresh PSCI affinity evidence that every other CPU is off;
        3. checks the state with TarwinBoot's `aarch64KernelEntryStateValid`;
        4. enters a stand-in kernel through `tarboot_enter_kernel`, which reports the
           registers it was entered with and powers the machine off through PSCI.

        `run.sh <work directory> [<processors>] [<cpu model>]` builds and runs it;
        `check.py` judges the console. The default CPU is `max`; the probe then runs
        the production admission composition itself and the check requires every CPU
        to satisfy the mandatory section 5.1 feature admission. With
        `TARBOOT_ADMISSION=any` the same transfer proof remains available for a CPU
        model below that admission, which the production application must refuse
        before transfer. Needs `EDK2_CODE`, `EDK2_VARS`, qemu-system-aarch64 (or
        `QEMU`), mtools, python3, openssl and the toolchain `uefi/build.sh` uses.
        """#)

        // tarwin-operator-conversion-source-end
    }
}
