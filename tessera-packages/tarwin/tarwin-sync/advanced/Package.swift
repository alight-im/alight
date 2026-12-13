// swift-tools-version: 6.2
import PackageDescription

// Advanced synchronization semantics of Tarwin section 15: starvation-bounded
// sequence-lock reads and nonblocking sequence-lock writer sections whose
// exact contention evidence publishes no odd sequence, race-exact thread
// parking, two-phase wait-queue edge
// handling, mutex/condition-variable composition, fixed-storage counting
// semaphores, reusable fixed-party barriers, dynamically registered phase
// barriers with atomic caller-sized registration and retirement batches,
// scoped exact temporary batch membership and scoped worker-side single or
// serialized-batch retirement sections whose terminating deregistration edge
// still publishes across normal or throwing return, countdown latches including scoped
// exact single-event and serialized-batch completion publication across
// normal or throwing return, dynamically counted work groups, resettable
// events with scoped nonblocking signal observation sections whose exact
// unsignaled evidence manufactures no waiter, permanent completions with
// exactly-once publication evidence and
// scoped completion sections whose terminating work still publishes across
// normal or throwing return, exactly-once initialization including scoped
// scheduler-boundary execution whose throwing attempts are abandoned before
// their error escapes and scoped nonblocking execution whose exact running
// evidence manufactures no waiter, fixed lock-free word rings with scoped
// exact batch and single-word publication/consumption sections whose
// transfer edges surround throwing bodies correctly, bounded blocking word
// queues with atomic caller-sized transfer batches and scoped single-word or
// serialized-batch publication/consumption sections whose exact transfer
// edges surround throwing bodies correctly, scoped nonblocking single-word
// bounded-queue publication/consumption sections whose full, empty or closed
// evidence never manufactures a waiter, scoped
// semaphore permit publication sections whose exact capacity-validated
// batches surround throwing bodies correctly, scoped nonblocking semaphore
// permit sections whose exact empty-count refusal runs no body and whose won
// permit is republished across normal or throwing return, scoped semaphore
// permit acquisition and work-group activity sections — including exact
// all-or-nothing activity batches — that republish or complete their exact
// counted units across normal or throwing return, scoped blocking and
// nonblocking semaphore permit-consumption sections whose exactly-once
// acquisition has no compensation publication, scoped worker-side work-group
// completion sections
// whose pre-counted units still publish done evidence across normal or
// throwing return,
// scoped sleeping mutex, reader-writer and mutex/condition predicate critical
// sections that release exact ownership across normal or throwing return,
// scoped nonblocking sleeping mutex and reader-writer try sections whose
// refusal is exact admission evidence that runs no body and whose deferred
// release still forwards queued handoff across normal or throwing return,
// continuous ownership-transition sections whose hidden read-to-write
// conversion or write-to-read downgrade still retires every intermediate
// ownership across exact refusal evidence, scoped nonblocking continuous
// ownership-transition sections whose refused upgrade still releases the
// intermediate read ownership and whose won conversion or downgrade is
// released across normal or throwing return, exact scheduler-boundary
// thread-park and address-wait composition including scoped unpark
// publication sections whose terminating work still notifies the owner
// across normal or throwing return, scoped thread-park observation sections
// whose consumer work runs only after exactly-once token and owner-side edge
// consumption, scoped nonblocking thread-park token observation sections
// whose exact empty-token evidence manufactures no parked ticket, scoped
// physical-address wake and
// object-signal publication sections whose exact upfront key refusal or
// deferred FIFO release surrounds throwing bodies correctly, scoped
// physical-address requeue publication sections whose deferred exact FIFO
// wake/move transfer preserves live-selection width refusal as atomic
// evidence, scoped physical-address and synchronous-object wait observation
// sections whose bodies run only after exact wake evidence or frozen
// publication words, scoped private-sleep observation sections whose bodies
// run only after exact monotonic deadline retraction, and scoped wait-queue
// observation sections that run
// consumer work only after exact wake evidence, including edge snapshots
// whose owner-side consumption is already complete, scoped
// permanent-completion,
// countdown-latch, event and work-group observation sections whose consumer
// work runs only after exact completion, open, signal or drain evidence,
// bounded-word-queue close publication sections whose terminating close edge
// still publishes across a throwing producing body, requeue classification
// and lock-order depth/witness analysis.
// The package belongs to layer 2 with tarwin-sync; lower layers must not
// depend on it, and nothing in it depends on a higher layer.
let package = Package(
  name: "TarwinSyncAdvanced",
  platforms: [.macOS(.v26)],
  products: [
    .library(name: "TarwinSyncAdvanced", targets: ["TarwinSyncAdvanced"])
  ],
  dependencies: [.package(name: "TarwinSync", path: "..")],
  targets: [
    .target(
      name: "TarwinSyncAdvanced",
      dependencies: [.product(name: "TarwinSync", package: "TarwinSync")],
      swiftSettings: [
        .strictMemorySafety(), .define("TARWIN_LOCK_ORDER", .when(configuration: .debug)),
        // The bounded sequence lock's publication and validation fences are
        // compiler builtins, as in kcore.
        .unsafeFlags(["-enable-builtin-module"]),
      ]),
    .testTarget(
      name: "TarwinSyncAdvancedTests",
      dependencies: [
        "TarwinSyncAdvanced", .product(name: "TarwinSync", package: "TarwinSync")
      ]),
  ]
)
