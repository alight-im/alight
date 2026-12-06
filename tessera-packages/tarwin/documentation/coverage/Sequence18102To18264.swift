import DocKit

/// Landed Tarwin evidence supplement for 18102–18264.
///
/// Converted from `tessera-packages/tarwin/docs/coverage.md` lines 1994-2096.
/// The markdown original remains the canonical ledger until the DocKit pipeline
/// renders this tree end-to-end; do not delete it yet.
@DocPage(title: "Tarwin coverage sequences 18102–18264", path: "tarwin/coverage/sequences-18102-18264")
enum CoverageSequence18102To18264 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Landed evidence supplement: sequences 18102–18264").docHeading(1).tocID("landed-evidence-supplement-sequences-18102-18264")

        DocText(#"""
        The table above remains the milestone summary; this supplement records the Tarwin implementation evidence landed after the previous supplement without changing the release-blocked status.
        """#)

        DocText(#"""
        Platform, boot and security evidence: SMP machine-composition heart duplicate checks are indexed at processor scale. Early-boot composition validates mutable CPU-startup state against immutable handoff and admitted inventory memory before any doorbell or publication write, and overlap evidence outranks downstream identity evidence. Protection-key activation composes per-CPU x64, aarch64 and hosted proofs into exact machine-wide admission; CPU mitigation seed composition is fixed-storage and allocation-free. rv64 has exact Sstc comparator readback, host-proven kernel control transfer and QEMU/OpenSBI instruction-cache publication; aarch64 counter grants distinguish counter reads from timer-register frames and prove complete writes by readback. x64 user protection keys now carry exact CPUID/XSAVE evidence, keyed user leaves, PKRU context state and QEMU execution evidence, while aarch64 data-cache maintenance executes exact-range clean, flush and whole-line invalidate operations on QEMU. DICE issuance refuses overlapping input and output before writing, so a certificate or evidence output cannot destroy its CDI or alter the input chain it copies. Firmware boot-probe compilation now uses the machine-wide compile queue. These remain emulator and hosted-machine development gates, not physical acceptance.
        """#).docListItem()

        DocText(#"""
        Memory, scheduler, time and lifecycle evidence: compressed-pool evacuation victim selection is indexed or bounded by fixed shard geometry rather than compressed population, target selection uses exact occupied-shard buckets, indexed and compatibility paths share one eligibility rule, and empty shards are never targets. Aging cadence adapts across pressure transitions by counting elapsed passes, accelerating immediately under critical pressure without restarting or doubling aging when pressure relaxes. Power-service and thermal deadlines are Boot-clock sources of the deep per-CPU timer lanes, with exact serialized comparator programming and fail-closed ownership evidence. The 65,536-timer process maximum has hosted boundary, cleanup, generation-reuse and concurrent-owner evidence. Hotplug evacuation is benchmarked at the section 32 processor ceiling. The hosted kernel scheduler has one validated boot composition that pins its storage, derives one processor description per hosted CPU, converts machine time before initialization, rejects machine-shape mismatch and starts secondary CPUs in the scheduler idle context. Lifecycle jetsam and job-kill termination lookup now run inside one object read epoch, so a recycled process slot cannot redirect termination to a later occupant; deferred standing and footprint-violation work uses the same exact-live barrier for its constant task-space access.
        """#).docListItem()

        DocText(#"""
        IPC, LibTessera and hosted user-mode evidence: failed early-service bootstrap closes channel-pair and endpoint ownership exactly. The hosted Mach surface covers send-possible notifications and receive queue limits; removable file servers run on synchronous dedicated workers, compose in process with fresh stable rings and stop old workers before ring memory is released or new media are scanned. The hosted system-call gate composes verified rewrite, enrollment, audited endpoint registration and task transfer, pumps ready continuations at kernel ticks, and refuses foreign, dead or duplicate endpoint registration on a real booted hosted kernel. Ring channel operations are proven in the target probe and that validation now compiles embedded-safely under `-no-allocations`. Link-closure rollback has repeated-cycle exactness evidence. The 65,536-handle per-process default has exact hosted boundary, whole-refusal, exit-drain and concurrent-owner evidence. None of this is yet a complete signed guest application userland.
        """#).docListItem()

        DocText(#"""
        Device, input, storage and I/O evidence: ALPS protocol versions 5 and 7 join the PS/2 precision-touchpad driver, with version 7's four contact slots tracked exactly by balanced position matching. PCI hot-plug slot facts and reset routes are carried in machine inventory from enumeration rather than rescanned after device state changes. SCMI pin control resolves firmware states, indexes string-named device-tree resources once at startup, refuses unsupported electrical evidence rather than partially applying it, and requests pin ownership pin by pin across group boundaries. macOS media keys forward as a fifteen-control Consumer-page HID device with exact press state, descriptor and focus-loss release behaviour. Block QoS policy and termination publication join the task-lifecycle worker edge with exact fixed-capacity overflow state.
        """#).docListItem()

        DocText(#"""
        Hypervisor, graphics and reference-machine evidence: nested virtual-machine composition covers hardware redirection, outer-first interception, exact budget boundaries and correct control-page fault publication, with entry validation driven through the real machine run result. Migration gains its exact authenticated control-plane stream and exactly-once reconnect semantics. Hosted translation shootdowns have machine bindings and their malformed-input, offline-target, mismatched-machine and abandonment/repair failure edges are proven. Hosted scanout backing ownership is bound to output generations and real Metal textures, external-copy ownership drains exactly, stale scanout is invalidated before drawable presentation, and TVISA operand-byte decoding follows the exact 16-byte encoding contract. MPTCP receive memory is bounded by the session receive buffer without losing forward progress under reassembly pressure. These are host/emulator composition facts, not hardware GPU or confidential-machine acceptance.
        """#).docListItem()

        DocText(#"""
        Loader, packaging, update and conformance evidence: the platform gate audits harness coverage of tree entry points, scans adjacent integration roots and runs hosted driver and kernel conformance suites over production code. End-to-end boot validation compilation uses the shared compile queue; hosted validation preserves declared evidence, separates `not-verified` from failure, terminates whole timed-out process groups and records machine-readable verdicts. Hosted conformance isolates each case's strict report in a dedicated capture file. Independent mirror trains validate in parallel without changing canonical output or first-failure identity; boot-set composition streams large members, train publication is bounded to the signed 52-train window, refused artifacts are revalidated through the manifest before refetching, and release-layout production, reproduction checking and inventory hashing parallelize only independent lanes. The per-train image cache has direct identity, eviction, saturation, stale-release and scale evidence; this strengthens section 7.2 mechanism evidence but does not prove a signed kernel boot to user space.
        """#).docListItem()
    }
}
