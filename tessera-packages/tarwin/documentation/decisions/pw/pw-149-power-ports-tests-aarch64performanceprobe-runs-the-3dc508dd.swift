import DocKit

/// DocKit conversion of `PW-149` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PW-149 — power-ports/tests/Aarch64PerformanceProbe runs the production MappedPerformancePort on…", path: "tarwin/decisions/pw/pw-149-power-ports-tests-aarch64performanceprobe-runs-the-3dc508dd")
enum DecisionPW149PowerPortsTestsAarch64performanceprobeRunsThe3DC508DD {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `power-ports/tests/Aarch64PerformanceProbe` runs the production `MappedPerformancePort` on bare-metal aarch64 QEMU. The probe reuses the architecture package's entropy boot harness, with only its pass marker changed, because that harness already supplies the EL3-to-EL2 boot and semihosting exit; its TRNG stand-in is present but unused. QEMU's virt machine has no SCMI fast channel, so the probe maps ordinary RAM where a kernel would map the channel register words. Through the port it proves that non-memory spaces, zero-width or uncovered fields, unknown access sizes and misaligned accesses are rejected; that byte, word, double-word and quad-word accesses execute in the embedded build; that narrow fields preserve surrounding bits; that an over-wide control and a mismatch in either the desired or maximum field are refused before any write; that maximum-only targets are driven and whole-register writes need no merge; and that maximum is written before desired. Overlapping fields in one passive memory word make that ordering observable: maximum bits 0...7 followed by desired bits 4...11 leaves a different value from the reverse order for the same request.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Hosted tests already exercise `MappedPerformancePort` against host memory, but they do not prove that the freestanding Embedded Swift build emits and executes the real single-width accesses or that the production port's prevalidation and ordering survive on the kernel target. Passive RAM cannot model an SCMI device's side effects, yet it is sufficient machine evidence for the port's memory-access contract; the fast channel's transport remains the board composition's responsibility. Reusing the boot harness keeps one owner for the bare-metal entry contract while the probe owns only the power behavior under test.
        """#)

        DocText("Rejected alternatives").docHeading(1).tocID("rejected-alternatives-1")

        DocMarkdown(#"""
        Waiting for a QEMU SCMI fast channel (rejected: the machine available to CI exposes none, while the memory-register port still needs embedded machine evidence). Copying the architecture package's boot assembly (rejected: two owners would drift in the entry and semihosting contract). Declaring write ordering unobservable without a device model (rejected: overlapping fields are valid inputs to the type and make the order observable even in passive memory).
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 3136, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.

        The markdown row has more populated cells than the headed Decision and Reason columns; additional cells are preserved under descriptive headings rather than being compressed away.
        """#)
    }
}
