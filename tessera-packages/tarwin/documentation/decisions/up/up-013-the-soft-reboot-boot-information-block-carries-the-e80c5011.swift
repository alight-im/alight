import DocKit

/// DocKit conversion of `UP-013` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "UP-013 — The soft-reboot boot information block carries the running train as producer, passes…", path: "tarwin/decisions/up/up-013-the-soft-reboot-boot-information-block-carries-the-e80c5011")
enum DecisionUP013TheSoftRebootBootInformationBlockE80C5011 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The soft-reboot boot information block carries the running train as producer, passes firmware tables and the framebuffer through from the block this kernel received, and replaces the memory map, boot set location, entropy seed, event log extent, kernel bases and options. The panic record is zero, the slot is the target, and security state keeps bits 0–3 and sets bit 4. An all-zero seed or the seed this kernel was booted with is rejected. The block must pass TarwinBoot's `validBootInfo` and `bootBlockFits` before the jump.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        "Equivalent to `tarboot`'s" (§29.3 step 3) with Appendix A.1's soft-reboot bit; a reused seed would repeat KASLR and early randomness across kernels, and a stale panic record would be reported as a new crash.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2099, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
