import DocKit

/// DocKit conversion of `AC-042` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AC-042 — The guest's System calls cases also compose ObjectPropertyCalls (Object.info, Object.setName).", path: "tarwin/decisions/ac/ac-042-the-guest-s-system-calls-cases-also-compose-1575371c")
enum DecisionAC042TheGuestSSystemCallsCases1575371C {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The guest's System calls cases also compose `ObjectPropertyCalls` (`Object.info`, `Object.setName`). The image's machine conforms to `TaskUsageMachine` and answers `Object.info` with the task space's records (EX-163); the scheduler's accounting is part of the recording model (processor time charged by koid, a process's start read from the clock when its first thread is started) and the memory figures are the image's one user mapping. The valid case reads a job, a process and a thread record through the wire layout and checks that each follows what other calls did (a process joining the job, a thread starting, a quality-of-service change, an exit code, a kill). An event has no record in this image and is refused `NotSupported`. The name `Object.setName` wrote is read back with the kernel's diagnostic accessor, since no call returns it.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 34.1 wants every call entered with valid and invalid arguments; the two calls needed no image or address space, only the record owner EX-163 added. LibTessera gives no call that reads a name back.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2243, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
