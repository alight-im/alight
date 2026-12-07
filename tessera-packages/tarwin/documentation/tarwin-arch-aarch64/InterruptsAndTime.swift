import DocKit

/// Conceptual guide to aarch64 interrupt, timer and hardware-accounting surfaces.
@DocPage(title: "aarch64 interrupts and time", path: "tarwin/arch-aarch64/interrupts-time")
enum TarwinAarch64InterruptsTimeGuide {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        Tarwin treats the GICv3 CPU interface and architectural timer as machine contracts, not as device-driver conveniences. Interrupt identity, priority, group, trigger, routing, active state and completion are represented exactly because an incorrect interrupt acknowledgement can terminate the wrong device operation or lose a watchdog event. Likewise, the counter and timer registers are shared evidence used by scheduling, user timekeeping, power management and profiling; each surface names which architectural clock it reads.
        """#)

        DocText("GIC priority model").docHeading(1).tocID("gic-priority-model")

        DocText(#"""
        GIC priority bytes use their implemented high bits. Numerically lower values are higher priority and ICC_PMR masks priorities numerically greater than its value. The implementation width is read from the CPU interface and only canonical bytes are accepted; rounding a noncanonical byte would silently program a different priority on different silicon.
        """#)

        DocText(#"""
        Tarwin's pseudo-NMI plan assigns watchdog evidence a higher priority than profiling, and both a higher priority than ordinary interrupts. Ordinary critical sections therefore mask through ICC_PMR rather than DAIF once the plan is installed. This is not a claim that the architecture has a true unmaskable NMI: it is a precise priority policy that keeps lockup and profiling evidence deliverable inside short ordinary-interrupt exclusion while still allowing full architectural masking at entry boundaries.
        """#)

        DocText("CPU-interface lifecycle").docHeading(1).tocID("cpu-interface-lifecycle")

        DocText(#"""
        Local CPU-interface initialization is fail-closed. The primitive enables system-register access, proves the implemented priority width, selects separate priority-drop and deactivation, clears exactly the active-priority registers that exist for that width, programs the binary point and priority mask, enables Group 1 and proves the readback. A CPU that cannot complete that sequence is unsupported interrupt hardware, not a partially usable controller.
        """#)

        DocText(#"""
        Group-1 completion is split deliberately. Acknowledgement reads IAR, source quiescence and controller masking happen first, EOIR drops the running priority, and DIR performs deactivation only when the interrupt object is complete. Collapsing those operations would make a device interrupt look finished while its handler-owned work could still be in flight.
        """#)

        DocText("Wired interrupts, SGIs and LPIs").docHeading(1).tocID("wired-sgi-lpi")

        DocText(#"""
        Wired interrupt decoding preserves interrupt-parent and trigger evidence from firmware. SPIs, PPIs and private per-CPU interrupts have distinct register geometry even when their numeric interrupt identifiers look adjacent. Group assignment combines IGROUPR and IGRPMODR exactly and reports what the controller read back, because private-peripheral register banking makes a write-only assumption unsafe.
        """#)

        DocText(#"""
        Kernel IPIs are architected SGIs with fixed meanings for reschedule, remote function call and stop. Their priority and target-list encoding are validated before one ICC_SGI1R write exists. Stop behavior is terminal and does not share ordering with an ordinary remote call merely because both travel through the same instruction.
        """#)

        DocText("Private peripheral interrupts").docHeading(1).tocID("private-peripheral-interrupts")

        DocText(#"""
        PPIs are not small SPIs. They are per-CPU redistributor state in a linear private register file: ordinary PPIs occupy the low entries and extended PPIs continue after them, so the architectural INTID is never used directly as a register index. The private-line surface validates redistributor PPInum evidence before any access, treats malformed group or trigger readback as foreign ownership rather than as a writable reset value, and installs a line masked before assigning non-secure Group 1, priority and trigger.
        """#)

        DocText(#"""
        Installation drains pre-ownership pending evidence once, before publication. Completion is deliberately different: it re-enables the line without clearing the controller latch because a new edge may have arrived while the driver-owned source was being serviced. Source quiescence belongs to the timer, PMU or statistical-profiling owner; the redistributor transition proves only controller delivery state. This separation is what lets the performance overflow line carry hard-lockup and profiling counter bits without pretending that one GIC interrupt identifier can distinguish them.
        """#)

        DocText(#"""
        Firmware-described performance interrupts are admitted as exact bindings. The PMU overflow PPI uses the watchdog pseudo-NMI priority because the same architectural line can carry lockup evidence and counter-session overflow; the SPE buffer PPI uses the profiling priority and is accepted only in its level-sensitive form. Firmware polarity is retained as wire evidence, but it is not invented as a GIC trigger bit because ICFGR has no polarity encoding. A fixed bitmap allocation proves that performance, profiling and timer owners do not claim the same scarce PPI before any CPU's redistributor is written.
        """#)

        DocText(#"""
        LPI configuration and pending tables are indexed by architectural interrupt identifier arithmetic. ITS command encodings are width-checked against GITS_TYPER before bytes are formed: device, event, collection and target fields are not clipped into silently different commands. GICv4.1 direct-injection commands are owned at the same layer because the virtual interrupt controller can only consume exact command evidence.
        """#)

        DocText(#"""
        GICv4.1 reinvents the redistributor's vPE property base as table geometry. The implemented entry size is read-only machine evidence measured in eight-byte units, the GIC page granularity is discovered by probing rather than assumed to match the kernel's translation granule, and the size field counts architectural GIC pages in the first-level or flat allocation. A flat table indexes entries contiguously. An indirect table instead contains eight-byte level-one entries; a populated entry is the physical address of one whole zeroed level-two GIC page with the architectural valid bit set in bit sixty-three. vPE location therefore remains division and modulo by entries-per-page, never a scan over existing vPEs.
        """#)

        DocText(#"""
        That geometry is necessary correctness evidence for direct injection. An inherited table deliberately clears the zeroing transition because its entries are already populated, while a newly allocated table is published with zeroing only after the memory composition has made the zero bytes visible at the required cacheability and shareability. Indirection does not itself prove backing: the composition must allocate the level-two pages covering every vPE it maps, on every redistributor copy of the level-one table, before VMAPP can use the identifier. Width evidence from GICD_TYPER2 still gates every vPE-bearing ITS command.
        """#)

        DocText("Architectural time").docHeading(1).tocID("architectural-time")

        DocText(#"""
        Host monotonic time is the physical counter and host deadlines use the EL2 physical timer CNTHP. CNTVCT is exposed only for composition code that has proved the fixed VHE host regime in which the virtual-count view has the required meaning. CNTVOFF_EL2 remains owned machine state and is published only by exact write/readback, never zeroed incidentally as part of another operation.
        """#)

        DocText(#"""
        User counter access is a deliberate grant field in CNTHCTL_EL2. Publishing access preserves unrelated hypervisor controls and proves the complete resulting value. The architecture package does not decide whether user processes may read counters; it makes the grant boundary exact so the time package cannot accidentally expose more than intended.
        """#)

        DocText(#"""
        Guest architectural timers are separate machine state, not a reuse of the host CNTHP deadline timer. The architecture surface models CNTV/CNTP compare and control exactly: ISTATUS is derived output rather than writable policy, a disabled timer never asserts merely because its comparison is true, masking changes interrupt output without clearing status, TVAL writes sign-extend exactly thirty-two bits and add modulo the counter width, and a virtual timer compares the physical count minus CNTVOFF_EL2 rather than the host physical count directly. CNTHCTL_EL2's lower-level policy is encoded with its real polarities — physical counter/timer bits are positive permissions, while virtual counter/timer bits are positive trap controls — so a direct-virtual/emulated-physical guest cannot be confused with a fully passed-through machine. Trapped MRS/MSR syndromes decode to the exact frequency, counter, control, compare or TVAL register with direction and target register preserved; unknown system-register encodings remain generic exits rather than being forced into timer emulation. Access routing composes those surfaces in architectural order for the non-TGE guest regime: EL0 first honors CNTKCTL and can trap to guest EL1, then CNTHCTL applies positive physical permissions or positive virtual trap controls to reach EL2, and only an accepted write to a read-only counter or frequency register becomes undefined. CNTKCTL_EL1 is separate per-guest architectural context: its low field carries the EL0 counter and timer grants plus the virtual-counter event-stream enable, direction and selected counter bit. Tarwin preserves those event semantics exactly, generating output only when the selected CNTVCT bit changes in the programmed direction and publishing CNTKCTL as complete vCPU context rather than merging stale event state. The behavioral emulator implements the same register semantics in fixed storage for trapped timer frames, dispatches decoded MRS/MSR traps across the complete physical and virtual pair, and reports counter or frequency writes as architecturally undefined guest writes. Every mutation is atomic with the interrupt-level transition accepted by its consumer: a refused line transition commits neither register nor line state, while an offset write uses the new virtual-counter view for that transition. Snapshots store only compare, ENABLE/IMASK and CNTVOFF because ISTATUS and interrupt-line acceptance are derived or composition state; restoration deliberately starts with no accepted line transition and the first serialized update rebinds output exactly. Register publication writes compare before control so an enabled timer never arms a stale compare value, and readback proves the writable control bits while allowing hardware to derive ISTATUS immediately. Capture, migration, virtual-interrupt injection and the choice of direct or emulated physical timer remain serialized hypervisor composition proofs.
        """#)

        DocText("Watchdogs, metering and lockup evidence").docHeading(1).tocID("watchdogs-metering")

        DocText(#"""
        The generic watchdog is modeled as control and refresh frames with architecturally exact register offsets and widths. A watchdog operation is MMIO evidence, so width, alignment and kernel-range membership are checked before the scalar access. Refresh and compare programming are separate operations; composing them into a keepalive or escalation policy belongs to the power and panic owners.
        """#)

        DocText(#"""
        PMU-based hard-lockup and instruction-meter surfaces expose counter selection, event typing, overflow state and bounded control sequences. They do not infer causality. A hard-lockup source is evidence that a CPU failed to make progress under a policy chosen elsewhere; instruction-meter evidence is accounting input, not a completed scheduler charge.
        """#)

        DocText("General performance counters").docHeading(1).tocID("performance-counters")

        DocText(#"""
        General PMU sessions are fixed-width architecture evidence rather than an assumed Linux-style perf implementation. PMCEID0 and PMCEID1 expose the architectural common events the part really implements; implementation-defined event numbers are admitted only behind nonzero CPU-model evidence supplied by the composition that owns that table. A migratory or machine-wide session is admitted only from the fixed-size processor-set intersection: the usable counter count is the minimum on any online CPU and the two architectural event-support words are intersected bit by bit, so a boot CPU cannot publish a counter or event another core lacks. Counter allocation is a bounded bitmap, never a scan over sessions, and high counters are reserved for watchdog or native-probe owners by policy rather than overwritten by a later allocation.

