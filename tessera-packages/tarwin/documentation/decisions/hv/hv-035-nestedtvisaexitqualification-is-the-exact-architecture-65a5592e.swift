import DocKit

/// DocKit conversion of `HV-035` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "HV-035 — nestedTVISAExitQualification is the exact architecture-neutral handling-fact word of a reflected nested exit.", path: "tarwin/decisions/hv/hv-035-nestedtvisaexitqualification-is-the-exact-architecture-65a5592e")
enum DecisionHV035NestedtvisaexitqualificationIsTheExactArchitecture65A5592E {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `nestedTVISAExitQualification` is the exact architecture-neutral handling-fact word of a reflected nested exit. Memory faults carry operation in bits 0...7, width in bits 8...15, transfer register in bits 16...23, permission in bit 24 and fault kind in bits 25...28; port I/O carries width, direction and port; system-register exits carry direction; hypercalls carry their immediate; exceptions carry their exact kind. Facts not representable there remain architectural adapter evidence or register state, never zeroed ambiguity.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Once the inner vCPU has advanced, the outer hypervisor cannot reliably reconstruct why the exit happened from the architectural registers alone. Section 23 requires exact interception evidence but leaves the nested contract's qualification encoding to implementation. Preserving the operation shape, permission/fault kind, immediate or exception kind in the exit record prevents a reflected exit from becoming a generic fault the outer VMM cannot handle correctly. Tests: nested reflection and integration qualification cases.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 87, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
