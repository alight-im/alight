import TarwinABI
import TarwinChannelCalls
import TarwinCallKernel
import TarwinIPCChannels
import TarwinIPCObservers
import TarwinMemoryKernel
import TarwinMM
import TarwinMMCalls
import TarwinObject
import TarwinObjectCalls
import TarwinSyscall

/// The production input boundary of one native large-channel activation:
/// fault-recoverable unprivileged copies into the activation's leased
/// capture scratch.
public typealias KernelLargeChannelInput<M: MemoryCallMachine> = ChannelCaptureInput<M.Copy>

/// The production pinning primitive of one native large-channel activation.
public typealias KernelLargeChannelPinning<M: MemoryCallMachine> =
  LargeChannelOutputPinning<KernelLargeChannelOutputMemory<M>>

/// The production output boundary of one native large-channel activation:
/// writable user frames pinned and aliased through the activation's leased
/// output window.
public typealias KernelLargeChannelOutput<M: MemoryCallMachine> =
  ChannelPinningOutput<KernelLargeChannelPinning<M>>

/// One user-memory value joining a production capture input and pinning
/// output of a native large-channel activation.
///
/// `KernelServiceContext` and other providers that move requests in both
/// directions require one value conforming to both `ChannelUserInput` and
/// `ChannelUserOutput`. This product is that value: input operations use
/// the fault-recoverable capture boundary and output operations use the
/// pinning boundary, with neither operation weakening the other's
/// production contract. Copies have exactly the sharing behavior of the two
/// boundary values; this product adds no state of its own.
@safe
public struct LargeChannelUserMemory<Input: ChannelUserInput, Output: ChannelUserOutput>:
  ChannelUserInput, ChannelUserOutput
{
  private var input: Input
  private var output: Output

  /// Nil when the boundaries do not name the same user range: joining them
  /// would make the boundary protocol's `userRange` a lie for one direction.
  // Invariant: after the equality proof, copies have exactly the two
  // boundaries' documented sharing behavior; this value adds no storage.
  @_semantics("tarwin.context.any")
  public init?(input: Input, output: Output) {
    guard input.userRange == output.userRange else { return nil }
    self.input = input
    self.output = output
  }

  public var userRange: Range<UInt64> { input.userRange }

  // Invariant: exactly the capture input's invariant. Forwarding adds no
  // access, lock or consumption step.
  @_semantics("tarwin.context.sleepable")
  public mutating func withCaptured(
    names: Range<UInt64>, bytes: Range<UInt64>?,
    _ body: (UnsafeBufferPointer<UInt64>, UnsafeRawBufferPointer?) -> CallResult
  ) -> CallResult? {
    unsafe input.withCaptured(names: names, bytes: bytes, body)
  }

  // Invariant: exactly the pinning output's invariant. Forwarding adds no
  // access, lock or consumption step.
  @_semantics("tarwin.context.sleepable")
  public mutating func withWritable(
    bytes: Range<UInt64>, names: Range<UInt64>,
    _ body: (UnsafeMutableRawBufferPointer, UnsafeMutableBufferPointer<UInt64>) -> CallResult
  ) -> CallResult? {
    unsafe output.withWritable(bytes: bytes, names: names, body)
  }
}

/// The production joined user-memory boundary of one native large-channel
/// activation.
public typealias KernelLargeChannelUserMemory<M: MemoryCallMachine> =
  LargeChannelUserMemory<KernelLargeChannelInput<M>, KernelLargeChannelOutput<M>>

/// The concrete nonblocking byte provider (`Channel.write`, `Channel.read`
/// and `Channel.peek`) made by `withKernelLargeIPCCalls`.
public typealias KernelLargeChannelByteCalls<
  M: MemoryCallMachine,
  Space: ChannelNamespace,
  Lifecycle: HandleRetirement
> = LargeChannelCalls<
  Space,
  KernelLargeChannelUserMemory<M>,
  KernelLargeChannelUserMemory<M>,
  Lifecycle,
  KernelLargeMessageTransfers<M>,
  KernelLargeMessageSerialization<M>
>

