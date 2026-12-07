import DocKit

/// DocKit conversion of `BO-059` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "BO-059 — tarboot admits the svec requirement of the kernel and of every early image against…", path: "tarwin/decisions/bo/bo-059-tarboot-admits-the-svec-requirement-of-the-kernel-e70b2869")
enum DecisionBO059TarbootAdmitsTheSvecRequirementOfE70B2869 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        tarboot admits the `svec` requirement of the kernel and of every early image against `bootVectorScale(machine:)`: the fixed vector scale of the architecture's baseline target (1 on aarch64, 2 on x64, none on rv64, whose baseline is vector-length agnostic). Both boot applications pass it.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Sections 6.3 and 7.5 make tarboot check that boot-set images are native for the device target, and a fixed-width image is admitted only at exactly its scale (LD-012), but no process exists at boot to supply one. The applications passed no scale, which refused every `aarch64.base` image, the only aarch64 target a W0 boot set can be built for; the first complete boot set run on QEMU exposed it. The baseline scale is the one every admitted CPU supports; a boot set built for a wider fixed target is refused until the kernel's process-scale selection (TVISA section 15.2) is something tarboot can be told about.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1746, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
