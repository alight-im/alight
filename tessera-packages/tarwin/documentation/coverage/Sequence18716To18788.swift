import DocKit

/// Landed Tarwin evidence supplement for 18716–18788.
///
/// Converted from `tessera-packages/tarwin/docs/coverage.md` lines 1052-1166.
/// The strict DocKit pipeline renders this tree end-to-end. The markdown
/// original remains the input ledger for later evidence updates pending the
/// separate tree-wide markdown-retirement migration; do not delete it here.
@DocPage(title: "Tarwin coverage sequences 18716–18788", path: "tarwin/coverage/sequences-18716-18788")
enum CoverageSequence18716To18788 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocMarkdown("Landed evidence supplement: sequences 18716–18788").docHeading(1).tocID("landed-evidence-supplement-sequences-18716-18788").docAttribute("tarwin.coverage.sequence", "18716-18788").docAttribute("tarwin.coverage.item", "heading").docAttribute("tarwin.coverage.source-lines", "1052")

        DocMarkdown(#"""
        The table above remains the milestone summary; this supplement records the Tarwin implementation and harness evidence landed after the previous supplement without changing the release-blocked status. Documentation-only folds, public-mirror work, Cairn infrastructure work and non-Tarwin framework work in the same sequence range are not listed as implementation evidence.
        """#).docAttribute("tarwin.coverage.sequence", "18716-18788").docAttribute("tarwin.coverage.item", "introduction").docAttribute("tarwin.coverage.source-lines", "1054-1058")

        DocMarkdown(#"""
        Security and update evidence: attestation-statement issuance now proves transcript and quote storage disjoint before writing the first transcript byte (SE-099, copied centrally), so an overlap refusal no longer emits most of a transcript and failure behavior no longer depends on storage layout. DICE attestation issuance is write-nothing on every failure rather than only on overlap (SE-100, copied centrally): the one fallible signature step is ordered into the signature's canonical trailing position before any infallible key, count, header or certificate copy, and key derivation refuses a wrong-length CDI before any output byte exists, so a malformed argument, overlapping input or unusable CDI leaves every output byte unchanged. Train-publication withdrawal classifies a train edition name without following symbolic links (UP-076, copied centrally): only a genuine directory is recursively withdrawn, a file or symbolic link at an edition name is foreign damage that refuses the publication, and a later begin can never write signed train objects through a link into foreign namespace.
        """#).docListItem().docAttribute("tarwin.coverage.sequence", "18716-18788").docAttribute("tarwin.coverage.item", "evidence-bullet-1").docAttribute("tarwin.coverage.source-lines", "1060-1075")

        DocMarkdown(#"""
        Boot, loader and memory evidence: tarboot firmware-table backing no longer treats attributeless conventional memory or memory-mapped I/O as firmware-table evidence (BO-083): conventional memory is the unallocated pool however it is attributed, and MMIO is not memory at all, so bytes found in either are never firmware's own table evidence, matching the log-view type allowlist. The process image installer's exact memory-ownership proof is finished across the closure-load path, so the mutation-disable and refusal boundaries recorded in the previous supplement cover the remaining image-placement form. The kernel memory space composes reverse translation indexing (`VirtTranslationReverseIndex` in tarwin-mm/memory-kernel) beside the shared virtual-memory reverse index machinery, with package tests over the composed space. These are composition facts, not linked-kernel boot evidence.
        """#).docListItem().docAttribute("tarwin.coverage.sequence", "18716-18788").docAttribute("tarwin.coverage.item", "evidence-bullet-2").docAttribute("tarwin.coverage.source-lines", "1076-1089")

        DocMarkdown(#"""
        Machine-boundary and architecture evidence: the x64 system-reset probe image is now proved scalar, extending the probe's retained vector/x87 scan evidence while remaining package-level evidence rather than a root-gate verdict. rv64 gains Zawrs store-wait primitives (`TarwinArchRv64/StoreWait.swift`) checked by package tests and exercised in the architecture's inter-processor-interrupt probe and entry-assembly audit. These are QEMU machine-boundary facts, not physical-processor acceptance.
        """#).docListItem().docAttribute("tarwin.coverage.sequence", "18716-18788").docAttribute("tarwin.coverage.item", "evidence-bullet-3").docAttribute("tarwin.coverage.source-lines", "1090-1097")

        DocMarkdown(#"""
        Execution and hosted-composition evidence: the hosted kernel composition now composes exact CPU entry state (`KernelEntry` in tarwin-sched/hosted) into secondary boot rather than leaving entry state implicit. The hosted macOS platform implements XNU work intervals over the host's workloop primitives, with host benchmarks beside the hosted tests; this is macOS user-mode development evidence, not native scheduler acceptance. The LibTessera target probe's memory-mapping coverage corrections keep the W^X, split-unmap, floor-hint, query and accounting evidence aligned with the implementation they exercise. These are hosted user-mode facts, not native boot evidence.
        """#).docListItem().docAttribute("tarwin.coverage.sequence", "18716-18788").docAttribute("tarwin.coverage.item", "evidence-bullet-4").docAttribute("tarwin.coverage.source-lines", "1098-1107")

        DocMarkdown(#"""
        Job, lifecycle and synchronization evidence: a lifecycle worker round reports remaining work as the exact end-of-round state of every drain chain, reread through constant-time chain-head predicates after memory settle, rather than the moment each drain finished (TA-024, copied centrally); a footprint violation whose termination publication is linked only after that round's termination drain therefore keeps the worker from reporting idle, so the dead process's scheduler and I/O projection removal runs before recycling. This is host composition evidence.
        """#).docListItem().docAttribute("tarwin.coverage.sequence", "18716-18788").docAttribute("tarwin.coverage.item", "evidence-bullet-5").docAttribute("tarwin.coverage.source-lines", "1108-1115")

        DocMarkdown(#"""
        Hypervisor evidence: nested TVISA speculation residue is attributed to inner principals. The nested engine derives each inner run's principal from the outer identity and the inner address space (translation mode, stage-one configuration and root), keyed so one inner guest keeps one principal across entries while distinct address spaces are distinct principals; residue an inner vCPU leaves in the CPU's buffers and predictor is therefore visible to its hypervisor rather than invisible under the outer guest's identity.
        """#).docListItem().docAttribute("tarwin.coverage.sequence", "18716-18788").docAttribute("tarwin.coverage.item", "evidence-bullet-6").docAttribute("tarwin.coverage.source-lines", "1116-1123")

        DocMarkdown(#"""
        Device, power and input evidence: DeviceKit hot-unplug removal ownership is committed in the manager runtime, removal and supervisor planes, with typed removal-commitment tests. Devicetree frequency formation (`deviceTreeFrequencyClusters`, PW-159 copied centrally) forms the fixed tables `ClusterFrequencyActuator` takes: CPUs naming an `opp-shared` table join one conservatively coordinated `.everyCPU` cluster, a table without `opp-shared` gives each CPU its own cluster over the same copied control-point slice, control points are compacted once per used table rather than once per CPU, and a level-less table is left undriven rather than given an invented control; formation is two linear passes over caller-pinned scratch, validated whole before any output write, measured proportional from 64 to 4,096 CPUs. The macOS HID capture driver drives physical keyboard LEDs, with a compile repair of that evidence landing in the same range. These are host and firmware-description facts, not physical-device acceptance.
        """#).docListItem().docAttribute("tarwin.coverage.sequence", "18716-18788").docAttribute("tarwin.coverage.item", "evidence-bullet-7").docAttribute("tarwin.coverage.source-lines", "1124-1138")

        DocMarkdown(#"""
        Network evidence: the multipath pipe's pending first-transmission assignments are converted to fixed creation memory (`MpPending` in tarwin-net) beside the send-schedule and receive-plane fixed memory already recorded, with the scheduler, data and hosted-pipe planes and the kernel-profile audit updated together.
        """#).docListItem().docAttribute("tarwin.coverage.sequence", "18716-18788").docAttribute("tarwin.coverage.item", "evidence-bullet-8").docAttribute("tarwin.coverage.source-lines", "1139-1143")

        DocMarkdown(#"""
        Image and packaging evidence: boot-image staging compares the staged kernel member through bounded bulk extents rather than byte-at-a-time reads, keeping the comparison exact over the member extent. Release CI's macOS release bundles are validated atomically as one release family: `releasebundle` stages the authenticated layout and produces both transports from it below a private sibling, synchronized and renamed only when all three outputs are complete, and `releasebundlecheck` validates the layout exactly as `releasecheck` and then both transports end to end, requiring each transport's authenticated release report to equal the layout's report exactly, so a valid transport from a different release fails closed beside the wrong layout. Neither transport revalidates the just-staged layout from scratch during production; their object copies still recompute and enforce the authenticated inventory digests. These are packaging-composition facts, not release acceptance.
        """#).docListItem().docAttribute("tarwin.coverage.sequence", "18716-18788").docAttribute("tarwin.coverage.item", "evidence-bullet-9").docAttribute("tarwin.coverage.source-lines", "1144-1157")

        DocMarkdown(#"""
        Validation and harness evidence: the platform integration gate fails closed when its own gate accounting breaks rather than treating an accounting loss as evidence; the duplicated hosted conformance loop is dropped from the Darwin gate so each hosted row is recorded once. CI now rejects validation-skipping trigger filters and prevents conditional validation skips, so a workflow change cannot silently narrow the validation surface. These are harness facts; they move no requirement row.
        """#).docListItem().docAttribute("tarwin.coverage.sequence", "18716-18788").docAttribute("tarwin.coverage.item", "evidence-bullet-10").docAttribute("tarwin.coverage.source-lines", "1158-1165")
    }
}
