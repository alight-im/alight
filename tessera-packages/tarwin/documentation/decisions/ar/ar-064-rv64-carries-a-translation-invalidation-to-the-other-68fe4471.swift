import DocKit

/// DocKit conversion of `AR-064` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AR-064 — rv64 carries a translation invalidation to the other harts by a kcore remote call sent…", path: "tarwin/decisions/ar/ar-064-rv64-carries-a-translation-invalidation-to-the-other-68fe4471")
enum DecisionAR064Rv64CarriesATranslationInvalidationTo68FE4471 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        rv64 carries a translation invalidation to the other harts by a kcore remote call sent as the remote-call IPI (section 18.3; `Shootdown.swift`). An `RvShootdown` is an `RvLiveEditInvalidation` (what `RvLiveEditSequence` asks for) with the address space it belongs to (ASID, generation, the `RvTranslationEpoch` the edit advanced to), the paging mode and whether the harts have Svinval; it is refused for a page that is address zero, unaligned or not canonical, since a fence with a zero address names every page. `rvLocalInvalidation` gives what a hart executes: SINVAL.VMA between SFENCE.W.INVAL and SFENCE.INVAL.IR for one non-global leaf when Svinval is present, SFENCE.VMA with the page and ASID otherwise, SFENCE.VMA with the page and no ASID for a global leaf, with the ASID alone for an address space, with neither for everything. `rv64RunShootdown` executes it and acknowledges the epoch in the hart's `RvProcessorASIDs`; `rv64SendShootdown` posts the request to another hart's `KernelRemoteCallQueue` and sends the IPI when the post asks for one; `rv64ServeShootdown` is the receiving side. A request without an address space is for the kernel half, or a machine without ASIDs, and acknowledges nothing. `tests/ShootdownProbe/run.sh` runs it on two QEMU harts in one address space: an edit fenced on one hart only is still read stale by the other; the shootdown brings it current for a frame change, an address-space request, a permission downgrade, an unmap and a map from invalid; a hart running another address space fences the ASID it does not have installed and has seen the epoch; a hart not sent an edit drops the ASID at its switch back. Run with SFENCE.VMA and, on a QEMU that has Svinval (7.0 or later, `RV64_QEMU`), with SINVAL.VMA. Which harts to send to is the caller's record.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The fences are hart-local on every rv64 machine, so unlike aarch64 (AA-055) and x64 with INVLPGB (AX-055) there is no broadcast form and section 18.3's "`sinval.vma` with Svinval" is what each hart executes on receiving the IPI. A hart can fence any ASID, so there is no deferred form as x64 has without INVPCID. An SBI remote fence would hide which harts acknowledged the epoch and costs a firmware call a page.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2618, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
