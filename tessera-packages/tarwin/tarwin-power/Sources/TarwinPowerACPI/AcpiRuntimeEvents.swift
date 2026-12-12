import TarwinFirmware

// Deferred runtime ACPI event consumption (ACPI 6.5 §5.6.4). The hardware
// half of an event is interrupt-context evidence: the source is disabled,
// an edge-triggered status is cleared before the method is queued, and a
// level-triggered status remains latched until its method has completed.
// AML evaluation itself is serialized work outside that context. This file
// joins the exact namespace rows to a fixed caller-pinned queue without
// owning interrupt-controller masking, status-register access or the worker
// serialization those machine operations require.

/// One validated runtime ACPI event method and the trigger ordering its
/// source requires.
///
/// The payload remains the exact row produced by firmware decoding. Fixed
/// GPE rows carry their own trigger; GPIO rows do not, so resolution copies
/// the trigger of the `_AEI` descriptor the pin belongs to. Generic Event
/// Device rows carry trigger inside their interrupt resource. Machine
/// composition uses `trigger` to choose the two exact completion orders:
/// an edge source's status is cleared before queueing and only the source is
/// enabled again, while a level source's status is cleared after the method
/// completes and only then is the source enabled again.
public enum AcpiRuntimeEventConsumption: Equatable, Sendable {
  /// A method in the system-wide fixed GPE number space.
  case fixedGPE(AcpiGPEEventMethod)
  /// A GPIO event pin and its descriptor trigger.
  case gpio(AcpiGPIOEventPin, trigger: AcpiGPEEventTrigger)
  /// A Generic Event Device interrupt.
  case generic(AcpiGenericEvent)

  /// The hardware trigger governing status clear and source re-enable
  /// ordering around deferred method execution.
  public var trigger: AcpiGPEEventTrigger {
    switch self {
    case .fixedGPE(let event): return event.trigger
    case .gpio(_, let trigger): return trigger
    case .generic(let event): return event.interrupt.levelTriggered ? .level : .edge
    }
  }
}

/// The answer of resolving and queueing one interrupt-context event.
public enum AcpiRuntimeEventIntake: Equatable, Sendable {
  /// The exact method consumption is now queued. An edge-triggered source
  /// may be enabled again after its pre-queue status clear; a level source
  /// remains disabled until method completion.
  case queued(AcpiRuntimeEventConsumption)
  /// The hardware evidence names no validated event method. This is not a
  /// queue failure: composition handles device-driver dispatch or wake
  /// policy without manufacturing AML work.
  case noMethod
  /// A fixed GPE number is outside ACPI's two-digit zero-through-255 method
  /// vocabulary. It can still be wake or device evidence, but no `_Lxx` or
  /// `_Exx` method can name it.
  case outsideMethodVocabulary
  /// Rows from different generations or incomplete output do not agree with
  /// one another. The source must remain disabled and the evidence must not
  /// be reinterpreted.
  case inconsistentEvidence
  /// The queue is full and the consumption was not queued. Composition must
  /// leave the event source disabled or pending and retry intake after the
  /// worker drains space; dropping or overwriting it would lose an event.
  case full(AcpiRuntimeEventConsumption)
}

/// One fixed caller-pinned slot of the deferred ACPI runtime-event queue.
///
/// The zero-valued slot is unused backing. Queue construction validates that
/// every slot is in that state before taking ownership, so a composition
/// cannot accidentally publish storage already carrying another generation's
/// events.
public struct AcpiRuntimeEventSlot {
  fileprivate var state: UInt8 = 0
  fileprivate var consumption: AcpiRuntimeEventConsumption? = nil

  public init() {}
}

