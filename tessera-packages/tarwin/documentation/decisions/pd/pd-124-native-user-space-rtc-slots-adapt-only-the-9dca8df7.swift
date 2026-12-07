import DocKit

/// DocKit conversion of `PD-124` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PD-124 — Native user-space RTC slots adapt only the resources the kernel wire contract actually names.", path: "tarwin/decisions/pd/pd-124-native-user-space-rtc-slots-adapt-only-the-9dca8df7")
enum DecisionPD124NativeUserSpaceRtcSlotsAdapt9DCA8DF7 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Native user-space RTC slots adapt only the resources the kernel wire contract actually names. `NativeClockSlot` maps the slot's one MMIO range at offset zero with device-memory attributes for the runtime-supplied architecture page granularity, uses `Object.waitAsync` in level mode on the wired interrupt because the interrupt object remains signaled until `Interrupt.complete`, and refuses CMOS port blocks and ACPI Time-and-Alarm method firmware rather than inventing encodings. Surplus MMIO windows or interrupt objects make the node unsupported and their unused handles are closed.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin.md section 5.3 defines MMIO ranges, interrupt objects and scalar firmware calls, but does not define x64 port grants or a buffer-carrying ACPI method binding. Mapping an assumed register length would either read outside the granted aperture or silently depend on a machine page size, so the native runtime supplies the page-granular span; a malformed or richer resource set cannot be half-used without violating isolation. Level waiting is required because the object's signaled state is explicitly level-like until completion. `NativeClockSlotTests` covers exact object-call composition, delivery pairing through `InterruptSource`, absent interrupts and fail-closed port/firmware paths.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2829, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
