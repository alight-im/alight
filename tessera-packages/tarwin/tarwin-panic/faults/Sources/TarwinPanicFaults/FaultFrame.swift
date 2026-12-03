import TarwinPanic

// Tarwin §18.3: "Kernel faults are either expected faults in copy routines or
// panics (section 30)". Each architecture port classifies an exception it
// took and leaves the interrupted state in its trap frame. This module is
// what stands between that frame and the panic: the cause of §30.1 the frame
// states, and the registers and backtrace of §28.4 it holds. Nothing here
// reads memory itself: the frame and the stacks are read through the
// caller's closures, so the same code runs on a frame in a test.

/// How one architecture port's trap frame holds a kernel fault.
public protocol KernelFaultFrame {
  /// Words of the capture's register section, in the order a reader of the
  /// panic record finds them.
  @_semantics("tarwin.context.any")
  static var registerWords: Int { get }
  /// Byte offset in the port's trap frame of one word of the register
  /// section. Called with `0 ..< registerWords`.
  @_semantics("tarwin.context.any")
  static func frameOffset(ofRegisterWord index: Int) -> Int
  /// Byte offset of the interrupted program counter.
  @_semantics("tarwin.context.any")
  static var programCounterOffset: Int { get }
  /// Byte offset of the interrupted frame pointer.
  @_semantics("tarwin.context.any")
  static var framePointerOffset: Int { get }
  /// Where the port's code keeps a frame record.
  @_semantics("tarwin.context.any")
  static var frameRecords: FrameRecordLayout { get }
  /// The cause a fault the port classified as a kernel panic states.
  ///
  /// `word` reads the frame at a byte offset. `trapSite` looks a program
  /// counter up in the image's trap-site table and returns the site's
  /// section 35 number; it is asked only when the fault is the
  /// architecture's trap instruction.
  @_semantics("tarwin.context.any")
  static func cause(
    cpu: UInt32, word: (Int) -> UInt64, trapSite: (UInt64) -> UInt16?
  ) -> PanicCause
}

extension KernelFaultFrame {
  /// Bytes of the capture's register section.
  @_semantics("tarwin.context.any")
  public static var registerBytes: UInt32 { UInt32(registerWords) * 8 }
}

/// Write the faulting CPU's capture from its trap frame: the register
/// section, little-endian word by word, then the backtrace from the
/// interrupted program counter along the frame records.
///
/// `stack` is the stack the fault was taken on; without one only the
/// interrupted program counter is emitted. `interrupted` is the thread stack
/// when the port switched to an exception stack to take the fault.
/// `readStack` is called only for addresses inside those stacks. `put` and
/// `emit` are the capture area's (`tarwin_panic_capture_register_byte`,
/// `tarwin_panic_capture_frame`); a refusal ends the part it refuses.
@_semantics("tarwin.context.any")
public func captureKernelFault<Frame: KernelFaultFrame>(
  _ frame: Frame.Type, word: (Int) -> UInt64, stack: StackBounds?,
  interrupted: StackBounds? = nil, frameLimit: Int,
  strip: (UInt64) -> UInt64 = { $0 }, readStack: (UInt64) -> UInt64,
  put: (UInt32, UInt8) -> Bool, emit: (UInt64) -> Bool
) {
  var index = 0
  registers: while index < frame.registerWords {
    let value = word(frame.frameOffset(ofRegisterWord: index))
    var byte = 0
    while byte < 8 {
      guard put(UInt32(index * 8 + byte), UInt8(truncatingIfNeeded: value >> UInt64(byte * 8)))
      else { break registers }
      byte += 1
    }
    index += 1
  }
  let pc = strip(word(frame.programCounterOffset))
  guard let stack else {
    if frameLimit > 0 { _ = emit(pc) }
    return
  }
  _ = walkFrames(
    pc: pc, framePointer: word(frame.framePointerOffset), stack: stack,
    interrupted: interrupted, layout: frame.frameRecords, limit: frameLimit, strip: strip,
    read: readStack, emit: emit)
}

// The frame of the machine the kernel is built for.
#if arch(arm64) && canImport(TarwinArchAarch64)
  public typealias MachineKernelFaultFrame = ArmKernelFaultFrame
#elseif arch(x86_64) && canImport(TarwinArchX64)
  public typealias MachineKernelFaultFrame = X64KernelFaultFrame
#elseif arch(riscv64) && canImport(TarwinArchRv64)
  public typealias MachineKernelFaultFrame = Rv64KernelFaultFrame
#endif
