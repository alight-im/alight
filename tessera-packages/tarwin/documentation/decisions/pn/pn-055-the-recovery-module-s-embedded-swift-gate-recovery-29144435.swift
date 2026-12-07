import DocKit

/// DocKit conversion of `PN-055` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PN-055 — The recovery module's Embedded Swift gate (recovery/check-embedded.sh) compiles a…", path: "tarwin/decisions/pn/pn-055-the-recovery-module-s-embedded-swift-gate-recovery-29144435")
enum DecisionPN055TheRecoveryModuleSEmbeddedSwift29144435 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The recovery module's Embedded Swift gate (`recovery/check-embedded.sh`) compiles a composition of its own, `recovery/EmbeddedComposition`: `RecoveryProgram` over `TrfsSlotImages`, `TrfsSlotVolumes`, `BootDiagnosticSource` and `NoCarriedTrains`, with the slots' media, the key chain, the driver inventory, the boot-set and slot-state stores, the secure element, physical memory and the link as C symbols `recovery_gate_device_*` that stay undefined. It is linked with unreferenced sections dropped, rooted at the composition's serve loop and at every function the module declares; the link must leave undefined only those device symbols, the C memory routines and the stack protector's, and must leave the device symbols of repair, restoration, erase, export and the link undefined (a program the linker dropped would ask for none). The copies of standard-library functions in the module's object and the `hashValue`/`hash(into:)` the compiler writes for payload-free enums are not roots. The device symbols are the check's, not an interface: a recovery boot set implements the protocols. The serial path of `tarwin-recover` is tested over a pseudoterminal (`RecoverySerialTests`), whose line discipline is the host kernel's own.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        `RecoveryProgram` and the operations under it are generic, and Embedded Swift emits a generic function only where it is used with concrete types, so compiling the module alone checks none of that code for allocation or for a runtime a kernel lacks; a gate without a use would pass while proving nothing. Leaving the device's parts undefined keeps the composition from containing a model of a device that could be mistaken for one. The synthesized hash functions call the hasher's random seed (`arc4random_buf`); nothing in the module hashes, and code that did would be rooted and reported. A pseudoterminal is the one terminal a test can have: it starts cooked and echoing, so frames survive only if raw mode was really set.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2819, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