        PMEVTYPER privilege filtering is explicit. User sessions exclude EL1 and admit host EL0; kernel sessions exclude EL1 and EL0 while setting NSH for Tarwin's non-secure EL2 kernel; system sessions combine those host scopes without silently charging guest time. Counting sessions widen wrapping 32-bit evidence in software. Sampling sessions load the negated period, enable the exact counter interrupt bit and require overflow bit, counter enable, interrupt enable and event-type ownership before consuming a shared PMU interrupt. A restart verifies the reload and enable evidence, and a failed read never invents continuity for the missing interval.

        The shared overflow line is routed by fixed architectural counter bits, not by scanning performance-session objects. A CPU-local router has thirty-one slots because that is the architectural counter maximum; only unarmed sampling sessions can be installed, and arm, read, stop and removal then pass through the router so the stored ownership evidence cannot diverge from the hardware transition. One service samples PMOVSCLR once, services exactly the pending registered bits, and reports unowned bits, registered-but-foreign ownership, restart failure, accepted samples and composition sink loss as distinct bitmaps. Sample evidence is delivered one item at a time to a bounded sink rather than staged in a variable-size interrupt-stack array, with the same ownership-first ordering for ordinary frame chains and guarded-control corroboration. Migration and object lifetime remain composition policy; the architecture owns exact CPU-local attribution and refusal.

