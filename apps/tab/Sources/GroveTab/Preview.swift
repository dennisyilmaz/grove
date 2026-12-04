import SwiftUI

struct DiffLine: Identifiable, Equatable {
  enum Kind { case same, added, removed, gap }
  let id: Int
  let kind: Kind
  let text: String
}

enum Diff {
  static func lines(old: String, new: String) -> [DiffLine] {
    let before = old.isEmpty ? [] : old.components(separatedBy: "\n")
    let after = new.isEmpty ? [] : new.components(separatedBy: "\n")
    let change = after.difference(from: before)
    let removed = Set(change.removals.compactMap { if case .remove(let offset, _, _) = $0 { offset } else { nil } })
    let added = Set(change.insertions.compactMap { if case .insert(let offset, _, _) = $0 { offset } else { nil } })
    var result: [DiffLine] = []
    var i = 0
    var j = 0
    while i < before.count || j < after.count {
      if i < before.count, removed.contains(i) {
        result.append(DiffLine(id: result.count, kind: .removed, text: before[i]))
        i += 1
      } else if j < after.count, added.contains(j) {
        result.append(DiffLine(id: result.count, kind: .added, text: after[j]))
        j += 1
      } else {
        if i < before.count { result.append(DiffLine(id: result.count, kind: .same, text: before[i])) }
        i += 1
        j += 1
      }
    }
    return result
  }

  /// Keeps two lines either side of each change and folds the rest, so a one-line edit in a long block reads as one line.
  static func collapsed(_ lines: [DiffLine], context: Int = 2) -> [DiffLine] {
    let changed = lines.indices.filter { lines[$0].kind != .same }
    guard !changed.isEmpty else { return lines }
    if changed.count == lines.count, lines.count > 26, lines.allSatisfy({ $0.kind == .added }) {
      return Array(lines.prefix(22)) + [DiffLine(id: lines.count, kind: .gap, text: "\(lines.count - 22) more lines")]
    }
    var keep = Set<Int>()
    for index in changed { for near in (index - context)...(index + context) { keep.insert(near) } }
    var result: [DiffLine] = []
    var hidden = 0
    func flush() {
      if hidden > 0 { result.append(DiffLine(id: result.count, kind: .gap, text: hidden == 1 ? "1 unchanged line" : "\(hidden) unchanged lines")) }
      hidden = 0
    }
    for (index, line) in lines.enumerated() {
      if keep.contains(index) {
        flush()
        result.append(DiffLine(id: result.count, kind: line.kind, text: line.text))
      } else {
        hidden += 1
      }
    }
    flush()
    return result
  }

  static let risky = ["sudo ", "rm -", " -rf", "--force", " -f ", "--hard", "--no-verify", "| sh", "| bash", "chmod ", "chown ", "DROP ", "TRUNCATE ", "mkfs", "dd if=", "> /dev/", "curl ", "git push", "git reset", "git clean", "kill "]

  /// The command exactly as it will run, with chained steps on their own lines and the parts worth a second look marked.
  static func styled(_ command: String) -> AttributedString {
    var shown = command
    for joiner in [" && ", " || ", " ; "] { shown = shown.replacingOccurrences(of: joiner, with: joiner.dropLast() + "\n  ") }
    var text = AttributedString(shown)
    for word in risky {
      var from = text.startIndex
      while let range = text[from...].range(of: word, options: .caseInsensitive) {
        text[range].foregroundColor = .orange
        text[range].inlinePresentationIntent = .stronglyEmphasized
        from = range.upperBound
      }
    }
    return text
  }

  static func lines(for input: [String: Any]) -> [DiffLine] {
    if let edits = input["edits"] as? [[String: Any]] {
      let all = edits.flatMap { lines(old: $0["old_string"] as? String ?? "", new: $0["new_string"] as? String ?? "") }
      return all.enumerated().map { DiffLine(id: $0.offset, kind: $0.element.kind, text: $0.element.text) }
    }
    return lines(old: input["old_string"] as? String ?? "", new: (input["new_string"] as? String) ?? (input["content"] as? String) ?? "")
  }
}

struct EstimateLine: View {
  let estimate: Estimate

  var body: some View {
    switch estimate {
    case .high(let note):
      Label {
        Text(EstimateLine.trimmed(note)).fixedSize(horizontal: false, vertical: true)
      } icon: {
        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
      }
      .font(.callout)
    case .low(let note):
      Text(EstimateLine.trimmed(note)).font(.caption).foregroundStyle(.secondary)
    case .pending:
      Text("Checking what this changes…").font(.caption).foregroundStyle(.secondary)
    case .none:
      EmptyView()
    }
  }

