import AppKit
import MarkdownUI
import SwiftUI

struct PanelView: View {
  @ObservedObject var store: Store
  @State private var draft = ""
  @FocusState private var messageFocused: Bool
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      header
      if let row = store.rows.first(where: { $0.id == store.viewingID }) {
        ConversationPane(store: store, row: row)
      } else {
        if store.composing {
          NewSessionForm(store: store) { store.composing = false }.padding(.horizontal, 10)
        } else {
          cardArea
        }
        agentList
      }
      Divider()
      messageBar
    }
    .frame(width: 400)
    .onChange(of: store.focusRequest) { messageFocused = true }
  }

  private var header: some View {
    HStack(alignment: .firstTextBaseline, spacing: 8) {
      if let row = store.rows.first(where: { $0.id == store.viewingID }) {
        Button {
          store.viewingID = nil
        } label: {
          Label("Agents", systemImage: "chevron.left")
        }
        .buttonStyle(.borderless)
        Text(row.name).fontWeight(.semibold)
        Text(row.state.label).foregroundStyle(.secondary)
        Spacer()
        Menu {
          AgentActions(store: store, row: row)
        } label: {
          Image(systemName: "stop.circle")
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Stop or end \(row.name)")
        .accessibilityLabel("Stop or End")
      } else {
        Text("Grove").fontWeight(.semibold)
        Text(headline).foregroundStyle(.secondary).contentTransition(.numericText())
      }
      Spacer()
      Button(action: escape) { EmptyView() }
        .keyboardShortcut(escapeFree ? .cancelAction : nil)
        .frame(width: 0, height: 0)
        .opacity(0)
        .accessibilityHidden(true)
      Button {
        store.composing = true
      } label: {
        Image(systemName: "plus")
      }
      .buttonStyle(.borderless)
      .help("New Session")
      .accessibilityLabel("New Session")
      Menu {
        Button("Set Up Grove…") { store.openSetup() }
        Divider()
        Button("Quit Grove") { NSApp.terminate(nil) }
      } label: {
        Image(systemName: "ellipsis.circle")
      }
      .menuStyle(.borderlessButton)
      .menuIndicator(.hidden)
      .fixedSize()
      .accessibilityLabel("More")
      Button {
        store.dismissPanel()
      } label: {
        Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
      }
      .buttonStyle(.borderless)
      .help("Close (Escape)")
      .accessibilityLabel("Close")
    }
    .padding(.horizontal, 16)
    .padding(.top, 14)
    .padding(.bottom, 10)
  }

  private var escapeFree: Bool {
    if store.viewingID != nil || store.composing == false && messageFocused { return true }
    guard let front = store.front, !store.composing else { return !store.composing }
    return front.kind != .permission && front.kind != .plan
  }

  private func escape() {
    if store.viewingID != nil {
      store.viewingID = nil
    } else {
      store.dismissPanel()
    }
  }

  private var headline: String {
    let total = store.rows.count
    let stopped = store.cards.count
    let noun = total == 1 ? "agent" : "agents"
    return stopped == 0 ? "\(total) \(noun), none stopped" : "\(stopped) of \(total) stopped"
  }

  @ViewBuilder private var cardArea: some View {
    VStack(spacing: 6) {
      if let front = store.front {
        CardView(store: store, card: front, keysEnabled: !messageFocused)
          .id(front.id)
          .transition(.asymmetric(insertion: .offset(x: 24).combined(with: .opacity), removal: .scale(scale: 0.96).combined(with: .opacity)))
        ForEach(store.cards.dropFirst()) { card in
          HoverRow(radius: 12, action: { store.bringToFront(card.id) }) {
          HStack(spacing: 8) {
            Circle().fill(card.blocking ? Color.orange : Color.accentColor).frame(width: 9, height: 9)
            Text(card.agentName).fontWeight(.semibold)
            Text(card.title).foregroundStyle(.secondary).lineLimit(1)
            Spacer()
            Text(card.arrived, style: .relative).font(.caption).foregroundStyle(.secondary)
          }
          .padding(.horizontal, 12)
          .padding(.vertical, 9)
          }
          .transition(.opacity.combined(with: .offset(y: 8)))
        }
        Text((store.hotKeyAvailable ? "Option-Space brings Grove forward." : "Option-Space is taken by another app. Click the tab to bring Grove forward.") + " Then Return allows and Escape denies. On a high-risk command, Return asks for Touch ID.")
          .font(.caption)
          .foregroundStyle(.secondary)
          .frame(maxWidth: .infinity, alignment: .leading)
          .padding(.horizontal, 6)
      } else {
        VStack(spacing: 3) {
          Text("No Requests").fontWeight(.semibold)
          Text("Requests from your agents appear here.").font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 18)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
      }
    }
    .padding(.horizontal, 10)
    .animation(reduceMotion ? nil : .spring(response: 0.34, dampingFraction: 0.82), value: store.cards.map(\.id))
  }

  private var agentList: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 0) {
        Text("Agents").font(.caption).fontWeight(.semibold).foregroundStyle(.secondary)
          .padding(.horizontal, 6).padding(.bottom, 5)
        ForEach(store.rows) { row in
          AgentRowView(row: row, selected: store.target?.id == row.id) {
            store.targetID = row.id
            store.viewingID = row.id
          }
          .contextMenu { AgentActions(store: store, row: row) }
        }
      }
      .padding(.horizontal, 10)
      .padding(.top, 12)
      .padding(.bottom, 6)
    }
  }

  private var messageBar: some View {
    VStack(alignment: .leading, spacing: 6) {
      MessageField(placeholder: placeholder, draft: $draft, enabled: store.target != nil, focused: $messageFocused) {
        store.send(draft)
        draft = ""
      }
      HStack {
        Text(delivery).font(.caption).foregroundStyle(.secondary)
        Spacer()
        if let target = store.target, target.owned, target.state == .working {
          Button("Stop") { store.session(target.id)?.interrupt() }
            .keyboardShortcut(".", modifiers: .command)
            .controlSize(.small)
            .buttonBorderShape(.capsule)
            .help("Stop this turn (⌘.)")
        }
        if let target = store.target, !target.owned {
          Button("Show Terminal") { _ = Terminals.focus(target.id) }
            .controlSize(.small)
            .buttonBorderShape(.capsule)
        }
      }
      .padding(.horizontal, 6)
    }
    .padding(.horizontal, 12)
    .padding(.top, 10)
    .padding(.bottom, 12)
  }

  private var stopCard: Card? {
    guard let id = store.viewingID else { return nil }
    return store.cards.first { $0.sessionID == id && [.asking, .next].contains($0.kind) }
  }

  private var placeholder: String {
    guard let target = store.target else { return "Start a session with the plus button" }
    return stopCard == nil ? "Message \(target.name)" : "Reply to \(target.name)"
  }

  private var delivery: String {
    guard let target = store.target else { return "No agents are running." }
    if let stopCard { return stopCard.kind == .asking ? "It asked you something and is waiting for this reply." : "It finished. A reply starts its next turn." }
    guard target.owned else { return store.deliveryError ?? "Typed into its terminal, as if you pasted it and pressed Return." }
    if draft.hasPrefix("!") { return "Runs in the project folder. The output goes to the agent with your next message." }
    switch target.state {
    case .working: return "Delivered during the current turn."
    case .waiting: return "It is waiting on you. A message is read after you answer."
    case .finished: return "Starts its next turn."
    case .ended: return "This session has ended."
    }
  }
}

