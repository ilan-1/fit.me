import SwiftData
import XCTest
@testable import FitMe

private final class ChatStub: CoachModel {
    var reply: String
    var lastInput: String?
    var calls = 0
    init(_ reply: String) { self.reply = reply }
    func complete(instructions: String, input: String, schema: [String: Any]) async throws -> String {
        calls += 1
        lastInput = input
        return reply
    }
}

@MainActor
final class CoachChatTests: XCTestCase {
    private var container: ModelContainer!
    private var context: ModelContext!
    private let cal = JournalCalendar.calendar

    override func setUp() async throws {
        let schema = Schema(JournalSchema.models)
        container = try ModelContainer(for: schema, configurations: ModelConfiguration(schema: schema, isStoredInMemoryOnly: true))
        context = container.mainContext
        SampleData.seed(context)
        try context.save()
    }

    private func ymd(_ date: Date) -> String {
        let f = DateFormatter()
        f.calendar = cal
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = .current
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: date)
    }

    private func reply(message: String = "Sounds good.", safety: String = "none", suggestions: String = "[]") -> String {
        #"{"message":"\#(message)","safety":"\#(safety)","suggestions":\#(suggestions),"quick_replies":["Thanks"]}"#
    }

    func testRequestLeadsWithGoalAndCarriesTheWeek() async {
        let model = ChatStub(reply())
        let chat = CoachChat(context: context, model: model, storeURL: nil)
        await chat.send("How's my week looking?", recovery: RecoverySnapshot())
        let input = try! XCTUnwrap(model.lastInput)
        XCTAssertTrue(input.hasPrefix(#"{"goal":{"#), input)
        XCTAssertTrue(input.contains("Upper body strength"))
        XCTAssertTrue(input.contains("How's my week looking?"))
        XCTAssertEqual(chat.messages.map(\.role), [.user, .coach])
        XCTAssertEqual(chat.messages.last?.quickReplies, ["Thanks"])
    }

    func testPainNeverReachesTheModel() async {
        let model = ChatStub(reply())
        let chat = CoachChat(context: context, model: model, storeURL: nil)
        await chat.send("My shoulder hurts when I press", recovery: RecoverySnapshot())
        XCTAssertEqual(model.calls, 0)
        XCTAssertEqual(chat.messages.last?.isSafety, true)
        XCTAssertEqual(chat.messages.last?.suggestions, [])
    }

    func testMoveSessionAppliesOnlyOnTap() async throws {
        let today = cal.startOfDay(for: .now)
        let tomorrow = cal.date(byAdding: .day, value: 1, to: today)!
        let suggestion = #"[{"kind":"move_session","label":"Move to tomorrow","session_date":"\#(ymd(today))","new_date":"\#(ymd(tomorrow))","day":null,"text":null,"about_you":null,"reason":"Short sleep"}]"#
        let chat = CoachChat(context: context, model: ChatStub(reply(suggestions: suggestion)), storeURL: nil)
        await chat.send("I slept badly", recovery: RecoverySnapshot())
        let message = try XCTUnwrap(chat.messages.last)
        XCTAssertEqual(message.suggestions.count, 1)

        let todays = Journal(context: context).sessions(from: today, to: tomorrow).filter { $0.kind == .gym }
        XCTAssertEqual(todays.count, 1, "not moved before the tap")

        XCTAssertNotNil(chat.apply(messageID: message.id, index: 0))
        let moved = Journal(context: context).sessions(from: tomorrow, to: tomorrow.addingTimeInterval(86_400))
            .filter { $0.title == "Upper body strength" }
        XCTAssertEqual(moved.count, 1)
        XCTAssertNil(chat.apply(messageID: message.id, index: 0), "applies once")
        let records = try context.fetch(FetchDescriptor<ChangeRecord>()).filter { $0.journalAction == .moveSession }
        XCTAssertEqual(records.count, 1)
    }

    func testInvalidSuggestionsAreDropped() async {
        let past = cal.date(byAdding: .day, value: -3, to: .now)!
        let bad = #"[{"kind":"add_reminder","label":"Remind me","session_date":null,"new_date":null,"day":"\#(ymd(past))","text":"Bring chalk","about_you":null,"reason":null}]"#
        let chat = CoachChat(context: context, model: ChatStub(reply(suggestions: bad)), storeURL: nil)
        await chat.send("Remind me about chalk", recovery: RecoverySnapshot())
        XCTAssertEqual(chat.messages.last?.suggestions, [])
    }

    func testParsesFencedJSON() throws {
        let parsed = try CoachChatReply.parse("```json\n" + reply(message: "Hi") + "\n```")
        XCTAssertEqual(parsed.message, "Hi")
    }
}
