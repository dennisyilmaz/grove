import Foundation
import LocalAuthentication
import SwiftUI

enum AgentState: String {
  case waiting, working, finished, ended

  var label: String {
    switch self {
    case .waiting: "Waiting on you"
    case .working: "Working"
    case .finished: "Finished"
    case .ended: "Ended"
    }
  }

  var color: Color {
    switch self {
    case .waiting: .orange
    case .working: .green
    case .finished: .accentColor
    case .ended: .secondary
    }
  }
}

struct AgentRow: Identifiable, Equatable {
  let id: String
  var name: String
  var line: String
  var state: AgentState
  var owned: Bool
  var claudeSession: String?
  var idleSeconds: Int?
  var activity: String?
  var pid: Int32? = nil

  var now: String { state == .working ? activity ?? line : line }
}

struct ShellRun: Identifiable, Equatable {
  let id = UUID()
  let command: String
  var output: String?
  var failed = false
}

struct Question: Equatable {
  let text: String
  let options: [String]
  let multi: Bool
}

enum Estimate: Equatable {
  case none, pending, low(String), high(String)

  var note: String? {
    switch self {
    case .low(let text), .high(let text): text
    case .none, .pending: nil
    }
  }

  /// No estimate yet counts as high, so Return cannot beat the estimate to a risky command.
  var needsAuthentication: Bool {
    switch self {
    case .pending, .high: true
    case .none, .low: false
    }
  }

  static func from(model reply: String) -> Estimate {
    let text = reply.trimmingCharacters(in: .whitespacesAndNewlines)
    let lowered = text.lowercased()
    return lowered.hasPrefix("low") || lowered.hasPrefix("medium") ? .low(text) : .high(text)
  }
}

enum NeedKind: Equatable {
  case permission, choice, plan, asking, hands, next, recovery, inTerminal
}

struct Card: Identifiable {
  let id: String
  let sessionID: String
  let agentName: String
  let kind: NeedKind
  var title: String
  var text: String
  var tool = ""
  var input: [String: Any] = [:]
  var command: String?
  var estimate = Estimate.none
  let arrived = Date()

  var blocking: Bool { kind != .next }

  var priority: Int {
    switch kind {
    case .permission, .choice, .plan, .asking, .hands, .inTerminal: 0
    case .recovery: 1
    case .next: 2
    }
  }

  var questions: [Question] {
    (input["questions"] as? [[String: Any]] ?? []).compactMap { raw in
      guard let text = raw["question"] as? String else { return nil }
      let options = (raw["options"] as? [[String: Any]])?.compactMap { $0["label"] as? String } ?? []
      return Question(text: text, options: options, multi: raw["multiSelect"] as? Bool ?? false)
    }
  }

  static func request(id: String, sessionID: String, agentName: String, tool: String, input: [String: Any]) -> Card {
    switch tool {
    case "AskUserQuestion":
      return Card(
        id: id, sessionID: sessionID, agentName: agentName, kind: .choice,
        title: "needs you to choose", text: "", tool: tool, input: input)
    case "ExitPlanMode":
      return Card(
        id: id, sessionID: sessionID, agentName: agentName, kind: .plan,
        title: "has a plan ready", text: input["plan"] as? String ?? "", tool: tool, input: input)
    default:
      let command = input["command"] as? String
      let edits = ["Edit", "Write", "MultiEdit", "NotebookEdit"].contains(tool)
      return Card(
        id: id, sessionID: sessionID, agentName: agentName, kind: .permission,
        title: Card.title(tool: tool, command: command != nil, edits: edits),
        text: body(tool: tool, input: input), tool: tool, input: input,
        estimate: command != nil ? .pending : .none)
    }
  }

  static func title(tool: String, command: Bool, edits: Bool) -> String {
    if command { return "wants to run a command" }
    if tool == "Write" { return "wants to write a file" }
    if edits { return "wants to edit a file" }
    let known = ["WebFetch": "wants to fetch a web page", "WebSearch": "wants to search the web", "Read": "wants to read a file"]
    if let known = known[tool] { return known }
    let parts = tool.components(separatedBy: "__")
    if parts.first == "mcp", parts.count >= 3 { return "wants to use \(parts[2...].joined(separator: " ")) from \(parts[1])" }
    return "wants to use \(tool)"
  }