struct ConversationPane: View {
  @ObservedObject var store: Store
  let row: AgentRow

  var body: some View {
    if let session = store.session(row.id) {
      LiveConversation(store: store, session: session)
    } else {
      WatchedConversation(store: store, row: row)
    }
  }
}

struct LiveConversation: View {
  @ObservedObject var store: Store
  @ObservedObject var session: OwnedSession

  var body: some View {
    ConversationBody(store: store, agentID: session.id, items: session.items, streaming: session.streaming)
  }
}

struct WatchedConversation: View {
  @ObservedObject var store: Store
  let row: AgentRow
  @StateObject private var watcher = TranscriptWatcher()

  var body: some View {
    ConversationBody(store: store, agentID: row.id, items: watcher.items, echoes: store.echoes[row.id] ?? [], loaded: watcher.loaded)
      .onAppear { watcher.watch(session: row.claudeSession) }
      .onChange(of: row.claudeSession) { watcher.watch(session: row.claudeSession) }
      .onDisappear { watcher.stop() }
      .onChange(of: watcher.items) {
        let said = Set(watcher.items.suffix(12).filter { $0.role == .user }.map(\.text))
        for text in store.echoes[row.id] ?? [] where said.contains(text) { store.dropEcho(text, for: row.id) }
      }
  }
}

struct ConversationBody: View {
  @ObservedObject var store: Store
  let agentID: String
  let items: [TranscriptItem]
  var streaming = ""
  var echoes: [String] = []
  var loaded = true

