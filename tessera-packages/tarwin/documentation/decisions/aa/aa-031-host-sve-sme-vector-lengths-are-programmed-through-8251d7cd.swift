import DocKit

/// DocKit conversion of `AA-031` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AA-031 — Host SVE/SME vector lengths are programmed through explicit ZCR_EL2/SMCR_EL2 access, not an EL12 encoding.", path: "tarwin/decisions/aa/aa-031-host-sve-sme-vector-lengths-are-programmed-through-8251d7cd")
enum DecisionAA031HostSveSmeVectorLengthsAre8251D7CD {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Host SVE/SME vector lengths are programmed through explicit ZCR_EL2/SMCR_EL2 access, not an EL12 encoding. The architecture package exposes only exact quadwords-minus-one LEN replacement: valid lengths are 128 through 2,048 bits in 128-bit steps, the requested length must not exceed the machine-wide implementation maximum supplied by composition, and all non-LEN bits (including SMCR EZT0/FA64) are preserved unchanged. The assembly encodes the optional system registers numerically so the mandatory aarch64.base assembler target cannot silently make the feature optional at build time.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 12.10 requires lazy per-thread SVE/SME state and migration of the units actually used, but does not specify vector-length control ownership. In the VHE host regime EL2 controls describe the host execution regime while EL12 encodings describe lower-exception-level guest state; using the wrong one would either constrain a VM or fail the user thread. Bounding against machine-wide evidence avoids implementation-dependent effective-length reduction, and preserving non-LEN controls prevents vector-length selection from accidentally granting SME capabilities.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1491, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
