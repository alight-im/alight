import DocKit

/// DocKit conversion of `MM-194` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-194 — tarwin-mm depends on kcore only (§36.1, layer 1).", path: "tarwin/decisions/mm/mm-194-tarwin-mm-depends-on-kcore-only-36-1-5953ab98")
enum DecisionMM194TarwinMmDependsOnKcoreOnly5953AB98 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `tarwin-mm` depends on `kcore` only (§36.1, layer 1). The Memory system calls (`MemoryCallContext`, `MemorySyncCalls`) are the nested package `tarwin-mm/calls`, product `TarwinMMCalls`, which depends on `tarwin-mm`, `tarwin-object` and `tarwin-syscall` and so, by TW-024, sits at layer 4, above `tarwin-syscall`; no package of a lower layer may depend on it. `MemoryComposition`, `MemoryFileBacking` and `MemoryCallConstants` stay in `TarwinMM` (`MemoryComposition.swift`): they name no object or call type. The five binding-reservation operations the calls use (`reserveBinding`, `attachReservedObject`, `cancelEmptyReservation`, `publishBinding`, `abandonBinding`) became public for that. `tarwin-mm/calls/check-embedded.sh` compiles `TarwinMM` with `kcore` alone before it, then `TarwinMMCalls`, as allocation-free Embedded Swift for the three targets. A composition that makes the calls imports `TarwinMMCalls` as well as `TarwinMM`.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The call provider needs handles, object headers and the call numbers, which are layers 2 and 3, and it was a source file of the layer 1 package: the one dependency on a higher layer in the tree. Moving the provider out, instead of abstracting the object layer behind a protocol inside `tarwin-mm`, keeps one definition of each type and changes no behavior. The composition state stays below because the hosted memory package and the pagers use it without making a call.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1703, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
