import DocKit

/// DocKit conversion of `EX-169` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "EX-169 — Crash.setReporter (TarwinCall.crashSetReporter, LibTessera 20.2) runs over the native…", path: "tarwin/decisions/ex/ex-169-crash-setreporter-tarwincall-crashsetreporter-libtessera-588c2c4c")
enum DecisionEX169CrashSetreporterTarwincallCrashsetreporterLibtessera588C2C4C {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `Crash.setReporter` (`TarwinCall.crashSetReporter`, LibTessera 20.2) runs over the native call context: `KernelTaskContext` conforms to `CrashReporterContext` over a `CrashReporterMachine` (`providers/Sources/TarwinCallKernel/CrashReporter.swift`). A reporter is a record of `KernelExceptionSpace` keyed by the process's koid, beside the lanes and from the same pinned pool, not a lane: it decides nothing and no thread waits on it. A new registration replaces the process's previous one and releases that channel; the record ends when the process terminates, at the place its process lane ends. The channel's handle (kind Channel, `Write`) is resolved before the entitlement is asked, so a bad handle answers as on every other call; `tessera.debug.crash` is answered by `CrashReporterMachine.permitsCrashReporter(of:)`. A kernel with no exception space bound, or a process already terminating, answers `BadState`; a full pool answers `OutOfMemory`.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        LibTessera 20.2 names the call, its entitlement and "once per process"; section 11.4 rule 3 names the report but not where the registration lives. The lane pool is already bounded, hashed and released with the process, so registering costs one handle lookup and one hashed insertion however many processes have a reporter (`CrashReporterBenchmarks`). `tessera.debug.crash` is not in section 25.4's kernel-enforced table, so it is an exact-name query on the signed note, which the machine owns, not a bit of the entitlement word.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 959, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