  var body: some View {
    ScrollViewReader { proxy in
      ScrollView {
        LazyVStack(alignment: .leading, spacing: 10) {
          if items.isEmpty, echoes.isEmpty, streaming.isEmpty, store.shellRuns[agentID] == nil {
            Text(loaded ? "Nothing said yet." : "Loading…")
              .foregroundStyle(.secondary)
              .frame(maxWidth: .infinity)
              .padding(.top, 40)
          }
          ForEach(items) { item in
            TranscriptRow(item: item).id(item.id)
          }
          ForEach(Array(echoes.enumerated()), id: \.offset) { _, text in
            TranscriptRow(item: TranscriptItem(id: -1, role: .user, text: text)).opacity(0.7)
          }
          if !streaming.isEmpty {
            Prose(text: streaming)
          }
          ForEach(store.shellRuns[agentID] ?? []) { run in
            ShellRunView(run: run)
          }
          if let card = store.cards.first(where: { $0.sessionID == agentID && ![.asking, .next].contains($0.kind) }) {
            CardView(store: store, card: card, keysEnabled: false)
          }
          Color.clear.frame(height: 1).id("end")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
      }
      .defaultScrollAnchor(.bottom)
      .onChange(of: items.count) { proxy.scrollTo("end", anchor: .bottom) }
      .onChange(of: streaming.count) { proxy.scrollTo("end", anchor: .bottom) }
      .onChange(of: echoes.count) { proxy.scrollTo("end", anchor: .bottom) }
      .onChange(of: store.cards.count) { proxy.scrollTo("end", anchor: .bottom) }
      .onChange(of: store.shellRuns[agentID]) { proxy.scrollTo("end", anchor: .bottom) }
    }
  }
}

extension Theme {
  static let grove = Theme()
    .text { FontSize(13) }
    .code {
      FontFamilyVariant(.monospaced)
      FontSize(.em(0.9))
      BackgroundColor(Color.primary.opacity(0.1))
    }
    .strong { FontWeight(.semibold) }
    .link { ForegroundColor(.accentColor) }
    .heading1 { configuration in
      configuration.label.markdownMargin(top: 14, bottom: 6).markdownTextStyle {
        FontWeight(.semibold)
        FontSize(.em(1.3))
      }
    }
    .heading2 { configuration in
      configuration.label.markdownMargin(top: 12, bottom: 5).markdownTextStyle {
        FontWeight(.semibold)
        FontSize(.em(1.15))
      }
    }
    .heading3 { configuration in
      configuration.label.markdownMargin(top: 10, bottom: 4).markdownTextStyle { FontWeight(.semibold) }
    }
    .paragraph { configuration in
      configuration.label.fixedSize(horizontal: false, vertical: true).relativeLineSpacing(.em(0.18)).markdownMargin(top: 0, bottom: 8)
    }
    .listItem { configuration in
      configuration.label.markdownMargin(top: .em(0.2))
    }
    .blockquote { configuration in
      configuration.label
        .markdownTextStyle { ForegroundColor(.secondary) }
        .padding(.leading, 10)
        .overlay(alignment: .leading) { Rectangle().fill(.tertiary).frame(width: 3) }
        .markdownMargin(top: 0, bottom: 8)
    }
    .codeBlock { configuration in
      ScrollView(.horizontal, showsIndicators: false) {
        configuration.label
          .fixedSize(horizontal: false, vertical: true)
          .relativeLineSpacing(.em(0.2))
          .markdownTextStyle {
            FontFamilyVariant(.monospaced)
            FontSize(.em(0.88))
          }
          .padding(10)
      }
      .background(.black.opacity(0.28), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
      .markdownMargin(top: 2, bottom: 10)
    }
    .table { configuration in
      ScrollView(.horizontal, showsIndicators: false) {
        configuration.label
          .markdownTableBorderStyle(.init(color: .secondary.opacity(0.35)))
          .markdownTableBackgroundStyle(.alternatingRows(Color.clear, Color.primary.opacity(0.05)))
      }
      .markdownMargin(top: 2, bottom: 10)
    }
    .tableCell { configuration in
      configuration.label.markdownTextStyle { FontSize(.em(0.92)) }.padding(.vertical, 4).padding(.horizontal, 8)
    }
}

struct Prose: View {
  let text: String

  var body: some View {
    Markdown(text).markdownTheme(.grove).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
  }
}

struct TranscriptRow: View {
  let item: TranscriptItem

