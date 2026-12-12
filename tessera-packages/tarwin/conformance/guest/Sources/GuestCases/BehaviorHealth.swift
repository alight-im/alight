import GuestSuite

// Writes the strict completion-health prefix shared by the finite §34.1
// behavior suites. The body runs first with its observations held in fixed
// storage; only then does the capture receive the machine-readable prefix,
// the terminator, and those observations as raw output. A row can therefore
// never be mistaken for prose written by the mechanism under test.
func finishBehaviorHealth(
  _ context: inout CaseContext,
  rowKind: StaticString,
  health: StaticString,
  behavior: StaticString,
  checks: Observations,
  heapRestored: Bool,
  completionMask: UInt64,
  figureCaptureMeasured: Bool = false,
  figureCaptureComplete: Bool = true
) {
  let completed = checks.completedSegments & completionMask == completionMask
  let figuresFailed = figureCaptureMeasured && !figureCaptureComplete
  let failed = checks.failed || !heapRestored || figuresFailed
  let outcome: StaticString
  if completed {
    outcome = failed ? "completed-failed" : "completed-passed"
  } else {
    outcome = failed ? "failed-incomplete" : "incomplete"
  }

  context.capture.text(health)
  context.capture.text("\tv1\t26.11.1\n")
  context.capture.row("collection", context.collection)
  context.capture.row("key", context.key)
  context.capture.row("arch", context.architecture)
  context.capture.row("build", context.build)
  context.capture.text(rowKind)
  context.capture.byte(9)
  context.capture.text(behavior)
  context.capture.byte(9)
  context.capture.text(outcome)
  context.capture.byte(10)
  context.capture.text("end\t")
  context.capture.text(health)
  context.capture.byte(10)

  checks.report(&context)
  context.expect(heapRestored, "the heap returned to its starting state")
  if figureCaptureMeasured {
    context.expect(figureCaptureComplete, "every measured figure of the case was recorded")
  }
}

/// Runs a one-segment behavior case. The body itself must reach
/// `completeSegment(0)`; merely returning from the closure is not evidence
/// that its finite observation sequence reached the end.
func measuredBehavior(
  _ context: inout CaseContext,
  rowKind: StaticString,
  health: StaticString,
  behavior: StaticString,
  _ body: (inout Observations) -> Void
) {
  let heap = HeapMark()
  var checks = Observations()
  body(&checks)
  let restored = heap.restored
  finishBehaviorHealth(
    &context, rowKind: rowKind, health: health, behavior: behavior,
    checks: checks, heapRestored: restored, completionMask: 1)
}

/// Figures a case measured, kept off the heap until the heap comparison is
/// done and then written under the observations. The largest sealed figure
/// population is the trivial-probe overhead capture: eight shape, cost, best
/// and overhead rows plus six start/end/total rows for each of its seven
/// interleaved repetitions, fifty rows in all. The fixed capacity must never
/// silently turn that complete experiment back into partial evidence.
struct Figures {
  private var names = InlineArray<50, StaticString>(repeating: "")
  private var values = InlineArray<50, UInt64>(repeating: 0)
  private var count = 0
  private(set) var overflowed = false
  mutating func note(_ name: StaticString, _ value: UInt64) {
    guard count < 50 else {
      overflowed = true
      return
    }
    names[count] = name
    values[count] = value
    count &+= 1
  }
  func report(_ context: inout CaseContext) {
    var index = 0
    while index < count {
      context.capture.note(names[index], values[index])
      index &+= 1
    }
  }
}

/// Runs a one-segment behavior case that also measures figures. The figures
/// are written after the health rows and observations, as raw output.
func measuredBehaviorWithFigures(
  _ context: inout CaseContext,
  rowKind: StaticString,
  health: StaticString,
  behavior: StaticString,
  _ body: (inout Observations, inout Figures) -> Void
) {
  var figures = Figures()
  let heap = HeapMark()
  var checks = Observations()
  body(&checks, &figures)
  let restored = heap.restored
  finishBehaviorHealth(
    &context, rowKind: rowKind, health: health, behavior: behavior,
    checks: checks, heapRestored: restored, completionMask: 1,
    figureCaptureMeasured: true, figureCaptureComplete: !figures.overflowed)
  figures.report(&context)
}

/// Runs a behavior case whose body writes its observations straight into the
/// context's capture. The body's output is held aside while it runs; only
/// then does the real capture receive the machine-readable prefix, the
/// terminator and those observations as raw output, so no observation text
/// can be mistaken for a health row. Completion is the body's own
/// `completeBehavior()` at the end of its finite sequence; merely returning
/// is not completion.
func measuredCaseBehavior(
  _ context: inout CaseContext,
  rowKind: StaticString,
  health: StaticString,
  behavior: StaticString,
  _ body: (inout CaseContext) -> Void
) {
  // The capture buffer itself allocates, so a heap comparison is not
  // meaningful for the buffered shape; the fixed-storage behavior runner
  // keeps it. Completion and failure are the body's own explicit records.
  let outer = context.capture
  context.capture = Capture()
  body(&context)
  let capture = context.capture
  context.capture = outer
  let completed = context.behaviorCompleted
  let failed = context.failed
  let outcome: StaticString
  if completed {
    outcome = failed ? "completed-failed" : "completed-passed"
  } else {
    outcome = failed ? "failed-incomplete" : "incomplete"
  }

  context.capture.text(health)
  context.capture.text("\tv1\t26.11.1\n")
  context.capture.row("collection", context.collection)
  context.capture.row("key", context.key)
  context.capture.row("arch", context.architecture)
  context.capture.row("build", context.build)
  context.capture.text(rowKind)
  context.capture.byte(9)
  context.capture.text(behavior)
  context.capture.byte(9)
  context.capture.text(outcome)
  context.capture.byte(10)
  context.capture.text("end\t")
  context.capture.text(health)
  context.capture.byte(10)
  context.capture.text(capture.bytes)
}
