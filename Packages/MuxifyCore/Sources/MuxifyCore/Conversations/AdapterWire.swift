import Foundation

/// The optional requests that a Chat Adapter's `hello` offers. `follow`, `unfollow` and `entries` are not optional.
public enum AdapterVerb: String, Codable, Sendable {
    /// Gives typed text to the Agent as the user's turn.
    case say
    /// Answers an Approval that the Adapter opened.
    case answer
    /// Links the sub-agent Threads of an Entry, and follows them.
    case threads
}

/// What a Chat Adapter's process says and hears, one JSON object on each line (ADR 0120). The bodies of items are those of the
/// Conversation Feed, so a line is the Host's own item with an `of` that names the follow.
enum AdapterWire {
    static let protocolVersion = 1
    /// A line longer than this ends the process.
    static let maxLineBytes = 16 * 1024 * 1024

    /// The first line of an Adapter.
    struct Hello: Equatable {
        var protocolVersion: Int
        var agent: String
        var verbs: Set<AdapterVerb>
    }

    /// A request to the Adapter. `id` is numbered by the process and never used again.
    enum Request {
        case follow(thread: String?, after: Int?, count: Int)
        case unfollow(follow: Int)
        case entries(thread: String?, from: Int, to: Int)
        case answer(ApprovalAnswer)
        case say(String)

        func line(id: Int) throws -> Data {
            var data = try JSONEncoder.adapter.encode(Line(id: id, request: self))
            data.append(0x0A)
            return data
        }

        private struct Line: Encodable {
            let id: Int
            let request: Request

            private enum CodingKeys: String, CodingKey { case id, follow, unfollow, entries, answer, say }

            private struct Follow: Encodable {
                var thread: String?
                var after: Int?
                var count: Int

                private enum CodingKeys: String, CodingKey { case thread, after, count }

                func encode(to encoder: Encoder) throws {
                    var values = encoder.container(keyedBy: CodingKeys.self)
                    try values.encodeIfPresent(thread, forKey: .thread)
                    try values.encode(after, forKey: .after)
                    try values.encode(count, forKey: .count)
                }
            }

            private struct Unfollow: Encodable { var follow: Int }

            private struct Entries: Encodable {
                var thread: String?
                var from: Int
                var to: Int
            }

            /// The Host's `answer` without its `request`, which only the Host's own ledger reads.
            private struct Answer: Encodable {
                var approval: String
                var option: String?
                var answers: [String: [String]]?
                var other: [String: String]?
                var text: String?

                private enum CodingKeys: String, CodingKey { case approval, option, answers, other, text }

                func encode(to encoder: Encoder) throws {
                    var values = encoder.container(keyedBy: CodingKeys.self)
                    try values.encode(approval, forKey: .approval)
                    try values.encode(option, forKey: .option)
                    try values.encode(answers, forKey: .answers)
                    try values.encode(other, forKey: .other)
                    try values.encode(text, forKey: .text)
                }
            }

            private struct Say: Encodable { var text: String }

            func encode(to encoder: Encoder) throws {
                var values = encoder.container(keyedBy: CodingKeys.self)
                try values.encode(id, forKey: .id)
                switch request {
                case .follow(let thread, let after, let count): try values.encode(Follow(thread: thread, after: after, count: count), forKey: .follow)
                case .unfollow(let follow): try values.encode(Unfollow(follow: follow), forKey: .unfollow)
                case .entries(let thread, let from, let to): try values.encode(Entries(thread: thread, from: from, to: to), forKey: .entries)
                case .answer(let answer):
                    try values.encode(Answer(approval: answer.approval, option: answer.option, answers: answer.answers, other: answer.other,
                                             text: answer.text), forKey: .answer)
                case .say(let text): try values.encode(Say(text: text), forKey: .say)
                }
            }
        }
    }

    /// An Adapter's answer to one request.
    struct Reply: Equatable {
        struct Failure: Equatable {
            var code: String
            var message: String
        }

        var id: Int
        var entries: [ConversationEntry]?
        var refusal: ApprovalAnswerResult.Refusal?
        var index: Int?
        var failure: Failure?
    }

    /// One line from the Adapter.
    enum Line {
        case hello(Hello)
        /// An item of the follow with this id.
        case item(of: Int, ConversationItem)
        case reply(Reply)
        /// A JSON line of a kind that this Muxify does not know. A side ignores what it does not know.
        case ignored

        /// Nil when `data` is not a JSON object: a protocol error.
        static func parse(_ data: Data) -> Line? {
            guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
            let decoder = JSONDecoder()
            if root["hello"] != nil { return (try? decoder.decode(HelloLine.self, from: data)).map { .hello($0.hello.value) } ?? .ignored }
            if root["reply"] != nil { return (try? decoder.decode(ReplyLine.self, from: data)).map { .reply($0.reply.value) } ?? .ignored }
            guard let of = root["of"] as? Int, let item = try? decoder.decode(ConversationItem.self, from: data) else { return .ignored }
            return .item(of: of, item)
        }

        private struct HelloLine: Decodable {
            struct Body: Decodable {
                var protocolVersion: Int
                var agent: String
                var verbs: [String]?

                private enum CodingKeys: String, CodingKey {
                    case protocolVersion = "protocol"
                    case agent, verbs
                }

                var value: Hello {
                    Hello(protocolVersion: protocolVersion, agent: agent, verbs: Set((verbs ?? []).compactMap(AdapterVerb.init(rawValue:))))
                }
            }

            var hello: Body
        }

        private struct ReplyLine: Decodable {
            struct Body: Decodable {
                struct Failure: Decodable {
                    var code: String
                    var message: String?
                }

                var id: Int
                var entries: [ConversationEntry]?
                var refusal: String?
                var index: Int?
                var error: Failure?

                var value: Reply {
                    Reply(id: id, entries: entries, refusal: refusal.flatMap(ApprovalAnswerResult.Refusal.init(rawValue:)), index: index,
                          failure: error.map { Reply.Failure(code: $0.code, message: $0.message ?? "") })
                }
            }

            var reply: Body
        }
    }
}

extension JSONEncoder {
    /// Sorted keys, so a request line reads the same each time.
    fileprivate static let adapter: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return encoder
    }()
}
