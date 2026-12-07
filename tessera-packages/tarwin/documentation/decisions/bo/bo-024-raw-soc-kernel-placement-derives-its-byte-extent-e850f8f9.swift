import DocKit

/// DocKit conversion of `BO-024` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "BO-024 — Raw-SoC kernel placement derives its byte extent and strictest alignment from the…", path: "tarwin/decisions/bo/bo-024-raw-soc-kernel-placement-derives-its-byte-extent-e850f8f9")
enum DecisionBO024RawSocKernelPlacementDerivesItsE850F8F9 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Raw-SoC kernel placement derives its byte extent and strictest alignment from the authenticated, measured kernel member. One fresh platform entropy word selects the virtual base among the exact 2^18 positions; separate fresh words drive the unbiased physical sampler, with a rejected word never reused and at most eight physical draws before failing closed. The resulting whole-page physical extent is an explicit input to Appendix A.1 memory-map composition and is emitted as reserved before any image bytes are installed. Adjacent memory nodes form one contiguous physical extent for both placement and memory-map containment.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §7.6 requires independent randomized virtual and physical placement but does not define how a raw payload, which has no firmware allocator, proves ownership of the selected memory. Binding geometry and placement to the measurement proof prevents caller substitution; fresh rejection draws preserve uniformity; publishing the exact extent as reserved closes the otherwise possible reuse of kernel pages as free memory. The eight-draw bound only chooses a fail-closed outcome and never changes the distribution of successful draws.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 297, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
