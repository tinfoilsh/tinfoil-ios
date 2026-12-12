import Testing
import UIKit
@testable import TinfoilChat

/// Rows of one height, enough of them to scroll.
private final class Rows: NSObject, UITableViewDataSource, UITableViewDelegate {
    static let count = 40
    static let height: CGFloat = 50

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { Self.count }
    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell { UITableViewCell() }
    func tableView(_ tableView: UITableView, heightForRowAt indexPath: IndexPath) -> CGFloat { Self.height }
}

/// A table of messages on screen, with a text view where a row would hold
/// a field or its text.
@MainActor
private struct Fixture {
    static let tableHeight: CGFloat = 400
    let window: UIWindow
    let table: MessageListTableView
    let text: UITextView
    private let rows = Rows()

    init(textAt y: CGFloat, height: CGFloat = 20, editable: Bool = true) throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        window = UIWindow(windowScene: scene)
        table = MessageListTableView(frame: CGRect(x: 0, y: 0, width: 300, height: Self.tableHeight), style: .plain)
        table.contentInsetAdjustmentBehavior = .never
        table.dataSource = rows
        table.delegate = rows
        window.addSubview(table)
        window.makeKeyAndVisible()
        table.reloadData()
        table.layoutIfNeeded()
        text = UITextView(frame: CGRect(x: 20, y: y, width: 260, height: height))
        text.isEditable = editable
        text.isScrollEnabled = false
        table.addSubview(text)
    }

    /// Gives the text view the keyboard, with the table back at its top:
    /// the system scrolls a field it gives the keyboard to into view.
    func focus() throws {
        try #require(text.becomeFirstResponder())
        table.layer.removeAllAnimations()
        table.setContentOffset(.zero, animated: false)
    }

    /// Puts the keyboard and the table away.
    func close() {
        text.resignFirstResponder()
        window.isHidden = true
    }
}

@Suite("Typing in a row of the messages")
@MainActor
struct MessageListTableViewTests {
    @Test func theLineTypedInAFieldKeepsItsDistanceFromTheEdgeOfTheMessages() throws {
        let fixture = try Fixture(textAt: 600)
        defer { fixture.close() }
        let line = fixture.text.frame
        let margin = Constants.UI.typedLineScrollMargin

        // With no field taking the keyboard, a rect scrolls to the edge.
        fixture.table.scrollRectToVisible(line, animated: false)
        #expect(fixture.table.contentOffset.y == line.maxY - Fixture.tableHeight)

        try fixture.focus()
        fixture.table.scrollRectToVisible(line, animated: false)
        #expect(fixture.table.contentOffset.y == line.maxY + margin - Fixture.tableHeight)
        // And from the top edge, for a line above what shows.
        fixture.table.setContentOffset(CGPoint(x: 0, y: 1000), animated: false)
        fixture.table.scrollRectToVisible(line, animated: false)
        #expect(fixture.table.contentOffset.y == line.minY - margin)
    }

    @Test func aFieldThatGrowsPastTheEdgeOfTheMessagesScrollsBackIntoView() throws {
        let fixture = try Fixture(textAt: 370)
        defer { fixture.close() }
        try fixture.focus()
        #expect(fixture.table.contentOffset.y == 0)

        // The field takes a second line, and its row grows by it.
        fixture.text.frame.size.height = 40
        fixture.table.contentSize.height += 20
        #expect(fixture.table.contentOffset.y == fixture.text.frame.maxY + Constants.UI.typedLineScrollMargin - Fixture.tableHeight)
    }

    @Test func rowsThatGrowLeaveAReaderWhoTypesInNoneOfThemInPlace() throws {
        // Text that is only selected takes the keyboard's commands, not its
        // typing.
        let fixture = try Fixture(textAt: 370, height: 40, editable: false)
        defer { fixture.close() }
        fixture.table.contentSize.height += 20
        #expect(fixture.table.contentOffset.y == 0)

        fixture.text.isSelectable = true
        try fixture.focus()
        fixture.table.contentSize.height += 20
        #expect(fixture.table.contentOffset.y == 0)
    }
}
