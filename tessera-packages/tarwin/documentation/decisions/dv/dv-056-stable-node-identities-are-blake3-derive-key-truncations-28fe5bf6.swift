import DocKit

/// DocKit conversion of `DV-056` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "DV-056 — Stable node identities are BLAKE3 derive_key truncations over an exact length-prefixed canonical encoding.", path: "tarwin/decisions/dv/dv-056-stable-node-identities-are-blake3-derive-key-truncations-28fe5bf6")
enum DecisionDV056StableNodeIdentitiesAreBlake3Derive28FE5BF6 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Stable node identities are BLAKE3 `derive_key` truncations over an exact length-prefixed canonical encoding. The device salt is exactly 256 nonzero bits. Hardware-enumerated nodes encode `salt || u16le path-count || canonical bus path || u16le serial-count || serial` under the hardware context string; driver-published children encode `salt || parent high u64le || parent low u64le || u16le address-count || bus-local address || u16le serial-count || serial` under a distinct child context string. The first sixteen output bytes become the 128-bit stable ID and the all-zero truncation is rejected. Canonical bus paths are bounded at 512 bytes, bus-local addresses and serials at 256 bytes.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        DeviceKit §5.1 requires a 128-bit stable identity derived from bus path, serial where present and the system device salt, but defines neither the derivation algorithm nor the byte encoding. Because the identity persists across boots and is part of driver-visible registry behavior, the encoding must be explicit, unambiguous and endian-independent. BLAKE3 derive-key domain separation prevents hardware and child evidence namespaces from colliding, while length prefixes prevent concatenation ambiguity. The bounds keep every derivation inside one fixed bounded input instead of letting driver-controlled evidence consume unbounded manager work.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1164, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
