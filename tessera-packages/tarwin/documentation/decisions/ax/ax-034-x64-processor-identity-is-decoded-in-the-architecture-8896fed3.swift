import DocKit

/// DocKit conversion of `AX-034` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AX-034 — x64 processor identity is decoded in the architecture package from CPUID leaf 0 EBX/ECX/EDX and leaf 1 EAX.", path: "tarwin/decisions/ax/ax-034-x64-processor-identity-is-decoded-in-the-architecture-8896fed3")
enum DecisionAX034X64ProcessorIdentityIsDecodedIn8896FED3 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        x64 processor identity is decoded in the architecture package from CPUID leaf 0 EBX/ECX/EDX and leaf 1 EAX. Display family is base family plus the extended family only when base family is 0xf; display model adds the extended model field only for base families 0x6 and 0xf. The fixed stage-0 snapshot is valid identity evidence only when it covers leaf 1 within the leaf-0 maximum and its rows are zero-extended 32-bit registers; malformed evidence is no identity.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §25.8 requires a train-versioned table of CPU models, while `tarwin-security` is a higher layer and cannot own privileged CPUID access. The architectural extended family/model rules are exact hardware decode, not security policy. Fail-closed malformed snapshots prevent a truncated boot handoff from being mistaken for a model-zero processor.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1562, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
