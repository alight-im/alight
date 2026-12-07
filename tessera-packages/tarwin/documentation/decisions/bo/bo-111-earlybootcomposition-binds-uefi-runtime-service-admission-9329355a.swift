import DocKit

/// DocKit conversion of `BO-111` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "BO-111 — EarlyBootComposition binds UEFI runtime-service admission to the immutable handoff root…", path: "tarwin/decisions/bo/bo-111-earlybootcomposition-binds-uefi-runtime-service-admission-9329355a")
enum DecisionBO111EarlybootcompositionBindsUefiRuntimeServiceAdmission9329355A {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `EarlyBootComposition` binds UEFI runtime-service admission to the immutable handoff root before the memory-inventory transition. A nonzero system-table address must first produce the checksum-valid `UEFIRuntimeServiceTable` through caller-pinned physical memory; attempting inventory establishment before that artifact exists is exact `runtimeServicesNotAdmitted` evidence, while malformed or incomplete firmware tables surface as their unchanged `UEFIRuntimeServicesFailure` cases inside `runtimeServicesAdmission`. The composition never accepts a caller-supplied system-table address, never reads the dead boot-services pointer and changes no state until validation succeeds. Admission is one-shot; a raw handoff whose system-table root is zero skips this phase because there are no UEFI runtime services to admit, and requesting the phase there is exact `runtimeServicesAbsentInHandoff` evidence rather than a silent no-op.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 4.2 requires the kernel to use firmware runtime services and section 6.6 ends boot services at the handoff, but neither fixes when the kernel composition admits those tables. Binding the phase to the handoff's immutable root prevents a caller-substituted table from becoming a second opinion, requiring it before memory inventory keeps firmware-service validation inside the boot's ordered machine evidence, and one-shot admission prevents later bytes from replacing the authority already accepted. Exact absence evidence keeps a raw SoC handoff distinguishable from a UEFI boot whose table is malformed. Tests: `EarlyBootCompositionTests` runtime-service cases.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 232, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
