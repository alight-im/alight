import DocKit

/// DocKit conversion of `AA-016` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AA-016 — Bulk aarch64 user copies use LDTR/STTR for every user-side byte.", path: "tarwin/decisions/aa/aa-016-bulk-aarch64-user-copies-use-ldtr-sttr-for-17fff288")
enum DecisionAA016BulkAarch64UserCopiesUseLdtr17FFF288 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Bulk aarch64 user copies use LDTR/STTR for every user-side byte. When kernel and user addresses have compatible low three bits the copy aligns both sides and uses doubleword accesses; otherwise it remains byte granular. Every distinct access instruction has an exact fixup symbol, and only a synchronous current-EL data abort at one of those symbols is recoverable. The assembly publishes those fourteen link addresses into caller-owned words in a fixed order using PC-relative addressing; Swift decodes the words explicitly rather than assuming Swift struct layout or requiring a runtime relocation. The architecture classifier routes lower-EL `svc #0` to the syscall layer, SVE/SME first-use traps to lazy enablement, IRQ/FIQ slots to interrupt delivery, SError slots to RAS/machine-check handling, unsupported AArch32 lower-EL state to a user fault, and every non-copy kernel synchronous fault to panic.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 10.3 requires copy routines and fault recovery but not their granularity or exception-table shape, while section 18.4 requires dispatch without assigning causes. Exact access labels preserve the narrow expected-fault boundary; byte fallback avoids depending on unaligned-access policy, and routing first-use SVE/SME traps to enablement implements section 12.10 rather than reporting a false user fault.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1475, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
