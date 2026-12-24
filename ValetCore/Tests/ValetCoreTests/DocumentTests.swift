import CoreGraphics
import CoreText
import Foundation
import Testing
@testable import ValetCore

@Suite struct DocumentTests {
    private let calendar: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }()
    private func day(_ s: String) -> DayDate { DayDate(string: s)! }

    @Test(arguments: [
        ("Date of expiry: 03 Mar 2027", "2027-03-03"),
        ("DATE OF EXPIRY\n03 MAR/MARS 2027", "2027-03-03"),
        ("Date of issue   Date of expiry\n04/03/2017   03/04/2027", "2027-04-03"),
        ("Valid from 1 January 2026 to 31 December 2026", "2026-12-31"),
        ("Policy expires on December 5th, 2026", "2026-12-05"),
        ("Valid until 2027-02-28", "2027-02-28"),
        ("Expires 12/25/2026", "2026-12-25"),
        ("Warranty valid till 09.08.2028", "2028-08-09"),
    ])
    func findsTheExpiry(text: String, expected: String) {
        #expect(DocumentDates.expiry(in: text, dayFirst: true) == day(expected))
    }

    @Test func monthFirstAndNoGuess() {
        #expect(DocumentDates.expiry(in: "Expires 03/04/2027", dayFirst: false) == day("2027-03-04"))
        #expect(DocumentDates.expiry(in: "Date of birth 03/04/1990\nIssued 1 May 2020", dayFirst: true) == nil)
        #expect(DocumentDates.expiry(in: "Expires 31/02/2027", dayFirst: true) == nil)
        #expect(DocumentDates.expiry(in: "", dayFirst: true) == nil)
    }

    @Test func remindsOncePerExpiryAndAgainAfterRenewal() throws {
        let database = try ValetDatabase.inMemory()
        let store = DocumentStore(database: database), todos = ToDoStore(database: database)
        let id = try store.add(title: " Passport ", expires: day("2027-03-03"), leadDays: 30, path: nil)
        func remind(_ on: String) throws -> [ToDo] { try store.remind(today: day(on), todos: todos, calendar: calendar) }
        #expect(try remind("2027-01-31").isEmpty)
        let made = try remind("2027-02-01")
        #expect(made.map(\.title) == ["Renew Passport"])
        #expect(made.first?.notes == "Expires 3 Mar 2027")
        #expect(made.first?.due == day("2027-02-01") && made.first?.source == .document)
        #expect(ToDoCopy.meta(try #require(made.first)) == "From your documents · Expires 3 Mar 2027")
        #expect(try remind("2027-02-02").isEmpty)
        try store.update(id, title: "Passport", expires: day("2027-03-03"), leadDays: 60, path: nil)
        #expect(try remind("2027-02-03").isEmpty)
        try store.update(id, title: "Passport", expires: day("2037-03-03"), leadDays: 30, path: nil)
        #expect(try remind("2027-02-03").isEmpty)
        #expect(try remind("2037-02-20").count == 1)
        #expect(try todos.open().count == 2)
    }

    @Test func alreadyExpiredRemindsAtOnce() throws {
        let database = try ValetDatabase.inMemory()
        let store = DocumentStore(database: database)
        try store.add(title: "Insurance", expires: day("2026-01-02"), leadDays: 7, path: nil)
        let made = try store.remind(today: day("2026-12-24"), todos: ToDoStore(database: database), calendar: calendar)
        #expect(made.first?.notes == "Expired 2 Jan 2026")
    }

    @Test func soonestFirstBlankRefusedAndDeleteKeepsToDos() throws {
        let database = try ValetDatabase.inMemory()
        let store = DocumentStore(database: database), todos = ToDoStore(database: database)
        try store.add(title: "B", expires: day("2028-01-01"), leadDays: 30, path: nil)
        let a = try store.add(title: "A", expires: day("2027-01-01"), leadDays: 30, path: "/x/warranty card.pdf")
        #expect(try store.all().map(\.title) == ["A", "B"])
        #expect(throws: ToDoError.emptyTitle) { try store.add(title: " ", expires: day("2027-01-01"), leadDays: 1, path: nil) }
        #expect(try HistorySearch(database: database, calendar: calendar).find("warranty").map(\.kind) == [.document])
        try store.remind(today: day("2026-12-24"), todos: todos, calendar: calendar)
        try store.delete(a)
        #expect(try store.all().map(\.title) == ["B"])
        #expect(try todos.open().count == 1)
    }

    /// A PDF with real text, and one that is only a picture of text.
    @Test(arguments: [false, true]) func readsAPDFOnThisMac(scanned: Bool) async throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "doc-\(UUID().uuidString).pdf")
        var box = CGRect(x: 0, y: 0, width: 600, height: 300)
        let line = CTLineCreateWithAttributedString(NSAttributedString(
            string: "Policy valid until 14 Aug 2028",
            attributes: [.init(kCTFontAttributeName as String): CTFontCreateWithName("Helvetica" as CFString, 30, nil)]))
        func draw(_ context: CGContext) {
            context.textPosition = CGPoint(x: 40, y: 150)
            CTLineDraw(line, context)
        }
        let pdf = try #require(CGContext(url as CFURL, mediaBox: &box, nil))
        pdf.beginPDFPage(nil)
        if scanned {
            let bitmap = try #require(CGContext(data: nil, width: 600, height: 300, bitsPerComponent: 8, bytesPerRow: 0,
                                                space: CGColorSpaceCreateDeviceRGB(),
                                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            bitmap.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
            bitmap.fill(box)
            draw(bitmap)
            pdf.draw(try #require(bitmap.makeImage()), in: box)
        } else {
            draw(pdf)
        }
        pdf.endPDFPage()
        pdf.closePDF()
        let text = try await DocumentReader.text(in: url)
        #expect(DocumentDates.expiry(in: text, dayFirst: true) == day("2028-08-14"))
    }

    @Test func aLongCapturedLineKeepsItsWholeText() {
        let long = String(repeating: "word ", count: 60).trimmingCharacters(in: .whitespaces)
        #expect(SortJob.plain(long).notes == long)
        #expect(SortJob.plain("Pay rent").notes == "")
    }
}
