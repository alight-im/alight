import DocKit

/// DocKit conversion of `VM-077` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "VM-077 — Direct-boot tvmm machines publish their measurements as a crypto-agile TCG event log in…", path: "tarwin/decisions/vm/vm-077-direct-boot-tvmm-machines-publish-their-measurements-as-e856bf37")
enum DecisionVM077DirectBootTvmmMachinesPublishTheirE856BF37 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Direct-boot tvmm machines publish their measurements as a crypto-agile TCG event log in the second half of the x64 firmware-table extent (64 KiB at 0xF0000): the ACPI tables themselves are bounded to the first half, the TPM2 revision-4 LAML/LASA fields name the exact log, and Tarwin's TBIB names the same memory. Events are EV_IPL records in one SHA-256 bank. Tarwin uses tarboot's exact event labels `Tarwin boot set` and `Tarwin boot configuration`; Linux uses `Linux kernel`, `Linux initrd` and `Linux command line`, in extension order. The log is bounded to 1,024 measurements and event text to 1,024 bytes; a machine that cannot record every measurement refuses layout rather than publishing a partial log.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin.md §6.4 rule 1 requires the TCG event log format and §24.2 makes tvmm the boot loader for direct-boot guests, but neither says where a virtual machine's log lives nor what object labels a Linux boot uses. Putting the log in memory already reserved as firmware tables avoids another low-memory extent and lets the TPM2 table and TBIB agree on one coverage rule; splitting the firmware extent in half gives table growth a static bound instead of depending on a particular table size. The event labels name immutable objects rather than payload bytes, matching tarboot's existing log behavior.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2979, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
