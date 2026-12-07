import DocKit

/// DocKit conversion of `LD-148` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LD-148 — initializeLateTLSBlocks takes caller-pinned orderScratch with exactly one Int per destination thread block.", path: "tarwin/decisions/ld/ld-148-initializelatetlsblocks-takes-caller-pinned-orderscratch-d1adff8b")
enum DecisionLD148InitializelatetlsblocksTakesCallerPinnedOrderscratchD1ADFF8B {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `initializeLateTLSBlocks` takes caller-pinned `orderScratch` with exactly one `Int` per destination thread block. The function proves the scratch disjoint from the authenticated file, relocated image, destination descriptor array and every destination before writing it, fills it with destination ordinals and heap-sorts those ordinals by destination address in place. Disjointness is then checked once in sorted order against the greatest end seen, so validation costs O(count log count) comparisons instead of comparing every pair of thread blocks; the copies themselves remain the unavoidable linear cost. The scratch count must equal the destination count and its contents are undefined after the call.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        TVISA.md section 19.2 requires a late-loaded image's template in the surplus of threads that already exist, while the kernel profile forbids allocation and the repository's performance rule forbids quadratic validation as thread counts grow. The function has no production caller yet, so tightening its signature now is safer than keeping an allocation-free but quadratic shape that a process loader would inherit. Sorting only ordinals keeps the destination descriptors immutable; exact-count scratch makes the disjointness proof cover every byte that can be written (tests `LoadedTLSTemplateTests`, scale benchmark `LoaderScaleBenchmarkTests.testLateTLSInitializationValidationDoesNotBecomeQuadraticInThreads`, loader-core embedded check on the three targets).
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2749, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
