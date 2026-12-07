import DocKit

/// DocKit conversion of `OB-063` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "OB-063 — The kernel dump is block-oriented (format version 2, superseding the byte stream of…", path: "tarwin/decisions/ob/ob-063-the-kernel-dump-is-block-oriented-format-version-f642f08e")
enum DecisionOB063TheKernelDumpIsBlockOrientedF642F08E {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The kernel dump is block-oriented (format version 2, superseding the byte stream of OB-005): block 0 of the dump partition is a header (magic, version, commit state, architecture, block size, extent count, payload bytes, CRC-32 of the extent table and of the payload, kernel image base, direct map base, translation root, Monotonic time, CRC-32 of the header), the extent table follows from block 1 and the payload from the next block. The writer plans and maps every extent before the first write, clears and flushes the header block, writes table and payload, flushes, then writes and flushes the committed header. The payload checksum is of the bytes handed to the device. `readKernelDumpHeader`, `kernelDumpExtent` and `verifyKernelDump` read it back.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 28.4 rule 3 names a polled storage writer and a dump partition but no encoding. Storage takes whole blocks, so a byte stream needs a second buffering layer at a panic. Clearing the header first keeps a half-overwritten partition from showing the previous dump's header over the new dump's bytes; flushing before the committed header keeps a cache from putting the header on the medium ahead of what it describes. A debugger needs the image and direct map placement of that boot (both randomized) and the translation root to read the memory.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 453, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
