import DocKit

/// DocKit conversion of `BO-040` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "BO-040 — Freestanding UEFI diagnostics carry their compiler-runtime division and…", path: "tarwin/decisions/bo/bo-040-freestanding-uefi-diagnostics-carry-their-compiler-runtime-2832f685")
enum DecisionBO040FreestandingUefiDiagnosticsCarryTheirCompiler2832F685 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Freestanding UEFI diagnostics carry their compiler-runtime division and allocation-refusal entries in Swift: `__udivti3` uses high/low-word long division rather than recursive 128-bit division, `posix_memalign` always returns ENOMEM, and `free` is unreachable because that allocator never produces memory. The fixed-storage heap diagnostic is exported as one `@export(interface)` Embedded Swift object boundary because TarwinMM represents optional hardware-tag entropy as an escaping closure type even when the boot-core instantiation passes nil.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The compiler lowers some 128-bit arithmetic through compiler-rt but Embedded Swift cannot spell the i128 C type in a `@_cdecl` signature, and deleting the heap probe would remove evidence for boot-core memory ownership. Keeping the runtime support in Swift preserves the implementation-language rule; the narrow object boundary avoids weakening the lexical no-allocations check over tarboot itself while any accidental runtime allocation still fails closed rather than using host memory.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 291, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
