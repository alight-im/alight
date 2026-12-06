import DocKit

/// Landed Tarwin evidence supplement for 17543–17592.
///
/// Converted from `tessera-packages/tarwin/docs/coverage.md` lines 2893-2937.
/// The strict DocKit pipeline renders this tree end-to-end. The markdown
/// original remains the input ledger for later evidence updates pending the
/// separate tree-wide markdown-retirement migration; do not delete it here.
@DocPage(title: "Tarwin coverage sequences 17543–17592", path: "tarwin/coverage/sequences-17543-17592")
enum CoverageSequence17543To17592 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocMarkdown("Landed evidence supplement: sequences 17543–17592").docHeading(1).tocID("landed-evidence-supplement-sequences-17543-17592").docAttribute("tarwin.coverage.sequence", "17543-17592").docAttribute("tarwin.coverage.item", "heading").docAttribute("tarwin.coverage.source-lines", "2893")

        DocMarkdown(#"""
        The table above remains the milestone summary; this supplement records the Tarwin implementation evidence landed after the previous audit fold without changing the release-blocked status.
        """#).docAttribute("tarwin.coverage.sequence", "17543-17592").docAttribute("tarwin.coverage.item", "introduction").docAttribute("tarwin.coverage.source-lines", "2895-2897")

        DocMarkdown(#"""
        Platform, boot and execution: boot-set image links now carry exact TLS templates for non-kernel images while kernel images still refuse TLS, the hosted loader resolves DISPATCH64 fields to the same addresses as their dispatch slots with per-field pointer signing, and rv64 has bare-metal boot-entry and SBI system-reset probes. Scheduler reclassification remains processor-local, recursion-bound analysis distinguishes direct self-edges from indirect cycles, and channel-call providers join the three-architecture kernel-profile gate. Kernel randomness consumes the exact-once boot seed through an erasing terminal handout.
        """#).docListItem().docAttribute("tarwin.coverage.sequence", "17543-17592").docAttribute("tarwin.coverage.item", "evidence-bullet-1").docAttribute("tarwin.coverage.source-lines", "2899-2907")

        DocMarkdown(#"""
        Devices, storage, power and time: clock refresh republishes external UTC projections inside the same snapshot before comparator repair. The production kernel packet-wake dispatcher lends the pinned wake-source registry and rollback scratch through one serialized operation. Device-tree direct IOMMU evidence composes exact translation ownership and alias groups; x64 VT-d invalidates remapped interrupt entries according to capability evidence and proves retargeted delivery on QEMU. USB serial covers FTDI HP/HA channelled bridges, PS/2 covers legacy Elantech touchpads, and TRFS external references are exercised explicitly by the platform gate.
        """#).docListItem().docAttribute("tarwin.coverage.sequence", "17543-17592").docAttribute("tarwin.coverage.item", "evidence-bullet-2").docAttribute("tarwin.coverage.source-lines", "2908-2917")

        DocMarkdown(#"""
        Hypervisor, reference VMM and graphics: the SVM run path completes AVIC incomplete-IPI trap exits through the xAPIC/x2APIC command-register model. Virtio-pmem retains a pending flush descriptor chain exactly ahead of younger work, and the virtio QTest fixture can bridge frames through an fd-backed network attachment. MosaicMetal revalidates trusted execution deadlines at buffer/encoder creation and immediately before commit, with expiry during encoding a definite non-submission that leaves lane state and pixels unchanged.
        """#).docListItem().docAttribute("tarwin.coverage.sequence", "17543-17592").docAttribute("tarwin.coverage.item", "evidence-bullet-3").docAttribute("tarwin.coverage.source-lines", "2918-2925")

        DocMarkdown(#"""
        Updates, packaging and hosted evidence: update download backing files are opened, exclusively locked, grown without truncating resumable bytes, synchronized and unlocked deterministically. The hosted live-update case exercises production path selection, PCR 11 measurement, snapshot migration and refusal disposition. macOS train releases gain validated canonical ZIP64 transport archives, the signed boot-set fixture is regenerated through the production pipeline, and the hosted warm-remount runner proves ordered boot/measurement evidence plus data-file survival. Mach port lifecycle notifications are primitive owned messages in the hosted transport. These remain development and host/emulator gates, not release acceptance evidence.
        """#).docListItem().docAttribute("tarwin.coverage.sequence", "17543-17592").docAttribute("tarwin.coverage.item", "evidence-bullet-4").docAttribute("tarwin.coverage.source-lines", "2926-2936")
    }
}
