import DocKit

/// DocKit conversion of `MM-246` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-246 — Demand-zero fill, copy-on-write, private-file copy, pager read and pager write-upgrade…", path: "tarwin/decisions/mm/mm-246-demand-zero-fill-copy-on-write-private-file-8542b9c6")
enum DecisionMM246DemandZeroFillCopyOnWrite8542B9C6 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Demand-zero fill, copy-on-write, private-file copy, pager read and pager write-upgrade execute through the virt fault director's backing-completion contract. `executeVirtBackingOperationCompletion` revalidates the current backing identity and object-entry evidence after admission, accepts only the backing class the plan named, requires a write fault for copy/upgrade operations, distinguishes a full frame allocator as `.noMemory` from corruption as `.failed`, invokes the memory owner's complete resolution and only then rereads the exact replacement frame or pager lease for publication. Compressed and swapped restoration remain the separate `RestoreHandoff` path. The synchronous wrapper is valid only inside the same memory-owner serialization as cancellation; asynchronous pager re-entry uses the same completion validation.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        MM-243 through MM-245 made operation lifetime, epoch admission and classification exact but did not execute the ordinary backing operations through that contract. Letting each caller invoke `resolveFault` directly would erase the distinction between reclamation pressure and corrupt/stale backing and could publish a replacement the director never proved. Keeping validation and completion in one owner preserves exact cancellation, backing-generation and lease/tag evidence without duplicating memory-owner mechanism. Tests: `VirtBackingOperationTests` and the backing-operation cases of `VirtFaultDirectorTests`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 11, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
