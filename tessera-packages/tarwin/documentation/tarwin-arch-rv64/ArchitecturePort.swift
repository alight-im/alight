import DocKit

/// Conceptual architecture-port contract for the rv64 implementation.
///
/// This page is subsystem documentation, not a markdown conversion. It
/// explains what the package proves itself, what belongs to machine
/// composition and why malformed architecture evidence is fail-closed.
@DocPage(title: "Tarwin rv64 architecture port", path: "tarwin/arch/rv64")
enum TarwinArchRv64Overview {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        The rv64 architecture package is the architecture boundary of the Tarwin kernel for 64-bit RISC-V. It is not a platform package and it is not a collection of convenience encodings. Its public surface turns ratified architecture facts into exact admission, publication, entry, interrupt, translation, cache, control-flow-integrity, timer, power and hypervisor operations. Every operation either preserves Tarwin's ownership model or refuses the evidence that would violate it.
        """#)

        DocText(#"""
        The implementation targets RVA23S64 as a supervisor profile with the decomposition required by the Tarwin boot decision ledger. A boot hart is admitted only after machine-wide discovery proves the required instruction and privilege closure, hypervisor support, Sstc, Svpbmt, Svinval, Svnapot, Sv48, shadow-stack and landing-pad control-flow integrity, AIA, SBI 2.0 evidence and a nonzero power-of-two vector length. Optional capabilities such as Sv57, Svvptc, Zkr and cryptographic vector subsets are admitted only as independent evidence; they are never inferred from a marketing profile string.
        """#)

        DocText("Layering").docHeading(1).tocID("layering")

        DocText(#"""
        The package has three layers. The assembly layer contains only operations that Swift cannot express: exact exception entry state capture, CSR sequences that must not be split, MMIO access fences, context switching, cache maintenance instructions, shadow-stack and landing-pad sequences, SBI calls and guest entry. The freestanding Swift layer validates inputs, composes those primitives and exposes architecture objects with exact ownership. The hosted test layer runs the portable arithmetic, admission, encoding and ownership behavior on macOS while QEMU probes execute the freestanding operations on real rv64 control flow.
        """#)

        DocText(#"""
        Platform composition remains outside this package. Device-tree or ACPI interpretation, IMSIC file placement policy, APLIC child-domain assignment, device identity allocation above the kernel IPI band, firmware-idle policy and the final kernel idle loop belong to the packages that own those resources. The rv64 package supplies validated architectural operations and refuses malformed facts early enough that composition cannot accidentally program overlapping, noncanonical or architecturally reserved state.
        """#)

        DocText("Failure posture").docHeading(1).tocID("failure-posture")

        DocText(#"""
        Architecture evidence is fail-closed. Reserved bits, impossible widths, noncanonical addresses, overlapping index fields, non-power-of-two vector lengths, malformed SBI versions, out-of-range interrupt identities and duplicated or missing evidence are not normalized into a best-effort machine. They are refused. This is why many functions return optionals or Boolean admission results even though the architectural encoding itself has enough bits: encoding a word is trivial, while deciding that the word is a safe basis for kernel ownership is the real contract.
        """#)

        DocText(#"""
        The same posture applies to runtime interrupt evidence. A nonzero IMSIC top-external-interrupt value is valid only when the identity in bits 26:16 and the architectural priority copy in bits 10:0 agree and every other bit is zero. Noise in those reserved fields is controller malfunction evidence, not a device interrupt. The package therefore validates the whole claim before returning an identity for dispatch.
        """#)

        DocText("Evidence classes").docHeading(1).tocID("evidence-classes")

        DocText(#"""
        Host Swift tests prove portable behavior: decomposition and parity, exact admission ordering, arithmetic overflow boundaries, cache-line span geometry, interrupt identity populations, route retarget ownership, direct-map construction and fail-closed malformed inputs. QEMU probes execute what host tests cannot: exception vectors, syscall entry and four-register returns, user mode, context switch, preemption, live translation, instruction-cache maintenance, cache maintenance and zeroing, shadow-stack and landing-pad enforcement including ordinary shadow-memory reads and forbidden ordinary stores, entropy, wired interrupts, kernel interprocessor interrupts and native-probe per-hart slot publication, machine identity, system reset, firmware idle, hard-lockup overflow delivery, hypervisor entry and stage-two invalidation.
        """#)

        DocText(#"""
        Neither evidence class substitutes for the other. A host test cannot prove that the assembly reached hardware in the right order. A probe marker cannot prove every portable edge case at scale. The conformance gate distinguishes those classes explicitly: a missing emulator or compiler is recorded as missing harness evidence, never as a passing architectural result.
        """#)

        DocText("Admission and publication").docHeading(1).tocID("admission-publication")

        DocText(#"""
        Processor admission is machine-wide rather than per-hart guesswork. The package decomposes the profile requirements, checks extension evidence against that decomposition and requires uniform vector geometry before the first hart is published. Hart publication uses the exact SBI HSM transaction: validate every argument before the call, perform one release-fenced ECALL, interpret terminal firmware refusal exactly and never retry a hart whose start transaction has already been consumed by firmware or another owner.
        """#)

        DocText(#"""
        Machine identity is similarly evidence-bound. A portable hart identifier is useful only after the platform's interrupt-file addressing facts, timer frequency, cache geometry and firmware capabilities have been validated into one coherent machine view. The architecture package keeps those facts separate instead of smuggling them into global mutable state; this lets tests replace evidence and lets QEMU probes compare the kernel's machine tree against the emulator's own statement.
        """#)

        DocText("Control flow and state ownership").docHeading(1).tocID("control-flow-state")

        DocText(#"""
        Supervisor control-flow integrity is part of entry correctness, not an optional mitigation. Landing pads are required at architectural indirect-branch targets and supervisor shadow-stack state is initialized so every protected entry and return has a well-defined control stack. User threads begin with scalar floating-point and vector state zeroed and their RISC-V extension state marked Initial rather than dirty; vector state is eager ordinary thread state, not a lazy optional add-on.
        """#)

        DocText(#"""
        Context switching owns the complete architectural thread state selected by the machine: integer registers, program counter, privilege status, floating-point state and vector state. Firmware idle states are explicit about context loss. A retentive state wakes with state intact; a non-retentive state reports context loss and the next thread switch reloads floating-point and vector state rather than pretending the sleeping hart preserved it.
        """#)

        DocText(#"""
        Stopped-vCPU state is equally explicit. The hypervisor assembly boundary captures and publishes the eleven architectural VS-system words in the fixed transfer order — vsstatus, vsie, vstvec, vsscratch, vsepc, vscause, vstval, vsip, vsatp, vstimecmp and htimedelta — with the five reserved transfer words zeroed. Swift admits the value only after UXL, dirty-summary, interrupt-delegation, vector-control, timer and machine-shape validation; publication is all-or-nothing at the register-set boundary and finishes with vsstatus so no partial image is treated as a runnable guest. Guest scalar floating-point and RVV state uses the same exact eager copy discipline as ordinary thread state, with whole-register moves made only after vstart is controlled and with heterogeneous VLEN refused rather than truncated.
        """#)

        DocText("Native-probe architecture boundary").docHeading(1).tocID("native-probes")

        DocText(#"""
        Native probes need exactly two architectural facts in the hot helper path: which dense logical processor is running and where that processor's helper-frame slot lives. rv64 keeps both in the hart-local per-CPU control block addressed through tp. The dense number is not the platform hart ID: hart IDs can be sparse or noncontiguous, while probe tables are fixed kernel arrays indexed from zero. Boot composition publishes the probe dispatcher's contiguous pinned slot table once per hart before a hook can be armed. Publication validates kernel-half addresses for the selected Sv48 or Sv57 mode, pointer alignment, bounded length, arithmetic overflow and the processor's membership in the table before any hart-local control word changes.
        """#)

        DocText(#"""
        The architecture port exports `tarwin_probe_current_frame` without depending upward on the probe package. It reads the precomputed hart-local slot address once and returns its opaque frame pointer, or nil before publication or after withdrawal. There is deliberately no lock or retry loop in that lookup: only the running hart writes its own slot, nested interrupt hits save and restore it in execution order, and the boot composition owns pinning for the table's lifetime. Probe-image ownership, entry arguments and the hit lifecycle remain dispatcher responsibilities.
        """#)

        DocText(#"""
        A kernel trap inside the current probe image follows the PR-045 recovery boundary. Dispatcher-proved recovery evidence is validated as even-aligned canonical kernel text before exception classification and takes precedence over copy fixup, because the trapping instruction is failed hit evidence rather than ordinary kernel copy implementation. Applying it replaces only sepc and a0 in the trap frame and clears sstatus.SPELP so a stale Zicfilp landing-pad expectation from the trapping stream cannot be restored against the fixed recovery pad. The interrupted stack pointer, syndrome and all other thread and control-flow state remain as delivery recorded them; user-origin frames are never native-probe recovery frames.
        """#)

        DocText("Performance-sample call chains").docHeading(1).tocID("performance-call-chains")

        DocText(#"""
        Section 28.3 sampling records are exact interrupted-context evidence. The architecture port first extracts the interrupted PC, s0 frame pointer and correct user or kernel shadow-stack pointer from trap-frame evidence — the kernel value is captured by entry before dispatcher calls can push return edges of their own — with cross-half validation before any memory extent is trusted. It then validates the two rv64 chain shapes before the trace layer serializes them: ordinary frame-pointer records and Zicfiss shadow-stack entries. A frame pointer names a caller frame base, the previous frame base is two words below it and the return PC one word below it. Because rv64 ordinary stacks grow downward, a valid caller chain ascends strictly in memory; cycles, backward pointers, misalignment, incomplete records, unreadable words, zero or odd PCs and cross-half PCs end the chain instead of being normalized.
        """#)

        DocText(#"""
        Shadow-stack capture is indexed hardware evidence rather than a linked chain. The interrupted context's SSP names the newest occupied return-address word and older entries sit upward toward the end of the validated shadow extent. The port proves the extent's alignment, canonical half and SSP membership once, then performs constant-time indexed reads for the record writer. User and kernel captures deliberately use different canonical-half validation so a user sample cannot claim kernel text and a kernel sample cannot escape into user text. The architecture never dereferences the interrupted thread itself in this portable surface: composition supplies the exact word reader for current kernel memory, user copy-fault access or a stopped remote hart.
        """#)

        DocText("Operational rule").docHeading(1).tocID("operational-rule")

        DocText(#"""
        New architecture work lands with three pieces together: the exact implementation, host behavioral or parity tests for every portable edge, and probe evidence when the behavior depends on real privilege transitions or hardware ordering. Documentation belongs in this DocKit shard. A probe that cannot run prints missing-evidence output rather than success, and stale audit text is corrected only after checking the current implementation and probes rather than copied forward.
        """#)

        DocLink(
            title: "rv64 translation and guest-physical memory ownership — `tarwin/arch/rv64/translation`.",
            destination: "doc:tarwin/arch/rv64/translation"
        )

        DocLink(
            title: "rv64 performance counters — `tarwin/arch/rv64/performance-counters`.",
            destination: "doc:tarwin/arch/rv64/performance-counters"
        )

        DocLink(
            title: "rv64 later profile extensions — `tarwin/arch/rv64/later-profile-extensions`.",
            destination: "doc:tarwin/arch/rv64/later-profile-extensions"
        )

        DocLink(
            title: "rv64 supervisor-domain memory protection — `tarwin/arch/rv64/supervisor-domains`.",
            destination: "doc:tarwin/arch/rv64/supervisor-domains"
        )
    }
}
