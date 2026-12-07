import DocKit

/// DocKit conversion of `PR-040` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PR-040 — The compile service links the Swift compiler's relocatable object for a verified module…", path: "tarwin/decisions/pr/pr-040-the-compile-service-links-the-swift-compiler-s-b9806f23")
enum DecisionPR040TheCompileServiceLinksTheSwiftB9806F23 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The compile service links the Swift compiler's relocatable object for a verified module itself (`linkProbeObject`, `tarwin-probe/compiler/Sources/ProbeLink`): the object is built with one section per function; the text is an entry veneer (the architecture's landing pad and a jump to `tarwin_probe_entry`), the seven helper stubs, then only the sections the entry reaches, each relocated relative to the program counter. Padding is trap instructions. A reached section that is writable, thread-local or without file bytes, a reached undefined symbol that is no helper, a relocation that needs the load address or a table, a place or target out of an instruction's reach, and more than 1 MiB of text are refused; the entry is always at offset zero.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The object carries standard-library code the entry never reaches, with references (`memset`, casts) a probe must not have; linking by reachability drops it instead of resolving it. A general linker would accept writable data and absolute relocations, which PR-016 forbids, so the refusals are the linker's whole policy and stay small enough to audit. The compiler emits no landing pad for the freestanding targets, so the veneer supplies the one the kernel requires at the entry.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 373, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