  var body: some View {
    switch item.role {
    case .user:
      HStack {
        Spacer(minLength: 50)
        Text(item.text)
          .textSelection(.enabled)
          .padding(.horizontal, 11)
          .padding(.vertical, 7)
          .background(Color.accentColor, in: RoundedRectangle(cornerRadius: 15, style: .continuous))
          .foregroundStyle(.white)
      }
    case .assistant:
      Prose(text: item.text)
    case .tool:
      StepRow(item: item)
    }
  }
}

struct StepRow: View {
  let item: TranscriptItem
  @State private var expanded = false
  @State private var hovering = false

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      Button {
        withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) { expanded.toggle() }
      } label: {
        HStack(spacing: 6) {
          Image(systemName: "chevron.right").font(.system(size: 8, weight: .bold)).rotationEffect(.degrees(expanded ? 90 : 0))
          Text(item.text).font(.system(size: 11, design: .monospaced)).lineLimit(1).truncationMode(.middle)
          Spacer(minLength: 0)
        }
        .foregroundStyle(hovering || expanded ? .primary : .secondary)
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .onHover { hovering = $0 }
      .accessibilityHint(expanded ? "Hides the details" : "Shows what was run and its output")
      if expanded {
        block(item.detail)
        if let result = item.result {
          Text("Output").font(.caption).foregroundStyle(.secondary)
          block(result.isEmpty ? "(no output)" : result)
        } else {
          Text("Still running, or no output recorded.").font(.caption).foregroundStyle(.secondary)
        }
      }
    }
  }

  private func block(_ text: String) -> some View {
    let body = Text(text)
      .font(.system(size: 11, design: .monospaced))
      .textSelection(.enabled)
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(9)
    return ViewThatFits(in: .vertical) {
      body
      ScrollView { body }
    }
    .frame(maxHeight: 220)
    .background(.black.opacity(0.28), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
  }
}

struct ShellRunView: View {
  let run: ShellRun

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      Text("$ " + run.command).font(.system(size: 12, weight: .semibold, design: .monospaced))
      if let output = run.output {
        ScrollView {
          Text(output).font(.system(size: 11, design: .monospaced)).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxHeight: 160)
        .fixedSize(horizontal: false, vertical: true)
        Text(run.failed ? "Failed. Goes to the agent with your next message." : "Goes to the agent with your next message.")
          .font(.caption)
          .foregroundStyle(run.failed ? Color.orange : .secondary)
      } else {
        ProgressView().controlSize(.small)
      }
    }
    .padding(10)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(.black.opacity(0.28), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
  }
}

struct HoverRow<Content: View>: View {
  var radius: CGFloat = 8
  var selected = false
  let action: () -> Void
  @ViewBuilder let content: Content
  @State private var hovering = false

  var body: some View {
    Button(action: action) {
      content
        .background(
          .quaternary.opacity(selected ? 1 : hovering ? 0.75 : radius > 8 ? 0.5 : 0),
          in: RoundedRectangle(cornerRadius: radius, style: .continuous)
        )
        .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .onHover { hovering = $0 }
    .animation(.easeOut(duration: 0.12), value: hovering)
  }
}

struct AgentRowView: View {
  let row: AgentRow
  let selected: Bool
  let select: () -> Void

  var body: some View {
    HoverRow(selected: selected, action: select) {
      HStack(spacing: 10) {
        Circle()
          .fill(row.state == .ended ? Color.clear : row.state.color)
          .overlay(Circle().stroke(row.state == .ended ? Color.secondary : .clear, lineWidth: 1.5))
          .frame(width: 9, height: 9)
        VStack(alignment: .leading, spacing: 1) {
          Text(row.name)
          Text(row.now).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            .contentTransition(.opacity)
            .animation(.easeOut(duration: 0.2), value: row.now)
        }
        Spacer()
        Text(row.state == .finished && !row.owned ? EdgeTabView.quiet(row.idleSeconds) : row.state.label).font(.caption).foregroundStyle(.secondary)
      }
      .padding(.horizontal, 9)
      .frame(height: 42)
    }
  }
}

struct AgentActions: View {
  @ObservedObject var store: Store
  let row: AgentRow

  var body: some View {
    if row.owned, row.state == .working {
      Button("Stop This Turn") { store.session(row.id)?.interrupt() }
    }
    if !row.owned {
      Button("Show Terminal") { _ = Terminals.focus(row.id) }
    }
    Divider()
    Button(row.owned ? "End Session" : "End Claude in Terminal", role: .destructive) { store.end(row.id) }
  }
}

struct MessageField: View {
  let placeholder: String
  @Binding var draft: String
  var enabled = true
  var focused: FocusState<Bool>.Binding
  let send: () -> Void

