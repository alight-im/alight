import DocKit

/// Landed Tarwin evidence supplement for 17697–17815.
///
/// Converted from `tessera-packages/tarwin/docs/coverage.md` lines 2723-2784.
/// The strict DocKit pipeline renders this tree end-to-end. The markdown
/// original remains the input ledger for later evidence updates pending the
/// separate tree-wide markdown-retirement migration; do not delete it here.
@DocPage(title: "Tarwin coverage sequences 17697–17815", path: "tarwin/coverage/sequences-17697-17815")
enum CoverageSequence17697To17815 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocMarkdown("Landed evidence supplement: sequences 17697–17815").docHeading(1).tocID("landed-evidence-supplement-sequences-17697-17815").docAttribute("tarwin.coverage.sequence", "17697-17815").docAttribute("tarwin.coverage.item", "heading").docAttribute("tarwin.coverage.source-lines", "2723")

        DocMarkdown(#"""
        The table above remains the milestone summary; this supplement records the Tarwin implementation evidence landed after the previous audit fold without changing the release-blocked status.
        """#).docAttribute("tarwin.coverage.sequence", "17697-17815").docAttribute("tarwin.coverage.item", "introduction").docAttribute("tarwin.coverage.source-lines", "2725-2727")

        DocMarkdown(#"""
        Boot, memory and loading: UEFI runtime-service tables and entry points, complete device trees and the UEFI panic-record extent are now bound to immutable memory ownership before use. Raw-SoC kernel placement draws virtual and physical positions from fresh entropy while excluding every static reservation and already pinned extent; adjacent memory nodes remain one contiguous backing extent without releasing unaligned interior memory. Loader attachment generations continue to reject stale image mappings, W1 executable demand paging captures the two authenticated RX segments through recomputed BLAKE3 witnesses, batch closure installation publishes the late-TLS surplus before answering and rolls the whole batch back when that finish cannot be published, and late-TLS initialization rollback is covered directly. Device page requests carry never-reused page-table binding epochs, zero is unauthenticated, and requests queued across unbind cannot be serviced by a replacement binding.
        """#).docListItem().docAttribute("tarwin.coverage.sequence", "17697-17815").docAttribute("tarwin.coverage.item", "evidence-bullet-1").docAttribute("tarwin.coverage.source-lines", "2729-2742")

        DocMarkdown(#"""
        Execution, scheduling and security: job policy carries an inherited realtime reservation cap (JT-010) through lifecycle's scheduler/I/O projection (TA-017). `Object.waitAsync` and timer arming report fixed observer/completion storage exhaustion as `OutOfMemory` rather than handle exhaustion (EX-216/EX-217). Hardware entropy collection is canonicalized with bounded waiting, continuous health failure, complete secure-element samples and volatile erasure of incomplete output (SE-089). Sleep resume is a machine clock-refresh generation that discards stale comparator-program beliefs before reprogramming each target (TS-186). aarch64 exposes user guarded-control-stack state through the production trap and first-entry boundary only after machine-wide FEAT_GCS evidence, rv64 gains validated whole-block Zicboz zeroing, and Mach-hosted messaging adds guarded receive-right transfer and exact audit identity evidence.
        """#).docListItem().docAttribute("tarwin.coverage.sequence", "17697-17815").docAttribute("tarwin.coverage.item", "evidence-bullet-2").docAttribute("tarwin.coverage.source-lines", "2743-2755")

        DocMarkdown(#"""
        Devices, storage and networking: exact IOMMU attachment plans and device-tree inventory ownership are composed fail-closed; block QoS is wired to kernel scheduler standing state; removable batch launch starts every valid partition in disk order after validating it before ring allocation; legacy UFS transfer slots complete independently; USB serial supports the FT8U232AM; ACPI GPIO lines are enumerated and scoped exactly; writable FAT allocation modes are implemented with power-cut and semantic coverage; raw endpoint mailboxes move into fixed owner memory; and the hosted transmit bridge owns its TxBridge storage.
        """#).docListItem().docAttribute("tarwin.coverage.sequence", "17697-17815").docAttribute("tarwin.coverage.item", "evidence-bullet-3").docAttribute("tarwin.coverage.source-lines", "2756-2764")

        DocMarkdown(#"""
        Graphics, virtualization and input: hosted MosaicMetal execution is bound to trapped doorbells, completion interrupts and registered memory backing; retired devices are quarantined, frozen queue priority is carried, and mediated-queue authority is rechecked at publication. Nested virtualization preserves cancellation precedence and batches control-page translation so entry/writeback cost does not grow with history. tvmm retains waiting virtio-blk, virtio-net and console output exactly across backpressure and corrects TX queue notification. ALPS v1, v2 and v6 touchpads are decoded.
        """#).docListItem().docAttribute("tarwin.coverage.sequence", "17697-17815").docAttribute("tarwin.coverage.item", "evidence-bullet-4").docAttribute("tarwin.coverage.source-lines", "2765-2772")

        DocMarkdown(#"""
        Validation, release and diagnostics: no-acknowledge remote debugging is negotiated only on reliable transports (OB-123), stop replies carry exact expedited frame/stack/program-counter registers where the composition can prove them (OB-124), and their evidence is exercised. The user-trap probe validates exact syscall instructions and compiles embedded trap sources. Power-boundary, aarch64 performance, rv64 CPPC and system-transition probes are wired into the platform gate; compile-only integration gates go through swiftq; kernel-ports and power-ports test layouts use the tree's lowercase spelling. Complete mirror release trees can be staged with canonical catalogs. These remain development and host/emulator gates, not release acceptance evidence.
        """#).docListItem().docAttribute("tarwin.coverage.sequence", "17697-17815").docAttribute("tarwin.coverage.item", "evidence-bullet-5").docAttribute("tarwin.coverage.source-lines", "2773-2783")
    }
}
