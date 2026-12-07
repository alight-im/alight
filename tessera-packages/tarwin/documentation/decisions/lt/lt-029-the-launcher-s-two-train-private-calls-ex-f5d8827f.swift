import DocKit

/// DocKit conversion of `LT-029` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LT-029 — The Launcher's two train-private calls (EX-146, EX-147) are…", path: "tarwin/decisions/lt/lt-029-the-launcher-s-two-train-private-calls-ex-f5d8827f")
enum DecisionLT029TheLauncherSTwoTrainPrivateF5D8827F {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The Launcher's two train-private calls (EX-146, EX-147) are `processCreate(launch:job:options:)`, returning the process handle and the process identifier, and `processStart(_:)`, in `Launcher.swift`. `ProcessCreateOptions` is the 64-byte record of EX-146 built on the caller's stack; its `flags` is an option set of the two defined bits, and a value with any other bit is refused with `InvalidArgument` before the kernel is entered, as the kernel would refuse it. Nothing else is checked in user space: which resource, job, node and channel are acceptable is the kernel's judgement. LibTessera does not write the Startup message for the Launcher; `processCreate` and `processStart` stay two methods so the Launcher writes it to its end of the bootstrap channel between them.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 31 names LibTessera as the only code that enters the kernel, so the Launcher needs these calls here like any other; the spec gives them no LibTessera spelling. Keeping create and start apart is what section 11.2's order (create, write Startup, start) requires.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2201, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
