import DocKit

/// DocKit conversion of `PN-052` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PN-052 — BootDiagnosticSource is DiagnosticSource for a device started by tarboot, over the boot…", path: "tarwin/decisions/pn/pn-052-bootdiagnosticsource-is-diagnosticsource-for-a-device-909a9f48")
enum DecisionPN052BootdiagnosticsourceIsDiagnosticsourceForADevice909A9F48 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `BootDiagnosticSource` is `DiagnosticSource` for a device started by `tarboot`, over the boot information block (Appendix A.1) and a `DiagnosticMemory` (the recovery kernel's direct map). The panic record is the block's address at offset 208, used only when it lies inside a memory-map entry of the panic-record type, with the bytes from it to that entry's end (at most the 1 MiB of §28.4) as the region; the map is read once, when the source is made. The record is exported only when `tarwin-trace`'s `panicSize` finds a committed record that validates there, and then as exactly its bytes; a clear, torn or failing region, an address outside the extent, a block without a map, and memory that cannot be read are all "absent". Validation happens once, at the first question, through a 64-byte window. The measurement log is the block's TCG event log extent (offset 160), absent when its address or size is zero or the extent wraps. The recovery log and the kernel dump are `DiagnosticBytes` the composition supplies (`NoDiagnosticBytes` for one a device lacks). Reads are held to the artifact's length. `recovery/` therefore depends on `tarwin-trace` as well (PN-044).
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        PN-044 left the source to "the recovery boot set's composition", but where the record and the event log are is fixed by Appendix A.1 for every device, so each composition would write the same code. The block is input from the previous boot stage and the record is input from a kernel that failed: exporting the region raw would hand support a megabyte that may hold no record, and trusting the address would let a wrong block make recovery read any memory. Validating once keeps the cost at about two reads of each record byte whatever the scratch size the export uses. The recovery log and dump have no location the specification fixes.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2816, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
