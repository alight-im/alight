/// Architectural description of one x64 I/O-instruction VM exit.
///
/// VMX supplies the access size, direction, string/repeat form, immediate-port
/// form and port number in the exit qualification. The port transaction itself
/// is reported exactly once; for a string instruction the VMM uses the linear
/// memory address and access count to carry out the architectural iteration.
/// No guest memory is copied by this decoder, so malformed or huge repeat
/// counts cannot turn reporting into an unbounded kernel operation.
public struct X64PortIOInfo: Equatable, Sendable {
  public let port: UInt16
  public let width: UInt8
  public let input: Bool
  public let string: Bool
  public let repeated: Bool
  public let immediatePort: Bool
  public let count: UInt64
  public let memoryAddress: UInt64
  /// Present only for scalar OUT. String output remains in guest memory and
  /// input has no guest-supplied port data at exit time.
  public let data: UInt64

  public init(
    port: UInt16, width: UInt8, input: Bool, string: Bool, repeated: Bool,
    immediatePort: Bool, count: UInt64, memoryAddress: UInt64, data: UInt64
  ) {
    self.port = port
    self.width = width
    self.input = input
    self.string = string
    self.repeated = repeated
    self.immediatePort = immediatePort
    self.count = count
    self.memoryAddress = memoryAddress
    self.data = data
  }
}

/// Decode and validate the architectural VMX I/O-exit qualification.
///
/// Bit layout (Intel SDM, VM-exit qualification for I/O instructions):
/// bits 0...2 encode bytes minus one, bit 3 is IN, bit 4 is a string access,
/// bit 5 is REP, bit 6 is an immediate port, bits 7...15 are reserved, and
/// bits 16...31 are the port number. `rax` is used only for scalar OUT data,
/// `rcx` only for a repeated string access count, and `memoryAddress` is the
/// already-formed linear INS/OUTS address. The architecture layer supplies
/// those values from its saved guest state; this function performs no trust
/// decision and no memory access.
public func x64PortIOExit(
  qualification: UInt64, rax: UInt64, rcx: UInt64, memoryAddress: UInt64
) -> ExitRecord? {
  // Reserved qualification bits are never accepted as metadata. In nested
  // virtualization they can originate from the outer guest, so fail closed
  // rather than inventing an access shape the hardware did not report.
  guard qualification >> 32 == 0, qualification & 0xff80 == 0 else { return nil }

  let sizeEncoding = qualification & 7
  guard sizeEncoding == 0 || sizeEncoding == 1 || sizeEncoding == 3 else { return nil }
  let width = UInt8(sizeEncoding + 1)
  let input = qualification & 8 != 0
  let string = qualification & 16 != 0
  let repeated = qualification & 32 != 0
  let immediate = qualification & 64 != 0
  let port32 = UInt32(truncatingIfNeeded: qualification >> 16)
  guard port32 <= UInt32(UInt16.max), let port = UInt16(exactly: port32) else { return nil }

  // INS and OUTS always use DX. An immediate port is one byte in the
  // instruction. A REP prefix byte on a scalar IN/OUT is reported by VMX but
  // does not iterate the operation, so it is preserved below with count one.
  guard !(string && immediate), !immediate || port <= 0xff else { return nil }

  let count: UInt64
  if string {
    count = repeated ? rcx : 1
    // RCX=0 performs no access and therefore cannot be the architectural
    // reason for an I/O VM exit.
    guard count != 0 else { return nil }
  } else {
    count = 1
  }

  let data: UInt64
  if !input && !string {
    data = rax & (width == 8 ? UInt64.max : (UInt64(1) << (UInt64(width) * 8)) - 1)
  } else {
    data = 0
  }

  let info = X64PortIOInfo(
    port: port, width: width, input: input, string: string, repeated: repeated,
    immediatePort: immediate, count: count, memoryAddress: string ? memoryAddress : 0,
    data: data)
  return ExitRecord(
    reason: .portIo, address: UInt64(port), width: UInt64(width), write: !input,
    data: data, registerIndex: 0, portIO: info)
}