  static func body(tool: String, input: [String: Any]) -> String {
    if let command = input["command"] as? String { return command }
    if let path = input["file_path"] as? String {
      let added = (input["new_string"] as? String) ?? (input["content"] as? String) ?? ""
      let removed = input["old_string"] as? String ?? ""
      let minus = removed.isEmpty ? "" : removed.split(separator: "\n", omittingEmptySubsequences: false).map { "− \($0)" }.joined(separator: "\n") + "\n"
      let plus = added.split(separator: "\n", omittingEmptySubsequences: false).map { "+ \($0)" }.joined(separator: "\n")
      return added.isEmpty && removed.isEmpty ? path : "\(path)\n\(minus)\(plus)"
    }
    let data = try? JSONSerialization.data(withJSONObject: input, options: [.prettyPrinted, .sortedKeys])
    return data.flatMap { String(data: $0, encoding: .utf8) } ?? ""
  }
}

enum Decision {
  case allow
  case answers([String: String])
  case deny(String?)
}

struct SavedSession: Codable, Equatable, Identifiable {
  var id: String
  var directory: String
  var claudeSessionID: String
  var title: String
}

@MainActor
final class Store: ObservableObject {
  static let armingDelay: TimeInterval = 0.4

  @Published var adopted: [AgentRow] = []
  @Published var sessions: [OwnedSession] = []
  @Published var cards: [Card] = []
  @Published var targetID: String?
  @Published var frontSince = Date()
  @Published var composing = false
  @Published var hotKeyAvailable = true
  @Published var deliveryError: String?
  @Published var viewingID: String?
  @Published var focusRequest = 0
  @Published var tabHovering = false
  @Published var echoes: [String: [String]] = [:]
  @Published var shellRuns: [String: [ShellRun]] = [:]
  var authenticating = false
  var dismissPanel: () -> Void = {}
  var openSetup: () -> Void = {}

  var responders: [String: (String) -> Void] = [:]
  var typeIntoTerminal: (String, String) -> Bool = Terminals.type

  let savedURL: URL
  var authenticate: (String) async -> Bool = Store.touchID

