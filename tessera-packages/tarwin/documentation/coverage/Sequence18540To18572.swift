import DocKit

/// Landed Tarwin evidence supplement for 18540–18572.
///
/// Converted from `tessera-packages/tarwin/docs/coverage.md` lines 1395-1489.
/// The strict DocKit pipeline renders this tree end-to-end. The markdown
/// original remains the input ledger for later evidence updates pending the
/// separate tree-wide markdown-retirement migration; do not delete it here.
@DocPage(title: "Tarwin coverage sequences 18540–18572", path: "tarwin/coverage/sequences-18540-18572")
enum CoverageSequence18540To18572 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocMarkdown("Landed evidence supplement: sequences 18540–18572").docHeading(1).tocID("landed-evidence-supplement-sequences-18540-18572").docAttribute("tarwin.coverage.sequence", "18540-18572").docAttribute("tarwin.coverage.item", "heading").docAttribute("tarwin.coverage.source-lines", "1395")

        DocMarkdown(#"""
        The table above remains the milestone summary; this supplement records the Tarwin implementation and harness evidence landed after the previous supplement without changing the release-blocked status. Documentation-only folds, public-mirror and release preparation work, and non-Tarwin framework work in the same sequence range are not listed as implementation evidence.
        """#).docAttribute("tarwin.coverage.sequence", "18540-18572").docAttribute("tarwin.coverage.item", "introduction").docAttribute("tarwin.coverage.source-lines", "1397-1401")

        DocMarkdown(#"""
        Boot and measurement evidence: the developer-mode measurement is now adjacency evidence (BO-143, copied centrally). `verifyMeasuredBootLog`, `eventLogDeveloperMode` and `replayColdFirmwarePCRs` refuse a correctly formed PCR 9 developer-mode statement when any event intervenes between it and the boot-configuration measurement; the required position still verifies exactly as before and the refusal evidence is unchanged. The staged-measurement SHA-256 implementation also had one incorrect round constant corrected, so the event-log digests it records are the real SHA-256 contract rather than a near-miss. `BootResources.create` now makes its fixed ten-object population explicit to the memory-safety compiler boundary and treats an impossible out-of-population index as a programming error; this hardens the BR-001 edge without widening it.
        """#).docListItem().docAttribute("tarwin.coverage.sequence", "18540-18572").docAttribute("tarwin.coverage.item", "evidence-bullet-1").docAttribute("tarwin.coverage.source-lines", "1403-1414")

        DocMarkdown(#"""
        Memory restoration evidence: compressed and swapped source backing now remains owned for the whole fault-restoration data path. Decompression and swap-in open their own restoration transfers when the fault begins, so swap-out, recompression, slot reuse or a conflicting storage handoff cannot consume the old backing while restoration I/O is in flight, and a concurrent restoration reader retries rather than sharing a transfer whose first completion could retire its input. Cancellation or failure reopens the source for a fresh fault and closes an empty transfer record rather than exhausting fixed coordination storage. These are host composition and real restoration-path tests, not native MMU or device acceptance.
        """#).docListItem().docAttribute("tarwin.coverage.sequence", "18540-18572").docAttribute("tarwin.coverage.item", "evidence-bullet-2").docAttribute("tarwin.coverage.source-lines", "1415-1424")

        DocMarkdown(#"""
        Device and storage evidence: DeviceKit removal execution (DV-162, copied centrally) now serializes one hardware subtree's asynchronous prepare/stop driver calls with execution-owned nonzero generations. Starting is idempotent while a call is outstanding, only exact current generations complete work, a transport retry makes late earlier answers stale, foreign answers are inert and driver-visible failures are recorded with bounded detail while the mandatory removal order proceeds. Block devices gain a strict control-plane registration record carrying validated limits, queue count and per-queue depth in a record kind outside the data-ring operation range; scheduler constructors reuse exactly that registered geometry and refuse a caller slab too narrow for its queue count. Adreno closed-buffer DMA retirement is indexed as its own work list instead of scanning unrelated live buffers for every timeline completion, with the scale benchmark isolated to repeated completed-timeline polls; this is host fake-device scale evidence, not Adreno hardware evidence. Removable GPT scanning now authenticates and uses the exactly placed backup header and entry array when the primary copy is damaged, while a valid primary remains authoritative and a tampered backup never falls through to whole-media bytes.
        """#).docListItem().docAttribute("tarwin.coverage.sequence", "18540-18572").docAttribute("tarwin.coverage.item", "evidence-bullet-3").docAttribute("tarwin.coverage.source-lines", "1425-1444")

        DocMarkdown(#"""
        User-mode memory-call evidence: the LibTessera target probe now crosses the trap boundary for section 13 address-space operations. It proves fixed and kernel-drawn placement inside the ordinary region, exact query records and holes, protection changes and writable-executable refusal, occupied fixed mappings, split partial unmaps, private-mapping clone ownership and teardown accounting, reservation query/release, and exact commit/decommit counts. The probe machine publishes no translations for those mappings, so this is bookkeeping and system-call-boundary evidence, not evidence that dereferenced translations execute correctly.
        """#).docListItem().docAttribute("tarwin.coverage.sequence", "18540-18572").docAttribute("tarwin.coverage.item", "evidence-bullet-4").docAttribute("tarwin.coverage.source-lines", "1445-1453")

        DocMarkdown(#"""
        Architecture and diagnostics evidence: the x64 ACPI system-reset probe is bare-metal QEMU evidence when run directly. It enters through PVH, establishes long mode, discovers and checksums firmware RSDP/root/FADT state in identity-mapped memory, proves the system-I/O primitive refuses a system-memory register before touching the machine, prints its positive marker immediately before the terminal write and treats QEMU's clean `-no-reboot` exit after that marker as reset acceptance. It is not currently wired into the root gate or host-suite registry, so those runs cannot cite it. The x64 performance-counter probe is now wired into the host-suite registry as `probe.trace.x64-counters`; it remains absent from `platform-tests.sh`, so root-gate evidence still covers only the aarch64 and rv64 counter probes directly.
        """#).docListItem().docAttribute("tarwin.coverage.sequence", "18540-18572").docAttribute("tarwin.coverage.item", "evidence-bullet-5").docAttribute("tarwin.coverage.source-lines", "1454-1465")

        DocMarkdown(#"""
        Update and packaging evidence: train withdrawal is now durable before replacement (UP-075, copied centrally). Hosted publication synchronizes removed stale manifests and edition directories through the publication directory and its ancestors before reporting withdrawal success, uses macOS's `F_FULLFSYNC` power-cut barrier with the documented fallback shape, refuses a directory at a manifest name as foreign damage instead of recursively deleting it and cannot write replacement boot sets on the strength of an uncertain removal. TPK1 train packages now have canonical format version 2: each distinct object size/SHA-256 identity is stored once, byte-identical A/B slot images alias that extent in the archive and extraction still writes every record independently. Canonical version-1 archives remain readable and reproducible for historical releases, staging preserves the input format and validation verifies only distinct stored extents in version 2 while rejecting noncanonical aliases. Repository release validation also runs its filters in release configuration so debug-only behavior cannot stand in for optimized release artifacts.
        """#).docListItem().docAttribute("tarwin.coverage.sequence", "18540-18572").docAttribute("tarwin.coverage.item", "evidence-bullet-6").docAttribute("tarwin.coverage.source-lines", "1466-1481")

        DocMarkdown(#"""
        IPC scale evidence: the channel `write`/`read` system-call path now has a host benchmark over real syscall providers and fixed channel storage. A 64-byte round trip is measured with the handle table holding 16 against 4,096 unrelated handles and with 1 against 1,000 already queued messages, rejecting growth by a factor of four or more; the queue-population helper uses the owner handle table itself rather than an accidental copy. These are fixed-storage/no-scan scale guards, not the release performance gate.
        """#).docListItem().docAttribute("tarwin.coverage.sequence", "18540-18572").docAttribute("tarwin.coverage.item", "evidence-bullet-7").docAttribute("tarwin.coverage.source-lines", "1482-1488")
    }
}
