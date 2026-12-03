// Control flow of one function: dominators, natural loops and their nesting.

struct IRLoop {
  var header: Int
  var blocks: [Int] = []
  var latches: [Int] = []
  var parent = -1
}

struct IRFlow {
  let successors: [[Int]]
  let predecessors: [[Int]]
  /// Reachable blocks in reverse postorder; `order[b]` is a block's position,
  /// -1 when the entry cannot reach it.
  let reversePostorder: [Int]
  let order: [Int]
  let immediateDominator: [Int]
  private let enter: [Int]
  private let leave: [Int]
  /// False when a cycle has more than one entry, or loops nest too deeply
  /// to analyse in bounded time.
  let reducible: Bool
  var loops: [IRLoop] = []
  /// Innermost loop of each block, -1 outside every loop.
  var innermost: [Int]

  init(_ function: IRFunction) {
    let count = function.blocks.count
    var next = [[Int]](repeating: [], count: count)
    var previous = [[Int]](repeating: [], count: count)
    for (index, block) in function.blocks.enumerated() {
      guard let last = block.instructions.last else { continue }
      var seen: [Int] = []
      for target in last.targets where isTerminator(last.kind) && !seen.contains(target) {
        seen.append(target)
        previous[target].append(index)
      }
      next[index] = seen
    }
    successors = next
    predecessors = previous

    // Depth-first postorder without recursion.
    var postorder: [Int] = []
    var state = [UInt8](repeating: 0, count: count)  // 1 on the stack, 2 finished
    var retreating: [(Int, Int)] = []
    var stack: [(Int, Int)] = [(0, 0)]
    state[0] = 1
    while let (block, position) = stack.last {
      if position < next[block].count {
        stack[stack.count - 1].1 += 1
        let target = next[block][position]
        if state[target] == 0 {
          state[target] = 1
          stack.append((target, 0))
        } else if state[target] == 1 {
          retreating.append((block, target))
        }
      } else {
        state[block] = 2
        postorder.append(block)
        stack.removeLast()
      }
    }
    let ordered = Array(postorder.reversed())
    var position = [Int](repeating: -1, count: count)
    for (index, block) in ordered.enumerated() { position[block] = index }
    reversePostorder = ordered
    order = position

    // Immediate dominators (Cooper, Harvey and Kennedy).
    var dominator = [Int](repeating: -1, count: count)
    dominator[0] = 0
    var changed = true
    while changed {
      changed = false
      for block in ordered.dropFirst() {
        var best = -1
        for from in previous[block] where dominator[from] >= 0 {
          if best < 0 {
            best = from
            continue
          }
          var a = from
          var b = best
          while a != b {
            while position[a] > position[b] { a = dominator[a] }
            while position[b] > position[a] { b = dominator[b] }
          }
          best = a
        }
        if best >= 0, dominator[block] != best {
          dominator[block] = best
          changed = true
        }
      }
    }
    // Number the dominator tree so that dominance is two comparisons.
    var children = [[Int]](repeating: [], count: count)
    for block in ordered.dropFirst() { children[dominator[block]].append(block) }
    var entered = [Int](repeating: -1, count: count)
    var left = [Int](repeating: -1, count: count)
    var clock = 0
    var walk: [(Int, Int)] = [(0, 0)]
    entered[0] = 0
    while let (block, at) = walk.last {
      if at < children[block].count {
        walk[walk.count - 1].1 += 1
        clock += 1
        entered[children[block][at]] = clock
        walk.append((children[block][at], 0))
      } else {
        clock += 1
        left[block] = clock
        walk.removeLast()
      }
    }
    immediateDominator = dominator
    enter = entered
    leave = left

    var sound = true
    var latches: [Int: [Int]] = [:]
    var headers: [Int] = []
    for (from, to) in retreating {
      if entered[to] <= entered[from], left[from] <= left[to] {
        if latches[to] == nil { headers.append(to) }
        latches[to, default: []].append(from)
      } else {
        sound = false
      }
    }
    innermost = [Int](repeating: -1, count: count)
    guard sound else {
      reducible = false
      return
    }

    var found: [IRLoop] = []
    var mark = [Int](repeating: -1, count: count)
    var members = 0
    for (number, header) in headers.enumerated() {
      var loop = IRLoop(header: header, latches: latches[header] ?? [])
      var work = loop.latches
      mark[header] = number
      loop.blocks.append(header)
      while let block = work.popLast() {
        if mark[block] == number { continue }
        mark[block] = number
        loop.blocks.append(block)
        for from in previous[block] where position[from] >= 0 { work.append(from) }
      }
      members += loop.blocks.count
      // Nesting deeper than any compiled probe: refused rather than walked.
      guard members <= 32 * count + 32 else {
        reducible = false
        return
      }
      found.append(loop)
    }
    reducible = true
    // Smallest first: a block's innermost loop is the first that holds it,
    // and a loop's parent the next larger loop holding its header.
    found.sort { $0.blocks.count < $1.blocks.count }
    for (number, loop) in found.enumerated() {
      for block in loop.blocks {
        if innermost[block] < 0 {
          innermost[block] = number
        } else if block == found[innermost[block]].header {
          var inner = innermost[block]
          while found[inner].parent >= 0 { inner = found[inner].parent }
          if inner != number { found[inner].parent = number }
        }
      }
    }
    loops = found
  }

  func reachable(_ block: Int) -> Bool { order[block] >= 0 }

  func dominates(_ a: Int, _ b: Int) -> Bool {
    enter[a] >= 0 && enter[b] >= 0 && enter[a] <= enter[b] && leave[b] <= leave[a]
  }

  /// Whether `block` lies in loop `loop` or a loop nested in it.
  func contains(_ loop: Int, _ block: Int) -> Bool {
    var inner = innermost[block]
    while inner >= 0 {
      if inner == loop { return true }
      inner = loops[inner].parent
    }
    return false
  }
}

func isTerminator(_ kind: IRKind) -> Bool {
  switch kind {
  case .ret, .branch, .conditionalBranch, .switchBranch, .unreachable: return true
  default: return false
  }
}