        The PPI itself is a shared architecture route rather than an ownerless private line. Firmware's exact interrupt becomes a CPU-local object whose kind must be PMU overflow; the line is installed masked at the hard-lockup priority, publication drains stale pre-ownership pending state and is a bounded write-proven enable before any owned counter is armed, and service masks delivery before reading PMOVSCLR once. That one snapshot is supplied to both the hard-lockup owner and the fixed-bitmap sampling router, so a counter that overflows while another owner is being restarted cannot be retrospectively attributed to the interrupt already in progress. A composition that registers the watchdog counter as a sampling counter is contradictory ownership and is refused before hardware is touched. Pending bits admitted by neither owner are never acknowledged: they remain foreign or corruption evidence, including the architectural cycle-counter bit whenever its singular owner is absent or unproved, and the shared service fails closed with delivery still masked rather than rearming an unattributable source. Only when every pending bit is owned and every admitted owner has finished does the route prove delivery enabled again; if that completion evidence fails, the already exact counter evidence is still carried but overflow delivery is treated as unavailable rather than guessed.

        The bare-metal performance-overflow execution probe closes the machine side of that contract instead of simulating it. Two general counters receive the same system-scope cycle event, period and simultaneous enable write on QEMU virt; the first real vector-entry service must sample both bits in one PMOVSCLR snapshot, prove event, global-control, overflow, interrupt-enable and counter-enable ownership independently, acknowledge and reload each exact bit, and restart both bits. Repeated overflows prove continuity, delivery at the watchdog priority passes the ordinary-interrupt mask, and teardown admits no further interrupt. Machines without the architectural PMU report absence rather than passing through a model assumption.

