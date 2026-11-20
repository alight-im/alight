import XCTest
@testable import TarwinLoader

final class ImageDependencyPlanTests: XCTestCase {
  private func plan(
    nodes: [LoaderDependencyNode], edges: [LoaderDependencyEdge]
  ) -> (LoaderDependencyPlanResult, [LoaderImageLoadStep]) {
    var order = [LoaderImageLoadStep](
      repeating: LoaderImageLoadStep(image: UInt32.max, reuseExisting: false), count: nodes.count)
    var indegree = [UInt32](repeating: UInt32.max, count: nodes.count)
    var queue = [UInt32](repeating: UInt32.max, count: nodes.count)
    var starts = [UInt32](repeating: UInt32.max, count: nodes.count + 1)
    let result = nodes.withUnsafeBufferPointer { nodeBytes in
      edges.withUnsafeBufferPointer { edgeBytes in
        order.withUnsafeMutableBufferPointer { orderBytes in
          indegree.withUnsafeMutableBufferPointer { indegreeBytes in
            queue.withUnsafeMutableBufferPointer { queueBytes in
              starts.withUnsafeMutableBufferPointer { startBytes in
                planEagerImageLoadOrder(
                  nodes: nodeBytes, edges: edgeBytes, order: orderBytes,
                  indegree: indegreeBytes, queue: queueBytes, edgeStarts: startBytes)
              }
            }
          }
        }
      }
    }
    return (result, order)
  }

  func testDiamondGraphPlansDependenciesBeforeDependentsAndReusesLoadedImages() {
    let nodes = [
      LoaderDependencyNode(alreadyLoaded: false),
      LoaderDependencyNode(alreadyLoaded: false),
      LoaderDependencyNode(alreadyLoaded: false),
      LoaderDependencyNode(alreadyLoaded: true),
    ]
    let edges = [
      LoaderDependencyEdge(dependent: 0, dependency: 1),
      LoaderDependencyEdge(dependent: 0, dependency: 2),
      LoaderDependencyEdge(dependent: 1, dependency: 3),
      LoaderDependencyEdge(dependent: 2, dependency: 3),
    ]
    let (result, order) = plan(nodes: nodes, edges: edges)
    XCTAssertEqual(result, .planned)
    XCTAssertEqual(order, [
      LoaderImageLoadStep(image: 3, reuseExisting: true),
      LoaderImageLoadStep(image: 1, reuseExisting: false),
      LoaderImageLoadStep(image: 2, reuseExisting: false),
      LoaderImageLoadStep(image: 0, reuseExisting: false),
    ])
  }

  func testIndependentNodesUseStableIndexOrder() {
    let (result, order) = plan(
      nodes: Array(repeating: LoaderDependencyNode(alreadyLoaded: false), count: 4), edges: [])
    XCTAssertEqual(result, .planned)
    XCTAssertEqual(order.map(\.image), [0, 1, 2, 3])
  }

  func testCyclesNeverPartiallyLoad() {
    let nodes = Array(repeating: LoaderDependencyNode(alreadyLoaded: false), count: 2)
    let edges = [
      LoaderDependencyEdge(dependent: 1, dependency: 0),
      LoaderDependencyEdge(dependent: 0, dependency: 1),
    ]
    let (result, _) = plan(nodes: nodes, edges: edges)
    XCTAssertEqual(result, .cyclic)
  }

  func testMalformedEdgesRejectBeforePlanning() {
    let nodes = Array(repeating: LoaderDependencyNode(alreadyLoaded: false), count: 3)
    XCTAssertEqual(
      plan(nodes: nodes, edges: [LoaderDependencyEdge(dependent: 0, dependency: 0)]).0,
      .invalid, "self dependency")
    XCTAssertEqual(
      plan(nodes: nodes, edges: [LoaderDependencyEdge(dependent: 3, dependency: 0)]).0,
      .invalid, "dependent outside graph")
    XCTAssertEqual(
      plan(nodes: nodes, edges: [
        LoaderDependencyEdge(dependent: 1, dependency: 2),
        LoaderDependencyEdge(dependent: 0, dependency: 2),
      ]).0,
      .invalid, "dependents for one dependency not canonical")
    XCTAssertEqual(
      plan(nodes: nodes, edges: [
        LoaderDependencyEdge(dependent: 0, dependency: 2),
        LoaderDependencyEdge(dependent: 0, dependency: 2),
      ]).0,
      .invalid, "duplicate edge")
    XCTAssertEqual(
      plan(nodes: nodes, edges: [
        LoaderDependencyEdge(dependent: 0, dependency: 2),
        LoaderDependencyEdge(dependent: 0, dependency: 1),
      ]).0,
      .invalid, "dependency groups not canonical")
  }
}
