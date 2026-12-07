import DocKit

/// DocKit conversion of `LT-056` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LT-056 — The five train-private WorkInterval calls of EX-188 are exposed from LibTesseraNative…", path: "tarwin/decisions/lt/lt-056-the-five-train-private-workinterval-calls-of-ex-761a0a4b")
enum DecisionLT056TheFiveTrainPrivateWorkintervalCalls761A0A4B {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The five train-private WorkInterval calls of EX-188 are exposed from `LibTesseraNative` as methods on `LibTessera` (`WorkIntervals.swift`): create, join, leave, begin and complete. They are thin typed marshals because every refusal, rights check, membership relation, epoch and scheduler notification belongs to the kernel's WorkInterval object owner; the library has no validation, cache or scheduler state of its own.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin.md section 12.4 and EX-188 define the object semantics and call arguments but not a user-side Swift shape. Thin methods are the smallest interface that preserves the kernel as the single authority and meets the no-allocation profile; begin's epoch is the only returned value besides create's handle. `ObjectKernelTests.workIntervalCallsReachTheKernelObjectOwner` runs all five methods through the production `WorkIntervalCalls` decoder and `KernelWorkIntervalSpace` on aarch64, x64 and rv64 argument passing, including duplicate membership, rights refusal, invalid deadlines, epoch mismatch, departure notification and destruction.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2171, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