/// The concrete composed channel provider made by `withKernelLargeIPCCalls`.
/// It covers the nonblocking byte calls and both forms of `Channel.call`;
/// the service call providers remain the service context's own surface.
public typealias KernelLargeIPCProvider<
  M: MemoryCallMachine,
  Space: ChannelNamespace,
  Lifecycle: HandleRetirement,
  Async: ChannelCallCaller,
  Blocking: BlockingChannelCallCaller
> = LargeIPCCalls<
  Space,
  KernelLargeChannelUserMemory<M>,
  KernelLargeChannelUserMemory<M>,
  Lifecycle,
  KernelLargeMessageTransfers<M>,
  KernelLargeMessageSerialization<M>,
  Async,
  Blocking
>

/// The concrete serialized `Port.enter` caller a native ring-port
/// composition makes over one activation's transfer owner.
public typealias KernelLargePortEnterCaller<
  M: MemoryCallMachine,
  Context: PortEnterCaller
> = SerializedLargePortEnterCaller<Context, KernelLargeMessageSerialization<M>>

/// The concrete serialized polling-machine wrapper a native ring-polling
/// composition makes over the memory serialization shared by one
/// activation's transfer owner.
public typealias KernelLargeRingPollMachine<
  M: MemoryCallMachine,
  Machine: RingPollMachine
> = SerializedLargeRingPollMachine<Machine, KernelLargeMessageSerialization<M>>

/// The canonical fixed-storage shape of a complete native large-channel
/// composition.
///
/// `capture` and `output` have the same number of independently leased
/// slots. `output` admits every payload and handle-name output span the
/// channel wire can express at the machine's small frame size, and `capture`
/// admits every copy-path input message, including a large payload whose
/// address is not page-aligned. `pinFrameRecords` is the exact number of
/// `LargeChannelOutputPinFrame` records `LargeChannelOutputPinningSpace`
/// needs in total for the same output geometry, and `precaptureStates` is
/// the number of independent calling-context precapture cells.
///
/// The geometry allocates nothing: the kernel composition pins backing
/// storage of these sizes and alignments itself. A composition that chooses
/// narrower capacities is making an admission decision and must size the
/// three directories itself; this canonical shape is the complete §16.1 wire
/// surface.
public struct KernelLargeChannelGeometry: Equatable, Sendable {
  /// Fixed capture-input scratch shape.
  public let capture: ChannelCaptureGeometry
  /// Fixed pinning-output window and frame-number shape.
  public let output: ChannelOutputGeometry
  /// Pin reversal records in one independently leased output slot.
  public let pinFrameRecordsPerSlot: Int
  /// Pin reversal records in the whole fixed table.
  public let pinFrameRecords: Int
  /// Independent calling-context large-message precapture cells.
  public let precaptureStates: Int

  /// Nil when either underlying geometry refuses the shape. `frameBytes` is
  /// the machine's small frame size, a nonzero power of two of at least
  /// eight as `ChannelOutputGeometry` requires.
  @_semantics("tarwin.context.any")
  public init?(slots: Int, frameBytes: Int) {
    guard
      let capture = ChannelCaptureGeometry.canonical(slots: slots),
      let output = ChannelOutputGeometry.canonical(slots: slots, frameBytes: frameBytes)
    else { return nil }
    self.capture = capture
    self.output = output
    pinFrameRecordsPerSlot = output.byteFramesPerSlot + output.nameFramesPerSlot
    pinFrameRecords = output.frameWords
    precaptureStates = slots
  }
}

/// The production user-memory and memory-owner edges of one native
/// large-channel activation, valid only inside the lease body that made them.
///
/// A kernel uses one value to compose every IPC provider of the activation:
/// the byte channel provider, the asynchronous and blocking channel callers,
/// service contexts and ring-port drains that run for the same calling
/// process. Keeping the lease at this level means those providers share the
/// same capture scratch, output window, pin records, transfer owner and
/// memory-serialization edge rather than leasing overlapping fixed storage
/// once a provider.
///
/// The value is copyable routing state only. Its input and output buffers
/// borrow the leases of `withKernelLargeChannelMemory`, and its transfer
/// owner shares the caller-pinned precapture cell; no copy may be used after
/// that function's body returns.
@safe
public struct KernelLargeChannelMemory<M: MemoryCallMachine> {
  /// The capture-only input half, for providers that cannot output.
  public let input: KernelLargeChannelInput<M>
  /// The pinning-only output half, for providers that cannot input.
  public let output: KernelLargeChannelOutput<M>
  /// Both directions as one value, for service and reply contexts whose
  /// memory generic must conform to both channel user-memory protocols.
  public let inputOutput: KernelLargeChannelUserMemory<M>
  /// The activation's copy-on-write transfer owner and precapture-cell
  /// handle. Providers copy it under the same fixed-state sharing rules as
  /// the existing large-message providers.
  public let transfers: KernelLargeMessageTransfers<M>
  /// The memory-owner serialization shared by the transfer owner and every
  /// provider made here.
  public let serialization: KernelLargeMessageSerialization<M>