        PMCCNTR_EL0 is a separate architected cycle counter, never event counter thirty-one in the indexed PMEVCNTRn namespace. Its bitmap position is thirty-one in PMCNTEN, PMINTEN and PMOVS, but its value and privilege filter live in PMCCNTR and PMCCFILTR. The cycle-counter session therefore has its own exact register surface: PMCR.LC selects the architectural sixty-four-bit counting mode while the independent general-event counters keep PMCR.LP clear, PMCCFILTR carries the same host user/kernel/system scope bits, and sampling periods use the full-width negated-load contract. Because the counter is singular rather than scarce, it is not allocated from the general-counter bitmap; a CPU-local overflow router either registers its one sampling owner or leaves bit thirty-one explicitly foreign. The complete shared-overflow form services bit thirty-one and the indexed counter bits from the same masked PMOVSCLR generation, so cycle samples receive the same ownership-first frame and guarded-control chain treatment without destroying unattributed overflow evidence.
        """#)

        DocText("Call-chain capture").docHeading(1).tocID("call-chain-capture")

        DocText(#"""
        Sampling evidence includes a bounded AArch64 frame-pointer chain. Element zero is the interrupted program counter; later entries are link values in caller order. The walker validates the ABI shape before trusting it: frame records are sixteen-byte aligned and wholly inside the sampled stack window, caller frame pointers move upward because the stack grows down, a zero initial frame pointer is the complete ABI root, and a zero link value or non-monotonic pointer is corruption evidence rather than another frame. Memory itself is supplied through a safe composition primitive, so capture in interrupt context never faults and never follows a stale or attacker-controlled frame pointer outside the sampled stack.

        Capture is fixed-depth evidence, not a best-effort infinite walk. A depth limit preserves every proven frame and says so explicitly; unreadable, invalid or cyclic chains retain partial caller evidence with a distinct termination reason. This is the architectural input that a PerformanceSession serializes beside its counter identity and sample ordinal.

