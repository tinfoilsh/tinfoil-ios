import SwiftUI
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

@MainActor
private final class WorkRows: NSObject, UITableViewDataSource {
    let expansion = WorkStepExpansion()
    let rowID = "work"

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { 1 }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = UITableViewCell()
        let thought = WorkStep.thinking(content: "Planning", isThinking: false, duration: 1, startedAt: nil)
        let run = WorkRun(steps: Array(repeating: thought, count: 12))
        cell.contentConfiguration = UIHostingConfiguration {
            WorkBox(
                run: run, rowId: self.rowID, isActive: false, isStreaming: false, isDarkMode: false,
                thinkingSummary: nil, webSearchSummary: nil, expansion: self.expansion
            )
        }
        .minSize(width: 0, height: 0)
        .margins(.all, 0)
        return cell
    }
}

@MainActor
struct WorkRowLayoutTests {
    @Test(.timeLimit(.minutes(1)))
    func openingAndClosingWorkResizesTheCellInTheSameFrameAsItsContents() async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        let table = MessageListTableView(frame: CGRect(x: 0, y: 0, width: 320, height: 360), style: .plain)
        let rows = WorkRows()
        table.dataSource = rows
        table.contentInsetAdjustmentBehavior = .never
        table.rowHeight = UITableView.automaticDimension
        table.estimatedRowHeight = Constants.HeightEstimation.fallbackHeight
        window.addSubview(table)
        window.isHidden = false
        defer { window.isHidden = true }
        table.layoutIfNeeded()
        let cell = try #require(table.cellForRow(at: IndexPath(row: 0, section: 0)))
        let (frames, next) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let updates = UIUpdateLink(view: table) { _, _ in next.yield() }
        updates.requiresContinuousUpdates = true
        updates.isEnabled = true
        defer { updates.isEnabled = false }
        let maximumFrames = 90
        for await _ in frames.prefix(maximumFrames) where cell.layer.presentation() != nil { break }
        let collapsedHeight = cell.bounds.height
        let top = cell.frame.minY - table.contentOffset.y
        for expanding in [true, false] {
            rows.expansion.toggle(rows.rowID)
            for await _ in frames.prefix(maximumFrames) where (cell.bounds.height > collapsedHeight) == expanding { break }
            try #require((cell.bounds.height > collapsedHeight) == expanding)
            let visible = try #require(cell.layer.presentation()?.frame)
            #expect(abs(visible.height - cell.bounds.height) < 1)
            #expect(abs(visible.minY - table.contentOffset.y - top) < 1)
        }
    }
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
