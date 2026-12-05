// The wire form of a §23.3 exit record (decision HV-015): what `run` hands
// the VMM. It lives beside `ExitRecord` so every composition that returns
// an exit, the object-layer call provider and a bare run loop alike,
// encodes it the same way.

/// Words in an encoded exit record.
public let exitRecordWordCount = 12

private func exitReasonWord(_ reason: GuestExit) -> UInt64 {
  switch reason {
  case .mmio: 1
  case .portIo: 2
  case .hypercall: 3
  case .systemRegister: 4
  case .wait: 5
  case .exception: 6
  case .debug: 7
  case .shutdown: 8
  case .reset: 9
  case .canceled: 10
  }
}

private func hypercallKindWord(_ kind: HypercallKind) -> UInt64 {
  switch kind {
  case .hvc: 1
  case .vmcall: 2
  case .vmmcall: 3
  case .sbiEcall: 4
  }
}

/// Serialize the fixed twelve-word private exit record:
///
/// 0 reason, 1 address, 2 width, 3 flags (bit zero means write, bit one a
/// vector-memory move), 4 data,
/// 5 target register, 6 port, 7 port flags, 8 port count, 9 port memory
/// address, 10 scalar OUT port data, 11 hypercall kind/immediate/AArch32.
///
/// Metadata is accepted only with its matching exit reason. This validation
/// keeps a malformed kernel composition from publishing ambiguous exit facts;
/// it is not a trust boundary against the kernel object implementation.
public func encodeExit(_ record: ExitRecord, into words: UnsafeMutableBufferPointer<UInt64>) -> Bool {
  guard words.count == exitRecordWordCount
  else { return false }
  for index in words.indices { words[index] = 0 }

  if record.portIO != nil && record.reason != .portIo { return false }
  if record.hypercall != nil && record.reason != .hypercall { return false }
  // Wire word five is the target register of an MMIO or system-register
  // access only (HV-015); every other exit kind carries zero there. An
  // exception's error code or a port number must never reach the VMM as
  // register authority through the fixed record.
  if record.reason != .mmio && record.reason != .systemRegister && record.registerIndex != 0 {
    return false
  }

  if record.vector && (record.reason != .mmio || record.data != 0) { return false }

  words[0] = exitReasonWord(record.reason)
  words[1] = record.address
  words[2] = record.width
  // Bit one of the flags names a vector-memory move: the register word then
  // names a lane image of the vector-state register set, not a GPR.
  words[3] = (record.write ? 1 : 0) | (record.vector ? 2 : 0)
  words[4] = record.data
  words[5] = record.registerIndex

  if let port = record.portIO {
    guard UInt64(port.port) == record.address, UInt64(port.width) == record.width,
      port.input != record.write, port.width == 1 || port.width == 2 || port.width == 4, port.count != 0,
      port.string || port.memoryAddress == 0,
      port.immediatePort == false || port.port <= 0xff,
      port.input || port.string || port.data == record.data,
      !port.input || port.data == 0,
      port.string || port.count == 1,
      !(port.string && port.immediatePort)
    else { return false }
    words[6] = UInt64(port.port)
    words[7] = UInt64(port.width)
      | (port.input ? UInt64(1) << 8 : 0)
      | (port.string ? UInt64(1) << 9 : 0)
      | (port.repeated ? UInt64(1) << 10 : 0)
      | (port.immediatePort ? UInt64(1) << 11 : 0)
    words[8] = port.count
    words[9] = port.memoryAddress
    words[10] = port.data
  }

  if let hypercall = record.hypercall {
    guard hypercall.immediate <= 0xffff else { return false }
    if hypercall.kind != .hvc {
      guard hypercall.immediate == 0, !hypercall.aarch32 else { return false }
    }
    words[11] = hypercallKindWord(hypercall.kind)
      | (hypercall.immediate << 8)
      | (hypercall.aarch32 ? UInt64(1) << 63 : 0)
  }
  return true
}

