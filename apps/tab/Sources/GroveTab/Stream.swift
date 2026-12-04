import Foundation

enum StreamEvent: Equatable {
  case started(sessionID: String, mode: String)
  case request(id: String, tool: String, input: Data)
  case delta(String)
  case text(String)
  case tool(id: String, name: String, summary: String, detail: String)
  case toolResult(id: String, text: String)
  case result(text: String, failed: Bool)
}

enum Stream {
  static func parse(_ line: Data) -> [StreamEvent] {
    guard let message = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else { return [] }
    let type = message["type"] as? String
    if ["assistant", "user", "stream_event"].contains(type), message["parent_tool_use_id"] is String { return [] }
    switch type {
    case "system":
      guard message["subtype"] as? String == "init", let id = message["session_id"] as? String else { return [] }
      return [.started(sessionID: id, mode: message["permissionMode"] as? String ?? "default")]
    case "control_request":
      guard let id = message["request_id"] as? String,
        let request = message["request"] as? [String: Any],
        request["subtype"] as? String == "can_use_tool"
      else { return [] }
      let input = request["input"] as? [String: Any] ?? [:]
      let data = (try? JSONSerialization.data(withJSONObject: input, options: [.sortedKeys])) ?? Data("{}".utf8)
      return [.request(id: id, tool: request["tool_name"] as? String ?? "tool", input: data)]
    case "stream_event":
      guard let event = message["event"] as? [String: Any], event["type"] as? String == "content_block_delta",
        let delta = event["delta"] as? [String: Any], delta["type"] as? String == "text_delta",
        let text = delta["text"] as? String
      else { return [] }
      return [.delta(text)]
    case "assistant":
      let content = (message["message"] as? [String: Any])?["content"] as? [[String: Any]] ?? []
      return content.compactMap { block in
        if let text = block["text"] as? String, !text.isEmpty { return .text(text) }
        if block["type"] as? String == "tool_use", let name = block["name"] as? String {
          let input = block["input"] as? [String: Any] ?? [:]
          return .tool(
            id: block["id"] as? String ?? "", name: name, summary: Transcript.step(name, input), detail: Card.body(tool: name, input: input))
        }
        return nil
      }
    case "user":
      let content = (message["message"] as? [String: Any])?["content"] as? [[String: Any]] ?? []
      return content.compactMap { block in
        guard block["type"] as? String == "tool_result", let id = block["tool_use_id"] as? String else { return nil }
        return .toolResult(id: id, text: resultText(block))
      }
    case "result":
      let failed = (message["subtype"] as? String ?? "success") != "success"
      return [.result(text: message["result"] as? String ?? "", failed: failed)]
    default:
      return []
    }
  }

  static func resultText(_ block: [String: Any]) -> String {
    let parts = block["content"] as? [[String: Any]] ?? []
    let text = block["content"] as? String ?? parts.compactMap { $0["text"] as? String }.joined(separator: "\n")
    return String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(6000))
  }

  static func summary(of input: [String: Any]) -> String {
    for key in ["description", "command", "file_path", "pattern", "url", "query"] {
      if let value = input[key] as? String { return value }
    }
    return ""
  }

  static func userMessage(_ text: String) -> [String: Any] {
    ["type": "user", "message": ["role": "user", "content": [["type": "text", "text": text]]]]
  }

  static func response(to requestID: String, _ body: [String: Any]) -> [String: Any] {
    ["type": "control_response", "response": ["subtype": "success", "request_id": requestID, "response": body]]
  }

  static let interrupt: [String: Any] = [
    "type": "control_request", "request_id": "grove-interrupt", "request": ["subtype": "interrupt"],
  ]
}

enum StopKind: String {
  case asking, hands, offer, done
}

enum StopRule {
  /// A turn that ends on a question is asking. Checked before any model, and wins over it.
  static func endsOnQuestion(_ text: String) -> Bool {
    let tail = text.trimmingCharacters(in: .whitespacesAndNewlines).suffix(400)
    guard let last = tail.split(separator: "\n").last else { return false }
    return last.contains("?")
  }

  static func command(in text: String) -> String? {
    let parts = text.components(separatedBy: "`")
    guard parts.count >= 3 else { return nil }
    let candidates = stride(from: 1, to: parts.count, by: 2).map { parts[$0] }
    return candidates.first { $0.contains(" ") && !$0.contains("\n") }
  }

  static func mentionsUserStep(_ text: String) -> Bool {
    let lowered = text.lowercased()
    return command(in: text) != nil
      || ["sign in", "log in", "login", "password", "secret", "api key", "token", "install", "grant", "approve in"].contains { lowered.contains($0) }
  }

  static func kind(fromModel reply: String) -> StopKind {
    let head = reply.uppercased().prefix(8)
    if head.hasPrefix("ACTION") { return .hands }
    if head.hasPrefix("ANSWER") { return .asking }
    if head.hasPrefix("OFFER") { return .offer }
    return .done
  }
}
