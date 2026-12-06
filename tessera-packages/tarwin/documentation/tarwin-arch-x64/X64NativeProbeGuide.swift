import DocKit

/// Conceptual documentation for the x64 architecture boundary used by native
/// probe dispatch, helper lookup and trap recovery.
@DocPage(title: "x64 native-probe machine boundary", path: "tarwin/arch-x64/native-probes")
enum X64NativeProbeGuide {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        A native probe runs in kernel mode on the CPU that observed its hook. It may interrupt ordinary kernel work and may itself be interrupted, so the architecture boundary must answer two questions without allocation, locking or knowledge of the probe package's Swift types: which helper frame is current on this CPU, and how a trap inside signed probe text returns control to the dispatcher. Tarwin keeps those questions in the x64 port because they are CPU-local machine facts, while probe verification, image pinning, map ownership and hit policy remain above the architecture layer.
        """#)

        DocText("Dense logical processors").docHeading(1).tocID("logical-processors")

        DocText(#"""
        x64 hardware names processors by x2APIC identifier. Those identifiers are architectural and may be sparse, noncontiguous or unrelated to the order in which boot composition brought CPUs online. Probe dispatch tables are fixed dense kernel arrays, so they are indexed by the composition's zero-based logical processor number instead. The x64 per-CPU control block carries that number beside the entry assembly's stack and speculation words. Publishing it is not a second processor identity system: it is the fixed table index of a CPU already admitted by machine composition.
        """#)

        DocText(#"""
        The same distinction matters to the observer platform. A probe hit reports the dense logical processor that can index the dispatcher's slots, not the x2APIC ID. Machine startup remains responsible for proving that the logical numbers are unique, bounded by Tarwin's 4,096-processor ceiling and stable for the life of the boot.
        """#)

        DocText("Helper-frame publication").docHeading(1).tocID("frame-publication")

        DocText(#"""
        The probe package owns helper frames and the dispatcher slots that make them current. The x64 port cannot depend upward on that package, so boot composition publishes only the table's architectural shape into each CPU's control block: base address and slot count. The table entries are pointer-sized and indexed by logical processor. Publication is validated completely before any control word changes. The base must be aligned, nonzero and canonical in the kernel half of the paging mode the machine admitted; the inclusive end must fit in the address space; and the CPU's logical processor must name an entry inside the table. LA57 storage may therefore use the wider five-level kernel half rather than being forced into the four-level intersection.
        """#)

        DocCode(#"""
        admit every CPU and assign its dense logical number
        create the probe dispatcher in pinned storage
        on each CPU, publish its logical number and the dispatcher slot table
        only then arm a hook that can enter native probe text
        """#, language: "text")

        DocText(#"""
        Publication precomputes the running CPU's slot address and installs it after the table shape. `tarwin_probe_current_frame` then reads exactly two aligned pointer words on the hot path: that CPU-local slot-address control word and the current-frame word it names. It has no lock because a CPU writes only its own slot and a hit cannot migrate while it executes. A nested hit saves and restores the interrupted slot in execution order. If publication was never installed or has been withdrawn the control word is zero and the answer is nil; helper entries then do nothing and the hit fails closed. Like the adjacent entry-stack words, the kernel-private slot address is validated at publication rather than re-audited on every helper call.
        """#)

        DocText(#"""
        Withdrawing the table is a teardown operation after every hook using it has been unpublished and drained. The precomputed slot clears before the stale shape words, so a late helper cannot mistake a half-withdrawn publication for authority. This is not a live reconfiguration protocol: probe storage is pinned for the period in which any hit can enter.
        """#)

        DocText("Trap recovery").docHeading(1).tocID("trap-recovery")

        DocText(#"""
        Probe text is allowed to contain trap instructions as the compiled evidence of impossible verifier refusals. A trap whose program counter lies in the image currently running on this CPU is therefore a failed hit, not a kernel panic. The probe dispatcher owns the decision and returns a recovery landing pad plus the saved trampoline state. The x64 frame operation is deliberately narrower: for a kernel-origin frame it writes that program counter to RIP, writes the trampoline state to RDI, and leaves the interrupted stack pointer, interrupt-enable state, error evidence and all other registers unchanged.
        """#)

        DocText(#"""
        FRED carries whether the interrupted control flow was waiting for ENDBR64 in its CS auxiliary word. That expectation belongs to the trapping instruction stream. Redirecting to the fixed recovery pad clears only that bit and preserves the selector and stack-level evidence. Legacy delivery has no corresponding frame word. The architecture cannot prove that the target is the probe package's landing pad; naming the correct `ProbeTrapResume` answer is the dispatcher integration's obligation. The frame operation proves only that the target is canonical kernel text for the machine's paging mode.
        """#)

        DocText("Layering and evidence").docHeading(1).tocID("evidence")

        DocText(#"""
        This boundary deliberately does not make the x64 package understand probe maps, helper vector layout, verdicts, image extents or signing. Such knowledge would invert the kernel's package layering. Equally, the probe package must not reach through GS base or guess x64 control offsets. The publication API is the whole bridge: architecture owns CPU-local machine access, probe dispatch owns frame lifetime, and kernel composition performs the one pinned-storage connection at boot.
        """#)

        DocText(#"""
        Host tests prove layout parity with the entry assembly, exact validation and refusal without partial output, four- and five-level canonical evidence, indexing across the whole 4,096-processor ceiling, kernel-versus-user trap admission, preservation of interrupted state and the FRED landing-pad bit. Those tests are necessary composition evidence but not machine execution evidence. A booted x64 native-hit probe still has to execute the exported symbol, enter signed text through the probe trampoline and recover from a real architectural trap before this path can be called target-proven.
        """#)
    }
}
