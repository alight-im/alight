import DocKit

/// Conceptual subsystem page for the rv64 hypervisor run path.
@DocPage(title: "Tarwin rv64 virtual CPU run path", path: "tarwin/hv/rv-run-path")
enum TarwinRVRunPath {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        The rv64 run path is the policy half of an HS/VS world switch. Hardware owns the register-bank switch, G-stage translation, trap entry and delivery of virtual interrupt bits. `RVGuestCpu` owns the machine-independent decisions around entry: it completes the VMM's answer, publishes `htimedelta` and `stimecmp`, combines the timer and IMSIC interrupt-file lines into `hvip`, enters through `RVProcessor`, imports the architectural timer state and classifies the synchronous cause exactly.
        """#)

        DocText("Boundary").docHeading(1).tocID("boundary")

        DocText(#"""
        `RVProcessor` exposes named HS trap fields, one entry operation over x0...x31, machine time, executable guest-text fetch, exact pinned guest-record access, device-map classification and retry of kernel-resolvable G-stage violations. Entry reports a synchronous architectural trap, a host interrupt, cancellation or failed entry. Host interrupts and cancellation remain run-control facts; failed entry quarantines the vCPU. Neither is represented as guest evidence.
        """#)

        DocText(#"""
        The same policy is used by the HS-mode implementation and by host tests that replay architectural traps. Tests therefore exercise completion order, PC movement, CSR semantics, interrupt publication, timer ownership and MMIO sign extension rather than a parallel software architecture invented for testing.
        """#)

        DocText("Kernel-owned architectural state").docHeading(1).tocID("kernel-owned")

        DocText(#"""
        G-stage translation identity is kernel-owned before entry. On a VMID machine the run path takes the virtual machine's machine-wide lease from `RVVmidAllocator` on the hart that is about to enter, performs the allocator's owed HFENCE.GVMA first and only then publishes the hgatp VMID field. Migration within one live generation keeps the same context; a generation transition revalidates the lease instead of trusting the numeric value stored in a sleeping control image. The no-allocator overload is not a compatibility shortcut on such a machine: it fails closed before entry because the kernel cannot prove which translation context hardware would use.
        """#)

        DocText(#"""
        The virtual timer remains explicit architectural state even when hardware accepts `htimedelta` and `stimecmp` directly. The run path exports both before entry, imports both after the trap and evaluates the Sstc unsigned comparison as a level. Trapped `time` and `stimecmp` CSR operations are consumed with their complete CSRRW/CSRRS/CSRRC and immediate-form write masks. Read-only violations do not partially update state.
        """#)

        DocText(#"""
        IMSIC state is likewise kernel-owned. `siselect` and `sireg` form the guest interrupt-file indirect window; `stopei` has the AIA's atomic read-and-claim behavior; `stopi` is read-only evidence of the selected top identity. Before entry the file's external-interrupt line and the timer line are merged into VSEIP and VSTIP while unrelated `hvip` bits are preserved.

        Register set 5 carries that same file when a vCPU is stopped. The image is the configured last identity, delivery and threshold controls, and every pending and enabled bitmap bank up to the architectural maximum rather than a queue of historic messages. Restore validates configuration, control widths, reserved identity zero and every unimplemented bitmap bit before changing the file, so a malformed migration image cannot become a half-restored interrupt controller. Because the width is backing-defined, the system-call layer is not an x64-only local-APIC transport: the same selector carries rv64 IMSIC state where an rv64 backing offers it.
        """#)

        DocText("Completion discipline").docHeading(1).tocID("completion")

        DocText(#"""
        The saved `sepc` names the trapped instruction for MMIO, forwarded hypercalls and delegated system-register reads. Register set 2 records the architectural instruction length; the next run applies the VMM's answer before entering. A scalar load without a supplied value cannot enter. When a value arrives, the decoded access width and signedness determine the exact destination register, after which `sepc` advances by the established two- or four-byte length. x0 remains hard-wired zero.
        """#)

        DocText(#"""
        Kernel-consumed CSR instructions are different: their complete architectural effect is committed inside the kernel before re-entry. WFI is completed as a no-op before a wait exit is reported, so no reply is owed; if an interrupt is already pending the instruction completes without sleeping. This prevents a wake racing the exit boundary from being lost while preserving the exact wait exit when nothing is pending.
        """#)

        DocText("Hypercalls and MMIO").docHeading(1).tocID("exits")

        DocText(#"""
        A VS-mode ECALL is first classified architecturally. SBI steal-time registration and Tarwin kick/yield are completed in registers inside the kernel; foreign SBI extensions remain exact hypercall exits. Kick and yield become scheduler effects for the machine owner, and yield voluntarily ends the slice after the call completes.
        """#)

        DocText(#"""
        G-stage data faults first offer the access to the kernel's mapped-memory resolver, covering write tracking without a VMM round trip. Unresolved faults must decode as explicit scalar VS loads or stores using `htinst` or executable guest text, with exact compressed-instruction length, alignment, address reconstruction and device ownership. Loads apply sign extension only according to the decoded instruction. Ambiguous page-walk evidence, implicit accesses and unsupported instruction shapes become exception exits carrying the architectural cause rather than fabricated MMIO effects.
        """#)

        DocText("Failure behavior").docHeading(1).tocID("failure")

        DocText(#"""
        Processor entry failure, impossible instruction length or inconsistent architectural state fails closed and quarantines the vCPU. Unknown synchronous traps become exact exception evidence only when they are guest facts; malformed kernel state never becomes a partial register write, a skipped access or an invented interrupt. That boundary is the central invariant the run path shares with the aarch64 and x64 implementations.
        """#)
    }
}
