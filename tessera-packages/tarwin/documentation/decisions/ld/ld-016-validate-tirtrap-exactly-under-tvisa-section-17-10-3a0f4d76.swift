import DocKit

/// DocKit conversion of `LD-016` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LD-016 — Validate .tirtrap exactly under TVISA section 17.10 and Appendix A.2: exact section…", path: "tarwin/decisions/ld/ld-016-validate-tirtrap-exactly-under-tvisa-section-17-10-3a0f4d76")
enum DecisionLD016ValidateTirtrapExactlyUnderTvisaSection3A0F4D76 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Validate `.tirtrap` exactly under TVISA section 17.10 and Appendix A.2: exact section size, strictly increasing image offsets, zero padding and architecture trap-instruction bytes. User-image installation requires that table plus paired `.eh_frame_hdr`/`.eh_frame`, returns their validated extents before execution, and also exposes optional `.tirlsda`. Every returned section must occupy matching read-only PT_LOAD bytes. Do not invent the unnamed function-start table's ELF section name; it remains unregistered until TVISA supplies that binding.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The trap-table wire format and finalized-image requirements are normative, while process registration state is outside image-file loading. Exact instruction validation implements the required audit surface without inventing unwind decoding, kernel registration ownership or the missing function-start section binding.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 539, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
