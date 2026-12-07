import DocKit

/// DocKit conversion of `AA-070` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AA-070 — ArmMachineCheckEvent joins aarch64 exception evidence with the RAS memory-error actions…", path: "tarwin/decisions/aa/aa-070-armmachinecheckevent-joins-aarch64-exception-evidence-with-150cdcc0")
enum DecisionAA070ArmmachinecheckeventJoinsAarch64ExceptionEvidenceWith150CDCC0 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `ArmMachineCheckEvent` joins aarch64 exception evidence with the RAS memory-error actions of section 18.5 without taking ownership lookup, counting, retirement or process termination into the architecture package. A precise synchronous external abort or parity/ECC abort is consumed; UEU is consumed; UC and reserved or implementation-defined SError syndrome are fatal; CE, UEO and UER may resume. The handler must note every applied `ArmMemoryErrorAction` and explicitly finish the RAS record scan. An uncorrected exception has no survivable outcome unless a noted action both retires the page and terminates its user mappings, and a panic action always wins. The outcome terminates consumed user execution, resumes unconsumed execution, and in the kernel uses a copy fixup only for a synchronous data abort whose ELR exactly names a fault-recoverable access.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 18.5 states the memory-owner policy but not how the interrupted exception context leaves. x64 has the same separation of scan, containment and outcome, but aarch64's AET and precise-abort evidence differ. Requiring positive user-only containment prevents a UEO or UER with no usable RAS record from being treated as recovered merely because its name sounds recoverable. Restricting copy recovery to exact synchronous data evidence prevents an asynchronous error or instruction-fetch abort from being redirected to a copy epilogue that does not correspond to the failing operation; the extra panic is fail-closed. Tests cover unfinished scans, corrected, restartable, recoverable, unrecoverable, uncontainable, malformed, user, kernel-copy and kernel-noncopy outcomes.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2725, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
