import DocKit

/// DocKit conversion of `PR-039` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PR-039 — A probe image reaches the kernel helpers through a helper vector: one read-only page…", path: "tarwin/decisions/pr/pr-039-a-probe-image-reaches-the-kernel-helpers-through-e9c1cd82")
enum DecisionPR039AProbeImageReachesTheKernelE9C1CD82 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A probe image reaches the kernel helpers through a helper vector: one read-only page the kernel maps at the image's address zero, directly below the text load at 0x1000, whose slot `n` holds the 64-bit entry address of helper `n` (`ProbeHelper` order: map load, map store, hash lookup, hash insert, hash erase, ring emit, packet read). Every helper call in the text goes to a 16-byte stub that loads its slot relative to the program counter and jumps through it (x64 `jmp *slot(%rip)`; AArch64 `ldr x16` then `br x16`; RV64 `auipc`/`ld t2` then `jr t2`). `ProbeHelperVector.fill` refuses a zero entry.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        PR-016 gives the image no relocation, no dynamic section and no writable byte, and the kernel's helper addresses differ per boot (address randomisation), so they cannot be in signed text. A page at a fixed distance from the text needs no load-time patching, stays read-only, and keeps one signed image valid across boots.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 372, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
