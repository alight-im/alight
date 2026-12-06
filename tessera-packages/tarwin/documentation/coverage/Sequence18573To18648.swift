import DocKit

/// Landed Tarwin evidence supplement for 18573–18648.
///
/// Converted from `tessera-packages/tarwin/docs/coverage.md` lines 1272-1394.
/// The markdown original remains the canonical ledger until the DocKit pipeline
/// renders this tree end-to-end; do not delete it yet.
@DocPage(title: "Tarwin coverage sequences 18573–18648", path: "tarwin/coverage/sequences-18573-18648")
enum CoverageSequence18573To18648 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Landed evidence supplement: sequences 18573–18648").docHeading(1).tocID("landed-evidence-supplement-sequences-18573-18648")

        DocText(#"""
        The table above remains the milestone summary; this supplement records the Tarwin implementation and harness evidence landed after the previous supplement without changing the release-blocked status. Documentation-only folds, public-mirror and Cairn infrastructure work, and non-Tarwin framework work in the same sequence range are not listed as implementation evidence.
        """#)

        DocText(#"""
        Boot, processor and memory evidence: device page requests that need an ordinary frame now wait through the same reclamation ladder as processor faults rather than failing immediately. The device context publishes nothing while the servicing thread waits outside the memory lock, retries as a fresh fault against current backing after reclamation and answers the ordinary exception when reclamation is exhausted or interrupted. Hosted secondary CPU composition now uses firmware-shaped asynchronous starts: the kernel entry is declared before any start, each secondary start is accepted independently, firmware's acceptance is never arrival evidence, and boot reads exact arrival order and missing CPUs from the rendezvous the arriving processors write. In tarwin-boot the device-mapping planner now reserves the unconditional guard page beneath the lowest device mapping (BO-144, copied centrally), so a device mapping cannot sit adjacent to the heap end and turn a heap or device overrun into register or heap corruption. These are host composition and hosted-machine facts, not native secondary CPU or MMU acceptance.
        """#).docListItem()

        DocText(#"""
        Loader, hypervisor and task evidence: closure-load finish refusal now has explicit whole-closure rollback evidence. After every image has bound and sealed, a refused finish withdraws installed placements newest first, unwinds bindings, closes every image exactly once, publishes no late-TLS surplus and leaves the process able to accept the same closure when room exists. The loader execution probe's late-TLS case now uses the signed ProbeLib framework's own distinct PT_TLS template inside the dependency closure rather than reusing the executable's template shape. TVISA hosted and nested interrupt delivery are compared for multiple pending interrupts in architectural order, wait-for-interrupt with a pending interrupt, non-nesting inside a handler, absent maintenance while list registers remain, masked pending interrupts and undefined nested entry without nested virtualization. The lifecycle target now has an embedded-profile compile gate for aarch64, x64 and rv64 (TA-023, copied centrally); this is freestanding compile evidence, not linked-kernel boot evidence.
        """#).docListItem()

        DocText(#"""
        Device, storage and power evidence: USB boot storage now scans multi-LUN UAS targets through REPORT LUNS, preserves sparse unit inventory and gives each served unit a logical-unit channel over the same serialized boot transport, while Bulk-Only keeps GET MAX LUN discovery and concurrent multi-command queueing remains outside the boot transport. TRFS server staging now withdraws an already granted input stage if the matching output grant is refused before publication, so no unowned stage remains with the server. DeviceKit removal batches gain DV-163 (copied centrally): independent subtrees start together in deterministic plan order, one batch generation space makes cross-subtree answers unambiguous, overlapping ownership is rejected, completion and retry are indexed rather than rescanned, driver-visible failures do not veto mandatory removal order, and `.finished` is the barrier before registry mutation. Hosted block loopbacks construct schedulers from the serving driver's canonical registration, so read-only and geometry truth is enforced at admission before the wire. Devicetree operating points preserve `opp-level` and convert exact firmware performance levels plus `clock-latency-ns` into actuator control points without inventing control values (PW-158, copied centrally). SCMI now implements the performance protocol through version 4.0, including indexed level/position translation, exact limits and pre-platform refusal of levels absent from a domain table; fast channels, statistics and notifications remain outside.
        """#).docListItem()

        DocText(#"""
        Network evidence: the multipath pipe send scheduler no longer uses growing scheduler memory (NET-124, copied centrally). Its send byte ring, 1024 issued-mapping chunks, coupled state for 32 subflows and bounded early-backup index are fixed at pipe creation; excessive session SendBuffer growth is refused when set, a full chunk list is scheduling backpressure, first-transmission assignments hold stable ring views, and TFO adoption failure rewinds its never-observed tail.
        """#).docListItem()

        DocText(#"""
        Hosted user-mode and syscall transport evidence: the hosted conformance registry now has machine-limit rows for 4,096 processors, the 2^52-byte physical-memory ceiling, 1,048,576 processes, the 8,192-thread default and 65,536-thread creator-selected process maximum, with exact boundary admission, one-beyond refusal, cleanup and concurrent hosted-processor use. The hosted I/O preflight now proves that a data image whose two anchors are damaged is refused without being reformatted: the damaged bytes remain untouched after the refused boot. Hosted event-queue benchmarks measure timer and Mach-port registration/cancellation, readiness dispatch and a gate-shaped round trip at small and large populations, and the hosted gate transport now exposes split-phase `send`/`receive` with the same request, reply validation and timeout ownership as the combined call. Split-phase and kernel-gate benchmarks measure port-set and outstanding-authorization populations for scan regressions; these are hosted scale evidence, not the release performance gate.
        """#).docListItem()

        DocText(#"""
        Diagnostics and security evidence: `tarwin-panic-inspect` renders exact validated panic evidence as one canonical line-oriented report in reader order: fixed cause and length, per-CPU registers and backtrace PCs, then kernel-log and non-placeholder trace payloads as hexadecimal evidence. Invalid evidence yields no partial diagnosis. aarch64 translation configuration now enables FEAT_S1POE when machine-wide evidence supports both it and TCR2, programs the kernel overlay register before translation with ordinary index zero unrestricted and protected indices closed, and keeps root-switch witnesses exact. Kernel-keyring operations isolate every caller byte interval from pinned keyring backing before copying, erasing, cryptographic or scratch-writing boundaries (SE-098, copied centrally); overlap is write-nothing refusal, and an overlapping installation source is not erased.
        """#).docListItem()

        DocText(#"""
        Validation harness evidence: root-gate selection is normalized once and applied before expensive equipment probes, including composite gate groups and embedded-toolchain discovery, so scoped host-only runs do not pay for deselected machine probes. A `TARWIN_GATE_SELECT` reaching no gate is now a nonzero vacuous-selection verdict rather than a green empty run. tarboot and rv64 probe compile/link invocations go through the machine-wide queue and refuse missing queue evidence rather than falling back to unqueued compilers. CI detection no longer pays a Swift-container pull for a job that only runs scripts and git queries; compile matrices retain the pinned container. Release automation validates that the active Linux toolchain is Swift 6.4.2 targeting Linux, checkpoint scanning uses artifact-list ordering as a hint while still verifying the owning run as evidence, and CI/release GitHub action references are pinned to immutable full-length commits with the pin itself machine-checked. These are validation supply-chain and cost controls, not machine behavior evidence.
        """#).docListItem()

        DocText(#"""
        Release and packaging evidence: `tarwin-image-stage` command execution is now validated end to end against a verified boot-set file: the sparse memory image's decoded boot block, copied archive bytes, zero padding, replayable measurement log, exact kernel extent, file size and RAM bound must agree. Packaging outputs are now durability ordered: files and staged trees are written below private temporary siblings, synchronized completely children before parents, renamed only after their bytes and namespace entries reach the platform barrier, and followed by synchronization up the output directory chain, with macOS's full power-cut barrier where available. A barrier failure fails the operation; release automation never receives success for output whose bytes or names were not ordered.
        """#).docListItem()
    }
}
