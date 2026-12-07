import DocKit

/// DocKit conversion of `AX-073` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AX-073 — x64 Protection Keys for User are optional user-mode state whose instruction evidence…", path: "tarwin/decisions/ax/ax-073-x64-protection-keys-for-user-are-optional-user-c1b7be60")
enum DecisionAX073X64ProtectionKeysForUserAreC1B7BE60 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        x64 Protection Keys for User are optional user-mode state whose instruction evidence (CPUID.7.0:ECX[3]) and PKRU XSAVE component evidence (component 9) are tracked independently and are usable together only after machine-wide intersection. The architectural key field of a user leaf is bits 62...59; retagging is restricted to present user leaves so supervisor memory cannot accidentally enter the user-key mechanism. PKRU is a zero-extended 32-bit per-thread register outside the fixed ordinary XSAVE image, with access-disable at bit `2*key` and write-disable at bit `2*key+1`; it constrains data reads and writes, never instruction fetch. XCR0 publication may add component 9 only to a complete ordinary x87/SSE/AVX baseline.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 25.2.1 requires protection-key user memory where the architecture provides it, but CPUID instruction availability, XSAVE state availability and heterogeneous-machine intersection are separate facts. Treating one as sufficient could expose instructions whose PKRU context is lost across a switch, or preserve state for instructions the machine does not have. Keeping the leaf transformation user-only prevents a key argument from reclassifying supervisor memory, while the exact PKRU bit model is needed before a composition can reason about read, write and execute behaviour. Tests: `UserProtectionKeysTests`; QEMU evidence: `UserProtectionKeysProbe`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 93, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
