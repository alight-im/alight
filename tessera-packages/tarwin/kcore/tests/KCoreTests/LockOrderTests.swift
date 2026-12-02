import KCore
import Testing

@Test func lockOrderRecordsObservedEdgesAndInternsClassesExactlyOnce() {
  var domain = KernelLockOrderDomain()
  var context = KernelLockOrderContext()

  #expect(domain.acquire(10, context: &context) == nil)
  #expect(domain.acquire(20, context: &context) == nil)
  #expect(domain.classCount == 2)
  #expect(domain.edgeCount == 1)
  #expect(domain.hasEdge(outer: 10, inner: 20) == true)
  #expect(domain.hasEdge(outer: 20, inner: 10) == false)
  #expect(context.count == 2)
  #expect(context.heldClass(at: 0) == 10)
  #expect(context.heldClass(at: 1) == 20)

  #expect(domain.release(10, context: &context) == nil)
  #expect(domain.acquire(30, context: &context) == nil)
  #expect(domain.hasEdge(outer: 20, inner: 30) == true)
  #expect(domain.hasEdge(outer: 10, inner: 30) == false)
  #expect(domain.edgeCount == 2)

  // Repeating an observed order does not duplicate either the class or edge.
  var second = KernelLockOrderContext()
  #expect(domain.acquire(10, context: &second) == nil)
  #expect(domain.acquire(20, context: &second) == nil)
  #expect(domain.classCount == 3)
  #expect(domain.edgeCount == 2)
  #expect(domain.hasEdge(outer: 10, inner: 20) == true)
  #expect(domain.hasEdge(outer: 10, inner: 30) == false)
}

@Test func lockOrderRejectsDirectAndTransitiveCyclesBeforeMutation() {
  var domain = KernelLockOrderDomain()

  var direct = KernelLockOrderContext()
  #expect(domain.acquire(40, context: &direct) == nil)
  #expect(domain.acquire(50, context: &direct) == nil)
  let directEdges = domain.edgeCount

  var reverse = KernelLockOrderContext()
  #expect(domain.acquire(50, context: &reverse) == nil)
  #expect(domain.acquire(40, context: &reverse) == .cycle)
  #expect(domain.edgeCount == directEdges)
  #expect(domain.hasEdge(outer: 50, inner: 40) == false)
  let reverseContains40 = reverse.contains(40)
  #expect(!reverseContains40)

  // Build the transitive path 1 -> 2 -> 3 without ever recording 1 -> 3.
  var first = KernelLockOrderContext()
  #expect(domain.acquire(1, context: &first) == nil)
  #expect(domain.acquire(2, context: &first) == nil)
  var second = KernelLockOrderContext()
  #expect(domain.acquire(2, context: &second) == nil)
  #expect(domain.acquire(3, context: &second) == nil)
  #expect(domain.hasEdge(outer: 1, inner: 3) == false)
  let transitiveEdges = domain.edgeCount

  var closing = KernelLockOrderContext()
  #expect(domain.acquire(3, context: &closing) == nil)
  #expect(domain.acquire(1, context: &closing) == .cycle)
  #expect(domain.edgeCount == transitiveEdges)
  #expect(domain.hasEdge(outer: 3, inner: 1) == false)
  let closingContains1 = closing.contains(1)
  #expect(!closingContains1)
  #expect(domain.release(1, context: &closing) == .notHeld)
}

@Test func lockOrderSupportsOutOfOrderReleaseAndRejectsBadTransitions() {
  var domain = KernelLockOrderDomain()
  var context = KernelLockOrderContext()
  #expect(domain.acquire(100, context: &context) == nil)
  #expect(domain.acquire(200, context: &context) == nil)
  #expect(domain.acquire(300, context: &context) == nil)

  #expect(domain.release(200, context: &context) == nil)
  #expect(context.count == 2)
  #expect(context.heldClass(at: 0) == 100)
  #expect(context.heldClass(at: 1) == 300)
  let contextContains200 = context.contains(200)
  #expect(!contextContains200)

  #expect(domain.acquire(400, context: &context) == nil)
  #expect(domain.hasEdge(outer: 100, inner: 400) == true)
  #expect(domain.hasEdge(outer: 300, inner: 400) == true)
  #expect(domain.acquire(400, context: &context) == .selfNesting)
  #expect(domain.acquire(0, context: &context) == .invalidClass)
  #expect(domain.release(0, context: &context) == .invalidClass)
  #expect(domain.release(999, context: &context) == .foreignContext)
}

@Test func lockOrderRejectsForeignContextsAndFixedCapacityOverflow() {
  var firstDomain = KernelLockOrderDomain()
  var secondDomain = KernelLockOrderDomain()
  var context = KernelLockOrderContext()
  #expect(firstDomain.acquire(7, context: &context) == nil)
  #expect(secondDomain.acquire(8, context: &context) == .foreignContext)
  #expect(secondDomain.release(7, context: &context) == .foreignContext)

  var fullContext = KernelLockOrderContext()
  for value in 1...KernelLockOrderContext.maximumHeldLocks {
    #expect(firstDomain.acquire(UInt64(1_000 + value), context: &fullContext) == nil)
  }
  #expect(firstDomain.acquire(9, context: &fullContext) == .contextFull)

  var fullDomain = KernelLockOrderDomain()
  for value in 1...KernelLockOrderDomain.maximumClasses {
    #expect(fullDomain.registerClass(UInt64(value)) != nil)
  }
  #expect(fullDomain.registerClass(999) == nil)
  #expect(fullDomain.registerClass(1) == 0)
  var empty = KernelLockOrderContext()
  #expect(fullDomain.acquire(999, context: &empty) == .classTableFull)
}
