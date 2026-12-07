import DocKit

/// DocKit conversion of `HV-003` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "HV-003 — x64 port-I/O exits are decoded from the architectural VMX qualification rather than by…", path: "tarwin/decisions/hv/hv-003-x64-port-i-o-exits-are-decoded-from-8ecfc54a")
enum DecisionHV003X64PortIOExitsAre8ECFC54A {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        x64 port-I/O exits are decoded from the architectural VMX qualification rather than by re-executing or scanning guest instructions. Only encoded widths 1, 2 and 4 bytes and zero reserved bits are accepted; an immediate port is imm8, and string INS/OUTS is always DX-based. Scalar REP prefix state is preserved but count remains one because scalar I/O does not iterate; repeated string I/O reports the nonzero RCX count. Scalar OUT data is exactly the width’s low bits of RAX. String operations report their already-formed linear memory address and architectural count without copying or iterating memory in the kernel.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 23.3 requires port-I/O exits but does not define their representation. Qualification is authoritative architectural state, while instruction decoding or repeated copying in the kernel would add unbounded work and another failure domain. Preserving string/count metadata lets the VMM implement the exact iteration semantics without making a scalar REP prefix look like multiple port transactions.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 315, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