        FEAT_GCS corroboration is a separate bounded walk over the interrupted context's live guarded-control stack. GCSPR names the next entry hardware would pop; because pushes move downward and pops advance upward by eight bytes, live return entries are read from GCSPR upward in memory. The walker validates the guarded window, eight-byte entry alignment, A64 instruction alignment and the composition-selected user EL0 or kernel EL2 pointer. An all-zero entry is the architectural end-of-stack marker, while a valid cap token is filtered as stack-switch control evidence rather than emitted as a PC. Unreadable, malformed or out-of-window entries terminate with the already proven prefix intact rather than turning exception-shaped data or unrelated memory into a return address. Safe memory authority still belongs to the composition: ordinary frame memory and guarded memory may need different non-faulting readers, but the architecture owns the exact chain shape, cap filtering and termination evidence. The kernel-shadow-stack QEMU probe does not accept the ordering as a tautology: at a live kernel trap it compares the walk with the interrupted call's independently captured x30 return target, and at user syscalls it reads through unprivileged user-load authority while comparing a checked user call and its completed pop with the known user-virtual return position.
        """#)

        DocText("Statistical profiling").docHeading(1).tocID("statistical-profiling")

        DocText(#"""
        Arm SPE is the statistical-profiling extension used when the machine proves it. Discovery is exact hardware evidence: ID_AA64DFR0_EL1.PMSVer admits only the architectural versions whose contract the port implements, PMBIDR.P refuses a buffer owned by a higher exception level, alignment and maximum-record encodings are bounded, unknown counter, interval, record-format, alternative-clock or buffer-error-reporting encodings fail closed, call-return and previous-branch-target capability remain distinct PMSIDR facts, and PMSEVFR support is measured only after profiling and the buffer are quiesced. Format zero is the only stream admitted to the packet decoder. The implementation never assumes that an unknown future encoding is merely a larger version of the one it knows.
        """#)

        DocText(#"""
        Tarwin's host execution regime makes PMSCR_EL2 the control boundary. E2SPE profiles the non-secure EL2 kernel and E0HSPE profiles host EL0 user work; PMSCR_EL1 is guest-control evidence, not a synonym for Tarwin's kernel and user boundary. Session scope is therefore explicit as user, kernel or system. Guest attribution and the entitlement decision that permits kernel, physical-address or machine-wide collection remain composition responsibilities rather than hidden architecture defaults.
        """#)

        DocText(#"""
        A profiling session that can migrate or run system-wide is not admitted from the boot CPU's discovery alone. The processor-set accumulator folds every online CPU's exact capabilities in fixed scalar storage: architectural version and optional feature bits are the common subset, implemented event bits are intersected, buffer alignment, maximum record size and the recommended minimum interval use the largest requirement any CPU imposes, and the sample-count width uses the narrowest implementation. Buffer-error behaviors remain a union of every observed kind, while alternative-clock support is uniform only when every CPU agrees. Raw PMSIDR and PMBIDR values are deliberately absent from that machine-wide answer because merging unlike register images would manufacture evidence no single CPU supplied. Program and buffer validation accept either one CPU's exact capabilities or this machine-wide operational intersection through the same architectural rules.
        """#)

        DocText(#"""
        A sample interval is represented in operations, must fit the narrowest admitted PMSICR width and is encoded once into PMSIRR's architectural field. Type, event, inverse-event, inverse-data-source and latency filters are admitted only when PMSIDR says they exist, and event bits are checked against the measured implementation mask. Random interval perturbation requires exact-random evidence and discard-on-full requires SPEv1p2. Unsupported configuration is refused before a register write exists; no profile is silently degraded into a different measurement.
        """#)

        DocText(#"""
        Profiling buffers are pinned contiguous virtual memory with a base aligned to the implementation's write alignment and an end exactly representable in PMBLIMITR. The architecture surface programs the buffer before enabling record generation, verifies every ownership-significant readback, stops generation before draining, and treats impossible pointer evidence as corruption rather than as a byte count. Interrupt service decodes PMBSR without clearing it: loss, collision, buffer-full, translation-fault and malformed event evidence remain intact until the performance-session owner has consumed the bytes. The raw event class and management-specific syndrome remain visible beside the typed classification so fault detail is not erased by categorization. Rearming makes the pointer and limit sane first, clears the syndrome second and only then re-enables profiling. This ordering is the difference between exact sampling evidence and records written over memory their consumer has not finished reading.
        """#)

        DocText(#"""
        The profiling-buffer PPI is joined to a session by an explicit interrupt route rather than by an implicit convention. The route admits only the firmware binding whose source kind is statistical profiling, claims that scarce private identifier exactly once, installs the redistributor line masked, arms the profiling registers before publication and then enables the line. If line publication cannot be proved, it stops the profiling source again rather than leaving a producer with no delivery owner. Service masks the PPI before reading PMBSR, distinguishes a foreign INTID, mask failure, a quiescent source and owned buffer evidence, and leaves PMBSR intact while the performance-session owner consumes the bytes. Completion rearms the buffer before re-enabling the level-sensitive line; a refused rearm keeps both producer and line stopped, while a failed completion stops profiling and carries the exact drain evidence. This is the composition boundary that prevents a level interrupt storm, an unowned producer or a buffer overwrite from being mistaken for sampled data.

