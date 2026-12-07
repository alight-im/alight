import DocKit

/// DocKit conversion of `AA-084` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AA-084 — Stage-two aarch64 TLB maintenance has leaf-exact single-page and FEAT_TLBIRANGE forms…", path: "tarwin/decisions/aa/aa-084-stage-two-aarch64-tlb-maintenance-has-leaf-exact-fee71765")
enum DecisionAA084StageTwoAarch64TlbMaintenanceHasFEE71765 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Stage-two aarch64 TLB maintenance has leaf-exact single-page and FEAT_TLBIRANGE forms alongside the all-levels page and VM-context forms: `ipas2le1is`, `ripas2e1is` and `ripas2le1is` join `ipas2e1is` and `vmalls12e1is` in the architecture dispatcher. The range operand carries ASID zero, TG=2 for Tarwin's 16 KiB granule, TTL=0, SCALE/NUM and a width-validated BADDR; BADDR is the 16 KiB page number in the non-LPA2 encoding and IPA[52:16] in an LPA2 stage-two regime, so LPA2 ranges start only on 64 KiB boundaries. `ArmStage2TlbiInvalidationPlan` decomposes a contiguous IPA interval exactly, falling back to single broadcasts when the feature is absent, the start is not encodable, the base passes the BADDR horizon or one odd page remains, and never rounds outside the requested interval.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 18.3 requires exact broadcast TLB maintenance and section 23 makes stage-two translation a hypervisor hot path. With only the all-levels page operation and the VM-wide flush, a leaf permission edit either over-invalidated the whole VM context or violated leaf precision, and a large guest-physical unmap paid one broadcast per page even on FEAT_TLBIRANGE machines. The range encoding is the architecture's exact broadcast mechanism; keeping single-page fallback mandatory preserves correctness where the feature or an encoding boundary is absent. Host tests cover operand boundaries and exact decomposition including LPA2 alignment and fallback; `TLBIRangeProbe` executes the new selectors on QEMU, and `check-entry-assembly.sh` holds the dispatcher's instruction and barrier shape.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2959, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
