import DocKit

/// Operator and validation contract converted from `tessera-packages/tarwin/tarwin-hv/tests/VMXMachine/README.md`.
///
/// The conversion preserves the source prose, tables, links and command blocks as DocKit markdown nodes and
/// represents lower-level headings as typed DocKit headings. The first markdown heading is represented by the
/// page title. No source statement is intentionally summarised or dropped. The markdown original is retained as
/// source evidence while the remaining package-owned markdown inventory is reconciled.
@DocPage(title: "The VMX machine monitor (§23.3, decision HV-026)", path: "tarwin/validation/vmx-machine-monitor")
enum VMXMachineValidation {
    static let content: [DocNode] = DocContentBuilder.build {
        DocMarkdown(#"""
        A bare-metal image that runs Tarwin's Intel vCPU run path, `VMXGuestCpu`, on
        a VMX processor and answers the §23.3 machine calls of a VMM outside it. It
        is the whole kernel of one QEMU/KVM machine, so it needs a Linux x86-64 host
        whose KVM offers nested VMX.

        ```sh
        sh build.sh <output directory>     # leaves monitor.elf there
        ```

        Needs a Swift toolchain with Embedded Swift for `x86_64-unknown-none-elf`
        (`SWIFT_TOOLCHAIN` names its bin directory, otherwise the `swiftc` on PATH).

        tvmm drives it: `VmxMonitorGate` (`tvmm/Sources/TVMMLinux`, decision VM-043)
        starts the image under QEMU with the machine's RAM in a shared file and
        carries each call through the mailbox in that RAM. With the image built,

        ```sh
        TVMM_VMX_MONITOR=<output directory>/monitor.elf \
        TVMM_LINUX_KERNEL=<bzImage> TVMM_LINUX_INITRD=<initramfs> \
          swift test --package-path tvmm --filter 'linuxGuestBootsOnTheVmxRunPath|vmxRunPathExitBenchmark'
        ```

        boots Linux to user space on the run path with one and four processors and
        measures an exit handled in the monitor and one that goes to the VMM and
        back. `tvmm/tests/linux-guest/make-initrd.sh` builds the initramfs.

        What runs unchanged from the package: the EPT tables (`GuestRadixTables`),
        the run admission of an idle vCPU, `VMXGuestCpu`, the guest CPUID policy and
        the local APICs with their timers. The monitor also carries register sets 4
        and 5 on a stopped vCPU: extended architectural state (including the debug
        registers that travel with the vCPU thread) and the complete in-kernel local
        APIC state, validated through the same capture and restore contracts as the
        system-call backing. Set 6 does not fit the mailbox's 64-word payload, so a
        migrated vector image still cannot cross this test gate. What the monitor
        supplies in the kernel's place: one host processor that runs up to 16 vCPUs
        in turn, handles that are small integers, memory objects that are ranges of
        the machine's RAM, and the mailbox. It has no dirty logging and no device
        assignment.

        The measurements are of nested virtualization, where each VM entry of the
        monitor is emulated by the host's KVM; they are not the cost of the run path
        on a physical processor.
        """#)

        // tarwin-operator-conversion-source-end
    }
}