  // Invariant: the input/output lease and pinned-cell promises are those of
  // `withKernelLargeChannelMemory`; construction alone changes nothing.
  init(
    input: KernelLargeChannelInput<M>, output: KernelLargeChannelOutput<M>,
    transfers: KernelLargeMessageTransfers<M>,
    serialization: KernelLargeMessageSerialization<M>
  ) {
    self.input = input
    self.output = output
    guard let joined = KernelLargeChannelUserMemory(input: input, output: output) else {
      preconditionFailure("large-channel composition split its user range")
    }
    inputOutput = joined
    self.transfers = transfers
    self.serialization = serialization
  }

  /// The nonblocking byte provider over these memory edges. The provider is
  /// valid only while this memory value's leases are valid.
  // Invariant: copies share fixed backing state rather than lease it again;
  // construction performs no user-memory or memory-manager access.
  @_semantics("tarwin.context.any")
  public func channelByteCalls<Space: ChannelNamespace, Lifecycle: HandleRetirement>(
    space: Space, lifecycle: Lifecycle
  ) -> KernelLargeChannelByteCalls<M, Space, Lifecycle> {
    let write = ChannelWriteCalls(
      space: space, memory: inputOutput, lifecycle: lifecycle, transfers: transfers)
    let receive = LargeChannelReceiveCalls(
      space: space, memory: inputOutput, transfers: transfers)
    return LargeChannelCalls(write: write, receive: receive, serialization: serialization)
  }

  /// The memory-serialized caller a process-local `Port.enter` uses while
  /// it drains deferred ring channel operations for this activation. The
  /// wrapper's park remains outside memory serialization by construction.
  // Invariant: construction only; the pinned precapture and memory-space
  // promises are those of the transfer owner already in this memory value.
  @_semantics("tarwin.context.any")
  public func portEnterCaller<Context: PortEnterCaller>(
    _ context: Context
  ) -> KernelLargePortEnterCaller<M, Context> {
    SerializedLargePortEnterCaller(context: context, serialization: serialization)
  }

  /// The memory-serialized polling-machine wrapper for a dedicated ring
  /// polling CPU, using the serialization shared by this activation's
  /// large-message owner. The polling directory remains a leaf outside the
  /// serialization.
  // Invariant: as for `portEnterCaller`; no polling work happens here.
  @_semantics("tarwin.context.any")
  public func ringPollMachine<Machine: RingPollMachine>(
    _ machine: Machine
  ) -> KernelLargeRingPollMachine<M, Machine> {
    SerializedLargeRingPollMachine(machine: machine, serialization: serialization)
  }

  /// The complete channel-call provider over these memory edges. Service
  /// receive and reply remain their own providers over the service context;
  /// this covers `Channel.write`, `Channel.read`, `Channel.peek` and both
  /// forms of `Channel.call`.
  // Invariant: as for `channelByteCalls`; the caller and blocking contexts
  // remain the composition's own values.
  @_semantics("tarwin.context.any")
  public func ipcCalls<
    Space: ChannelNamespace,
    Lifecycle: HandleRetirement,
    Async: ChannelCallCaller,
    Blocking: BlockingChannelCallCaller
  >(
    space: Space, lifecycle: Lifecycle, asynchronous: Async, blocking: Blocking
  ) -> KernelLargeIPCProvider<M, Space, Lifecycle, Async, Blocking> {
    LargeIPCCalls(
      bytes: channelByteCalls(space: space, lifecycle: lifecycle),
      asynchronous: asynchronous, blocking: blocking, serialization: serialization)
  }
}

