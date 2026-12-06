import KCore
internal import _Volatile

/// Byte-wide registers of a 16550A-compatible UART. The values are the
/// architectural register indexes before the platform's register stride is
/// applied; a memory-mapped implementation with four-byte words and a x64
/// port-I/O implementation with consecutive ports therefore share this
/// encoding. Which register offset 0 and 2 mean depends on whether the
/// access is a read or a write, so the driver names those uses at the call
/// site rather than encoding direction in the index.
public enum UART16550Register: UInt8, Sendable {
  /// Receiver buffer on read, transmitter holding register on write and the
  /// low divisor latch while line-control bit 7 is set.
  case data = 0
  /// Interrupt-enable register, or the high divisor latch while line-control
  /// bit 7 is set.
  case interruptEnable = 1
  /// Interrupt-identification register on read and FIFO-control register on
  /// write.
  case interruptIdentificationFIFOControl = 2
  /// Line-control register.
  case lineControl = 3
  /// Modem-control register.
  case modemControl = 4
  /// Line-status register.
  case lineStatus = 5
  /// Modem-status register.
  case modemStatus = 6
  /// Scratch register.
  case scratch = 7
}

/// Composition-issued authority to create the machine's one 16550A early
/// serial-console transport.
///
/// The token is noncopyable because the UART transmitter is a single ordered
/// output stream. It deliberately carries no register base: the platform's
/// device-tree, ACPI or board evidence owns selection and mapping of the
/// hardware window, while this token carries the immutable handoff's
/// debug-image authority. Architecture code consumes it once when starting
/// the driver. On a non-debug machine no token exists.
public struct UART16550ConsoleAdmission: ~Copyable {
  init() {}
}

/// Ordered byte access to one UART register window.
///
/// The platform supplies the machine-access primitive: volatile MMIO loads
/// and stores on a memory-mapped UART, or port input and output on x64. It
/// also owns serialization of the window and the mapping or port authority.
/// Implementations must not allocate, sleep, use interrupts or perform DMA.
public protocol UART16550Registers {
  /// Read one byte-wide register in the platform's order.
  @_semantics("tarwin.context.any")
  mutating func readUART16550(_ register: UART16550Register) -> UInt8
  /// Write one byte-wide register in the platform's order.
  @_semantics("tarwin.context.any")
  mutating func writeUART16550(_ register: UART16550Register, value: UInt8)
}

/// Volatile memory-mapped byte access to one 16550A register window.
///
/// The value owns no mapping: architecture code must already have mapped the
/// admitted physical window with device-memory attributes and must serialize
/// the writer it creates. The byte stride is architecture and board evidence
/// because neither the 16550 register numbering nor ACPI's full-16550 generic
/// address encoding carries that spacing. Every operation is exactly one
/// volatile byte load or store at `base + registerIndex * stride`; the driver
/// itself supplies the operation order. This type performs no allocation,
/// sleep, interrupt use, DMA or mapping ownership.
public struct UART16550MemoryMappedRegisters: UART16550Registers, Sendable {
  /// User or kernel virtual address of the mapped register window's first
  /// byte. This is never the physical ACPI address: mapping is architecture
  /// evidence established before construction.
  public let baseAddress: UInt
  /// Bytes between adjacent architectural register numbers.
  public let registerStride: UInt

  /// Create access to an already mapped window. Construction refuses a null
  /// base, zero stride and arithmetic that cannot represent the scratch
  /// register's address. It performs no memory access.
  public init?(baseAddress: UInt, registerStride: UInt) {
    guard baseAddress != 0, registerStride != 0 else { return nil }
    let (scratchOffset, overflow) = registerStride.multipliedReportingOverflow(by: 7)
    guard !overflow else { return nil }
    let (_, endOverflow) = baseAddress.addingReportingOverflow(scratchOffset)
    guard !endOverflow else { return nil }
    self.baseAddress = baseAddress
    self.registerStride = registerStride
  }

  @_semantics("tarwin.context.any")
  public mutating func readUART16550(_ register: UART16550Register) -> UInt8 {
    VolatileMappedRegister<UInt8>(
      unsafeBitPattern: baseAddress + UInt(register.rawValue) * registerStride
    ).load()
  }

  @_semantics("tarwin.context.any")
  public mutating func writeUART16550(_ register: UART16550Register, value: UInt8) {
    VolatileMappedRegister<UInt8>(
      unsafeBitPattern: baseAddress + UInt(register.rawValue) * registerStride
    ).store(value)
  }
}

