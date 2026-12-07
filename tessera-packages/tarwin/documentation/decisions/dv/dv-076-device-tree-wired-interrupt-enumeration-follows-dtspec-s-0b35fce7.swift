import DocKit

/// DocKit conversion of `DV-076` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "DV-076 — Device-tree wired-interrupt enumeration follows DTSpec's inherited interrupt-parent…", path: "tarwin/decisions/dv/dv-076-device-tree-wired-interrupt-enumeration-follows-dtspec-s-0b35fce7")
enum DecisionDV076DeviceTreeWiredInterruptEnumerationFollows0B35FCE7 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Device-tree wired-interrupt enumeration follows DTSpec's inherited `interrupt-parent` rule exactly: a nearer override wins, plain `interrupts` use that effective parent, and `interrupts-extended` takes precedence when both forms exist. Phandles are unique nonzero non-reserved tree identities, equal duplicate `phandle`/`linux,phandle` spellings are one identity, and an interrupt controller must carry `#interrupt-cells`; `#interrupt-cells` without `interrupt-controller` remains valid interrupt-nexus evidence. Controller specifier widths are bounded to eight cells and device wired-interrupt inventories to 64 entries. The generic decoder recognizes exact ARM GICv2, ARM GICv3 and RISC-V PLIC compatible bindings, validates their complete type/number/flag encodings fail-closed (including GICv3 extended SPI/PPI INTID bases 4096 and 1056), reports any other binding as unsupported rather than guessing, and resolves controllers through one sorted phandle index built once for enumeration.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin.md §19.1 requires firmware-described device resources in the kernel registry but does not choose how device-tree interrupt evidence becomes those resources. The inheritance and precedence rules are external DTSpec semantics, not implementation choices; encoding them incorrectly would silently route devices to the wrong controller or reject standard firmware. The fixed bounds make kernel memory proportional to the already bounded tree rather than malicious property length, while unsupported binding-specific formats remain the controller owner's responsibility because a generic kernel enumerator cannot know their meaning. A sorted index keeps whole-system enumeration from becoming quadratic as controllers and devices accumulate.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1673, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