  var body: some View {
    HStack(spacing: 6) {
      TextField(placeholder, text: $draft, axis: .vertical)
        .lineLimit(1...6)
        .textFieldStyle(.plain)
        .focused(focused)
        .disabled(!enabled)
        .onSubmit { if !draft.isEmpty { send() } }
      Button(action: send) {
        Image(systemName: "arrow.up").font(.caption.weight(.bold))
      }
      .buttonStyle(.borderedProminent)
      .buttonBorderShape(.circle)
      .controlSize(.small)
      .disabled(draft.isEmpty || !enabled)
      .accessibilityLabel("Send")
    }
    .padding(.leading, 12)
    .padding(.trailing, 4)
    .padding(.vertical, 6)
    .frame(minHeight: 32)
    .background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
  }
}

struct CardView: View {
  @ObservedObject var store: Store
  let card: Card
  let keysEnabled: Bool
  @State private var denyNote = ""
  @State private var noteOpen = false
  @State private var reply = ""
  @State private var picks: [String: Set<String>] = [:]
  @FocusState private var replyFocused: Bool

  private var keys: Bool { keysEnabled && !noteOpen && !replyFocused }

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack(spacing: 8) {
        Circle().fill(card.blocking ? Color.orange : Color.accentColor).frame(width: 9, height: 9)
        Text(card.agentName).fontWeight(.semibold)
        Text(card.title)
        Spacer()
        Text(card.arrived, style: .relative).font(.caption).foregroundStyle(.secondary)
      }
      switch card.kind {
      case .permission, .plan: permission
      case .choice: choice
      case .asking: asking
      case .hands: hands
      case .next: next
      case .recovery: recovery
      case .inTerminal: inTerminal
      }
    }
    .padding(12)
    .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    .onAppear { replyFocused = card.kind == .asking }
  }

  private func code(_ text: String) -> some View {
    let body = Text(text)
      .font(.system(size: 12, design: .monospaced))
      .textSelection(.enabled)
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(.horizontal, 10)
      .padding(.vertical, 9)
    return ViewThatFits(in: .vertical) {
      body
      ScrollView { body }
    }
    .frame(maxHeight: 140)
    .background(.black.opacity(0.28), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
  }

  /// A stop card shows only how the message ends; the whole message is one click away in the conversation.
  @ViewBuilder private func prose(_ text: String) -> some View {
    let paragraphs = text.trimmingCharacters(in: .whitespacesAndNewlines).components(separatedBy: "\n\n")
    Prose(text: paragraphs.last ?? text).lineLimit(6)
    if paragraphs.count > 1 {
      Button("Read the whole message") {
        store.targetID = card.sessionID
        store.viewingID = card.sessionID
      }
      .buttonStyle(.link)
      .font(.caption)
    }
  }

  @ViewBuilder private var permission: some View {
    if card.kind == .plan {
      ScrollView { Prose(text: card.text) }.frame(maxHeight: 220)
    } else {
      RequestPreview(card: card, maxHeight: 200)
    }
    EstimateLine(estimate: card.estimate)
    if noteOpen {
      TextField("Deny, and tell it what to do instead", text: $denyNote)
        .textFieldStyle(.roundedBorder)
        .onSubmit(deny)
    }
    HStack(spacing: 8) {
      Menu("Options") {
        Button("Deny with Message…") { noteOpen = true }
        if store.session(card.sessionID) == nil {
          Button("Answer in Terminal") { store.passToTerminal(card) }
        }
      }
      .menuStyle(.button)
      .buttonBorderShape(.capsule)
      .fixedSize()
      Spacer()
      Button(noteOpen ? "Send Denial" : "Deny", action: deny)
        .keyboardShortcut(keys ? .cancelAction : nil)
        .buttonBorderShape(.capsule)
      Button(allowLabel) {
        Haptic.tap(.levelChange)
        Task { await store.decide(card, .allow, fromKeyboard: NSApp.currentEvent?.type == .keyDown) }
      }
        .keyboardShortcut(keys ? .defaultAction : nil)
        .buttonStyle(.borderedProminent)
        .buttonBorderShape(.capsule)
    }
  }

  private var allowLabel: String {
    if card.estimate.needsAuthentication { return "Allow with Touch ID" }
    return card.kind == .plan ? "Approve" : "Allow"
  }

  private func deny() {
    let message = denyNote.isEmpty ? nil : denyNote
    let typed = NSApp.currentEvent?.type == .keyDown
    Task { await store.decide(card, .deny(message), fromKeyboard: typed) }
  }

  @ViewBuilder private var choice: some View {
    let questions = card.questions
    ForEach(Array(questions.enumerated()), id: \.offset) { index, question in
      Text(question.text).fontWeight(.semibold)
      ForEach(Array(question.options.enumerated()), id: \.offset) { number, option in
        let chosen = picks[question.text]?.contains(option) ?? false
        Button {
          pick(option, for: question, single: questions.count == 1 && !question.multi)
        } label: {
          HStack(spacing: 10) {
            if questions.count == 1 {
              Text("\(number + 1)").font(.system(size: 11, design: .monospaced)).foregroundStyle(.secondary)
            } else {
              Image(systemName: chosen ? "checkmark.circle.fill" : "circle").foregroundStyle(chosen ? Color.accentColor : .secondary)
            }
            Text(option)
            Spacer()
          }
          .padding(.horizontal, 10)
          .frame(height: 30)
          .background(.quaternary, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
          .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .keyboardShortcut(keys && index == 0 && questions.count == 1 && number < 9 ? KeyboardShortcut(KeyEquivalent(Character("\(number + 1)")), modifiers: []) : nil)
      }
    }
    if questions.count > 1 || (questions.first?.multi ?? false) {
      HStack {
        Spacer()
        Button("Answer") { submitPicks() }
          .keyboardShortcut(keys ? .defaultAction : nil)
          .buttonStyle(.borderedProminent)
          .buttonBorderShape(.capsule)
          .disabled(questions.contains { (picks[$0.text] ?? []).isEmpty })
      }
    }
  }

  private func pick(_ option: String, for question: Question, single: Bool) {
    if single {
      Task { await store.decide(card, .answers([question.text: option])) }
      return
    }
    var chosen = picks[question.text] ?? []
    if question.multi {
      if chosen.contains(option) { chosen.remove(option) } else { chosen.insert(option) }
    } else {
      chosen = [option]
    }
    picks[question.text] = chosen
  }

  private func submitPicks() {
    var answers: [String: String] = [:]
    for question in card.questions {
      let chosen = picks[question.text] ?? []
      answers[question.text] = question.options.filter(chosen.contains).joined(separator: ", ")
    }
    Task { await store.decide(card, .answers(answers)) }
  }

  @ViewBuilder private var asking: some View {
    prose(card.text)
    MessageField(placeholder: "Reply to \(card.agentName)", draft: $reply, focused: $replyFocused) {
      store.reply(to: card, reply)
    }
  }

  @ViewBuilder private var hands: some View {
    prose(card.text)
    if let command = card.command { code(command) }
    Text("Secrets and passwords are never typed into Grove.").font(.caption).foregroundStyle(.secondary)
    HStack(spacing: 8) {
      Spacer()
      if let command = card.command, let session = store.session(card.sessionID) {
        Button("Run in Terminal") { Shell.runInTerminal(command, directory: session.directory) }
          .buttonBorderShape(.capsule)
      }
      Button("Done, Continue") { store.reply(to: card, "Done. Continue.") }
        .buttonStyle(.borderedProminent)
        .buttonBorderShape(.capsule)
    }
  }

  @ViewBuilder private var next: some View {
    prose(card.text)
    MessageField(placeholder: "Reply to \(card.agentName)", draft: $reply, focused: $replyFocused) {
      store.reply(to: card, reply)
    }
    HStack(spacing: 8) {
      Spacer()
      Button("Not Now") { store.dismiss(card) }
        .buttonBorderShape(.capsule)
      Button("Yes, Do That") { store.reply(to: card, "Yes, go ahead.") }
        .buttonStyle(.borderedProminent)
        .buttonBorderShape(.capsule)
        .opacity(StopRule.endsOnQuestion(card.text) ? 1 : 0)
        .disabled(!StopRule.endsOnQuestion(card.text))
    }
  }

  @ViewBuilder private var inTerminal: some View {
    Text(card.text).foregroundStyle(.secondary)
    HStack {
      Spacer()
      Button("Show Terminal") { _ = Terminals.focus(card.sessionID) }
        .keyboardShortcut(keys ? .defaultAction : nil)
        .buttonStyle(.borderedProminent)
        .buttonBorderShape(.capsule)
    }
  }

  @ViewBuilder private var recovery: some View {
    Text(card.text.isEmpty ? "Its conversation is saved." : card.text).foregroundStyle(.secondary).lineLimit(3)
    HStack(spacing: 8) {
      Button("Dismiss") { store.dismiss(card) }
        .buttonBorderShape(.capsule)
      Spacer()
      if let id = card.input["claudeSessionID"] as? String, let directory = card.input["directory"] as? String {
        Button("Open in Terminal") {
          Shell.runInTerminal("claude --resume \(id)", directory: URL(fileURLWithPath: directory))
          store.dismiss(card)
        }
        .buttonBorderShape(.capsule)
      }
      Button("Resume Here") { store.resume(card) }
        .buttonStyle(.borderedProminent)
        .buttonBorderShape(.capsule)
        .disabled(card.input["claudeSessionID"] == nil)
    }
  }
}

struct NewSessionForm: View {
  @ObservedObject var store: Store
  let close: () -> Void
  @AppStorage("lastFolder") private var folder = ""
  @AppStorage("lastMode") private var mode = "auto"
  @State private var task = ""

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text("New Session").font(.system(size: 15, weight: .semibold))
      VStack(alignment: .leading, spacing: 5) {
        Text("Project").font(.caption).foregroundStyle(.secondary)
        HStack {
          Text(folder.isEmpty ? "No folder chosen" : (folder as NSString).abbreviatingWithTildeInPath)
            .lineLimit(1).truncationMode(.head)
          Spacer()
          Button("Choose Folder…", action: choose).buttonBorderShape(.capsule)
        }
      }
      VStack(alignment: .leading, spacing: 5) {
        Text("What should it do?").font(.caption).foregroundStyle(.secondary)
        TextField("Describe the task", text: $task, axis: .vertical)
          .lineLimit(3...6)
          .textFieldStyle(.roundedBorder)
      }
      Picker("When it needs permission", selection: $mode) {
        Text("Ask me").tag("default")
        Text("Ask me, but allow file edits").tag("acceptEdits")
        Text("Plan first, then ask").tag("plan")
        Text("Let Claude decide").tag("auto")
      }
      HStack(spacing: 8) {
        Spacer()
        Button("Cancel", action: close)
          .keyboardShortcut(.cancelAction)
          .buttonBorderShape(.capsule)
        Button("Start Session", action: start)
          .keyboardShortcut(.defaultAction)
          .buttonStyle(.borderedProminent)
          .buttonBorderShape(.capsule)
          .disabled(folder.isEmpty || task.isEmpty)
      }
    }
    .padding(14)
    .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
  }

  private func choose() {
    let dialog = NSOpenPanel()
    dialog.canChooseDirectories = true
    dialog.canChooseFiles = false
    dialog.prompt = "Choose"
    if dialog.runModal() == .OK, let url = dialog.url { folder = url.path }
  }

  private func start() {
    guard let session = store.startSession(in: URL(fileURLWithPath: folder), mode: mode) else { return }
    session.send(task)
    close()
  }
}