/// A fixed-capacity first-in-first-out queue of deferred ACPI event methods.
///
/// The queue is serialized by its owner and never allocates. Interrupt-side
/// intake appends validated method rows; the worker removes them in exactly
/// that order for AML evaluation. Capacity refusal is explicit rather than
/// overwriting the oldest event: ACPI gives no license to drop a level or
/// edge event merely because the machine is busy. `overflowCount` counts
/// refused intakes for audit; the events themselves remain pending or masked
/// in machine state and are not represented here.
public struct AcpiRuntimeEventQueue: ~Copyable {
  private let slots: UnsafeMutableBufferPointer<AcpiRuntimeEventSlot>
  private var head = 0
  private var tail = 0
  /// Number of occupied leading ring positions.
  public private(set) var count = 0
  /// Number of intakes refused because every slot was occupied.
  public private(set) var overflowCount: UInt64 = 0

  /// Take ownership of caller-pinned zero-valued slots. Nil means the backing
  /// was already used or otherwise is not the empty queue evidence the
  /// initializer requires. A zero-capacity queue is valid and refuses every
  /// enqueue as full.
  public init?(slots: UnsafeMutableBufferPointer<AcpiRuntimeEventSlot>) {
    for index in 0..<slots.count {
      guard slots[index].state == 0, slots[index].consumption == nil else { return nil }
    }
    for index in 0..<slots.count { slots[index].state = 1 }
    self.slots = slots
  }

  /// Fixed capacity of the queue.
  public var capacity: Int { slots.count }

  /// Append one consumption exactly once. False means every slot is occupied
  /// and the consumption remains owned by the caller's pending hardware
  /// evidence, never silently discarded inside the queue.
  @discardableResult
  public mutating func enqueue(_ consumption: AcpiRuntimeEventConsumption) -> Bool {
    guard count < slots.count else {
      overflowCount &+= 1
      return false
    }
    slots[tail].consumption = consumption
    slots[tail].state = 2
    tail += 1
    if tail == slots.count { tail = 0 }
    count += 1
    return true
  }

  /// Remove the oldest queued consumption. The worker owns method completion
  /// for the returned row; the slot becomes available immediately because
  /// invocation state does not share this fixed backing.
  public mutating func dequeue() -> AcpiRuntimeEventConsumption? {
    guard count != 0 else { return nil }
    let consumption = slots[head].consumption
    slots[head].consumption = nil
    slots[head].state = 1
    head += 1
    if head == slots.count { head = 0 }
    count -= 1
    return consumption
  }

  /// Resolve and enqueue one GPE number in its exact fixed or ACPI0006
  /// block-relative number space. Numbers above 255 cannot name ACPI's
  /// `_Lxx`/`_Exx` method vocabulary; lesser numbers use the immutable
  /// method lookup without collapsing equal numbers in different spaces.
  public mutating func enqueueGPE(
    _ event: UInt16, space: AcpiGPEEventSpace, methods: AcpiGPEEventMethodLookup
  ) -> AcpiRuntimeEventIntake {
    guard let number = UInt8(exactly: event) else { return .outsideMethodVocabulary }
    guard let row = methods.method(event: number, space: space) else { return .noMethod }
    return enqueueResolved(.fixedGPE(row))
  }

  /// Resolve and enqueue one fixed GPE number reported by the system-wide
  /// fixed blocks. This is the fixed-space form of `enqueueGPE`.
  public mutating func enqueueFixedGPE(
    _ event: UInt16, methods: AcpiGPEEventMethodLookup
  ) -> AcpiRuntimeEventIntake {
    enqueueGPE(event, space: .fixed, methods: methods)
  }

  /// Resolve and enqueue one GPIO interrupt assertion. Pin lookup supplies
  /// the exact pin row; the indexed descriptor rows supply the trigger that
  /// the pin row deliberately does not duplicate. Failure to find that
  /// descriptor in rows of the same publication is inconsistent evidence, not
  /// absence of a method.
  public mutating func enqueueGPIOEvent(
    controller: AcpiNodeID, pin: UInt16,
    pins: AcpiGPIOEventPinLookup,
    descriptors: AcpiGPIOEventDescriptorLookup
  ) -> AcpiRuntimeEventIntake {
    guard let row = pins.pin(controller: controller, pin: pin) else { return .noMethod }
    guard let descriptor = descriptors.descriptor(
      controller: controller, index: row.descriptorIndex)
    else { return .inconsistentEvidence }
    return enqueueResolved(.gpio(row, trigger: descriptor.trigger))
  }