  static func trimmed(_ note: String) -> String {
    let parts = note.split(separator: ":", maxSplits: 1)
    let text = parts.count == 2 ? parts[1].trimmingCharacters(in: .whitespaces) : note
    let level = note.lowercased().hasPrefix("high") ? "High risk. " : ""
    return level + text.prefix(1).uppercased() + text.dropFirst()
  }
}

/// What the agent is asking to do, drawn the way a reviewer reads it: a command as a command, an edit as a diff.
struct RequestPreview: View {
  let card: Card
  var maxHeight: CGFloat = 220
  var scale: CGFloat = 1

  var body: some View {
    VStack(alignment: .leading, spacing: 7) {
      if let command = card.input["command"] as? String {
        if let purpose = card.input["description"] as? String, !purpose.isEmpty {
          Text(purpose).fixedSize(horizontal: false, vertical: true)
        }
        scrolling {
          Text("\(Text("$ ").foregroundStyle(.secondary))\(Text(Diff.styled(command)))")
            .font(.system(size: 12 * scale, design: .monospaced))
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(9)
        }
      } else if let path = card.input["file_path"] as? String {
        let all = Diff.lines(for: card.input)
        let lines = Diff.collapsed(all)
        HStack(spacing: 6) {
          Image(systemName: "doc.text").foregroundStyle(.secondary)
          Text((path as NSString).lastPathComponent).fontWeight(.semibold)
          Text(((path as NSString).deletingLastPathComponent as NSString).abbreviatingWithTildeInPath)
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .truncationMode(.head)
          Spacer(minLength: 4)
          Text(all.contains { $0.kind != .added } ? "+\(all.filter { $0.kind == .added }.count)" : "New file").foregroundStyle(.green)
          if all.contains(where: { $0.kind == .removed }) {
            Text("−\(all.filter { $0.kind == .removed }.count)").foregroundStyle(.red)
          }
        }
        .font(.system(size: 12 * scale))
        .monospacedDigit()
        scrolling {
          VStack(alignment: .leading, spacing: 0) {
            ForEach(lines) { line in
              HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(line.kind == .added ? "+" : line.kind == .removed ? "−" : line.kind == .gap ? "⋯" : " ").foregroundStyle(.secondary)
                Text(line.text.isEmpty ? " " : line.text).textSelection(.enabled)
                  .foregroundStyle(line.kind == .gap ? AnyShapeStyle(.secondary) : AnyShapeStyle(.primary))
              }
              .font(.system(size: 11.5 * scale, design: line.kind == .gap ? .default : .monospaced))
              .frame(maxWidth: .infinity, alignment: .leading)
              .padding(.horizontal, 8)
              .padding(.vertical, 2 * scale)
              .background { Rectangle().fill(line.kind == .added ? Color.green.opacity(0.2) : line.kind == .removed ? Color.red.opacity(0.22) : .clear) }
            }
          }
          .padding(.vertical, 6)
        }
      } else {
        scrolling {
          VStack(alignment: .leading, spacing: 8) {
            ForEach(RequestPreview.fields(card.input), id: \.0) { name, value in
              VStack(alignment: .leading, spacing: 2) {
                Text(name).font(.caption).foregroundStyle(.secondary)
                Text(value).font(.system(size: 12 * scale, design: .monospaced)).textSelection(.enabled)
              }
            }
            if card.input.isEmpty { Text("No details.").foregroundStyle(.secondary) }
          }
          .frame(maxWidth: .infinity, alignment: .leading)
          .padding(10)
        }
      }
    }
  }

  static func fields(_ input: [String: Any]) -> [(String, String)] {
    input.keys.sorted().map { key in
      if let text = input[key] as? String { return (key, text) }
      let data = try? JSONSerialization.data(withJSONObject: input[key] as Any, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes, .fragmentsAllowed])
      return (key, data.map { String(decoding: $0, as: UTF8.self) } ?? "")
    }
  }

  private func scrolling<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
    let body = content()
    return ViewThatFits(in: .vertical) {
      body
      ScrollView { body }
    }
    .frame(maxHeight: maxHeight)
    .fixedSize(horizontal: false, vertical: true)
    .background(.black.opacity(0.3), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
  }
}
