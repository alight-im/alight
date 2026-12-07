import DocKit

/// DocKit conversion of `PR-035` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PR-035 — A probe is one Embedded Swift module: the author's file, which defines probe(_:) ->…", path: "tarwin/decisions/pr/pr-035-a-probe-is-one-embedded-swift-module-the-d9f2795d")
enum DecisionPR035AProbeIsOneEmbeddedSwiftD9F2795D {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A probe is one Embedded Swift module: the author's file, which defines `probe(_:) -> ProbeVerdict`, compiled with `compiler/kit/ProbeKit.swift` by the arguments `probeCompilerArguments` gives. The module exports `tarwin_probe_entry(context lanes) -> verdict word` and reaches the kernel only through direct calls to seven helpers whose every argument and result is one 64-bit word: `tarwin_probe_map_load(map, element, offset, width)`, `tarwin_probe_map_store(map, element, offset, width, value)`, `tarwin_probe_hash_lookup(map, key, missing)`, `tarwin_probe_hash_insert(map, key, value)`, `tarwin_probe_hash_erase(map, key)`, `tarwin_probe_ring_emit(map, words, w0, w1, w2, w3)` and `tarwin_probe_packet_read(index, width)`. Map, offset, width and word count must be constants; the element needs a proven range; a ring record is one to four words and must be the ring's whole element.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 27.1 names the source language and the maps a probe may touch but no calling surface. Word-only helpers keep every pointer out of the probe's hands, so the only memory a probe can address is its own stack, constants and the read-only context, and each helper call maps onto exactly one existing verifier term.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 368, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
