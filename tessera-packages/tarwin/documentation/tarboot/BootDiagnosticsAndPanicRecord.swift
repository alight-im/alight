import DocKit

/// Conceptual guide to the normative boot diagnostics tarboot raises and the
/// panic-record memory it hands from one kernel to the next.
@DocPage(title: "tarboot diagnostics and the panic-record handoff", path: "tarwin/tarboot/diagnostics-and-panic-record")
enum TarbootBootDiagnosticsAndPanicRecordGuide {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        Section 35 gives boot failures normative numbers because recovery depends on them: a user, a support tool or the update service must know whether the machine refused to boot, one slot exhausted its tries or a signature was invalid, and each of those is a different operational fact. tarboot raises exactly the diagnostics the section assigns in the `TARWIN-B` area and no private codes, because a diagnostic a specification does not name is not evidence anyone else can act on.
        """#)

        DocText("A diagnostic is an action, not a label").docHeading(1).tocID("diagnostic-action")

        DocText(#"""
        Every diagnostic carries the response section 35 mandates for it. `TARWIN-B0001` (boot-set signature invalid) and `TARWIN-B0002` (boot set below the anti-rollback floor) reject the selected boot set: nothing in it is measured, installed or entered during this boot. `TARWIN-B0003` (slot tries exhausted) abandons the slot and attempts the other boot path. `TARWIN-B0004` (mandatory hardware missing) refuses the machine before any boot set is opened. A boot loader that prints the number but boots anyway has not raised the diagnostic; the composition binds each case to its exact response through `bootDiagnosticResponse` so the two cannot drift.
        """#)

        DocText(#"""
        The mapping from refusal evidence to diagnostic is deliberately partial. Only a refused archive signature is `TARWIN-B0001`: a structurally damaged archive, a member whose digest disagrees with its directory or an inadmissible native image are refusals without a normative code, and reporting them as signature failures would misdirect recovery toward re-signing what is actually corrupted or malicious content. The exact typed refusal evidence travels to boot diagnostics output beside the normative number; the number itself stays within the specification's vocabulary.
        """#)

        DocText("Panic evidence survives the kernel that wrote it").docHeading(1).tocID("panic-record")

        DocText(#"""
        Sections 6.6 and 28.4 keep one region of RAM across a warm reset so a panicking kernel can leave its record where the next boot will find it. On a raw SoC chain the region is a static reservation in the immutable device tree, the child of `/reserved-memory` whose compatible list holds `tarwin,panic-record`: whole 4 KiB pages the chain neither uses nor clears. On UEFI the region is remembered in a non-volatile boot-services variable whose placement rule is exact, because runtime-reachable or volatile forms would either corrupt a running kernel or lose the evidence. Being a static reservation already keeps the memory out of the usable inventory; the declaration names which reservation it is.
        """#)

        DocText("The first byte is the only cross-train contract").docHeading(1).tocID("first-byte")

        DocText(#"""
        A panic record's layout belongs to the train that wrote it, which need not be the train of this tarboot. What every train shares is the commit discipline: the first byte is written last, with the committed value, once the record is whole. tarboot never interprets the rest. It reads exactly that byte and states at the fixed boot-information offset whether the previous kernel left a committed record: the region's address when the byte proves commitment, zero otherwise. A torn record, a half-written panic or a region never used all read as no evidence rather than as a damaged record a boot loader cannot validate, and the record's own reader validates the remainder against its version.
        """#)

        DocText(#"""
        The handoff is one-way evidence, never authority. The next kernel's panic-record recovery validates the payload independently, because the byte tarboot read is a hint left by a kernel that was already failing when it wrote. Malformed declarations are terminal for admission rather than silently dropped: a tree that declares more than one region, a disabled region or a region that is not whole pages contradicts the chain's own statement of where panic evidence lives, and guessing would risk handing the kernel memory it does not own.
        """#)

        DocText("Testing expectations").docHeading(1).tocID("testing")

        DocText(#"""
        Diagnostic tests pin the exact response of every normative case and the deliberate absence of a code for non-signature refusals. Panic-record tests build device-tree reservations and damage their count, status, cells and alignment, and exercise the commit byte across committed, torn and unwritten first bytes. UEFI variable tests refuse runtime-reachable and volatile attribute forms because the placement rule, not merely the variable's existence, is what keeps the evidence intact across the boot-services boundary.
        """#)
    }
}
