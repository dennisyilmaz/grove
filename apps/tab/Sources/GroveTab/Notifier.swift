import AppKit
import UserNotifications

/// What a stopped agent's notification shows and offers. Decisions that need the full request and Touch ID stay in Grove's own window.
struct NotificationPlan: Equatable {
  let title: String
  let subtitle: String
  let body: String
  let options: [String]
  let replies: Bool
  let sound: Bool

  static func plan(for card: Card) -> NotificationPlan? {
    switch card.kind {
    case .permission, .plan, .recovery:
      return nil
    case .choice:
      let question = card.questions.count == 1 ? card.questions[0] : nil
      let single = question.map { !$0.multi && (1...8).contains($0.options.count) } ?? false
      return NotificationPlan(
        title: card.agentName, subtitle: card.title, body: question?.text ?? plain(card.text),
        options: single ? question?.options ?? [] : [], replies: false, sound: true)
    case .asking, .hands, .inTerminal:
      return NotificationPlan(
        title: card.agentName, subtitle: card.title, body: plain(card.text), options: [], replies: card.kind != .inTerminal, sound: true)
    case .next:
      return NotificationPlan(title: card.agentName, subtitle: card.title, body: plain(card.text), options: [], replies: true, sound: false)
    }
  }

  /// The end of what the agent said, as plain text: that is where its question is.
  static func plain(_ markdown: String) -> String {
    let paragraph = markdown.components(separatedBy: "\n\n").last { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } ?? markdown
    let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
    let text = (try? AttributedString(markdown: paragraph, options: options)).map { String($0.characters) } ?? paragraph
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    return trimmed.count > 400 ? String(trimmed.prefix(399)) + "…" : trimmed
  }
}

@MainActor
final class Notifier: NSObject, UNUserNotificationCenterDelegate {
  private let store: Store
  private var posted: Set<String> = []
  private(set) var authorized = false
  var open: (Card) -> Void = { _ in }

  static let replyAction = "reply"

  init(store: Store) {
    self.store = store
    super.init()
  }

  private var center: UNUserNotificationCenter? { Bundle.main.bundleIdentifier == nil ? nil : .current() }

  func start() {
    center?.delegate = self
    refreshAuthorization()
  }

  func refreshAuthorization() {
    Task {
      let status = await center?.notificationSettings().authorizationStatus
      authorized = status == .authorized || status == .provisional
      if status == .notDetermined, !store.cards.filter({ NotificationPlan.plan(for: $0) != nil }).isEmpty { await requestAuthorization() }
    }
  }

  @discardableResult
  func requestAuthorization() async -> Bool {
    authorized = (try? await center?.requestAuthorization(options: [.alert, .sound, .badge])) ?? false
    return authorized
  }

  /// Posts a notification for each new stop, and takes back the ones that were answered anywhere else.
  func sync(panelVisible: Bool) {
    guard let center else { return }
    let current = Set(store.cards.map(\.id))
    let gone = posted.subtracting(current)
    if !gone.isEmpty {
      center.removeDeliveredNotifications(withIdentifiers: Array(gone))
      posted.subtract(gone)
    }
    let fresh = store.cards.filter { !posted.contains($0.id) && NotificationPlan.plan(for: $0) != nil }
    guard !fresh.isEmpty, !panelVisible else { return }
    if !authorized {
      refreshAuthorization()
      return
    }
    for card in fresh { post(card, to: center) }
  }

  private func post(_ card: Card, to center: UNUserNotificationCenter) {
    guard let plan = NotificationPlan.plan(for: card) else { return }
    posted.insert(card.id)
    let category = "card-\(card.id)"
    var actions: [UNNotificationAction] = plan.options.enumerated().map { index, option in
      UNNotificationAction(identifier: "option-\(index)", title: option)
    }
    if plan.replies {
      actions.insert(
        UNTextInputNotificationAction(
          identifier: Notifier.replyAction, title: "Reply", textInputButtonTitle: "Send",
          textInputPlaceholder: "Reply to \(card.agentName)"), at: 0)
    }
    Task {
      var categories = await center.notificationCategories().filter { posted.contains(String($0.identifier.dropFirst(5))) }
      categories.insert(UNNotificationCategory(identifier: category, actions: actions, intentIdentifiers: []))
      center.setNotificationCategories(categories)
      let content = UNMutableNotificationContent()
      content.title = plan.title
      content.subtitle = plan.subtitle
      content.body = plan.body
      content.threadIdentifier = card.sessionID
      content.categoryIdentifier = category
      content.userInfo = ["card": card.id]
      if plan.sound { content.sound = .default }
      content.interruptionLevel = card.blocking ? .active : .passive
      try? await center.add(UNNotificationRequest(identifier: card.id, content: content, trigger: nil))
    }
  }

  /// What a click, a typed reply or an answer button does. Kept apart from the delegate so it can be tested.
  func handle(cardID: String, action: String, text: String?) async {
    guard let card = store.cards.first(where: { $0.id == cardID }) else { return }
    if action == Notifier.replyAction, let text, !text.trimmingCharacters(in: .whitespaces).isEmpty {
      store.reply(to: card, text)
    } else if let answers = Notifier.answers(for: card, action: action) {
      await store.decide(card, .answers(answers))
    } else if action == UNNotificationDefaultActionIdentifier {
      open(card)
    }
  }

  static func answers(for card: Card, action: String) -> [String: String]? {
    guard action.hasPrefix("option-"), let index = Int(action.dropFirst(7)), let question = card.questions.first,
      question.options.indices.contains(index)
    else { return nil }
    return [question.text: question.options[index]]
  }

  nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
    let cardID = response.notification.request.content.userInfo["card"] as? String ?? response.notification.request.identifier
    let action = response.actionIdentifier
    let text = (response as? UNTextInputNotificationResponse)?.userText
    await handle(cardID: cardID, action: action, text: text)
  }

  nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async
    -> UNNotificationPresentationOptions
  {
    [.banner, .list, .sound]
  }
}
