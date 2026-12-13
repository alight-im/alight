// swift-tools-version: 6.2
import PackageDescription

// Hosted synchronization compositions: exact cross-CPU translation-shootdown
// evidence bound to the hosted translation hardware, and the hosted
// scheduler-boundary machine that runs advanced blocking synchronization with
// real host-thread parking, exact tickets, monotonic timeouts and cancellation,
// including the opaque ticket protocols of scheduler-composed thread parking
// and wait-on-address admission and host-thread-lifetime kernel-thread binding
// with bounded automatic identity allocation, plus the hosted installation
// binding real host threads to dense debug lock-order validator contexts with
// host-thread-lifetime ownership and generation-exact unbinding, the hosted
// epoch owner that pins reader storage, binds participant slots and
// drives bounded reclamation passes from retirement/timer evidence, the hosted
// publication cell that composes exact epoch-protected read-mostly object
// replacement with intrusive box retirement and universal type-erased
// handback, and fixed-storage hosted owners that adopt and pin the waiter,
// state, payload, wait-table, queued-spinlock-node and lock-free-ring value
// or cell storage of the synchronization primitive compositions for the
// lifetime of one reference-held object, including sequence-lock payload
// cells whose mutation and validated snapshot copies cross the exact lock
// publication boundary, host-thread-lifetime MCS
// execution-context node binding with exact live-ticket recycling rules and
// host-thread-lifetime singular ring-role binding for SPSC producer/consumer
// and MPSC consumer position-writing authority, including scoped
// current-thread batch and single-word publication/consumption sections whose
// use-depth prevents body-time role retirement and whose unbound evidence runs
// neither the body nor ring state, plus host-thread-lifetime
// address-queue sleeper-slot binding and exact current-thread blocking waits,
// and current-thread blocking forms of the hosted sleeping mutex,
// reader-writer lock, exactly-once cell including bound scoped execution
// whose throwing attempts are abandoned before their error escapes and bound
// scoped nonblocking execution whose exact running evidence manufactures no
// waiter, condition variable, phase barrier,
// work group, counting semaphore, countdown latch, event, fixed-party
// barrier, wait queue, completion, edge wait queue, thread parker and
// bounded word queue whose kernel-thread identity is the machine binding's,
// plus scoped bound critical sections of the sleeping mutex, reader-writer
// lock, counting semaphore and mutex/condition predicate ownership whose
// hidden ownership or exact permit is released across normal or throwing
// return, scoped bound nonblocking try sections of the sleeping mutex and
// reader-writer lock whose exact refusal evidence runs no body while a won
// ownership still forwards its queued handoff across normal or throwing
// return, bound scoped condition signal and broadcast publication sections
// whose terminating exact FIFO wake or generation drain still publishes
// across normal or throwing return, and bound scoped semaphore
// permit-consumption sections whose acquired units are observed exactly once
// without compensation publication,
// including bound continuous conversion and downgrade scopes whose refused
// transitions still release their intermediate ownership before the exact
// evidence returns, bound nonblocking continuous conversion and downgrade
// scopes whose refused try upgrade releases the intermediate read ownership
// and whose won ownership is released across normal or throwing return,
// plus bound scoped wait-queue observation sections whose
// consumer bodies run only after exact wake evidence and edge owner-side
// snapshot consumption, bound scoped thread-park observation sections whose
// consumer bodies run only after exactly-once token and owner-side edge
// consumption, bound scoped physical-address and synchronous-object wait
// observation sections whose sleeper-slot ownership spans scheduler
// resolution and consumer work after exact wake or frozen signal evidence,
// bound scoped private-sleep observation sections whose bodies run only
// after exact monotonic deadline retraction, and bound scoped
// permanent-completion,
// countdown-latch, event and work-group observation sections whose consumer
// bodies run only after exact completion, open, signal or drain evidence.
let package = Package(
  name: "TarwinSyncHosted",
  platforms: [.macOS(.v26)],
  products: [.library(name: "TarwinSyncHosted", targets: ["TarwinSyncHosted"])],
  dependencies: [
    .package(name: "TarwinSync", path: ".."),
    .package(name: "TarwinSyncAdvanced", path: "../advanced"),
    .package(path: "../../tarwin-arch-hosted"),
  ],
  targets: [
    .target(
      name: "TarwinSyncHosted",
      dependencies: [
        .product(name: "TarwinSync", package: "TarwinSync"),
        .product(name: "TarwinSyncAdvanced", package: "TarwinSyncAdvanced"),
        .product(name: "TarwinArchHostedMachine", package: "tarwin-arch-hosted"),
      ]),
    .testTarget(
      name: "TarwinSyncHostedTests",
      dependencies: [
        "TarwinSyncHosted",
        .product(name: "TarwinSync", package: "TarwinSync"),
        .product(name: "TarwinSyncAdvanced", package: "TarwinSyncAdvanced"),
        .product(name: "TarwinArchHostedMachine", package: "tarwin-arch-hosted"),
      ]),
  ],
  swiftLanguageModes: [.v6])