  init(savedURL: URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".grove/tab/sessions.json")) {
    self.savedURL = savedURL
  }

  var rows: [AgentRow] {
    let ownedSessions = Set(sessions.compactMap(\.claudeSessionID))
    let terminals = adopted.filter { !ownedSessions.contains($0.claudeSession ?? "") }.map { row -> AgentRow in
      var row = row
      if let card = cards.first(where: { $0.sessionID == row.id }) { row.state = card.blocking ? .waiting : .finished }
      return row
    }
    return sessions.map(\.row) + terminals
  }
  var blockingCount: Int { cards.filter(\.blocking).count }
  var target: AgentRow? { rows.first { $0.id == targetID } ?? rows.first }
  var front: Card? { cards.first }

  func session(_ id: String) -> OwnedSession? { sessions.first { $0.id == id } }

  func isArmed(_ card: Card) -> Bool {
    guard card.id == front?.id else { return false }
    return Date().timeIntervalSince(max(frontSince, card.arrived)) >= Store.armingDelay
  }

  func add(_ card: Card) {
    let index = cards.firstIndex { $0.priority > card.priority } ?? cards.count
    if index == 0 { frontSince = Date() }
    cards.insert(card, at: index)
    guard card.estimate == .pending, let command = card.command ?? card.input["command"] as? String else { return }
    Task {
      let estimate = await Estimator.estimate(command)
      if let index = cards.firstIndex(where: { $0.id == card.id }) { cards[index].estimate = estimate }
    }
  }

  func bringToFront(_ cardID: String) {
    guard let index = cards.firstIndex(where: { $0.id == cardID }), index > 0 else { return }
    cards.insert(cards.remove(at: index), at: 0)
    frontSince = Date()
  }

  func remove(_ cardID: String) {
    cards.removeAll { $0.id == cardID }
    frontSince = Date()
  }

  /// Ends an agent outright: a session Grove runs is stopped, a terminal session's Claude process is ended.
  func end(_ id: String) {
    if let session = session(id) {
      session.stop()
      sessions.removeAll { $0.id == id }
      drop(sessionID: id)
      persist()
    } else if let row = adopted.first(where: { $0.id == id }) {
      guard let pid = row.pid, kill(pid, SIGTERM) == 0 else {
        deliveryError = "Could not find Claude in \(row.name)'s terminal."
        return
      }
      drop(sessionID: id)
      adopted.removeAll { $0.id == id }
    }
    if viewingID == id { viewingID = nil }
    if targetID == id { targetID = nil }
    Haptic.tap(.generic)
  }

  func clearStops(for sessionID: String) {
    cards.removeAll { $0.sessionID == sessionID && [.asking, .hands, .next, .inTerminal].contains($0.kind) }
  }

  func drop(sessionID: String) {
    for card in cards where card.sessionID == sessionID { responders.removeValue(forKey: card.id)?("") }
    cards.removeAll { $0.sessionID == sessionID }
  }

  /// Answers a request card. Keyboard paths pass `fromKeyboard` so the arming delay applies.
  func decide(_ card: Card, _ decision: Decision, fromKeyboard: Bool = false, authenticated: Bool = false) async {
    if fromKeyboard, !isArmed(card) { return }
    if case .allow = decision, card.estimate.needsAuthentication, !authenticated {
      authenticating = true
      let approved = await authenticate("allow a command that looks high risk")
      authenticating = false
      guard approved else { return }
    }
    guard cards.contains(where: { $0.id == card.id }) else { return }
    if let session = session(card.sessionID) {
      session.answer(card, decision)
    } else {
      responders.removeValue(forKey: card.id)?(HookReply.line(decision))
    }
    remove(card.id)
  }

  func reply(to card: Card, _ text: String) {
    deliver(text, to: card.sessionID)
  }

  private func deliver(_ text: String, to sessionID: String) {
    if let session = session(sessionID) {
      if text.hasPrefix("!") { return runShell(String(text.dropFirst()).trimmingCharacters(in: .whitespaces), for: session) }
      let finished = (shellRuns[sessionID] ?? []).filter { $0.output != nil }
      shellRuns[sessionID] = nil
      return session.send(finished.map(Store.report).joined() + text)
    }
    echoes[sessionID, default: []].append(text)
    clearStops(for: sessionID)
    DispatchQueue.main.asyncAfter(deadline: .now() + 8) { [weak self] in self?.dropEcho(text, for: sessionID) }
    DispatchQueue.main.async { [weak self] in
      guard let self else { return }
      if self.typeIntoTerminal(sessionID, text) {
        self.deliveryError = nil
      } else {
        self.dropEcho(text, for: sessionID)
        self.deliveryError = "Could not type into that terminal. Grove can only reach Ghostty, and needs permission to control it."
      }
    }
  }

  static func report(_ run: ShellRun) -> String {
    "I ran `\(run.command)` in the project. Output:\n```\n\(run.output ?? "")\n```\n\n"
  }

  /// Runs in the session's folder. The output waits here and goes to the agent with the next message.
  func runShell(_ command: String, for session: OwnedSession) {
    guard !command.isEmpty else { return }
    let run = ShellRun(command: command)
    let sessionID = session.id
    shellRuns[sessionID, default: []].append(run)
    viewingID = sessionID
    let directory = session.directory
    Task {
      let result = await Task.detached { Shell.capture(command, directory: directory) }.value
      guard let index = shellRuns[sessionID]?.firstIndex(where: { $0.id == run.id }) else { return }
      shellRuns[sessionID]?[index].output = result.output
      shellRuns[sessionID]?[index].failed = result.failed
    }
  }

  func dropEcho(_ text: String, for sessionID: String) {
    guard let index = echoes[sessionID]?.firstIndex(of: text) else { return }
    echoes[sessionID]?.remove(at: index)
  }

  func passToTerminal(_ card: Card) {
    responders.removeValue(forKey: card.id)?("")
    remove(card.id)
    _ = Terminals.focus(card.sessionID)
  }

  /// Sorts a turn's last message into a card. A turn that ends on a question is asking, whatever the model says.
  @discardableResult
  func raiseStop(sessionID: String, name: String, text: String, stillStopped: () -> Bool = { true }) async -> Bool {
    guard !text.isEmpty else { return false }
    var kind = StopRule.endsOnQuestion(text) ? StopKind.asking : await Estimator.stopKind(text)
    if kind == .hands, !StopRule.mentionsUserStep(text) { kind = .done }
    guard stillStopped() else { return false }
    let cardID = "stop-\(UUID().uuidString)"
    switch kind {
    case .asking:
      add(Card(id: cardID, sessionID: sessionID, agentName: name, kind: .asking, title: "is asking you something", text: text))
    case .hands:
      add(
        Card(
          id: cardID, sessionID: sessionID, agentName: name, kind: .hands, title: "needs you to do something",
          text: text, command: StopRule.command(in: text)))
    case .offer, .done:
      add(Card(id: cardID, sessionID: sessionID, agentName: name, kind: .next, title: "finished", text: text))
    }
    return kind == .asking || kind == .hands
  }

  private func terminalID(_ tty: String, _ payload: [String: Any]) -> String {
    let session = payload["session_id"] as? String
    if let row = adopted.first(where: { $0.claudeSession != nil && $0.claudeSession == session }) { return row.id }
    return tty.isEmpty ? session ?? "" : tty
  }

  func hook(event: String, tty: String, payload: [String: Any], respond: @escaping (String) -> Void) -> String? {
    let id = terminalID(tty, payload)
    let name = (payload["cwd"] as? String).map { URL(fileURLWithPath: $0).lastPathComponent } ?? id
    guard !id.isEmpty else {
      respond("")
      return nil
    }
    switch event {
    case "PermissionRequest":
      let tool = payload["tool_name"] as? String ?? "tool"
      if ["AskUserQuestion", "ExitPlanMode"].contains(tool) {
        respond("")
        add(
          Card(
            id: UUID().uuidString, sessionID: id, agentName: name, kind: .inTerminal,
            title: tool == "AskUserQuestion" ? "needs you to choose" : "has a plan ready", text: "Answer it in its terminal."))
        return nil
      }
      let card = Card.request(
        id: UUID().uuidString, sessionID: id, agentName: name, tool: tool, input: payload["tool_input"] as? [String: Any] ?? [:])
      responders[card.id] = respond
      add(card)
      return card.id
    case "Stop":
      respond("")
      drop(sessionID: id)
      let text = payload["last_assistant_message"] as? String ?? (payload["transcript_path"] as? String).flatMap(Transcript.lastAssistantText)
      if let text { Task { await raiseStop(sessionID: id, name: name, text: text) } }
    case "UserPromptSubmit":
      respond("")
      clearStops(for: id)
    default:
      respond("")
    }
    return nil
  }

  func hookClosed(_ cardID: String) {
    if responders.removeValue(forKey: cardID) != nil { remove(cardID) }
  }

  @discardableResult
  func startSession(in directory: URL, mode: String = "default", resuming saved: SavedSession? = nil) -> OwnedSession? {
    guard let session = OwnedSession(directory: directory, mode: mode, resume: saved?.claudeSessionID, store: self) else { return nil }
    if let saved { session.title = saved.title }
    sessions.insert(session, at: 0)
    targetID = session.id
    return session
  }

  func send(_ text: String) {
    guard let target else { return }
    deliver(text, to: target.id)
  }

  var frozen = false

  func persist() {
    if frozen { return }
    var saved = sessions.compactMap { session -> SavedSession? in
      guard let id = session.claudeSessionID, session.state != .ended || session.unexpectedEnd else { return nil }
      return SavedSession(id: session.id, directory: session.directory.path, claudeSessionID: id, title: session.title)
    }
    for card in cards where card.kind == .recovery && !saved.contains(where: { $0.id == card.sessionID }) {
      guard let directory = card.input["directory"] as? String, let id = card.input["claudeSessionID"] as? String else { continue }
      saved.append(SavedSession(id: card.sessionID, directory: directory, claudeSessionID: id, title: card.input["title"] as? String ?? ""))
    }
    try? FileManager.default.createDirectory(at: savedURL.deletingLastPathComponent(), withIntermediateDirectories: true)
    try? JSONEncoder().encode(saved).write(to: savedURL, options: .atomic)
  }

  func loadSaved() -> [SavedSession] {
    guard let data = try? Data(contentsOf: savedURL) else { return [] }
    return (try? JSONDecoder().decode([SavedSession].self, from: data)) ?? []
  }

  func offerRestores() {
    for saved in loadSaved() {
      add(
        Card(
          id: "restore-\(saved.id)", sessionID: saved.id,
          agentName: URL(fileURLWithPath: saved.directory).lastPathComponent, kind: .recovery,
          title: "was running when Grove quit", text: saved.title,
          input: ["directory": saved.directory, "claudeSessionID": saved.claudeSessionID, "title": saved.title]))
    }
  }

  func resume(_ card: Card) {
    guard let directory = card.input["directory"] as? String, let id = card.input["claudeSessionID"] as? String else { return }
    let saved = SavedSession(id: card.sessionID, directory: directory, claudeSessionID: id, title: card.input["title"] as? String ?? "")
    sessions.removeAll { $0.id == card.sessionID }
    remove(card.id)
    startSession(in: URL(fileURLWithPath: directory), resuming: saved)
    persist()
  }

  func dismiss(_ card: Card) {
    remove(card.id)
    guard card.kind == .recovery else { return }
    sessions.removeAll { $0.id == card.sessionID && $0.state == .ended }
    persist()
  }

  static func touchID(_ reason: String) async -> Bool {
    let context = LAContext()
    var error: NSError?
    guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else { return false }
    return (try? await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason)) ?? false
  }
}
