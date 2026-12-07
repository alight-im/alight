import DocKit

/// DocKit conversion of `EX-045` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "EX-045 — Endpoint option values use exact wire widths at the syscall boundary: u32-shaped…", path: "tarwin/decisions/ex/ex-045-endpoint-option-values-use-exact-wire-widths-at-4c16de94")
enum DecisionEX045EndpointOptionValuesUseExactWire4C16DE94 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Endpoint option values use exact wire widths at the syscall boundary: u32-shaped options require a four-byte buffer, and MulticastJoin/Leave require exactly the 36-byte NetAddress-plus-interface shape. The interface selector must exactly match the serialized worker's interface; there is no wildcard in §15.2. Raw and ICMP endpoint creation uses the system-only copy-tap backend. IPv6 DualStack creation is valid; DualStack on an IPv4 endpoint is invalid. BindToInterface compares the declared length against the generation's exact interface-name length before copying so an attacker cannot turn a string option into a memory-copy amplification.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        LibTessera §15.3 types option values as u32 unless address- or string-shaped but does not state length strictness or multicast interface selection. Exact widths follow the typed contract and prevent reads beyond the caller's declared buffer. Exact interface selection is the safest reading inside a worker that serves one interface generation, while §15.3 explicitly permits Unsupported for mechanisms the backend lacks.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 736, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
