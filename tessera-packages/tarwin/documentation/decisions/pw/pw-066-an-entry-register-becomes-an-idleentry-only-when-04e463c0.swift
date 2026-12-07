import DocKit

/// DocKit conversion of `PW-066` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PW-066 — An entry register becomes an IdleEntry only when the processor named by AcpiIdlePlatform can enter it.", path: "tarwin/decisions/pw/pw-066-an-entry-register-becomes-an-idleentry-only-when-04e463c0")
enum DecisionPW066AnEntryRegisterBecomesAnIdleentry04E463C0 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        An entry register becomes an `IdleEntry` only when the processor named by `AcpiIdlePlatform` can enter it. Arm: functional fixed hardware address `0xFFFFFFFF` is the architectural wait and any other address with a zero upper half is a PSCI `CPU_SUSPEND` power state. RISC-V: functional fixed hardware with type code 1 in bits 63:60 and zero in bits 59:32 is the SBI suspend type in the low 32 bits. x64: functional fixed hardware of vendor 1, class 1 is a MONITOR/MWAIT hint when the board supplied CPUID.05H:EDX and it reports a sub-state for the hint's C-state; system I/O with a nonzero 16-bit address is a port read. Anything else is no state and is passed over, except that `_CST` type C1 through an unusable register is the halt, and the architectural wait is put first when the table is empty or its first state stops the timer or loses context. A firmware call stops the local timer when it loses context, an MWAIT hint when its C-state is above C1, a port read always, unless the board says the timer always runs; `_CST` states take their minimum residency as the latency times the board's factor.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        These are the published FFH bindings (Arm DEN0048, the RISC-V FFH specification, Intel's processor vendor-specific ACPI specification) and ACPI 6.5 §8.4.1. A register the processor cannot execute must not reach the idle path as an entry; passing it over loses a state, never correctness. ACPI states no timer behaviour, so the conservative per-entry rule holds unless the board knows of an always-running timer (ARAT, a system-wide timer); §12.7 requires the first state to be one the scheduler can always take.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1850, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
