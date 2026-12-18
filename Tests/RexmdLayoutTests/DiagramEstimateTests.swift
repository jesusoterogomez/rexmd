import CoreGraphics
import Foundation
@testable import RexmdLayout
import Testing

/// Diagrams of several kinds, to hold the size estimate against what Mermaid draws.
private let samples: [String] = [
  """
  flowchart TD
    beans[Weigh 18 g of beans] --> grind[Grind medium-fine]
    water[Heat 300 g of water to 94 °C] --> bloom
    grind --> bloom[Bloom with 40 g, wait 30 s]
    bloom --> pour[Pour the rest in slow circles]
    pour --> taste{Tastes right?}
    taste -- Yes --> cup[Enjoy]
    taste -- Sour --> finer[Grind finer next time]
    taste -- Bitter --> coarser[Grind coarser next time]
  """,
  """
  flowchart LR
    green[Green beans] --> sort[Sort and weigh]
    sort --> charge[Charge the drum at 200 °C]
    charge --> dry[Drying, 4 to 5 min]
    dry --> yellow[Yellowing]
    yellow --> maillard[Maillard browning]
    maillard --> crack[First crack]
    crack --> develop[Development, 1 to 2 min]
    develop --> drop[Drop into the cooling tray]
    drop --> cool[Cool in 4 min]
    cool --> rest[Rest for 3 days]
    rest --> bag[Bag with a one-way valve]
  """,
  """
  flowchart LR
    file[Markdown file] --> parse[Parse]
    parse --> layout[Lay out]
    layout --> tiles[Draw tiles]
    tiles --> pane[Rex pane]
    file -. changes .-> parse
  """,
  """
  graph TD
    A --> B & C
    B --> D
    C --> D
    D --> E
  """,
  """
  sequenceDiagram
    participant A as Alice
    participant B as Bob
    A->>B: Hello Bob
    B-->>A: Hi Alice
    A->>B: How are you?
    Note right of B: Bob thinks
    B-->>A: Fine, thanks
  """,
  """
  classDiagram
    class Animal {
      +String name
      +eat()
    }
    class Dog {
      +bark()
    }
    Animal <|-- Dog
  """,
  """
  stateDiagram-v2
    [*] --> Idle
    Idle --> Running: start
    Running --> Idle: stop
    Running --> [*]
  """,
  """
  pie title Pets
    "Dogs" : 386
    "Cats" : 85
    "Rats" : 15
  """,
  """
  erDiagram
    CUSTOMER ||--o{ ORDER : places
    ORDER ||--|{ LINE-ITEM : contains
  """,
  """
  gantt
    title A plan
    dateFormat YYYY-MM-DD
    section One
    Task a :a1, 2024-01-01, 30d
    Task b :after a1, 20d
    section Two
    Task c :2024-01-12, 12d
  """,
]

@MainActor @Suite(.timeLimit(.minutes(1))) struct DiagramEstimateTests {
  private func chain(_ direction: String, _ count: Int) -> String {
    "flowchart \(direction)\n" + (1..<count).map { "  n\($0 - 1)[Step \($0 - 1)] --> n\($0)[Step \($0)]" }.joined(separator: "\n")
  }

  @Test func aTopDownFlowchartGrowsTallerWithItsLongestPath() {
    let short = MermaidDiagram.estimatedSize(of: chain("TD", 3)), long = MermaidDiagram.estimatedSize(of: chain("TD", 8))
    #expect(long.height > short.height * 2)
    #expect(abs(long.width - short.width) < 1)
    // A branch makes it wider, not taller.
    let branched = MermaidDiagram.estimatedSize(of: chain("TD", 3) + "\n  n0 --> extra")
    #expect(branched.height == short.height && branched.width > short.width)
  }

  @Test func aLeftToRightFlowchartGrowsWiderAndStaysLow() {
    let short = MermaidDiagram.estimatedSize(of: chain("LR", 3)), long = MermaidDiagram.estimatedSize(of: chain("LR", 8))
    #expect(long.width > short.width * 2 && long.height == short.height && short.height < 120)
  }

  @Test func aCycleEndsTheWalk() {
    let size = MermaidDiagram.estimatedSize(of: "graph TD\n  A --> B\n  B --> C\n  C --> A\n  C --> C")
    #expect(size.height > 200 && size.height < 500)
  }

  @Test func aSequenceDiagramGrowsWithItsMessages() {
    let few = MermaidDiagram.estimatedSize(of: "sequenceDiagram\n  A->>B: hi\n  B-->>A: hello")
    let many = MermaidDiagram.estimatedSize(
      of: "sequenceDiagram\n" + (0..<10).map { "  A->>B: message \($0)" }.joined(separator: "\n"))
    #expect(many.height > few.height + 300)
  }

  @Test func anythingElseGetsABoundedGuess() {
    for source in ["", "journey\n  title A day", "mindmap\n" + String(repeating: "  node\n", count: 500)] {
      let size = MermaidDiagram.estimatedSize(of: source)
      #expect(size.height >= MermaidDiagram.estimateBounds.lowerBound && size.height <= MermaidDiagram.estimateBounds.upperBound)
      #expect(size.width > 0)
    }
  }

  @Test func aHugeGraphIsBoundedAndQuick() {
    let source = "graph TD\n" + (0..<3_000).map { "  n\($0) --> n\($0 + 1)" }.joined(separator: "\n")
    let start = ContinuousClock().now
    let size = MermaidDiagram.estimatedSize(of: source)
    #expect(size.height == MermaidDiagram.estimateBounds.upperBound)
    #expect(ContinuousClock().now - start < .milliseconds(200))
  }

  /// The estimate against the vendored Mermaid's own drawing, for every kind in `samples`: within a third.
  @Test(.enabled(if: CGSessionCopyCurrentDictionary() != nil, "needs a window server"))
  func theEstimateIsCloseToWhatMermaidDraws() async throws {
    let library = try #require(MermaidLibrary.locate(in: MermaidLibrary.candidates(executable: nil)))
    let renderer = WebDiagramRenderer(library: library)
    for source in samples {
      var outcome: DiagramResult?
      await OnceWaiter.wait { resume in
        renderer.render(source: source, colors: DiagramColors(.fallbackDark), scale: 1) { result in
          outcome = result
          resume()
        }
      }
      guard case .image(_, let real)? = outcome else {
        Issue.record("not drawn: \(source)")
        continue
      }
      let estimate = MermaidDiagram.estimatedSize(of: source)
      let ratio = estimate.height / real.height
      #expect(ratio > 0.67 && ratio < 1.5, "\(source.prefix(20)): estimated \(estimate), drawn \(real)")
    }
  }
}
