import DocKit

/// Conceptual documentation for x64 user-counter access, stop-stack topology
/// and translation access/dirty evidence.
@DocPage(title: "x64 counters, stop stacks and translation evidence", path: "tarwin/arch-x64/counters-stacks-evidence")
enum X64CounterStacksEvidenceGuide {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        Three x64 mechanisms are small in code but easy to place in the wrong layer: whether user code may execute RDTSC, whether the stop handoff has two valid pinned stacks, and what the paging hardware's accessed and dirty bits prove. The architecture package owns the exact instruction, register, entry and topology facts. It does not own time conversion, probe or process policy, backing storage lifetime, or the invalidation and accounting decisions of memory management.
        """#)

        DocText("User timestamp-counter access").docHeading(1).tocID("counter-access")

        DocText(#"""
        x64 exposes user timestamp-counter access through CR4.TSD, an inverse grant. Clearing the bit lets RDTSC execute in user code, and lets RDTSCP do so on machines that separately enumerate that instruction; setting it makes architecturally present timestamp-counter instructions privileged. There is no separate grant for reading a physical counter, a virtual counter or programming a timer. Tarwin therefore models only two exact states and treats timer programming as supervisor state in every configuration.
        """#)

        DocText(#"""
        The publication operation replaces exactly the TSD field in a complete CR4 value, preserving every unrelated control owner, performs the write and requires readback equality before reporting success. Feature admission is separate from the write shape. The process-visible monotonic-counter grant requires CPUID timestamp-counter and invariant-TSC evidence; even that pair is not frequency conversion or cross-CPU synchronization proof. tarwin-time remains responsible for intersecting machine-wide synchronization evidence, choosing ordering fences and converting raw samples to Tarwin Monotonic time. `x64TimestampCounter` is deliberately a raw sample primitive, not a clock service.
        """#)

        DocText(#"""
        This split prevents two common failures: hiding a frequency or synchronization assumption inside a control-register bit, and conversely refusing user access forever because clock composition is incomplete. Disabling the instructions is always the closed state. Granting them is precise architectural capability whose use is gated by higher-level time evidence.
        """#)

        DocText("Stop-stack topology").docHeading(1).tocID("stop-stacks")

        DocText(#"""
        The x64 stop handoff uses two kernel-only write-back data stacks, each exactly two 4 KiB pages: an outgoing stack that carries the captured frame and a fresh scheduler stack whose top is the handoff destination. `X64StopStacks` validates this shape against the kernel translation object rather than trusting addresses supplied by composition. Each stack must begin above an unmapped guard page in the machine's kernel half, use contiguous nonzero physical backing within the admitted physical-address width, and have every byte mapped by the exact non-global writable non-executable 4 KiB leaf the topology requires.
        """#)

        DocText(#"""
        The two runs must be disjoint in both virtual and physical space. Validation follows the paging mode actually admitted by the machine: LA57 uses the five-level kernel base and LA48 uses the four-level base. Large-leaf aliases at 2 MiB and 1 GiB are rejected at the guard addresses so a huge mapping cannot silently cover an apparently absent base-page entry. Pinning, ordinary alias exclusion, DMA exclusion and retention until every pending handoff has drained remain composition obligations because they are not encoded in the translation leaf bits.
        """#)

        DocText(#"""
        A handoff destination is produced only for the physical root that was validated and for a frame inside the outgoing stack with the fixed 64-byte `X64TrapLayout` alignment and room for its complete allocation. The answer is the top of the scheduler stack. The operation performs no copy and no stack switching; it is the architectural proof consumed by the composition that owns the handoff.
        """#)

        DocText("Accessed and dirty translation evidence").docHeading(1).tocID("translation-evidence")

        DocText(#"""
        An x64 paging walker sets accessed on every use of a valid leaf and dirty on every write. Unlike architectures with a software-access fallback, x64 has no writable-untracked state and no feature mode to negotiate. The architecture surface therefore exposes exact evidence operations rather than emulating another ISA's permission-trap protocol. `x64LeafAccessed` decodes evidence only at a valid leaf level whose frame encoding is possible in the machine's physical-address width, including the reserved alignment bits of a large page; malformed entries are refused rather than normalized. `x64ClearingLeafAccess` clears exactly bit five while preserving translation, permissions, memory type, protection keys, software bits, implemented reserved bits and dirty state.
        """#)

        DocText(#"""
        Dirty state is deliberately ternary. A valid writable leaf is clean when D is clear and dirty when D is set. A W-clear/D-clear leaf is not writable. A W-clear/D-set leaf is not ordinary read-only memory: it is x64's shadow-stack encoding. Classifying it as read-only would erase the distinction CET depends on. Every dirty transformation refuses that encoding rather than widening or normalizing it.
        """#)

        DocText(#"""
        `x64DirtyAfterWriteEntry` is the exact machine-model transition and comparison oracle for the first write. `x64DirtyRearmedEntry` clears only D after the owner has consumed the evidence, and `x64DirtySealedReadOnlyEntry` clears both W and D so sealing cannot accidentally construct shadow-stack memory. Neither function performs a table walk, store or TLB invalidation. Live-table edit serialization and the required invalidation remain memory-management obligations; without them a stale translation can retain evidence or writability that the new entry appears to remove.
        """#)

        DocText(#"""
        Dirty-tracked user constructors publish ordinary writable non-executable memory with accessed already set because the fault publishing the leaf is itself the access, while D starts clear so the first subsequent write is exact hardware evidence. Large pages are independent translation grains: a dirty 2 MiB or 1 GiB leaf proves that translation was written, not which constituent base page changed, and the evidence cannot be extrapolated across a split without fresh tracking. Device mappings are refused because they are not ordinary tracked memory objects. Whether publication itself should count as object dirtiness is memory-management accounting policy, not an architectural bit hidden in these constructors.
        """#)

        DocText("Evidence boundaries").docHeading(1).tocID("evidence-boundaries")

        DocText(#"""
        Host tests can prove bit-exact transformations, CPUID decoding, refusal without mutation, LA48/LA57 topology and large-leaf grain behavior. They cannot prove that a real machine's walker performs those transitions. `tests/HardwareEvidenceProbe` closes that gap for the access/dirty contract: it clears tracking evidence in a live 2 MiB large leaf of the harness's own stage-one table and in a 4 KiB base leaf the probe publishes beneath it, both through the production transforms, then requires the machine's walker to set accessed alone on a read, to make the leaf exactly equal to the production `x64DirtyAfterWriteEntry` oracle on a write and to observe a fresh write as dirty again after a production re-arm and invalidation. A machine whose walker cannot perform the architectural update is therefore a failed probe, never a silent zero measurement. Machine-wide TSC synchronization and correct stop-stack pinning or draining remain boot and integration evidence. Keeping the distinction visible is what allows the small x64 primitives to be strong exact oracles instead of quiet policy.
        """#)
    }
}