/// The exact reason a 16550A early console cannot be started.
///
/// Starting the console is a machine initialization transition. Cases after
/// `lineStatusUnreadable` may already have written the device's ordinary
/// configuration registers; they are exact evidence rather than a hidden
/// retry because a byte stream cannot prove that the device it just failed
/// to identify is the console firmware meant to use.
public enum UART16550StartFailure: Error, Equatable, Sendable {
  /// The caller supplied no positive bound for device polling. An unbounded
  /// early-console write can stop the kernel boot thread forever.
  case invalidPollLimit
  /// The first line-status read returned all ones. On the UART buses Tarwin
  /// uses that is the fail-closed signature of an absent or inaccessible
  /// device; the driver never treats it as a coincidentally valid status.
  case lineStatusUnreadable(status: UInt8)
  /// The scratch register did not return either probe pattern. A device
  /// without the scratch register is not the 16550A interface this driver
  /// initializes.
  case scratchRoundTripMismatch(probe: UInt8, readBack: UInt8)
  /// The interrupt-identification register did not publish both FIFO-present
  /// bits after FIFOs were enabled. That distinguishes a 16550A from the
  /// earlier one-byte parts, whose small queues would make every console
  /// write cost far more machine time and change flow-control behavior.
  case fifoBitsAbsent(interruptIdentification: UInt8)
}

/// Evidence for one completely written logical text operation.
public struct UART16550WriteReport: Equatable, Sendable {
  /// Bytes of the caller's logical UTF-8 text consumed.
  public let logicalBytes: Int
  /// Bytes placed in the transmitter holding register. This is greater than
  /// `logicalBytes` when a logical newline expanded to carriage return and
  /// line feed on the wire.
  public let wireBytes: Int
  /// Line-status polls performed by the operation, including polls that
  /// immediately found transmitter room.
  public let statusPolls: Int

  public init(logicalBytes: Int, wireBytes: Int, statusPolls: Int) {
    self.logicalBytes = logicalBytes
    self.wireBytes = wireBytes
    self.statusPolls = statusPolls
  }
}

/// The exact point at which one logical text write could not continue.
/// Bytes before the reported logical offset were already offered to the
/// device. The failure itself performs no transmitter write, so a caller may
/// retry the remaining text; the console does not manufacture a terminal
/// device error from what may only be a busy transmitter.
public enum UART16550WriteFailure: Error, Equatable, Sendable {
  /// A pinned byte source claims more bytes than this machine's native index
  /// type can name. No source or device byte is consumed because the extent
  /// cannot even be indexed exactly.
  case malformedByteCount(byteCount: UInt64)
  /// A line-status poll returned all ones before transmitter room was
  /// observed. As at startup this is fail-closed evidence of an absent or
  /// inaccessible window rather than a valid status combination.
  case lineStatusUnreadable(
    logicalOffset: Int, wireBytesWritten: Int, status: UInt8, polls: Int)
  /// No positive poll in the caller's bound found transmitter-holding room.
  /// The kernel never spins without a bound merely because boot output is
  /// important.
  case transmitterTimeout(logicalOffset: Int, wireBytesWritten: Int, polls: Int)
}

/// A bounded write-only 16550A early-console transport.
///
/// The object is noncopyable because a UART transmitter is a single ordered
/// byte stream. It owns no mapping and no interrupt or DMA state. The caller
/// supplies serialized ordered register access; this driver performs only the
/// device operations themselves and never allocates or sleeps. Output is
/// logical text: a newline byte expands to carriage return followed by line
/// feed on the wire, while every other UTF-8 byte is transmitted unchanged.
///
/// Startup deliberately preserves the divisor latch. On a boot machine the
/// UART that firmware or tarboot selected as its console has already been
/// clocked; replacing that divisor without knowing the platform's UART input
/// clock would be a guess rather than validated boot evidence. Startup does
/// disable interrupts, select eight data bits with no parity and one stop bit,
/// enable and reset both FIFOs, assert DTR and RTS, and identify the part by
/// the 16550A scratch and FIFO-present evidence.
public struct UART16550<R: UART16550Registers>: ~Copyable {
  private var io: R
  private let pollLimit: Int

  private init(io: R, pollLimit: Int) {
    self.io = io
    self.pollLimit = pollLimit
  }