/// Lease the production input scratch, output pin window and pin records of
/// one calling context and run `body` with its native large-message memory
/// edges.
///
/// This is the composition step that joins the three fixed stores a kernel
/// pins at boot:
///
/// - `captureSpace`, whose slot holds the copy-path handle and payload
///   scratch;
/// - `outputSpace`, whose matching slot holds the kernel virtual windows and
///   frame-number scratch; and
/// - `pinSpace`, whose matching slot holds the pin reversal records.
///
/// The same `outputSlot` must be passed to `outputSpace` and `pinSpace`:
/// their matching indexes are the composition's exclusion discipline, and
/// the pin record shape must exactly match the output geometry's worst-case
/// payload plus name frame shape. For a trap-dispatched system call the
/// omitted slots are the machine thread slot, which is exact because one
/// hardware-thread slot executes one activation at a time.
/// A kernel calling context that can share a machine thread slot passes
/// explicitly distinct slots instead. `inputSlot` belongs only to
/// `captureSpace` and may differ from `outputSlot` when the two directories
/// are sized or assigned differently.
///
/// The primitive's frame size is `outputSpace.geometry.frameBytes`, never a
/// separate admission decision: windows, frame-number scratch and pins must
/// be one frame shape. The memory manager's transfer owner is made over
/// `memorySpace`, `captureTable` and the caller-pinned per-thread
/// `precapture` cell. Nil
/// means a lease could not be taken or the calling process has no live
/// memory-manager address space. In that case no scratch pin exists. The
/// memory value is valid only inside `body`, because its input and output
/// borrow the two leases.
// Invariant: all pinned-store promises of `ChannelCaptureSpace`,
// `ChannelOutputSpace`, `LargeChannelOutputPinningSpace`,
// `kernelLargeMessageTransfers` and `kernelLargeChannelOutputPinning` are
// carried by the caller. The nested leases never escape their bodies; the
// memory value is handed only to the synchronous nonescaping `body`.
@_semantics("tarwin.context.sleepable")
public func withKernelLargeChannelMemory<M: MemoryCallMachine, R>(
  calls: KernelCallContext<M>,
  memorySpace: UnsafePointer<KernelMemorySpace<M.MemoryLock>>,
  captureSpace: borrowing ChannelCaptureSpace,
  outputSpace: borrowing ChannelOutputSpace,
  pinSpace: borrowing LargeChannelOutputPinningSpace,
  captureTable: UnsafeMutablePointer<MessageCaptureTable>,
  precapture: UnsafeMutablePointer<LargeMessageTransferPrecaptureState>,
  frameBase: UInt64,
  mapping: LargeChannelOutputWindowMapping,
  inputSlot: Int? = nil,
  outputSlot: Int? = nil,
  _ body: (inout KernelLargeChannelMemory<M>) -> R
) -> R? {
  let inputSlot = inputSlot ?? calls.machine.threadSlot
  let outputSlot = outputSlot ?? calls.machine.threadSlot
  let outputGeometry = outputSpace.geometry
  guard pinSpace.slots == outputGeometry.slots,
    pinSpace.framesPerSlot == outputGeometry.byteFramesPerSlot + outputGeometry.nameFramesPerSlot
  else { return nil }
  let frameBytes = UInt64(outputGeometry.frameBytes)
  let answer: R?? = captureSpace.withInput(
    slot: inputSlot, primitive: calls.machine.copy, userRange: calls.machine.userRange
  ) { input in
    guard
      let pinning = unsafe kernelLargeChannelOutputPinning(
        calls: calls, space: memorySpace, pinSpace: pinSpace, slot: outputSlot,
        frameBytes: frameBytes, frameBase: frameBase, mapping: mapping),
      let transfers = unsafe kernelLargeMessageTransfers(
        calls: calls, memory: memorySpace, table: captureTable, precapture: precapture)
    else { return nil }

    return outputSpace.withOutput(
      slot: outputSlot, pinning: pinning, userRange: calls.machine.userRange
    ) { output in
      var memory = KernelLargeChannelMemory(
        input: input, output: output, transfers: transfers,
        serialization: transfers.serialization)
      return body(&memory)
    }
  }
  guard let answer else { return nil }
  return answer
}

