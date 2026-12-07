import DocKit

/// Conceptual contract of hosted UEFI runtime-services validation:
/// tarwin-boot's admission, serialized caller and argument contract over
/// the hosted machine's real runtime firmware.
@DocPage(title: "Hosted runtime-services validation", path: "tarwin/arch-hosted/runtime-services")
enum HostedRuntimeServicesValidation {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        UEFI runtime services sit at an uncomfortable boundary for a kernel: the table is firmware memory whose every word is untrusted until the checksum proves it, the calling convention is architecture-specific, and the services themselves hold non-volatile state that outlives the machine. A mock firmware can answer variables and clocks, but it cannot prove that the kernel's table validation, reentry serialization and wire marshalling agree with what firmware actually does. `TarwinArchHostedBoot` therefore binds the two production halves: tarwin-boot's `admitUEFIRuntimeServices` and `UEFIRuntimeServiceCaller` run against real checksummed tables, and the caller's `invoke` edge is the hosted machine's firmware model through one marshalling layer.
        """#)

        DocText("The tables are real bytes").docHeading(1).tocID("tables-real-bytes")

        DocText(#"""
        `publishHostedUEFITables` plays firmware: it writes the system table and the runtime services table into pinned memory with the interface's signatures, revisions, header sizes and CRC32 envelopes, one entry point per offered service in declaration order. Production admission then validates what a kernel would validate — signature, revision, header, checksum, placement inside the pinned window, overlap and required-service evidence — so a tampered byte is a checksum refusal and a firmware that omits a required service is exact absent-service evidence, neither of them bypassed by constructing an already-admitted table object.
        """#)

        DocText(#"""
        There are no firmware instructions on the hosted machine for an entry point to execute, but the entry point is still a physical firmware address, never a small integer standing in for a service. The first runtime range of the hosted firmware is its entry window: the table publishes one sixteen-byte slot there for every offered service in declaration order, and the composition's immutable memory map must describe that window as runtime-service code. Tarwin-boot's ownership admission can therefore prove exactly what it proves on hardware — no callable address is allocator memory, reserved memory or foreign data — while the hosted transition decodes only slots inside the same window.
        """#)

        DocText("The transition is marshalling, not answers").docHeading(1).tocID("transition-marshalling")

        DocText(#"""
        On hardware the architecture's invoke performs the firmware calling-convention transition. `HostedRuntimeServiceInvoker` is the hosted form of that transition: it decodes the entry point to its service and reads or writes the caller's memory in the interface's byte order — EFI_TIME fields, UCS-2 variable names with their terminators, vendor GUIDs, size-in-out words and capsule headers. Nothing is answered from the port's own state. Every answer is the hosted firmware model's, with its non-reentrant entry, non-volatile write timing, reset behavior and store capacities intact, so the evidence is the same shape a hardware boot produces.
        """#)

        DocText(#"""
        The port deliberately keeps tarwin-boot's boundaries. Null required pointers, forbidden virtual-address-map services, absent services and the reentry table are refused in `UEFIRuntimeServiceCaller` before firmware is entered — the tests prove the forbidden services reach no firmware call at all. Scatter-gather capsule lists are answered unsupported, as firmware without that facility would, because the capsules a Tarwin kernel hands firmware are pinned whole.
        """#)

        DocText("The monotonic count is non-volatile").docHeading(1).tocID("monotonic-count")

        DocText(#"""
        tarwin-boot names `GetNextHighMonotonicCount` among the required services, so the hosted firmware model implements it as non-volatile platform state: the high word advances on every read and no reset restarts or decreases it. The low word and its hardware oscillator are not modelled; a platform whose high word moves at least this fast is a legal reading of the interface, and it is the whole of what the interface's callers may rely on. The wire test reads the count through the production caller, warm-resets the machine and reads it again on the next boot, proving monotonicity across the reset rather than inside one boot alone.
        """#)

        DocText("What the tests prove").docHeading(1).tocID("what-tests-prove")

        DocText(#"""
        The port tests drive the complete chain rather than its halves: publication, production admission, the production serialized caller, the marshalling transition and the firmware model. The clock is set and read back through the wire with its exact device-error-before-set behavior; the wake alarm arms and reports; variables are written, read, sized with the buffer-too-small protocol, enumerated from the empty name and deleted with the zero-data write, all against the machine's real variable store; query-variable-info answers the configured store sizes; a reset through the wire records its reason in the firmware model and really resets the machine; a capsule query answers the configured maximum and reset kind. The supplemental conformance row `hosted.boot.runtime-services` carries the same boundary through immutable handoff admission and memory-map ownership: a correctly owned entry window admits and services the machine, while the same checksummed table is refused when that window is only reserved memory. What remains hosted development evidence, as with every hosted port: no physical firmware, no reference-platform boot and no acceptance-suite substitution.
        """#)
    }
}
