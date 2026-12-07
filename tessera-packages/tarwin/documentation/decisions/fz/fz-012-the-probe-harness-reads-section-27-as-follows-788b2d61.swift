import DocKit

/// DocKit conversion of `FZ-012` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "FZ-012 — The probe harness reads section 27 as follows where it is silent.", path: "tarwin/decisions/fz/fz-012-the-probe-harness-reads-section-27-as-follows-788b2d61")
enum DecisionFZ012TheProbeHarnessReadsSection27788B2D61 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The probe harness reads section 27 as follows where it is silent. (1) A probe image has one canonical form, so an accepted image must equal, byte for byte, the image the harness's own emitter builds from the accepted text, entry and manifest; any other accepted byte is the failure `accepted-noncanonical-image`. (2) The limits it enforces on a manifest and an attachment are the specification's (1 to 1,000,000 instructions, 1 to 2^24 entries per map, at most 64 maps, declared hook equal to the attached hook); the package's narrower shape choices (24-byte hash entries, ring capacities and record sizes) only decide when a refusal is not a defect. (3) Table 27.3 gives the two filters a verdict and nothing else, so a helper that writes a map or ring from a filter hit is a failure, while a map load from a filter may fault or serve the stored value. (4) A helper call outside what the verifier accepts (wrong map, width, element, offset, CPU or record size) must fault, change no byte and make the hit fail. (5) A full hash table may refuse an absent key only when at least one whole collision window's worth of entries is stored; a present key is always replaced. (6) The consumer cursor of a ring is user memory: an emit that sees it ahead of the head must drop the record.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 27 states the limits and effects but not the encodings or the helper failure behavior, and the signature covers image bytes, so two spellings of one probe would be two signed artifacts; the readings chosen are the strictest ones that a compile service emitting one image per probe always satisfies, and each is checked against bytes and callbacks the harness owns rather than against the package's own predicates.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2414, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