enum Haptic {
  static func tap(_ pattern: NSHapticFeedbackManager.FeedbackPattern = .alignment) {
    NSHapticFeedbackManager.defaultPerformer.perform(pattern, performanceTime: .now)
  }
}

struct EdgeTabView: View {
  static let resting = NSSize(width: 34, height: 96)
  static let expanded = NSSize(width: 372, height: 340)

  @ObservedObject var store: Store
  let toggle: () -> Void
  var open: (PeekRow) -> Void = { _ in }
  @State var hovering = false
  var flat = false
  @State private var nudge = false
  @State private var breathing = false
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  struct PeekRow: Identifiable {
    let id: String
    let agentID: String
    let cardID: String?
    let color: Color
    let name: String
    let detail: String
    let status: String
  }

  private var blocked: Int { store.blockingCount }
  private var finished: Int { store.cards.count - blocked }
  private var working: Int { store.rows.filter { $0.state == .working }.count }
  private var shape: UnevenRoundedRectangle { UnevenRoundedRectangle(topLeadingRadius: 18, bottomLeadingRadius: 18) }

  var body: some View {
    HStack(spacing: 0) {
      if hovering {
        board.transition(.opacity.combined(with: .offset(x: 16)))
      }
      Button(action: toggle) {
        glyph
          .frame(maxHeight: .infinity)
          .background(blocked > 0 ? Color.orange : Color.clear)
          .foregroundStyle(blocked > 0 ? Color.black : Color.primary)
          .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .accessibilityLabel(blocked > 0 ? "Grove, \(blocked) waiting on you" : "Open Grove")
    }
    .fixedSize()
    .frame(minHeight: 86)
    .clipShape(shape)
    .background { if flat { shape.fill(Color(white: 0.22)) } }
    .glassEffect(flat ? .identity : .regular, in: shape)
    .offset(x: nudge ? -7 : 0)
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .trailing)
    .onChange(of: store.tabHovering) { _, inside in
      withAnimation(reduceMotion ? nil : .spring(response: 0.3, dampingFraction: 0.82)) { hovering = inside }
      if inside { Haptic.tap() }
    }
    .onChange(of: blocked) { old, new in
      guard new > old else { return }
      Haptic.tap(.generic)
      guard !reduceMotion else { return }
      withAnimation(.spring(response: 0.22, dampingFraction: 0.45)) { nudge = true }
      DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
        withAnimation(.spring(response: 0.35, dampingFraction: 0.6)) { nudge = false }
      }
    }
    .onAppear {
      guard !reduceMotion else { return }
      withAnimation(.easeInOut(duration: 1.4).repeatForever(autoreverses: true)) { breathing = true }
    }
  }

  private var glyph: some View {
    VStack(spacing: 7) {
      Image(systemName: "circle.hexagongrid.fill")
        .font(.system(size: 13))
        .symbolEffect(.bounce, value: blocked)
      if blocked > 0 {
        Text("\(blocked)").font(.system(size: 15, weight: .semibold)).monospacedDigit().contentTransition(.numericText())
      } else if finished > 0 {
        Circle().fill(Color.accentColor).frame(width: 7, height: 7)
        Text("\(finished)").font(.system(size: 12, weight: .semibold)).monospacedDigit().contentTransition(.numericText())
      } else if working > 0 {
        Circle().fill(.green).frame(width: 7, height: 7)
          .scaleEffect(breathing ? 1.25 : 0.85)
          .opacity(breathing ? 1 : 0.55)
        Text("\(working)").font(.system(size: 12, weight: .semibold)).monospacedDigit().contentTransition(.numericText())
      }
    }
    .frame(width: 34)
    .frame(minHeight: 86)
  }

  static func quiet(_ seconds: Int?) -> String {
    guard let seconds, seconds >= 60 else { return "Quiet" }
    return seconds < 3600 ? "Quiet \(seconds / 60)m" : "Quiet \(seconds / 3600)h"
  }

  private var peekRows: [PeekRow] {
    let stopped = store.cards.map { card in
      let line = store.rows.first { $0.id == card.sessionID }?.line ?? ""
      return PeekRow(
        id: card.id, agentID: card.sessionID, cardID: card.id, color: card.blocking ? .orange : .accentColor,
        name: card.agentName, detail: card.blocking || line.isEmpty ? card.title.prefix(1).uppercased() + card.title.dropFirst() : line,
        status: card.blocking ? "Needs you" : "Finished")
    }
    let stoppedAgents = Set(store.cards.map(\.sessionID))
    let rest = store.rows.filter { !stoppedAgents.contains($0.id) }.sorted { ($0.idleSeconds ?? 0) < ($1.idleSeconds ?? 0) }
    let moving = rest.map { row in
      PeekRow(
        id: row.id, agentID: row.id, cardID: nil, color: row.state == .working ? .green : .secondary, name: row.name, detail: row.now,
        status: row.state == .working ? "Working" : EdgeTabView.quiet(row.idleSeconds))
    }
    return stopped + moving
  }

  private var summary: String {
    if blocked > 0 { return blocked == 1 ? "1 agent needs you" : "\(blocked) agents need you" }
    if working > 0 { return working == 1 ? "1 agent working" : "\(working) agents working" }
    return store.rows.isEmpty ? "No agents running" : "All quiet"
  }

  private var board: some View {
    let rows = peekRows
    return VStack(alignment: .leading, spacing: 2) {
      HStack(alignment: .firstTextBaseline) {
        Text(summary).font(.system(size: 13, weight: .semibold))
        Spacer()
        Text(store.hotKeyAvailable ? "⌥Space" : "Click to open").font(.system(size: 11)).foregroundStyle(.secondary)
      }
      .padding(.horizontal, 8)
      .padding(.bottom, 5)
      if rows.isEmpty {
        Text("Start one with the plus button in Grove.").font(.system(size: 12)).foregroundStyle(.secondary).padding(.horizontal, 8)
      }
      ForEach(rows.prefix(5)) { row in
        HoverRow(action: { open(row) }) {
          HStack(spacing: 9) {
            Circle().fill(row.color).frame(width: 8, height: 8)
            VStack(alignment: .leading, spacing: 1) {
              Text(row.name).font(.system(size: 13, weight: .medium))
              Text(row.detail).font(.system(size: 11)).foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            Text(row.status).font(.system(size: 11, weight: row.cardID == nil ? .regular : .semibold))
              .foregroundStyle(row.cardID == nil ? Color.secondary : row.color)
          }
          .lineLimit(1)
          .padding(.horizontal, 8)
          .frame(height: 40)
        }
      }
      if rows.count > 5 {
        Text("and \(rows.count - 5) more").font(.system(size: 11)).foregroundStyle(.secondary).padding(.horizontal, 8).padding(.top, 3)
      }
    }
    .padding(.horizontal, 6)
    .padding(.vertical, 12)
    .frame(width: 318)
  }
}
