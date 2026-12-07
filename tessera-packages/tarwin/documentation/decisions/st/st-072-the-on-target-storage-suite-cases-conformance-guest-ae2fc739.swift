import DocKit

/// DocKit conversion of `ST-072` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "ST-072 — The on-target Storage suite cases (conformance/guest/Sources/GuestCases/Storage.swift…", path: "tarwin/decisions/st/st-072-the-on-target-storage-suite-cases-conformance-guest-ae2fc739")
enum DecisionST072TheOnTargetStorageSuiteCasesAE2FC739 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The on-target Storage suite cases (`conformance/guest/Sources/GuestCases/Storage.swift`, `conformance/check-storage-suite-guest.sh`) run the kernel's storage path (TRFS, sector encryption, block client, scheduler, A.4 rings) on the machine over a block device modelled in guest memory: stable media plus a volatile write cache, flush, forced unit access, discard, and a power cut at a chosen device write that either loses the whole cache or persists an arbitrary subset of cached blocks and half of the write in flight. The driver side of the model reads only ring records and granted DMA spans. The inline-encryption path is exercised with a modelled keyslot that holds the key and is programmed by key object reference. The rv64 machine is started with Zkne and Zknd (`TARWIN_QEMU_RV64_CPU`), which the guest reads from the device tree's `riscv,isa`.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 34.1 asks for "power-cut simulation", and none of the three QEMU boards used by the conformance guest has a disk the guest could lose power on mid-write under its own control; the kernel code under test is the same on a real device. Real media, a real keyslot and device latency belong to hardware targets. `storage.trfs-format-reference` has no on-target part: it compares against a reference implementation that does not exist yet (`trfs/external-reference/README.md`).
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2558, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
