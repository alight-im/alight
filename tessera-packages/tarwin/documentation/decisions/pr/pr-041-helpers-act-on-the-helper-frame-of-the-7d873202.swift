import DocKit

/// DocKit conversion of `PR-041` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PR-041 — Helpers act on the helper frame of the hit running on the CPU: its hook, CPU, the…", path: "tarwin/decisions/pr/pr-041-helpers-act-on-the-helper-frame-of-the-7d873202")
enum DecisionPR041HelpersActOnTheHelperFrame7D873202 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Helpers act on the helper frame of the hit running on the CPU: its hook, CPU, the attachment's pinned maps in manifest order and the packet. The dispatcher makes the frame current in a per-CPU slot before entering the image and restores the interrupted one afterwards; the helper entry symbols (`TarwinProbeEntries`) find it through `tarwin_probe_current_frame`, which the architecture port defines. A helper asked for anything the verifier would have refused (unknown map, wrong kind, range, width, effect not allowed at the hook) does nothing, returns zero and marks the frame; a marked frame fails the hit. Arrays, hash tables and rings are serialized by a per-map lock word holding the holder's CPU plus one: a hit that finds its own CPU holding it (it interrupted a helper) or a holder that does not leave within 65,536 attempts fails; per-CPU arrays take no lock. Hash tables use SipHash-1-3 over the key word with a 128-bit key private to the map object. A full ring or table is an answer (zero), not a fault.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The verifier already proved these accesses in range, so a refusal at run time means the image and its proof disagree: failing closed (PR-034) is the only safe reading. A probe may run in interrupt context and must not block (section 27.2), so a helper cannot wait for a lock its own CPU holds, and a bounded wait keeps the hit inside its instruction budget. A keyed hash stops whoever chooses keys (packet fields, object IDs) from filling one 64-slot collision window.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 374, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
