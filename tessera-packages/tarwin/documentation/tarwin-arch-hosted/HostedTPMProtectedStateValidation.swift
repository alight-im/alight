import DocKit

/// Conceptual contract of hosted TPM protected-state validation: pinned
/// protected slots and anti-rollback counters through production boot code.
@DocPage(title: "Hosted TPM protected-state validation", path: "tarwin/arch-hosted/tpm-protected-state")
enum HostedTPMProtectedStateValidation {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        Protected boot state is security authority, not ordinary persistent data. A test double that returns the bytes a test expects can prove a state machine's arithmetic, but it cannot prove that the state machine survives the TPM objects, authorization rules and irreversible counter behavior of the platform. `TarwinArchHostedBoot` therefore validates tarwin-boot's production TPM command paths against the hosted machine's wire-level TPM 2.0 model.
        """#)

        DocText(#"""
        The boundary covers both objects decisions BO-012, BO-054 and BO-004 pin in NV memory: the 16-byte protected slot object and the monotonic anti-rollback counter. Their indexes, public-area layouts and SHA-256 Names are installation policy. They are recomputed from the pinned public areas in the port, never read from a firmware variable, an ESP file or another input that an attacker could substitute.
        """#)

        DocText("Provisioning is separate from use").docHeading(1).tocID("provisioning-separate-from-use")

        DocText(#"""
        The pinned public areas describe initialized objects. A TPM cannot define an ordinary index or counter with `WRITTEN` already set: the bit is the device's evidence that the first complete write or increment committed. Hosted tests consequently perform the factory act explicitly over the wire. They define the exact object, publish its first complete state or increment its counter once, and only then hand the object to production boot code.
        """#)

        DocText(#"""
        This separation is part of the security contract. The production slot byte store never works around an uninitialized or substituted index. It first rereads and validates the public area and pinned Name, uses the index authorization in the password session the decisions require, validates the exact answer shape and clears the transport buffer. A wrong digest or wrong authorization fails closed, and a following correctly pinned store can still use the TPM, proving that validation failure did not depend on destroying the transport.
        """#)

        DocText("Slot evidence is a complete boot transition").docHeading(1).tocID("slot-complete-transition")

        DocText(#"""
        The hosted slot test does not stop at reading back bytes. `TPMProtectedSlotByteStore` is wrapped in tarwin-boot's production `EncodedProtectedSlotStore`, after which the real update arming, boot selection, try accounting and success confirmation transitions run. The evidence is behavioral: arming the inactive slot preserves the fallback, selection spends exactly the attempt it records, and confirmation changes only the selected slot's success evidence.
        """#)

        DocText(#"""
        Because the backend is the hosted TPM rather than a memory array, every transition crosses the FIFO transport, public-area validation, password authorization and synchronous `WRITEALL` NV write behavior. A torn or partial object would not merely fail a test assertion; it would violate the device contract the production command path checks before it accepts an acknowledgement.
        """#)

        DocText("Rollback evidence is irreversible").docHeading(1).tocID("rollback-irreversible")

        DocText(#"""
        The anti-rollback tests use both writer forms named by tarwin-boot. In the platform-hierarchy form, the first factory increment creates the initialized counter and production advancement performs bounded single increments with a fresh readback after each. A too-small increment budget is evaluated before the first irreversible write, so the counter remains unchanged rather than being partially advanced.
        """#)

        DocText(#"""
        Closing the platform hierarchy is modelled by changing the TPM platform authorization over the wire. The production advance then refuses the old empty authorization and succeeds only with the new one. In the index-authorized form, `lockTPMSecurityFloor` write-locks the counter for the rest of the boot. The hosted TPM's Name changes with that public-area state: a caller pinning the unlocked Name no longer accepts the object, the pinned locked Name reads it, and no later increment succeeds.
        """#)

        DocText("Measurement is bound to live registers").docHeading(1).tocID("measurement-live-registers")

        DocText(#"""
        The same hosted TPM validates tarboot's raw SoC measurement path. Production code starts or accepts an already started TPM, extends the boot-set and configuration measurements, writes the owned TCG event log and then verifies that log through tarwin-boot's complete verifier. The verifier's live-register callback reads PCRs 8 and 9 from the hosted TPM over the same FIFO wire, so a well-formed log is not enough: its complete replay must equal the machine's own registers.
        """#)

        DocText(#"""
        This validation closes a wire-format gap that a scripted TPM hid. PCR digests in a `TPM2_PCR_Read` response are `TPMT_HA` values, algorithm selector followed by digest bytes, not length-prefixed byte strings. The hosted model now emits that real shape and the production verifier consumes it successfully. A substituted boot set is rejected as digest evidence for different bytes even though the log itself remains well formed.
        """#)

        DocText("Scale and evidence boundary").docHeading(1).tocID("scale-evidence-boundary")

        DocText(#"""
        The pinned objects are found by handle. The security-floor benchmark provisions additional unrelated NV indexes and prints production read cost before and after that population change. The test's behavioral assertion is that the pinned counter remains readable at both populations; the measurements are machine evidence that the lookup does not scan the TPM's NV inventory. No time constant is hard-coded into the test.
        """#)

        DocText(#"""
        These tests prove the composition of production boot logic with a stateful TPM wire model. They do not replace parity runs against a reference TPM or hardware measurements of a device's actual TPM timing, locality contention, endorsement keys or physical tamper behavior. They are hosted development evidence for the exact command shapes, authorization decisions, object pinning and state transitions the boot chain depends on.
        """#)
    }
}