        The bare-metal statistical-profiling execution probe exercises that ordering on the architectural profiling PPI. It cold-installs the level-sensitive line masked at profiling priority, performs exact discovery and optional-filter readbacks, programs a 2 KiB aligned fill buffer and a bounded operation interval, and publishes the line only after the PMSCR_EL2 program is proven. In the real vector-entry service it masks the redistributor line before PMBSR is read, requires the full-buffer syndrome and in-range byte count while the status remains set, rearms pointer, limit, status and control in order, re-enables the line and only then writes EOIR and DIR. Repeated fills prove restart continuity, delivery passes the ordinary-interrupt priority gate, teardown is silent, and a machine without admitted FEAT_SPE evidence reports absence rather than failing or simulating the source.
        """#)

        DocText(#"""
        Drained bytes become architectural packets through an allocation-free cursor rather than through profiler policy. The decoder implements short and extended packet headers, the power-of-two payload-size field, little-endian payload reconstruction, end and padding packets, timestamps, event and data-source payloads, context and operation-type packets, address packets, latency counters and extended indices beyond the short three-bit space. It distinguishes a truncated tail from malformed bytes: truncation retains the offset for a later drain, while malformed input never invents resynchronization by skipping forward. Alignment padding is decoded against the virtual address of the original profiling buffer, because copying bytes to an aligned host snapshot must not change where the next architectural packet begins.

        Semantic interpretation stays exact evidence. Address indices are exposed as instruction, branch-target, data-virtual, data-physical or previous-branch-target evidence, with exception-level, non-secure, cacheable-home and page-attribute bits separated from the low address bits. Latency indices distinguish total, issue and translation latency while preserving the raw counter payload for implementation-width policy. Event packets expose the architectural event bits and preserve unassigned implementation bits rather than discarding them. Operation packets expose branch condition and call-return shape, memory-operation subclasses including memcpy, memset, tagging and guarded-control-stack forms, and scalable-vector or matrix subclass lengths where those fields exist; because operation payload bits are class- and subclass-specific, inapplicable meanings are nil rather than false. Unknown indices remain unknown evidence with exact framing. A record scan skips separation padding and commits only a complete END-terminated byte range, so a truncated tail can be retained across drains without advancing past evidence. A one-pass evidence aggregate can fold that architectural record into fixed-size occurrences: first, last and exact repetition count are retained for timestamps, events, data sources, valid EL1/EL2 context identifiers, operations, addresses and latency kinds, while reserved context indices and unknown address, counter or operation indices remain counted unknown evidence and unique-value conveniences become nil when repetition makes one answer ambiguous. The aggregate does not copy variable-length packets or choose policy; it is the exact boundary at which a composition can ask for the sampled instruction address. Timestamp clock policy, final sample attribution and serialization into PerformanceSession remain composition work outside the architecture package.
        """#)

        DocText("Scale discipline").docHeading(1).tocID("scale-discipline")

        DocText(#"""
        Controller operations are indexed and fixed-size. Redistributor and distributor register selection is arithmetic over the interrupt identity; ITS command construction is bounded by the command's fixed qwords; invalidation and IPI publication do not scan unrelated interrupts. Where a table grows with the implemented interrupt identifier width, allocation shape is validated once and per-operation cost remains constant.
        """#)
    }
}