/// Lease the production input scratch, output pin window and pin records of
/// one calling context and run `body` with the complete native large-channel
/// provider over them.
///
/// This is the composition step that joins the three fixed stores a kernel
/// pins at boot:
///
/// - `captureSpace`, whose slot holds the copy-path handle and payload
///   scratch;
/// - `outputSpace`, whose matching slot holds the kernel virtual windows and
///   frame-number scratch; and
/// - `pinSpace`, whose matching slot holds the pin reversal records.
///
/// The same `outputSlot` must be passed to `outputSpace` and `pinSpace`:
/// their matching indexes are the composition's exclusion discipline, and
/// the pin record shape must exactly match the output geometry's worst-case
/// payload plus name frame shape. For a trap-dispatched system call the
/// omitted slots are the machine thread slot, which is exact because one
/// hardware-thread slot executes one activation at a time.
/// A kernel calling context that can share a machine thread slot passes
/// explicitly distinct slots instead. `inputSlot` belongs only to
/// `captureSpace` and may differ from `outputSlot` when the two directories
/// are sized or assigned differently.
///
/// The primitive's frame size is `outputSpace.geometry.frameBytes`, never a
/// separate admission decision: windows, frame-number scratch and pins must
/// be one frame shape. The memory manager's transfer owner is made over
/// `memorySpace`, `captureTable` and the caller-pinned per-thread
/// `precapture` cell. Every
/// invocation inside `body` enters the memory serialization before channel,
/// handle-table or port locks; the blocking call's park remains outside it.
/// Nil means a lease could not be taken or the calling process has no live
/// memory-manager address space. In that case no scratch pin or provider
/// invocation exists. The provider is valid only inside `body`, because its
/// input and output values borrow the two leases.
///
/// `channelSpace`, `lifecycle`, `asynchronous` and `blocking` are the same
/// owners the kernel would give the uncomposed providers. They are not
/// replaced or serialized here; this function supplies only the user-memory
/// and memory-manager edges whose construction requires the fixed capture
/// and output stores.
// Invariant: all pinned-store promises of `ChannelCaptureSpace`,
// `ChannelOutputSpace`, `LargeChannelOutputPinningSpace`,
// `kernelLargeMessageTransfers` and `kernelLargeChannelOutputPinning` are
// carried by the caller. The nested leases never escape their bodies; the
// composed provider is handed only to the synchronous nonescaping `body`.
@_semantics("tarwin.context.sleepable")
public func withKernelLargeIPCCalls<
  M: MemoryCallMachine,
  Space: ChannelNamespace,
  Lifecycle: HandleRetirement,
  Async: ChannelCallCaller,
  Blocking: BlockingChannelCallCaller,
  R
>(
  calls: KernelCallContext<M>,
  memorySpace: UnsafePointer<KernelMemorySpace<M.MemoryLock>>,
  captureSpace: borrowing ChannelCaptureSpace,
  outputSpace: borrowing ChannelOutputSpace,
  pinSpace: borrowing LargeChannelOutputPinningSpace,
  captureTable: UnsafeMutablePointer<MessageCaptureTable>,
  precapture: UnsafeMutablePointer<LargeMessageTransferPrecaptureState>,
  frameBase: UInt64,
  mapping: LargeChannelOutputWindowMapping,
  channelSpace: Space,
  lifecycle: Lifecycle,
  asynchronous: Async,
  blocking: Blocking,
  inputSlot: Int? = nil,
  outputSlot: Int? = nil,
  _ body: (inout KernelLargeIPCProvider<M, Space, Lifecycle, Async, Blocking>) -> R
) -> R? {
  return unsafe withKernelLargeChannelMemory(
    calls: calls, memorySpace: memorySpace,
    captureSpace: captureSpace, outputSpace: outputSpace, pinSpace: pinSpace,
    captureTable: captureTable, precapture: precapture,
    frameBase: frameBase, mapping: mapping,
    inputSlot: inputSlot, outputSlot: outputSlot
  ) { memory in
    var provider = memory.ipcCalls(
      space: channelSpace, lifecycle: lifecycle,
      asynchronous: asynchronous, blocking: blocking)
    return body(&provider)
  }
}