  /// Resolve and enqueue one interrupt-signaled Generic Event Device
  /// assertion by its exact device generation and GSIV number.
  public mutating func enqueueGenericEvent(
    device: AcpiNodeID, interrupt: UInt32,
    events: AcpiGenericEventInterruptLookup
  ) -> AcpiRuntimeEventIntake {
    guard let row = events.interrupt(device: device, number: interrupt) else { return .noMethod }
    return enqueueResolved(.generic(row))
  }

  private mutating func enqueueResolved(
    _ consumption: AcpiRuntimeEventConsumption
  ) -> AcpiRuntimeEventIntake {
    enqueue(consumption) ? .queued(consumption) : .full(consumption)
  }
}

/// Why one queued runtime ACPI event method did not complete successfully.
/// The payload preserves the exact failure vocabulary of the hardware event
/// family rather than flattening distinct firmware malformation causes.
public enum AcpiRuntimeEventInvokeFailure: Equatable, Sendable, Error {
  case fixedGPE(AcpiGPEEventFailure)
  case gpio(AcpiGPIOEventFailure)
  case generic(AcpiGenericEventFailure)
}

/// One drained queue row and its invocation outcome. Even a failed
/// evaluation is method completion for trigger ordering: the AML interpreter
/// has finished with the row, so a level-triggered machine may perform its
/// post-completion status clear and source re-enable while reporting this
/// failure evidence upward.
public struct AcpiRuntimeEventDrain: Equatable, Sendable {
  public let consumption: AcpiRuntimeEventConsumption
  public let failure: AcpiRuntimeEventInvokeFailure?

  public init(
    consumption: AcpiRuntimeEventConsumption,
    failure: AcpiRuntimeEventInvokeFailure?
  ) {
    self.consumption = consumption
    self.failure = failure
  }
}

/// Invoke one dequeued runtime ACPI event through its exact validated
/// handler. This function performs no queue operation itself; composition
/// calls it for one consumption whether the row came from the fixed queue or
/// a small machine that evaluates immediately in a serialized event context.
public func acpiInvokeRuntimeEvent<Host: AcpiHost>(
  _ acpi: inout AcpiInterpreter<Host>, consumption: AcpiRuntimeEventConsumption
) -> AcpiRuntimeEventInvokeFailure? {
  switch consumption {
  case .fixedGPE(let event):
    switch acpiInvokeGPEEvent(&acpi, event: event) {
    case .success: return nil
    case .failure(let failure): return .fixedGPE(failure)
    }
  case .gpio(let event, _):
    switch acpiInvokeGPIOEvent(&acpi, event: event) {
    case .success: return nil
    case .failure(let failure): return .gpio(failure)
    }
  case .generic(let event):
    switch acpiInvokeGenericEvent(&acpi, event: event) {
    case .success: return nil
    case .failure(let failure): return .generic(failure)
    }
  }
}

/// Remove and invoke the oldest queued runtime event. Nil means the queue is
/// empty. Removal happens before evaluation because queue storage is not
/// invocation state; the returned drain row is the exact completion evidence
/// the machine uses for trigger-dependent status clearing and re-enabling.
public func acpiDrainRuntimeEvent<Host: AcpiHost>(
  _ acpi: inout AcpiInterpreter<Host>, queue: inout AcpiRuntimeEventQueue
) -> AcpiRuntimeEventDrain? {
  guard let consumption = queue.dequeue() else { return nil }
  return AcpiRuntimeEventDrain(
    consumption: consumption,
    failure: acpiInvokeRuntimeEvent(&acpi, consumption: consumption))
}
