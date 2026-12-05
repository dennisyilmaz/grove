import AppKit
import XCTest

@testable import GroveTab

final class StreamTests: XCTestCase {
  func parse(_ json: String) -> [StreamEvent] { Stream.parse(Data(json.utf8)) }

  func testInit() {
    let events = parse(#"{"type":"system","subtype":"init","session_id":"abc","permissionMode":"plan"}"#)
    XCTAssertEqual(events, [.started(sessionID: "abc", mode: "plan")])
  }

  func testPermissionRequest() throws {
    let events = parse(
      #"{"type":"control_request","request_id":"r1","request":{"subtype":"can_use_tool","tool_name":"Bash","input":{"command":"wc -c /etc/hosts"},"permission_suggestions":[]}}"#
    )
    guard case .request(let id, let tool, let input) = events.first else { return XCTFail("no request") }
    XCTAssertEqual(id, "r1")
    XCTAssertEqual(tool, "Bash")
    let decoded = try JSONSerialization.jsonObject(with: input) as? [String: String]
    XCTAssertEqual(decoded, ["command": "wc -c /etc/hosts"])
  }

  func testOtherControlRequestsAreIgnored() {
    XCTAssertEqual(parse(#"{"type":"control_request","request_id":"r2","request":{"subtype":"hook_callback"}}"#), [])
    XCTAssertEqual(parse("not json"), [])
  }

  func testAssistantTextAndTool() {
    let events = parse(
      #"{"type":"assistant","message":{"content":[{"type":"text","text":"Running it."},{"type":"tool_use","name":"Bash","input":{"command":"ls"}}]}}"#
    )
    XCTAssertEqual(events, [.text("Running it."), .tool(id: "", name: "Bash", summary: "Bash  ls", detail: "ls")])
    XCTAssertEqual(Transcript.step("Bash", ["command": "ls -la", "description": "List the files"]), "List the files")
  }

  func testLiveTextAndStepOutput() {
    let delta = parse(#"{"type":"stream_event","event":{"type":"content_block_delta","delta":{"type":"text_delta","text":"Hel"}}}"#)
    XCTAssertEqual(delta, [.delta("Hel")])
    let result = parse(#"{"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"u1","content":"a.ts"}]}}"#)
    XCTAssertEqual(result, [.toolResult(id: "u1", text: "a.ts")])
    let subagent = parse(#"{"type":"assistant","parent_tool_use_id":"u9","message":{"content":[{"type":"text","text":"inner"}]}}"#)
    XCTAssertEqual(subagent, [])
  }

  func testResult() {
    XCTAssertEqual(parse(#"{"type":"result","subtype":"success","result":"ONE"}"#), [.result(text: "ONE", failed: false)])
    XCTAssertEqual(parse(#"{"type":"result","subtype":"error_during_execution"}"#), [.result(text: "", failed: true)])
  }

  func testResponseShape() throws {
    let body = Stream.response(to: "r1", ["behavior": "deny", "message": "no"])
    let response = try XCTUnwrap(body["response"] as? [String: Any])
    XCTAssertEqual(response["request_id"] as? String, "r1")
    XCTAssertEqual((response["response"] as? [String: String])?["behavior"], "deny")
  }
}

final class TranscriptTests: XCTestCase {
  func testItemsKeepWhatWasSaidAndDropPlumbing() {
    let lines: [Substring] = [
      #"{"type":"user","message":{"content":"fix the login bug"}}"#,
      #"{"type":"user","message":{"content":"<system-reminder>ignore</system-reminder>"}}"#,
      #"{"type":"assistant","message":{"content":[{"type":"text","text":"Looking."},{"type":"tool_use","id":"u1","name":"Bash","input":{"command":"ls"}}]}}"#,
      #"{"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"u1","content":[{"type":"text","text":"a.ts"}]}]}}"#,
      #"{"type":"assistant","isSidechain":true,"message":{"content":[{"type":"text","text":"subagent"}]}}"#,
      "not json",
    ]
    let items = Transcript.items(lines: lines)
    XCTAssertEqual(items.map(\.role), [.user, .assistant, .tool])
    XCTAssertEqual(items.map(\.text), ["fix the login bug", "Looking.", "Bash  ls"])
    XCTAssertEqual(items[2].detail, "ls")
    XCTAssertEqual(items[2].result, "a.ts")
  }
}

final class DiffTests: XCTestCase {
  func testEditShowsOnlyWhatChanged() {
    let lines = Diff.lines(old: "a\nb\nc", new: "a\nB\nc\nd")
    XCTAssertEqual(lines.map(\.kind), [.same, .removed, .added, .same, .added])
    XCTAssertEqual(lines.map(\.text), ["a", "b", "B", "c", "d"])
  }

  func testLongUnchangedRunsFold() {
    let old = (1...20).map { "line \($0)" }.joined(separator: "\n")
    let new = old.replacingOccurrences(of: "line 10\n", with: "line ten\n")
    let shown = Diff.collapsed(Diff.lines(old: old, new: new))
    XCTAssertEqual(shown.first?.kind, .gap)
    XCTAssertEqual(shown.first?.text, "7 unchanged lines")
    XCTAssertEqual(shown.filter { $0.kind == .added }.map(\.text), ["line ten"])
    XCTAssertEqual(shown.count, 8)
  }

  func testRiskyPartsOfACommandAreMarkedNotChanged() {
    let styled = Diff.styled("git fetch && git push --force origin main")
    XCTAssertEqual(String(styled.characters), "git fetch &&\n  git push --force origin main")
    XCTAssertTrue(styled.runs.contains { $0.foregroundColor == .orange })
    XCTAssertFalse(Diff.styled("ls -la").runs.contains { $0.foregroundColor == .orange })
  }

  func testNewFileIsAllAdded() {
    XCTAssertEqual(Diff.lines(for: ["file_path": "x", "content": "one\ntwo"]).map(\.kind), [.added, .added])
  }
}

@MainActor
final class NotifierTests: XCTestCase {
  func choice(_ questions: [[String: Any]]) -> Card {
    Card.request(id: "c1", sessionID: "s1", agentName: "web", tool: "AskUserQuestion", input: ["questions": questions])
  }

  func testQuestionsAndStopsNotifyButPermissionsStayInGrove() {
    let asking = Card(id: "a", sessionID: "s", agentName: "docs", kind: .asking, title: "is asking you something",
      text: "I looked at both.\n\nShould the notebooks target **nbformat 4.5**?")
    let plan = NotificationPlan.plan(for: asking)
    XCTAssertEqual(plan?.body, "Should the notebooks target nbformat 4.5?")
    XCTAssertEqual(plan?.replies, true)
    XCTAssertNil(NotificationPlan.plan(for: Card.request(id: "p", sessionID: "s", agentName: "web", tool: "Bash", input: ["command": "ls"])))
    let finished = Card(id: "n", sessionID: "s", agentName: "api", kind: .next, title: "finished", text: "Done.")
    XCTAssertEqual(NotificationPlan.plan(for: finished)?.sound, false)
  }

  func testASingleChoiceBecomesButtonsAndOthersOpenGrove() {
    let single = choice([["question": "Size?", "options": [["label": "Small"], ["label": "Large"]]]])
    XCTAssertEqual(NotificationPlan.plan(for: single)?.options, ["Small", "Large"])
    let multi = choice([["question": "Extras?", "multiSelect": true, "options": [["label": "Cheese"], ["label": "Ham"]]]])
    XCTAssertEqual(NotificationPlan.plan(for: multi)?.options, [])
  }

  func testATypedReplyGoesToTheAgentsTerminal() async {
    let store = Store(savedURL: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
    var typed: [String] = []
    store.typeIntoTerminal = { _, text in
      typed.append(text)
      return true
    }
    store.add(Card(id: "a", sessionID: "ttys001", agentName: "docs", kind: .asking, title: "is asking you something", text: "Which?"))
    let notifier = Notifier(store: store)
    await notifier.handle(cardID: "a", action: Notifier.replyAction, text: "the first one")
    try? await Task.sleep(for: .milliseconds(50))
    XCTAssertEqual(typed, ["the first one"])
    XCTAssertTrue(store.cards.isEmpty)
  }

  func testAnAnswerButtonAnswersTheQuestion() {
    let card = choice([["question": "Size?", "options": [["label": "Small"], ["label": "Large"]]]])
    XCTAssertEqual(Notifier.answers(for: card, action: "option-1"), ["Size?": "Large"])
    XCTAssertNil(Notifier.answers(for: card, action: "option-7"))
    XCTAssertNil(Notifier.answers(for: card, action: Notifier.replyAction))
  }

  func testClickingOpensTheCard() async {
    let store = Store(savedURL: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
    store.add(Card(id: "a", sessionID: "s", agentName: "docs", kind: .asking, title: "", text: "Which?"))
    let notifier = Notifier(store: store)
    var opened: String?
    notifier.open = { opened = $0.id }
    await notifier.handle(cardID: "a", action: "com.apple.UNNotificationDefaultActionIdentifier", text: nil)
    XCTAssertEqual(opened, "a")
  }
}

final class HookSettingsTests: XCTestCase {
  func file(_ text: String?) throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathComponent("settings.json")
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    if let text { try Data(text.utf8).write(to: url) }
    return url
  }

  func hooks(_ url: URL) throws -> [String: Any] {
    try (JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])?["hooks"] as? [String: Any] ?? [:]
  }

  func testConnectKeepsOtherHooksAndSettings() throws {
    let url = try file(#"{"model":"opus","hooks":{"Stop":[{"hooks":[{"type":"command","command":"say done"}]}]}}"#)
    try HookSettings.write("/Applications/Grove.app/Contents/MacOS/Grove", to: url)
    XCTAssertEqual(HookSettings.installed(in: url), "/Applications/Grove.app/Contents/MacOS/Grove")
    let stop = try hooks(url)["Stop"] as? [Any]
    XCTAssertEqual(stop?.count, 2)
    XCTAssertEqual((try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])?["model"] as? String, "opus")
    XCTAssertTrue(FileManager.default.fileExists(atPath: url.appendingPathExtension("grove-backup").path))
  }

  func testReconnectReplacesTheOldPathInsteadOfAddingAnother() throws {
    let url = try file(nil)
    try HookSettings.write("/Users/a/Downloads/Grove.app/Contents/MacOS/Grove", to: url)
    try HookSettings.write("/Applications/Grove.app/Contents/MacOS/Grove", to: url)
    for event in HookSettings.events { XCTAssertEqual((try hooks(url)[event] as? [Any])?.count, 1, event) }
    XCTAssertEqual(HookSettings.installed(in: url), "/Applications/Grove.app/Contents/MacOS/Grove")
  }

  func testDisconnectRemovesOnlyGrove() throws {
    let url = try file(#"{"hooks":{"Stop":[{"hooks":[{"type":"command","command":"say done"}]}]}}"#)
    try HookSettings.write("/Applications/Grove.app/Contents/MacOS/Grove", to: url)
    try HookSettings.write(nil, to: url)
    XCTAssertNil(HookSettings.installed(in: url))
    XCTAssertEqual(Array(try hooks(url).keys), ["Stop"])
  }

  func testBrokenSettingsAreLeftAlone() throws {
    let url = try file("{ not json")
    XCTAssertThrowsError(try HookSettings.write("/Applications/Grove.app/Contents/MacOS/Grove", to: url))
    XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "{ not json")
  }
}

@MainActor
final class ApprovalPlacementTests: XCTestCase {
  let screen = NSRect(x: 0, y: 0, width: 1600, height: 1000)
  let size = NSSize(width: 508, height: 300)

  func testPreviewSitsBesideTheTouchIDDialog() {
    let dialog = NSRect(x: 600, y: 400, width: 390, height: 360)
    let origin = ApprovalHUD.position(size: size, beside: dialog, in: screen)
    XCTAssertEqual(origin.x + 24, dialog.maxX + 10)
    XCTAssertEqual(origin.y + size.height - 24, dialog.maxY)
  }

  func testPreviewFlipsLeftWhenThereIsNoRoom() {
    let dialog = NSRect(x: 1150, y: 400, width: 390, height: 360)
    let origin = ApprovalHUD.position(size: size, beside: dialog, in: screen)
    XCTAssertEqual(origin.x + size.width - 24, dialog.minX - 10)
  }
}

final class StopRuleTests: XCTestCase {
  func testQuestionAtEndIsAsking() {
    XCTAssertTrue(StopRule.endsOnQuestion("Done with the export.\n\nShould the notebooks target nbformat 4.5 or 4.4?"))
    XCTAssertTrue(StopRule.endsOnQuestion("Want me to open a pull request?  \n"))
  }

  func testQuestionEarlierIsNotAsking() {
    XCTAssertFalse(StopRule.endsOnQuestion("Why did it fail? The token had expired.\nFixed and tests pass."))
    XCTAssertFalse(StopRule.endsOnQuestion(""))
  }

  func testCommandExtraction() {
    XCTAssertEqual(StopRule.command(in: "Please run `gcloud auth login` and tell me when done."), "gcloud auth login")
    XCTAssertNil(StopRule.command(in: "The `token` is missing."))
  }

  func testModelReplyMapping() {
    XCTAssertEqual(StopRule.kind(fromModel: "ACTION"), .hands)
    XCTAssertEqual(StopRule.kind(fromModel: "answer."), .asking)
    XCTAssertEqual(StopRule.kind(fromModel: "Offer"), .offer)
    XCTAssertEqual(StopRule.kind(fromModel: "something else"), .done)
  }
}

@MainActor
final class StoreTests: XCTestCase {
  func card(_ id: String, estimate: Estimate = .none) -> Card {
    Card(id: id, sessionID: "s", agentName: "api", kind: .permission, title: "", text: "", estimate: estimate)
  }

  func temporaryStore() -> Store {
    Store(savedURL: FileManager.default.temporaryDirectory.appendingPathComponent("grove-test-\(UUID().uuidString).json"))
  }

  func testEstimateFailsClosed() {
    XCTAssertTrue(Estimate.pending.needsAuthentication)
    XCTAssertTrue(Estimate.from(model: "high: rewrites history").needsAuthentication)
    XCTAssertFalse(Estimate.from(model: "medium: installs packages").needsAuthentication)
    XCTAssertTrue(Estimate.from(model: "nonsense").needsAuthentication)
    XCTAssertFalse(Estimate.from(model: "Low: lists files").needsAuthentication)
    XCTAssertFalse(Estimate.none.needsAuthentication)
  }

  func testKeyboardIsIgnoredUntilArmed() async throws {
    let store = temporaryStore()
    store.cards = [card("a")]
    store.frontSince = Date()
    await store.decide(store.cards[0], .allow, fromKeyboard: true)
    XCTAssertEqual(store.cards.count, 1)
    try await Task.sleep(for: .milliseconds(450))
    await store.decide(store.cards[0], .allow, fromKeyboard: true)
    XCTAssertTrue(store.cards.isEmpty)
  }

  func testNextCardRearmsAfterDecision() async throws {
    let store = temporaryStore()
    store.cards = [card("a"), card("b")]
    try await Task.sleep(for: .milliseconds(450))
    await store.decide(store.cards[0], .allow, fromKeyboard: true)
    XCTAssertEqual(store.cards.map(\.id), ["b"])
    await store.decide(store.cards[0], .allow, fromKeyboard: true)
    XCTAssertEqual(store.cards.map(\.id), ["b"])
  }

  func testHighRiskNeedsAuthentication() async {
    let store = temporaryStore()
    store.cards = [card("a", estimate: .pending)]
    store.authenticate = { _ in false }
    await store.decide(store.cards[0], .allow)
    XCTAssertEqual(store.cards.count, 1)
    await store.decide(store.cards[0], .deny(nil))
    XCTAssertTrue(store.cards.isEmpty)
  }

  func testWaitingAgentsComeBeforeFinishedOnes() {
    let store = temporaryStore()
    store.add(Card(id: "done", sessionID: "s1", agentName: "web", kind: .next, title: "", text: ""))
    store.add(Card(id: "restore", sessionID: "s2", agentName: "docs", kind: .recovery, title: "", text: ""))
    store.add(card("ask"))
    XCTAssertEqual(store.cards.map(\.id), ["ask", "restore", "done"])
    store.bringToFront("done")
    XCTAssertEqual(store.front?.id, "done")
    XCTAssertFalse(store.isArmed(store.cards[0]))
  }

  func testErrorIsNotReportedAsStoppedByYou() throws {
    let store = temporaryStore()
    let session = try XCTUnwrap(store.startSession(in: FileManager.default.temporaryDirectory))
    defer { session.stop() }
    session.handle(.result(text: "", failed: true))
    XCTAssertEqual(store.front?.title, "stopped on an error")
    XCTAssertEqual(session.state, .waiting)
    store.cards = []
    session.interrupt()
    session.handle(.result(text: "", failed: true))
    XCTAssertTrue(store.cards.isEmpty)
    XCTAssertEqual(session.line, "Stopped")
  }

  func testTerminalPermissionIsAnsweredOnItsOwnConnection() async {
    let store = temporaryStore()
    store.adopted = [AgentRow(id: "ttys005", name: "web", line: "", state: .working, owned: false, claudeSession: "abc")]
    var reply: String?
    let cardID = store.hook(
      event: "PermissionRequest", tty: "", payload: ["session_id": "abc", "cwd": "/tmp/web", "tool_name": "Edit", "tool_input": ["file_path": "a.ts"]]
    ) { reply = $0 }
    XCTAssertEqual(store.front?.sessionID, "ttys005")
    XCTAssertEqual(store.rows.first?.state, .waiting)
    XCTAssertNil(reply)
    try? await Task.sleep(for: .milliseconds(450))
    await store.decide(store.cards[0], .deny("use b.ts"), fromKeyboard: true)
    XCTAssertTrue(reply?.contains("\"behavior\":\"deny\"") ?? false)
    XCTAssertTrue(reply?.contains("use b.ts") ?? false)
    XCTAssertTrue(store.cards.isEmpty)
    store.hookClosed(cardID ?? "")
  }

  func testAnsweringInTheTerminalClearsTheCard() {
    let store = temporaryStore()
    let cardID = store.hook(event: "PermissionRequest", tty: "ttys001", payload: ["tool_name": "Bash", "tool_input": ["command": "ls"]]) { _ in }
    XCTAssertEqual(store.cards.count, 1)
    store.hookClosed(cardID ?? "")
    XCTAssertTrue(store.cards.isEmpty)
  }

  func testMessageToTerminalSessionIsTyped() async {
    let store = temporaryStore()
    store.adopted = [AgentRow(id: "ttys002", name: "api", line: "", state: .finished, owned: false, claudeSession: nil)]
    var typed: [String] = []
    store.typeIntoTerminal = { tty, text in
      typed.append("\(tty):\(text)")
      return true
    }
    store.add(Card(id: "s", sessionID: "ttys002", agentName: "api", kind: .asking, title: "", text: "Which one?"))
    store.reply(to: store.cards[0], "the second")
    XCTAssertEqual(store.echoes["ttys002"], ["the second"])
    XCTAssertTrue(store.cards.isEmpty)
    await Task.yield()
    try? await Task.sleep(for: .milliseconds(50))
    XCTAssertEqual(typed, ["ttys002:the second"])
    store.typeIntoTerminal = { _, _ in false }
    store.targetID = "ttys002"
    store.send("hello")
    try? await Task.sleep(for: .milliseconds(50))
    XCTAssertNotNil(store.deliveryError)
    XCTAssertEqual(store.echoes["ttys002"], ["the second"])
  }

  func testBangRunsInTheProjectAndWaitsForTheNextMessage() async throws {
    let store = temporaryStore()
    let session = try XCTUnwrap(store.startSession(in: FileManager.default.temporaryDirectory))
    defer { session.stop() }
    store.targetID = session.id
    store.send("! echo hi && pwd")
    XCTAssertEqual(session.state, .finished)
    let deadline = Date().addingTimeInterval(20)
    while store.shellRuns[session.id]?.first?.output == nil, Date() < deadline { try await Task.sleep(for: .milliseconds(100)) }
    let run = try XCTUnwrap(store.shellRuns[session.id]?.first)
    XCTAssertTrue(run.output?.hasPrefix("hi") ?? false)
    XCTAssertFalse(run.failed)
    XCTAssertTrue(Store.report(run).contains("I ran `echo hi && pwd`"))
    store.send("what do you see?")
    XCTAssertNil(store.shellRuns[session.id])
    XCTAssertTrue(session.title.contains("I ran `echo hi && pwd`"))
  }

  func testQuestionsParse() {
    var choice = card("q")
    choice.input = [
      "questions": [
        ["question": "Which colour?", "options": [["label": "Red"], ["label": "Blue"]], "multiSelect": false],
        ["question": "Toppings?", "options": [["label": "Ham"]], "multiSelect": true],
      ]
    ]
    XCTAssertEqual(
      choice.questions,
      [Question(text: "Which colour?", options: ["Red", "Blue"], multi: false), Question(text: "Toppings?", options: ["Ham"], multi: true)])
  }

  func testRestoreOfferSurvivesRelaunch() throws {
    let store = temporaryStore()
    let saved = [SavedSession(id: "s1", directory: "/tmp/api", claudeSessionID: "c1", title: "fix login")]
    try JSONEncoder().encode(saved).write(to: store.savedURL)
    store.offerRestores()
    XCTAssertEqual(store.cards.first?.kind, .recovery)
    XCTAssertEqual(store.cards.first?.agentName, "api")
    store.persist()
    XCTAssertEqual(store.loadSaved(), saved)
    store.dismiss(store.cards[0])
    XCTAssertTrue(store.loadSaved().isEmpty)
  }

  func testRosterListsOnlyLiveTerminalSessions() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let records = [
      #"{"pid":11,"sessionId":"a","cwd":"/w/web","kind":"interactive","status":"busy","startedAt":2,"statusUpdatedAt":99000}"#,
      #"{"pid":12,"sessionId":"b","cwd":"/w/api","kind":"interactive","status":"idle","startedAt":1,"statusUpdatedAt":40000}"#,
      #"{"pid":13,"sessionId":"c","cwd":"/w/gone","kind":"interactive","status":"idle"}"#,
      #"{"pid":14,"sessionId":"d","cwd":"/w/sdk","kind":"sdk","status":"busy"}"#,
    ]
    for (index, record) in records.enumerated() {
      try Data(record.utf8).write(to: folder.appendingPathComponent("\(index).json"))
    }
    try Data("not json".utf8).write(to: folder.appendingPathComponent("junk.json"))
    let rows = Roster.rows(
      records: Roster.records(in: folder), terminals: [11: "ttys001", 12: "ttys002", 14: "ttys004"],
      now: Date(timeIntervalSince1970: 100))
    XCTAssertEqual(rows.map(\.id), ["ttys002", "ttys001"])
    XCTAssertEqual(rows.map(\.name), ["api", "web"])
    XCTAssertEqual(rows.map(\.state), [.finished, .working])
    XCTAssertEqual(rows.map(\.idleSeconds), [60, 1])
    XCTAssertEqual(rows.map(\.pid), [12, 11])
  }
}