  /// Initialize and identify one UART register window by consuming
  /// composition-issued debug-console authority.
  ///
  /// This is the production early-boot form: the noncopyable admission is what
  /// makes the machine's serial output single-writer even though mapping or
  /// port authority belongs to architecture code. Hardware selection itself
  /// remains the caller's device-tree, ACPI or board evidence.
  @_semantics("tarwin.context.any")
  public static func start(
    registers: R, pollLimit: Int,
    admission: consuming UART16550ConsoleAdmission
  ) -> Result<UART16550<R>, UART16550StartFailure> {
    return start(registers: registers, pollLimit: pollLimit)
  }

  /// Initialize and identify one UART register window.
  ///
  /// This low-level form is for tests and architecture code that already
  /// carries independent debug-image authority; composition code uses the
  /// consuming `UART16550ConsoleAdmission` form so the machine has exactly
  /// one serial-console writer.
  ///
  /// `pollLimit` bounds every later wait for transmitter-holding room. It is
  /// a count of status reads, not a time calibration: the platform chooses a
  /// count whose worst-case cost is acceptable for its early-boot budget.
  /// Shape validation that requires no machine access happens first. Device
  /// identification is then part of the initialization transition because a
  /// serial part cannot be identified without reading and writing its
  /// registers.
  @_semantics("tarwin.context.any")
  public static func start(
    registers: R, pollLimit: Int
  ) -> Result<UART16550<R>, UART16550StartFailure> {
    guard pollLimit > 0 else { return .failure(.invalidPollLimit) }
    var io = registers
    let initialStatus = io.readUART16550(.lineStatus)
    guard initialStatus != 0xff else {
      return .failure(.lineStatusUnreadable(status: initialStatus))
    }

    // Interrupts are never the early-console path: the driver is callable
    // while kernel interrupts are masked and must complete in bounded time.
    io.writeUART16550(.interruptEnable, value: 0)
    // 8 data bits, no parity, one stop bit and DLAB clear. Offset zero is
    // therefore the transmitter rather than the low divisor latch. The
    // divisor itself is deliberately left as firmware programmed it.
    io.writeUART16550(.lineControl, value: 0x03)
    // Enable both FIFOs and reset their queued bytes. Resetting here is part
    // of taking ownership of the console stream: bytes written by firmware
    // before handoff are not kernel output and cannot be interleaved safely
    // with a stream whose first byte ordering this driver must prove.
    io.writeUART16550(.interruptIdentificationFIFOControl, value: 0x07)
    let identification = io.readUART16550(.interruptIdentificationFIFOControl)
    guard identification & 0xc0 == 0xc0 else {
      return .failure(.fifoBitsAbsent(interruptIdentification: identification))
    }
    // Assert data-terminal-ready and request-to-send without enabling the
    // interrupt-output gate. The transport never depends on modem status.
    io.writeUART16550(.modemControl, value: 0x03)

    for probe in [UInt8(0xa5), UInt8(0x5a)] {
      io.writeUART16550(.scratch, value: probe)
      let readBack = io.readUART16550(.scratch)
      guard readBack == probe else {
        return .failure(.scratchRoundTripMismatch(probe: probe, readBack: readBack))
      }
    }
    return .success(UART16550(io: io, pollLimit: pollLimit))
  }

  /// Poll until the transmitter holding register has room, returning the
  /// number of polls consumed. An all-ones status is machine absence evidence
  /// in this driver, not a possible ready combination.
  @_semantics("tarwin.context.any")
  private mutating func transmitterRoom(
    logicalOffset: Int, wireBytesWritten: Int
  ) -> Result<Int, UART16550WriteFailure> {
    var polls = 0
    while polls < pollLimit {
      polls += 1
      let status = io.readUART16550(.lineStatus)
      guard status != 0xff else {
        return .failure(
          .lineStatusUnreadable(
            logicalOffset: logicalOffset,
            wireBytesWritten: wireBytesWritten,
            status: status,
            polls: polls))
      }
      if status & 0x20 != 0 { return .success(polls) }
    }
    return .failure(
      .transmitterTimeout(
        logicalOffset: logicalOffset,
        wireBytesWritten: wireBytesWritten,
        polls: polls))
  }

  /// Write one wire byte after proving bounded transmitter-holding room.
  /// The logical position and prior byte count are supplied by the caller so
  /// exact failure evidence names the outer operation rather than a helper's
  /// local zero.
  @_semantics("tarwin.context.any")
  private mutating func writeWireByte(
    _ byte: UInt8, logicalOffset: Int, wireBytesWritten: Int
  ) -> Result<Int, UART16550WriteFailure> {
    switch transmitterRoom(logicalOffset: logicalOffset, wireBytesWritten: wireBytesWritten) {
    case .failure(let failure):
      return .failure(failure)
    case .success(let polls):
      io.writeUART16550(.data, value: byte)
      return .success(polls)
    }
  }

