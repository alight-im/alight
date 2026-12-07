#if canImport(SwiftUI)
  import CairnMobileExternalFramework
  import SwiftUI

  /// One file of a diff: its path and operation, then its patch lines with
  /// their numbers, scrolling sideways for long lines. A long patch is shown
  /// a screenful at a time.
  public struct DiffFileView: View {
    let file: DiffFile
    @State private var shownLines = 80

    public init(file: DiffFile) {
      self.file = file
    }

    public var body: some View {
      VStack(alignment: .leading, spacing: 6) {
        HStack(spacing: 6) {
          Image(systemName: operationImage)
            .foregroundStyle(operationTint)
          Text(file.path)
            .font(.callout.monospaced())
            .lineLimit(2)
            .truncationMode(.head)
        }
        if let patch = file.patch {
          if patch.lines.isEmpty {
            Text("No line changes").font(.caption).foregroundStyle(.secondary)
          } else {
            ScrollView(.horizontal) {
              LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(Array(patch.lines.prefix(shownLines).enumerated()), id: \.offset) { _, line in
                  PatchLineView(line: line)
                }
              }
            }
            if patch.lines.count > shownLines {
              Button("Show \(min(200, patch.lines.count - shownLines)) more lines") {
                shownLines += 200
              }
              .font(.caption.weight(.semibold))
            }
          }
        } else if file.operation != .delete {
          Text("Binary or too large to show").font(.caption).foregroundStyle(.secondary)
        }
      }
      .padding(.vertical, 4)
    }

    private var operationImage: String {
      switch file.operation {
      case .delete: "minus.square"
      case .link: "link"
      case .put: file.isNew ? "plus.square" : "pencil"
      }
    }

    private var operationTint: Color {
      switch file.operation {
      case .delete: .red
      case .link: .secondary
      case .put: file.isNew ? .green : .orange
      }
    }
  }

  /// One patch line: old and new numbers, then the text on its add or remove
  /// tint.
  struct PatchLineView: View {
    let line: PatchLine

    var body: some View {
      HStack(alignment: .firstTextBaseline, spacing: 6) {
        number(line.oldNumber)
        number(line.newNumber)
        Text(marker + line.text)
          .fixedSize()
      }
      .font(.caption.monospaced())
      .padding(.horizontal, 4)
      .frame(maxWidth: .infinity, alignment: .leading)
      .background(background)
      .foregroundStyle(line.kind == .hunk || line.kind == .note ? .secondary : .primary)
    }

    private func number(_ value: Int?) -> some View {
      Text(value.map(String.init) ?? "")
        .frame(minWidth: 32, alignment: .trailing)
        .foregroundStyle(.tertiary)
    }

    private var marker: String {
      switch line.kind {
      case .added: "+"
      case .removed: "-"
      case .context: " "
      case .hunk, .note: ""
      }
    }

    private var background: Color {
      switch line.kind {
      case .added: .green.opacity(0.14)
      case .removed: .red.opacity(0.14)
      case .hunk: .secondary.opacity(0.08)
      case .context, .note: .clear
      }
    }
  }
#endif
