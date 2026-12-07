import DocKit

/// DocKit conversion of `BO-113` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "BO-113 — Device-tree processor inventory admission has the checked form admitTreeProcessors…", path: "tarwin/decisions/bo/bo-113-device-tree-processor-inventory-admission-has-the-checked-8d33ffc3")
enum DecisionBO113DeviceTreeProcessorInventoryAdmissionHas8D33FFC3 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Device-tree processor inventory admission has the checked form `admitTreeProcessors`, with exact public evidence for malformed flattened-tree structure, the absent or duplicated `/cpus` node, malformed or missing CPU-cell properties, malformed CPU records, duplicate hardware identities, empty inventory and scratch capacity. The optional `treeProcessors` form remains only a compatibility collapse of that evidence. `EarlyBootComposition` binds arm64 and rv64 publication to the device-tree inventory admitted through the immutable handoff device-tree root when that root exists, and otherwise to the ACPI inventory admitted through the immutable RSDP root; x64 always uses ACPI because Tarwin has no x64 device-tree processor inventory format. When both roots exist on arm64 or rv64 the device tree is the single authoritative inventory rather than a second opinion. Discovery is one-shot and not an IM-044 machine-state phase, while publication without the selected artifact, with an inventory parsed for another processor family, with a different population or with one substituted immutable identity is exact refusal evidence before any publication write.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        DTSpec v0.4 supplies the processor inventory format for device-tree machines, while section 6.7 requires exact all-or-nothing publication. The checked parser keeps malformed firmware evidence distinguishable; choosing the device tree when both firmware roots exist prevents two inventories from disagreeing silently, and the ACPI fallback preserves machines with no device-tree root. Tests: `ProcessorTableTests` device-tree inventory cases and `EarlyBootCompositionTests` arm64/rv64 publication cases.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 225, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
