import DocKit

/// Conceptual contract of hosted firmware-service validation: how trusted
/// enumeration's mediated ACPI/SCMI rows become `DeviceSlot.firmwareCall`
/// invocations on the hosted machine, and what the tests do and do not prove.
@DocPage(title: "Hosted firmware validation", path: "tarwin/arch-hosted/device-firmware")
enum HostedFirmwareValidation {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        A firmware call is a privileged scalar invocation of a platform endpoint that trusted enumeration bound to one device. Tarwin's driver-visible contract deliberately exposes only a service row index and fixed input and output word counts. The invocation target — an ACPI namespace method or an SCMI channel, protocol and message — is never driver input. `HostedDeviceFirmware` is the hosted implementation of that separation at the machine edge.
        """#)

        DocText(#"""
        The adapter is wiring, not a second device-call implementation. tarwin-device's kernel space still authenticates the slot handle, admits the exact service shape, copies user words outside the device lock, refuses calls while power or reset serialization is pending and revalidates the lease under the lock that covers invocation. The hosted port receives only the final admitted edge and closes it against malformed composition evidence.
        """#)

        DocText("Enumeration facts and lease lifetime").docHeading(1).tocID("enumeration-lease")

        DocText(#"""
        `HostedFirmwareNodeServices` is the immutable ordered table of one registry node. Row order is the wire meaning of the driver's service index. The port copies the row contracts into stable per-node storage when constructed; `services(of:)` therefore returns the same valid buffer for the composition's life rather than memory whose identity depends on a Swift array or a copy of the adapter. Duplicate nodes and tables beyond the one-byte service-index contract are malformed enumeration evidence and are refused at construction.
        """#)

        DocText(#"""
        The operation behind a row is private platform wiring. `publishLease` makes exactly one group epoch capable of invocation, `withdrawLease` clears only that same epoch, and an old epoch cannot close its replacement. Invocation validates node identity, live epoch, row index and exact input count before entering the operation. Validation failures never reach firmware: unknown services are unsupported, a closed lease is unsupported at this hardware edge, and an input-shape violation is a contract fault.
        """#)

        DocText("Answer shape and failure vocabulary").docHeading(1).tocID("answer-shape")

        DocText(#"""
        The operation models one bounded synchronous ACPI method or SCMI exchange. It must not sleep or retain the input buffer. When it completes, the answer must contain exactly the output-word count trusted enumeration published. Too few or too many words, including an overflowing inline answer, are platform damage and become `.fault`; the adapter counts those malformed answers separately from invocations rejected before firmware was entered.
        """#)

        DocText(#"""
        `.unsupported`, `.uncertain` and `.fault` outcomes produced by the firmware operation pass through unchanged. `.uncertain` is not retried by the adapter: retrying is meaningful only when idempotency is part of the device-service contract, which is DeviceKit and driver policy rather than a hardware fact. Invocation counters count entries into firmware, not arbitrary user attempts, so tests can distinguish admission failures from real endpoint behavior.
        """#)

        DocText("Scale and evidence boundary").docHeading(1).tocID("scale-evidence")

        DocText(#"""
        Service lookup and invocation are a direct node lookup followed by row indexing. They never scan unrelated nodes or rows, publish or withdraw storage, or allocate under the device lock. The scale test binds hundreds of nodes, invokes every service twice and prints lookup and invocation cost while checking that every operation was entered exactly the expected number of times.
        """#)

        DocText(#"""
        These tests prove the hosted composition edge: stable enumeration tables, exact lease epochs, scalar input transfer, strict answer-shape validation and bounded fixed metadata. They do not interpret ACPI AML, implement SCMI transport timing, or prove that a physical platform endpoint is idempotent or bounded. Those remain responsibilities of the firmware interpreter, transport driver and reference-machine validation that supply concrete `HostedFirmwareOperation` implementations.
        """#)
        DocText(#"""
        The supplemental conformance row `hosted.devices.mediated-firmware` exercises exact scalar invocation, lease/input rejection before firmware entry and malformed-answer faulting at the final hosted edge.
        """#)
    }
}
