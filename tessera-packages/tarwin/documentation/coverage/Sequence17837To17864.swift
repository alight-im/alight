import DocKit

/// Landed Tarwin evidence supplement for 17837–17864.
///
/// Converted from `tessera-packages/tarwin/docs/coverage.md` lines 2627-2676.
/// The strict DocKit pipeline renders this tree end-to-end. The markdown
/// original remains the input ledger for later evidence updates pending the
/// separate tree-wide markdown-retirement migration; do not delete it here.
@DocPage(title: "Tarwin coverage sequences 17837–17864", path: "tarwin/coverage/sequences-17837-17864")
enum CoverageSequence17837To17864 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocMarkdown("Landed evidence supplement: sequences 17837–17864").docHeading(1).tocID("landed-evidence-supplement-sequences-17837-17864").docAttribute("tarwin.coverage.sequence", "17837-17864").docAttribute("tarwin.coverage.item", "heading").docAttribute("tarwin.coverage.source-lines", "2627")

        DocMarkdown(#"""
        The table above remains the milestone summary; this supplement records the Tarwin implementation evidence landed after the previous audit fold without changing the release-blocked status.
        """#).docAttribute("tarwin.coverage.sequence", "17837-17864").docAttribute("tarwin.coverage.item", "introduction").docAttribute("tarwin.coverage.source-lines", "2629-2631")

        DocMarkdown(#"""
        Loading, execution and memory: static image conversion now carries native binding loader records exactly. `.rela.dyn` remains the only source of the output RELR table; validated input `.tirload` authenticated, import, runtime-entry, dispatch, TLS, GPU, feature and TLD1 v2 dispatch-field tables are re-emitted byte-exactly, while allocated `.tirimport` and `.tirfeat` content keeps its exact RELRO placement and foreign relocation writes never leave the producer. Exact syscall dispatch is now the allocation-free kernel module `TarwinSyscallExact`, with the edge module reduced to the hosted conformance oracle and the same dispatch code held by the three-architecture kernel-profile gate (EX-218). W1 user code demand paging can serve one raw fault through the plan's reservations: refusals write nothing, verification failure forfeits the process with CodeSignatureInvalid, and a prepared frame carries exactly file bytes plus trailing zeroes without installing a PTE. Compression byte-buffer witness operations are declared any-context for the kernel profile without a wire or memory-format change.
        """#).docListItem().docAttribute("tarwin.coverage.sequence", "17837-17864").docAttribute("tarwin.coverage.item", "evidence-bullet-1").docAttribute("tarwin.coverage.source-lines", "2633-2648")

        DocMarkdown(#"""
        Security, devices and virtualization: architecture entropy adapters now present FEAT_RNG/TRNG, RDSEED and Zkr through the canonical bounded health collector, with rv64 partial-sample preservation and terminal DEAD or malformed evidence (SE-090). Shared-virtual-address binding authenticates a presented consent proof against the exact live lease and manager-owned consent before any IOMMU attach, retains the proof in the PASID record and exposes indexed consent lookup for exact revocation and retirement. Block DMA vector disjointness now handles vectors reaching the final byte of the u64 IOVA space without wraparound hiding overlap. Hosted TRFS rename reports unsupported atomic no-replace/exchange modes exactly rather than as I/O damage. tvmm retains the exact bytes of a transmit packet refused by vsock host backpressure even when the guest rewrites its still-owned descriptor memory, and the hosted MosaicMetal whole-device service composes lane lifecycle, terminal pre-surface evidence, reset/power-loss ownership, serialized service and exact registered-memory blits through a real Metal queue.
        """#).docListItem().docAttribute("tarwin.coverage.sequence", "17837-17864").docAttribute("tarwin.coverage.item", "evidence-bullet-2").docAttribute("tarwin.coverage.source-lines", "2649-2664")

        DocMarkdown(#"""
        Validation and release: hosted conformance evidence is created before the first case, each completed capture is written immediately, unsafe machine tokens and case-insensitive duplicate capture names are refused, and the index finishes the run. Platform and host-suite wiring now uses the tree's lowercase power-probe paths, preflights literal harness script references and checks exact-case file existence so case-insensitive macOS volumes cannot hide wiring broken on case-sensitive systems. Release automation binds every planned artifact to the SHA-256 digest its builder staged before the artifact-service round trip. These remain development, host/emulator and release-automation gates, not release acceptance evidence.
        """#).docListItem().docAttribute("tarwin.coverage.sequence", "17837-17864").docAttribute("tarwin.coverage.item", "evidence-bullet-3").docAttribute("tarwin.coverage.source-lines", "2665-2675")
    }
}
