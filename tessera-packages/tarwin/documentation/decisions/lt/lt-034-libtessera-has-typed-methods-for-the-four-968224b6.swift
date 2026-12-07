import DocKit

/// DocKit conversion of `LT-034` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LT-034 — LibTessera has typed methods for the four PerformanceSession calls of EX-003 (65539 to…", path: "tarwin/decisions/lt/lt-034-libtessera-has-typed-methods-for-the-four-968224b6")
enum DecisionLT034LibtesseraHasTypedMethodsForThe968224B6 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        LibTessera has typed methods for the four `PerformanceSession` calls of EX-003 (65539 to 65542), in `libtessera/Sources/LibTesseraNative/Performance.swift`. `performanceSessionCreate(scope:target:)` sends the scope (1 thread, 2 process, the kernel's `CounterTargetScope`) and the handle of the thread or process; `performanceSessionCreateSystem(debug:)` sends scope 3 and the handle of the `Debug` resource, so the whole machine is asked for only by a method whose one argument is that resource. `performanceSessionStart` sends the session and the three words of OB-050: the selection word (event in bits 0 to 7, user bit 8, kernel bit 9), the raw event number and the period. `performanceSessionRead` answers the first result word and `performanceSessionStop` nothing. A selection that counts in neither mode, or names a raw number for an event that is not `raw`, is `InvalidArgument` before the kernel is entered; the limits on a period and which scope may count the kernel stay the kernel's to refuse. `PerformanceSample` reads one sample record in place and refuses it whole exactly where the kernel's `parsePerformanceSample` does.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 28.3 names the object and who may use it, and EX-003 the four operations, but neither gives the words of the calls, and no kernel provider decodes them yet. The words chosen are the ones the kernel's own pieces take (`createOwnedPerformanceSession`, `createSystemPerformanceSession`, `CounterSelection.init(word:raw:period:)`, `performanceSessionCall`), so a provider is those functions behind a handle lookup. Keeping system scope out of the owner method mirrors the kernel, whose owner entry point cannot widen. The two local refusals are true of every kernel whatever its limits; a period's bounds and the kernel bit depend on OB-050 values the kernel may tune, and repeating them in the library would let the two drift. A sample is read in place because a profiler reads millions; it is refused whole because half a call chain is a wrong call chain.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2206, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
