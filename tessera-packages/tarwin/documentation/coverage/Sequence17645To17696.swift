import DocKit

/// Landed Tarwin evidence supplement for 17645–17696.
///
/// Converted from `tessera-packages/tarwin/docs/coverage.md` lines 2785-2835.
/// The strict DocKit pipeline renders this tree end-to-end. The markdown
/// original remains the input ledger for later evidence updates pending the
/// separate tree-wide markdown-retirement migration; do not delete it here.
@DocPage(title: "Tarwin coverage sequences 17645–17696", path: "tarwin/coverage/sequences-17645-17696")
enum CoverageSequence17645To17696 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocMarkdown("Landed evidence supplement: sequences 17645–17696").docHeading(1).tocID("landed-evidence-supplement-sequences-17645-17696").docAttribute("tarwin.coverage.sequence", "17645-17696").docAttribute("tarwin.coverage.item", "heading").docAttribute("tarwin.coverage.source-lines", "2785")

        DocMarkdown(#"""
        The table above remains the milestone summary; this supplement records the Tarwin implementation evidence landed after the previous audit fold without changing the release-blocked status.
        """#).docAttribute("tarwin.coverage.sequence", "17645-17696").docAttribute("tarwin.coverage.item", "introduction").docAttribute("tarwin.coverage.source-lines", "2787-2789")

        DocMarkdown(#"""
        Execution, memory and security: lifecycle admission now charges the fixed scheduler/I/O policy-projection capacity it reserves for every process (TA-016). Incomplete compression backing transfers are cancelled before a bounded revocation quantum returns. Loader image-instance mappings remain bound to their attachment generation after reuse, native-image conversion carries the non-loaded GPU, RIDL, dependency, bridge and runtime metadata byte-exactly as signed evidence, and verified W1 user images are staged into disjoint private reservations only after total pre-write validation, with the one eager import written exactly once in the architecture's raw or signed form. rv64 vector state copies honor `vstart`, aarch64 preserves user POR_EL0 when FEAT_S1POE state is live, timer creation distinguishes fixed-pool exhaustion from the per-process quota (EX-215), published translation shootdowns are abandonable and repairable without stale target work satisfying the repair (SY-046), and hosted boot entropy is consumed exactly once even when random-service construction is refused (SE-088).
        """#).docListItem().docAttribute("tarwin.coverage.sequence", "17645-17696").docAttribute("tarwin.coverage.item", "evidence-bullet-1").docAttribute("tarwin.coverage.source-lines", "2791-2805")

        DocMarkdown(#"""
        Boot, release and validation: tarboot admission retains its allocation- free shape. Hosted recovery conformance exercises production slot reinstallation and repair over real TRFS media, power cuts and the hosted TPM protected-slot object. The production user-mode `TarwindKernelTests` target is both registered in the host-suite catalogue and run by the root macOS platform gate beside the conformance-composition checks. Train release discovery gains canonical TRC1 catalogs whose entries are derived from exact TRM1 bytes, canonicalized across trains and architectures, atomically emitted and reproducible through `catalogcheck`; those catalogs are discovery evidence, not installation trust.
        """#).docListItem().docAttribute("tarwin.coverage.sequence", "17645-17696").docAttribute("tarwin.coverage.item", "evidence-bullet-2").docAttribute("tarwin.coverage.source-lines", "2806-2815")

        DocMarkdown(#"""
        Devices, virtualization, graphics and networking: KMetal command buffers record exact stage-barrier ordering evidence, Mosaic surface rebinding is admitted only after the lane's frame, copy and retained-completion state drains, and the platform gate wires the block kernel-ports compile gate. The hardware-validated Linux guest integration boots a real Linux kernel through host KVM and, where nested VMX exists, through Tarwin's Intel run path. VMX TSC scaling covers multiplier programming, reads, writes, deadlines, migration and capability refusal. Split-virtqueue completion, virtio-input scatter and virtio-rtc request/alarm publication now retain ownership exactly across interrupted memory operations. Removable servers can serve one re-authenticated partition range, Cypress touchpad decoding corrections landed before reliance, x64 VT-d can encode remappable MSI messages, tarwin-net fixes accept-queue capacity and linear loopback draining (NET-117), and the SMP probe exercises governed idle-state selection.
        """#).docListItem().docAttribute("tarwin.coverage.sequence", "17645-17696").docAttribute("tarwin.coverage.item", "evidence-bullet-3").docAttribute("tarwin.coverage.source-lines", "2816-2830")

        DocMarkdown(#"""
        Diagnostics: the remote debug stub implements the binary memory-read packet with the same whole-snapshot failure ordering as hexadecimal reads (OB-122). These remain development and host/emulator gates, not release acceptance evidence.
        """#).docListItem().docAttribute("tarwin.coverage.sequence", "17645-17696").docAttribute("tarwin.coverage.item", "evidence-bullet-4").docAttribute("tarwin.coverage.source-lines", "2831-2834")
    }
}