  /// Write one byte exactly as supplied. This is the primitive dynamic boot
  /// formatting code uses after it has rendered a byte; unlike `write(_:)` for
  /// static text it performs no serial line-feed expansion.
  @_semantics("tarwin.context.any")
  @discardableResult public mutating func writeByte(
    _ byte: UInt8
  ) -> Result<Int, UART16550WriteFailure> {
    return writeWireByte(byte, logicalOffset: 0, wireBytesWritten: 0)
  }

  /// Write an exact binary byte extent from a pinned byte source. No newline
  /// translation is applied. The failure's logical offset is the source index
  /// of the first byte not written; bytes before it are already on the device
  /// stream. The source is read lazily one byte at a time, so a failing write
  /// never consumes input beyond the byte it could not transmit.
  @_semantics("tarwin.context.any")
  @discardableResult public mutating func write<S: ByteSource>(
    bytes source: S
  ) -> Result<UART16550WriteReport, UART16550WriteFailure> {
    var statusPolls = 0
    let count = source.byteCount()
    guard count <= UInt64(Int.max) else {
      return .failure(.malformedByteCount(byteCount: count))
    }
    var index: UInt64 = 0
    while index < count {
      let logicalOffset = Int(index)
      switch writeWireByte(
        source.byteAt(index), logicalOffset: logicalOffset, wireBytesWritten: logicalOffset)
      {
      case .failure(let failure): return .failure(failure)
      case .success(let polls): statusPolls += polls
      }
      index += 1
    }
    return .success(
      UART16550WriteReport(
        logicalBytes: Int(count), wireBytes: Int(count), statusPolls: statusPolls))
  }

  /// Write logical UTF-8 console text in bounded time.
  ///
  /// Every byte first waits for transmitter-holding room. A logical newline
  /// produces carriage return and line feed because the object is a serial
  /// text console rather than a binary channel; carriage-return bytes already
  /// present in the text are preserved, so CRLF input remains CRLF rather
  /// than gaining a second carriage return. The returned report is exact
  /// evidence for ordering and performance measurement. A failure carries
  /// the first logical byte that was not written; bytes before it are already
  /// on the device stream.
  @_semantics("tarwin.context.any")
  @discardableResult public mutating func write(
    _ text: StaticString
  ) -> Result<UART16550WriteReport, UART16550WriteFailure> {
    var wireBytes = 0
    var statusPolls = 0
    var previousWasCarriageReturn = false
    for logicalOffset in 0..<text.utf8CodeUnitCount {
      let byte = text.utf8Start[logicalOffset]
      if byte == 10 && !previousWasCarriageReturn {
        switch writeWireByte(
          13, logicalOffset: logicalOffset, wireBytesWritten: wireBytes)
        {
        case .failure(let failure): return .failure(failure)
        case .success(let polls):
          statusPolls += polls
          wireBytes += 1
        }
      }
      switch writeWireByte(
        byte, logicalOffset: logicalOffset, wireBytesWritten: wireBytes)
      {
      case .failure(let failure): return .failure(failure)
      case .success(let polls):
        statusPolls += polls
        wireBytes += 1
      }
      previousWasCarriageReturn = byte == 13
    }
    return .success(
      UART16550WriteReport(
        logicalBytes: text.utf8CodeUnitCount,
        wireBytes: wireBytes,
        statusPolls: statusPolls))
  }

  /// Wait until both the holding register and transmitter shift register are
  /// empty. This is used only when boot code must know output reached the
  /// wire before tearing down or resetting the console device. Like writes,
  /// the wait is bounded and never sleeps.
  @_semantics("tarwin.context.any")
  public mutating func drain() -> Result<Int, UART16550WriteFailure> {
    var polls = 0
    while polls < pollLimit {
      polls += 1
      let status = io.readUART16550(.lineStatus)
      guard status != 0xff else {
        return .failure(
          .lineStatusUnreadable(
            logicalOffset: 0, wireBytesWritten: 0, status: status, polls: polls))
      }
      if status & 0x40 != 0 { return .success(polls) }
    }
    return .failure(.transmitterTimeout(logicalOffset: 0, wireBytesWritten: 0, polls: polls))
  }
}
