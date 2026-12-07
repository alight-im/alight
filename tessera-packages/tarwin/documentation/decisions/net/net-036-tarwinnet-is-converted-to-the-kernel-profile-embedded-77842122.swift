import DocKit

/// DocKit conversion of `NET-036` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "NET-036 — TarwinNet is converted to the kernel profile (Embedded Swift with -no-allocations…", path: "tarwin/decisions/net/net-036-tarwinnet-is-converted-to-the-kernel-profile-embedded-77842122")
enum DecisionNET036TarwinnetIsConvertedToTheKernel77842122 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        TarwinNet is converted to the kernel profile (Embedded Swift with `-no-allocations`, AC-008) from the bottom up, never by leaving files out of the kernel's build. A converted file reads packets through `PacketBytes` (a checked view of bytes somebody else owns), writes them through `PacketWriter` (a bounded cursor whose refused writes change nothing), and holds an IPv4 or IPv6 address as the inline value `NetAddress`; fixed-size values (digests, the RSS key, gain tables) are inline; state that grows lives in storage the owner supplies, sized by a function of the capacity and refused when short, with open-addressed indexes kept at most half full and closed by backward-shift deletion (the DV-091 rules). A full structure reports it and the owner moves it to larger storage (`TimerHeap.move(into:)`), so growth is the owner's allocation, never an implicit one. SHA-256 and HMAC are streaming, so no caller concatenates a message. The deadline registry holds exactly one heap entry per id and removes it in place on re-arm and disarm, replacing lazy cancellation, whose garbage was bounded only by expiry. Array-taking forms of converted operations exist only in `LegacyArrayForms.swift`, each a view of the array passed to the converted form with no behavior of its own, for the files not yet converted and hosted tests; the file shrinks as its callers convert and is deleted with the last one. `tarwin-net/check-kernel-profile.sh` names the converted files and compiles them together, without the rest of the module, with `-no-allocations` for aarch64, x64 and rv64, so a converted file cannot depend on an unconverted one or allocate again. The whole-module gate (`conformance/check-embedded.sh`) stays red for TarwinNet until the last file converts.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §8.2 requires kernel collections that never allocate implicitly and AC-008 forbids dropping a module or weakening the flag; the spec does not say how a module written against Swift arrays gets there. Converting leaves first keeps every step testable against the existing behavior tests, and a check that compiles the converted set alone turns "converted" into something a machine verifies instead of a claim. Eager removal makes the registry's size exactly its live armings, which owner-supplied storage needs to state a capacity at all.
        """#)

        DocText("Specification references").docHeading(1).tocID("specification-references-1")

        DocMarkdown(#"""
        8.1, 8.2, 21.1, 36
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1939, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.

        The markdown row has more populated cells than the headed Decision and Reason columns; additional cells are preserved under descriptive headings rather than being compressed away.
        """#)
    }
}
