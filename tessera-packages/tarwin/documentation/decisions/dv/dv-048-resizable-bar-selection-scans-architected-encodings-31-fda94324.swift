import DocKit

/// DocKit conversion of `DV-048` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "DV-048 — Resizable-BAR selection scans architected encodings 31 down to 0 (128 TiB down to 1…", path: "tarwin/decisions/dv/dv-048-resizable-bar-selection-scans-architected-encodings-31-fda94324")
enum DecisionDV048ResizableBarSelectionScansArchitectedEncodingsFDA94324 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Resizable-BAR selection scans architected encodings 31 down to 0 (128 TiB down to 1 MiB), chooses the largest device-supported size not exceeding the trusted platform maximum, and programs it only during enumeration before a driver receives the slot. If that exact size is already selected the BAR is left alone; otherwise it is resized even when the target is smaller, because the platform maximum is the authoritative intersection of upstream window, decode limit and policy. Once enumeration has granted the slot, or no supported size fits, the BAR is never changed. Every nonzero supported-size bit is architecturally meaningful.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        DeviceKit §10.1 requires resizable BARs to be configured at enumeration to the largest size the platform allows but does not define the ordering, clamp source or post-enrollment behavior. Scanning architectural encodings largest-first is the direct implementation of “largest”; clamping only to trusted platform geometry prevents a device-supplied size from exceeding bridge resources. Freezing after slot grant is required because resizing can invalidate published MMIO and DMA records the kernel cannot reinterpret retroactively.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1156, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
