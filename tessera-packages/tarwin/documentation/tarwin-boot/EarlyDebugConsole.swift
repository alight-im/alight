import DocKit

@DocPage(title: "Early debug console authority", path: "tarwin/boot/early-debug-console")
enum EarlyDebugConsoleDocumentation {
  static let content: [DocNode] = DocContentBuilder.build {
    DocText(#"""
    The framebuffer fields of the boot information block are display evidence,
    not console authority by themselves. Tarwin permits an early framebuffer
    console only on an authenticated debug image, so `EarlyBootComposition`
    derives that answer from the admitted handoff's signed debug-image bit instead of
    trusting a caller-supplied boolean. The full canonical security-state
    representation remains in TarwinSecurity; this layer uses only the one boot
    protocol bit that gates console authority.
    """#)

    DocText("Exactly one machine answer").docHeading(1).tocID("one-answer")
    DocText(#"""
    Console admission is exact-once. A release machine receives a negative
    answer because its debug-image bit is clear. A debug machine without a
    usable linear aperture also receives a negative answer: tarboot may
    describe no display, and console absence is not a boot failure. When the
    handoff carries both the debug-image fact and a usable aperture, the
    composition issues one noncopyable `DebugConsoleAdmission` carrying the
    physical base and exact display mode. The train's suppress-early-console
    option is not part of this proof: it only removes output, so the higher
    boot-options layer may drop the token. Keep-console policy is a later
    display-driver handoff decision, not authority to create the early writer.
    """#)

    DocText("Mapping remains architecture evidence").docHeading(1).tocID("mapping")
    DocText(#"""
    The admission token does not map memory. Architecture boot code must map
    exactly the token's physical aperture as writable framebuffer memory and
    then consume the token to construct `DebugConsole`. Consumption is the
    single-writer handoff: the token cannot be copied into two consoles, and
    the noncopyable console itself stops at the bottom of the mode rather than
    scrolling beyond memory it owns.
    """#)

    DocText("16550A serial transport").docHeading(1).tocID("uart16550")
    DocText(#"""
    `UART16550` is the polled transport for a serial early console. It is not
    firmware discovery: device-tree `stdout-path`, ACPI SPCR or board evidence
    selects the UART, while architecture code supplies ordered volatile MMIO or
    x64 port access through `UART16550Registers`. The driver performs no
    allocation, copy, recursion, sleep or time calibration and owns no mapping.
    Every wait is a bounded count of line-status reads supplied by the platform,
    so cost is explicit machine evidence rather than a hidden timer.

    Start-up is deliberately fail-closed. A line-status value of all ones is
    treated as an absent window before the driver writes anything. Interrupts
    are disabled because the transport is polled, the line is put in 8N1 without
    modifying the firmware-programmed baud divisor, FIFOs are reset and enabled,
    the 16550A FIFO-identification bits must read back, and two complementary
    scratch-register probes must round-trip. A part failing any of those facts
    is not driven as a console.

    Composition supplies debug authority separately with one exact-once,
    noncopyable `UART16550ConsoleAdmission`. The token carries no address: it is
    not a substitute for platform hardware evidence. It carries only the admitted
    immutable handoff's signed debug-image fact. Consuming it in `UART16550.start`
    creates the machine's one ordered writer. A release machine receives nil as
    positive machine evidence, and even that negative answer cannot be requested
    again as if console policy were reconsiderable.

    The transport distinguishes logical text from wire bytes. Static text is UTF-8
    already present in the image; bare LF is transmitted as CRLF for terminal
    compatibility while an existing CR is never duplicated. Binary `ByteSource`
    writes pass through exactly. Writes stop at the exact logical byte whose
    transmitter wait failed, and failure evidence carries the logical offset,
    wire-byte count, status and poll count. `drain` separately waits for the
    shift-register-empty bit within the same caller-supplied bound so shutdown or
    reset cannot silently truncate the last byte.

    For memory-mapped UARTs `UART16550MemoryMappedRegisters` is the volatile
    byte-access adapter over a window architecture code has already mapped with
    device-memory attributes. It owns no mapping and merely applies the board's
    register stride. x64 port access remains architecture-specific because the
    port I/O instructions and their authority are not portable memory evidence.
    """#)

    DocText("ACPI hardware selection").docHeading(1).tocID("acpi-spcr")
    DocText(#"""
    On an ACPI boot the SPCR table is hardware-selection evidence, not console
    authority. `admitACPISerial16550Console` walks the checksum-valid RSDP and
    XSDT chain, admits at most one SPCR and validates the revision 2 through 4
    table encoding before naming a full 16550 register window. Redirection
    disabled and valid tables for another UART interface are negative machine
    evidence rather than malformation. Flow-control requirements are exact
    unsupported evidence because the bounded early transmitter does not implement
    DCD, RTS/CTS or XON/XOFF.

    The positive artifact is deliberately small: system-memory or system-I/O
    space, the base address, baud-rate evidence and an optional UART clock. It
    neither maps memory nor claims ports. Early-boot composition binds the
    complete checksum-covered RSDP and XSDT plus any SPCR against the immutable
    handoff memory map before recording even the negative answer, because deciding
    that no console exists is still a decision about the machine. A memory-mapped
    positive answer also proves its eight-byte register window outside allocator-
    owned memory; absence from the map is sufficient for an MMIO hole, while a
    system-I/O window has no memory-map extent. Architecture
    composition must join this firmware hardware evidence with the separate
    noncopyable debug-image token before it creates the UART register access and
    starts the transport.
    """#)

    DocText("Device-tree hardware selection").docHeading(1).tocID("device-tree-uart")
    DocText(#"""
    On a flattened-device-tree boot `/chosen/stdout-path` is the console
    selection, not merely a hint. The scanner consumes and validates the whole
    flattened structure before it trusts the property, takes the path portion
    before the specification's colon option suffix and resolves either a
    canonical absolute path or a `/aliases` property in place. It copies no
    path bytes, allocates no scratch and never touches the device.

    A selected node is positive only when its compatible string list names
    `ns16550` or `ns16550a`, its status is enabled, and its first and only
    `reg` tuple can be translated through exact ancestor bus evidence. Empty
    `ranges` is the devicetree identity mapping; absent `ranges` means no
    parent mapping exists and is exact refusal, never an implicit identity.
    Every nonempty translation must contain the complete register window in
    one triplet. `reg-shift` becomes the byte stride, `reg-io-width` other
    than byte access is unsupported for this early interface, and the window
    must reach the last architectural register at that stride. A zero
    `clock-frequency` is the binding's indeterminate-clock encoding, while a
    present zero `current-speed` is malformed baud evidence.

    Firmware can validly answer no: no selected console, another compatible
    UART interface or a disabled selected device is successful negative
    machine evidence. Positive evidence carries the physical base, byte stride,
    complete window length, optional firmware baud rate and optional UART clock,
    but it still neither maps memory nor creates a writer. Early-boot
    composition binds the complete consumed tree and refuses overlap between a
    positive register window and allocator-owned memory before recording the
    exact-once positive or negative answer. Architecture composition must join
    that hardware selection with the separate debug-image token, establish a
    device-memory mapping and only then start `UART16550`.
    """#)
  }
}
