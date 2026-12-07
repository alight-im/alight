import DocKit

/// DocKit conversion of `AX-067` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AX-067 — FRED's architectural surface is represented in…", path: "tarwin/decisions/ax/ax-067-fred-s-architectural-surface-is-represented-in-tarwin-7bb14fda")
enum DecisionAX067FredSArchitecturalSurfaceIsRepresented7BB14FDA {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        FRED's architectural surface is represented in `tarwin-arch-x64/Sources/TarwinArchX64/Fred.swift` before any entry-path switch-over: CR4.FRED and the FRED MSRs, the CS and SS/event-information words, the eight-quadword frame layout and a fail-closed decoder. The decoder rejects reserved bits, reserved event types, a mismatch between the duplicated NMI bit and event type, a nested double fault, and an instruction length on an external interrupt, NMI or hardware exception. The always-present error-code word and event-data word are preserved exactly, including zero for an event without an error code or data.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 5.1 requires FRED to be used when present but does not state how Tarwin represents its different event frame. Unlike an IDT delivery, vector, type, software-event status and instruction length arrive in the SS word and event data rather than in separate pushes and CR2 reads; collapsing them into the legacy vector/error model at the first decoder would lose exactly the evidence needed to distinguish exceptions, INT n and FRED system calls. The consistency rejections are architectural facts, not policy: an impossible word is treated as corruption rather than guessed into a dispatch class. The type is mechanism-first execution support, not yet evidence that the kernel enables FRED; entry-path integration and execution probing remain subsequent work. Host `FredTests` round-trip valid frames and reject malformed words.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2734, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
