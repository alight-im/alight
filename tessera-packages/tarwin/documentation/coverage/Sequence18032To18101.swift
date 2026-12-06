import DocKit

/// Landed Tarwin evidence supplement for 18032–18101.
///
/// Converted from `tessera-packages/tarwin/docs/coverage.md` lines 2097-2214.
/// The strict DocKit pipeline renders this tree end-to-end. The markdown
/// original remains the input ledger for later evidence updates pending the
/// separate tree-wide markdown-retirement migration; do not delete it here.
@DocPage(title: "Tarwin coverage sequences 18032–18101", path: "tarwin/coverage/sequences-18032-18101")
enum CoverageSequence18032To18101 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocMarkdown("Landed evidence supplement: sequences 18032–18101").docHeading(1).tocID("landed-evidence-supplement-sequences-18032-18101").docAttribute("tarwin.coverage.sequence", "18032-18101").docAttribute("tarwin.coverage.item", "heading").docAttribute("tarwin.coverage.source-lines", "2097")

        DocMarkdown(#"""
        The table above remains the milestone summary; this supplement records the Tarwin implementation evidence landed after the previous supplement without changing the release-blocked status.
        """#).docAttribute("tarwin.coverage.sequence", "18032-18101").docAttribute("tarwin.coverage.item", "introduction").docAttribute("tarwin.coverage.source-lines", "2099-2101")

        DocMarkdown(#"""
        Boot, loader and release evidence: early boot composition now proves the processor-publication output and the usable-memory inventory scratch disjoint from the immutable boot-information block, the memory-map bytes and the admitted inventory artifacts before any write, so CPU publication cannot destroy the handoff authority it describes; overlap is exact pre-write refusal evidence with byte arithmetic that refuses unrepresentable extents. Boot-set verification streams archives: `tarwin-image` reads TIRA members through bounded file windows with incremental BLAKE3 hashing rather than archive-sized resident copies, and packing writes TIRA boot-set archives directly from member files in bounded memory, validating the canonical archive before atomic replacement, with `tarboot-set` wired to the streamed path. The W0 loader binds verified firmware-measurement evidence to the exact protected log prefix, derives the PCR 10 transaction from the authenticated init digest, measures the pinned W1 init image and publishes exactly one `tessera.init` event, refusing mismatched evidence before any TPM command or log mutation. Linkage validation binds the TLD1 GPU scalar count to the signed non-loaded `.tirgpu` container — absence means zero, an empty container is exactly its 16-byte TGPU header, and the metadata section is proven non-loaded and disjoint before the count is trusted — and the `.tirgpu` version bytes must match the train-note encoding version bytes the producer emits. Linux release validation now refuses runtime library search paths in release binaries, and checkpoint validation in CI is decided by artifact presence rather than run conclusion.
        """#).docListItem().docAttribute("tarwin.coverage.sequence", "18032-18101").docAttribute("tarwin.coverage.item", "evidence-bullet-1").docAttribute("tarwin.coverage.source-lines", "2103-2126")

        DocMarkdown(#"""
        Memory evidence: the compressed pool's evacuation victim heap metadata, keyed on exact free bytes, is proven stable across occupant movement: regression coverage in the compressed-segment tests now proves the bucket index across the moves an evacuation pass performs, alongside the tightened evacuation-target selection coverage.
        """#).docListItem().docAttribute("tarwin.coverage.sequence", "18032-18101").docAttribute("tarwin.coverage.item", "evidence-bullet-2").docAttribute("tarwin.coverage.source-lines", "2128-2132")

        DocMarkdown(#"""
        Scheduler evidence: kernel clusters are indexed by compact identifiers. Because the coordinator already requires compact cluster identifiers, a cluster's record stands at its identifier and no composition pass scans the machine for membership; the per-processor membership walk that built cluster lists by comparison is retired.
        """#).docListItem().docAttribute("tarwin.coverage.sequence", "18032-18101").docAttribute("tarwin.coverage.item", "evidence-bullet-3").docAttribute("tarwin.coverage.source-lines", "2134-2138")

        DocMarkdown(#"""
        Time evidence: hosted machine validation now proves deep-timer sleep comparator repair and timer coalescing with tickless silence. Sleep completion requires exact per-CPU disarm acknowledgments before secondary parking, memory self-refresh and the suspending CPU's deepest idle; resume completion requires each target CPU to republish in the new epoch and reprogram its own comparator before acknowledgment, with Monotonic standing still and Boot advancing exactly by the slept interval. Timer delivery is validated as exact §17.2 coalescing and tickless behavior on the machine: timers whose interactive-slack windows intersect are programmed as one comparator compare at the earliest closing window rather than at any deadline, no interrupt fires while the counter crosses the deadlines inside their slack, exactly one interrupt delivers every covered timer in a single drain batch at one wake-up instant, and after the batch the comparator stays disarmed however far the counter runs.
        """#).docListItem().docAttribute("tarwin.coverage.sequence", "18032-18101").docAttribute("tarwin.coverage.item", "evidence-bullet-4").docAttribute("tarwin.coverage.source-lines", "2140-2153")

        DocMarkdown(#"""
        Objects and IPC evidence: the hosted conformance harness gained an IPC depth-limits suite that drives the archived §32 depth boundaries on the hosted machine, including concurrent exercise of the shared depth limits across independent callers. The libtessera target probe now arms signal waits through the kernel observer ring backend, settles observer reports on call return and proves delayed and immediate signal completions through the submission and completion rings.
        """#).docListItem().docAttribute("tarwin.coverage.sequence", "18032-18101").docAttribute("tarwin.coverage.item", "evidence-bullet-5").docAttribute("tarwin.coverage.source-lines", "2155-2162")

        DocMarkdown(#"""
        Hypervisor evidence: the hardware outer nested coordinator is driven through real AArch64 16 KiB stage-two radix mappings, including the architecture-required split between executable inner code and writable control-page memory, and the nested composition is proven over real radix tables rather than model mappings.
        """#).docListItem().docAttribute("tarwin.coverage.sequence", "18032-18101").docAttribute("tarwin.coverage.item", "evidence-bullet-6").docAttribute("tarwin.coverage.source-lines", "2164-2168")

        DocMarkdown(#"""
        Architecture evidence: aarch64 user branch-target enforcement publishes exact BT0 state for user branch-target identification, with the EL0 fault probe proving guarded user text, exact branch-target fault frames, BTYPE capture, compatible landing pads and resumed user execution. The aarch64 user guarded-control-stack probe executes real GCS state round trips across the exception boundary on QEMU's virt machine at EL2, and is wired into `platform-tests.sh` as an assembly-only probe beside the user-copy probe. rv64 models scounteren counter grants and the supervisor timer exactly, with entry-assembly checks, and the rv64 speculation-entry probe's cost decomposition was corrected.
        """#).docListItem().docAttribute("tarwin.coverage.sequence", "18032-18101").docAttribute("tarwin.coverage.item", "evidence-bullet-7").docAttribute("tarwin.coverage.source-lines", "2170-2179")

        DocMarkdown(#"""
        Device, driver and storage evidence: PCIe shared-virtual-addressing register programming is implemented in tarwin-device with validation. The USB driver package gained the xHCI debug capability polled byte-pump engine with register and memory surfaces plus simulation coverage. SCMI pin states are indexed by firmware handle with scale tests. The PS/2 input driver supports ALPS protocol v4 touchpads. Removable-media hotplug launches are supervised in the hosted TRFS composition. Host integration coverage of the block QoS standing kick consumer proves real processes in a real kernel task space reread live standing from the production job tree and publish exactly that ceiling, with fixed projection storage failing closed rather than evicting a live generation. The read-only virtual disk stage-two harness is submitted through the machine-wide compile queue like the other direct stage-two guest wrappers, with host-suite regression coverage so direct invocations cannot bypass the queue again.
        """#).docListItem().docAttribute("tarwin.coverage.sequence", "18032-18101").docAttribute("tarwin.coverage.item", "evidence-bullet-8").docAttribute("tarwin.coverage.source-lines", "2181-2195")

        DocMarkdown(#"""
        Power and thermal evidence: the power kernel space gained a serialized observation hook after thermal state, enforcement, PowerInfo and pressure publication are complete, so applied thermal evaluations are observed exactly, with kernel-log composition documentation and focused host evidence.
        """#).docListItem().docAttribute("tarwin.coverage.sequence", "18032-18101").docAttribute("tarwin.coverage.item", "evidence-bullet-9").docAttribute("tarwin.coverage.source-lines", "2197-2201")

        DocMarkdown(#"""
        Hosted machine evidence: concurrent hosted CPU joins now wait correctly — the joined bit previously meant both join-started and join-complete, so a concurrent caller could return before the hosted CPU body finished; the in-flight native join is tracked separately and concurrent waiters wake only after `pthread_join` completes, with regression coverage through the public `HostedCPUThread` join path. `platform-tests.sh` now detects whether the NativeDriverKit and LibTesseraTarwin manifests carry the macOS 26 deployment floor of the Tarwin packages they compile against and gates their dependent host suites on that evidence rather than hard-coding the exclusion, so the suites enter automatically once the dependency floor is fixed.
        """#).docListItem().docAttribute("tarwin.coverage.sequence", "18032-18101").docAttribute("tarwin.coverage.item", "evidence-bullet-10").docAttribute("tarwin.coverage.source-lines", "2203-2213")
    }
}
