import DocKit

/// Conceptual subsystem page for the complete virtual-CPU context contract
/// behind snapshots and migration (section 24.4).
@DocPage(title: "Tarwin virtual-CPU context and migration state", path: "tarwin/hv/context")
enum TarwinHVContextStates {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        A virtual CPU whose run call has returned is a completely inspectable object. Sections 23.3 and 24.4 require more than the integer registers for snapshots and migration: the whole architectural context must move as words through `getRegisters` and `setRegisters`, with nothing hidden in the kernel and nothing invented on restore. The register-set contract is therefore a small numbered space in which sets zero through two are architecture-independent and sets three through six carry everything an architecture needs beyond them.
        """#)

        DocText("The set space is architectural, not incidental").docHeading(1).tocID("sets")

        DocText(#"""
        Set zero is the integer bank, set one the program counter and flags, set two the completion datum of the exit the vCPU is stopped on. Set three is the x64 system state. Sets four, five and six are the extended state, the in-kernel interrupt controller and the vector unit, each in the architecture's own layout. The layouts are fixed train ABI: a snapshot written by one kernel of the window restores on another, and a snapshot that does not restore bit for bit is a defect of the kernel, not a compatibility choice.
        """#)

        DocText(#"""
        Every architecture answers the same questions with these sets, because migration needs the same completeness everywhere. On x64 the extended set is the system-call MSRs, debug registers, time-stamp counter and event-injection state; the interrupt set is the local APIC; the vector set is the standard-format XSAVE image. On aarch64 the extended set is the EL1 system state — translation control and table roots, thread pointers, timer control and compare values, the counter offset — the interrupt set is the virtual GIC CPU-interface and redistributor state, and the vector set is the thirty-two 128-bit AdvSIMD registers with FPCR and FPSR. On rv64 the extended set is the virtual-supervisor CSR file, the interrupt set is the IMSIC guest interrupt file, and the vector set is the floating-point register bank with its control and status word.
        """#)

        DocText("Validation is the entry contract, not a policy").docHeading(1).tocID("validation")

        DocText(#"""
        A write to a context set is validated before anything changes, and either the whole set installs or nothing does. What validation rejects is exactly what restore could not perform honestly: on x64, anything the processor would refuse at XRSTOR, WRMSR or VM entry. aarch64 has no architectural entry refusal for system registers, so its validation rejects instead what the kernel could not reproduce on the machine the state lands on — a translation-table root outside the machine's physical width, an unallocated granule encoding, a translation input size beyond the exposed feature evidence, an intermediate physical size wider than the machine, vector or matrix trap controls without their feature, timer controls outside bits two through zero — plus every reserved layout word that is not zero. State the guest legitimately wrote is never reinterpreted: WLRL fields such as rv64's cause and trap value, MAIR and the TTBR ASID halves restore bit for bit.
        """#)

        DocText(#"""
        Read-only architectural fields must arrive in their correct derived state, because a snapshot is evidence of a real processor. rv64's status SD bit is the summary of the dirty units and UXL reads as the constant user XLEN of a 64-bit guest; a word claiming dirty floating-point state without the summary bit, or the summary without any dirty unit, is not a state any hart was ever in and is refused.
        """#)

        DocText("Feature evidence bounds the restorable state").docHeading(1).tocID("features")

        DocText(#"""
        A machine created without a feature has no architectural meaning for that feature's control state, so the state cannot migrate onto it. Sstc's timer compare restores only on a machine with Sstc; aarch64's ZEN and SMEN trap controls restore only with scalable-vector and matrix evidence; memory tagging's tag-checking control restores only with MTE2. A fifty-two-bit translation input requires LPA2 evidence on both ends because stage one output is itself input to stage two. This is the same closure discipline as creation: restore never widens what the machine was admitted to be.
        """#)

        DocText("Lifecycle position of the transfer").docHeading(1).tocID("lifecycle")

        DocText(#"""
        The context sets describe a vCPU that owes its last exit nothing. While the vCPU runs, or while an instruction the VMM is emulating still waits for its completion value, the transfer is refused as busy: copying half of a live world switch or installing state under a pending load would corrupt the contract set two defines. A read brings the kernel's state up to date under the same lock the run path uses, so a snapshot never observes a partially written machine word. A write copies the caller's words into kernel storage first and validates that copy, so a malformed image leaves the running configuration untouched and a racing revocation cannot turn validation into a use-after-free.
        """#)

        DocText("The hardware boundary is exact").docHeading(1).tocID("hardware-boundary")

        DocText(#"""
        The processor port beneath a stopped aarch64 or rv64 vCPU owns only architectural truth: EL1 system registers and AdvSIMD state on aarch64, virtual-supervisor CSRs and floating-point state on rv64. Kernel-owned facts are not duplicated into that port and therefore cannot drift into a second version of the truth. The run object overwrites them while filling a snapshot: the virtual timer compare/control and counter or time delta, halt/startup activity, the scheduling-time origin and the steal-time record encoding. Restore repeats validation at the object boundary, installs the architectural image atomically through the processor port, then restores those software facts and clears any stale instruction completion. A false result means nothing in either half changed.
        """#)

        DocText(#"""
        Neither architecture has a second paravirtual clock register bank to serialize. aarch64's virtual counter and CNTVOFF are already the clock; PV_TIME contributes the machine-fixed steal-time record address, which a restore may not move because the guest discovered it architecturally. rv64's virtual time counter and htimedelta are likewise the clock, while its SBI STA record is guest-registered per vCPU. The migration encoding therefore uses bit zero as the record's enable bit so guest physical address zero remains representable, and it carries htimedelta explicitly. Scalable-vector state is deliberately outside these fixed sets: SVE/SME and RVV have implementation-variable lengths and need their own length-described migration surface rather than an invented fixed-width truncation.
        """#)
    }
}
