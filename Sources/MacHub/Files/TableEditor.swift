import AppKit
import SwiftUI

/// Tables: CSV and TSV, and the cells of Excel workbooks.
@MainActor @Observable
final class TableEditor: NSObject, FileEditor, NSTableViewDataSource, NSTableViewDelegate, NSTextFieldDelegate {
    typealias Cell = Workbook.Cell

    struct Loaded {
        var book: Workbook
        /// For CSV and TSV.
        var csv: CSVFile?, style = TextStyle()
        /// The Excel file as it was opened. Changes always go into that, so they can't end up in other rows when another app writes the file meanwhile.
        var original = Data()
    }

    /// One change of one sheet, with the way back.
    private struct Step {
        enum What {
            /// `count` is how many rows there were before.
            case row(Int, old: [String], new: [String], count: Int)
            case all(old: DataDocs.Table, new: DataDocs.Table)
        }
        let sheet: Int, what: What
    }

    /// More than this can't be shown side by side in reasonable time. The rest stays in the file.
    private static let widest = 300

    let ext: String
    let copyOnly: String?
    private(set) var sheet = 0
    private var history = History<Step>()
    /// Rows or columns can be put in and taken out only when the whole file is written anew. In Excel files, formulas would point to the wrong cells.
    let canRestructure: Bool

    @ObservationIgnored private var loaded: Loaded
    /// The rows of every sheet, as they are now.
    @ObservationIgnored private var tables: [DataDocs.Table]
    @ObservationIgnored private let scroll = NSScrollView()
    @ObservationIgnored private let table = NSTableView()

    nonisolated static func load(_ url: URL) throws -> Loaded {
        let ext = url.pathExtension.lowercased(), size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
        guard size <= 100_000_000 else { throw Converter.Failure(message: "\(url.lastPathComponent) is too big to edit here") }
        if ["csv", "tsv", "tab"].contains(ext) {
            let (text, encoding, mark) = TextFile.decode(try Data(contentsOf: url)), csv = CSVFile(text, ext: ext)
            return Loaded(book: Workbook(sheets: [Workbook.Sheet(name: "", rows: csv.rows)]), csv: csv, style: TextStyle(encoding: encoding, mark: mark, newline: nil))
        }
        // Read first: what is shown is then never newer than what is changed.
        let original = Workbook.excel.contains(ext) ? try Data(contentsOf: url) : Data()
        return Loaded(book: Workbook.excel.contains(ext) ? try Workbook.readExcel(original) : try Workbook.read(url), original: original)
    }

    /// A cell that is being typed in counts as a change, too.
    var version: Int { history.version &+ (typing ? 1 << 40 : 0) }
    private var typing = false
    var canUndo: Bool { history.canUndo }
    var canRedo: Bool { history.canRedo }
    private var isExcel: Bool { Workbook.excel.contains(ext) }

    init(_ loaded: Loaded, source: URL) {
        self.loaded = loaded
        tables = loaded.book.sheets.map(\.rows)
        let own = source.pathExtension.lowercased(), text = ["csv", "tsv", "tab"].contains(own)
        ext = text || Workbook.excel.contains(own) ? own : "xlsx"
        canRestructure = !Workbook.excel.contains(own)
        copyOnly = text || Workbook.excel.contains(own) ? nil : "Mac Hub can read this kind of sheet, but not write over it. Your changes go into a new Excel file, without the formatting."
        super.init()
        table.dataSource = self
        table.delegate = self
        table.style = .plain
        table.rowHeight = 22
        table.gridStyleMask = [.solidHorizontalGridLineMask, .solidVerticalGridLineMask]
        table.usesAlternatingRowBackgroundColors = true
        table.allowsMultipleSelection = true
        table.allowsColumnSelection = true
        table.allowsColumnReordering = false
        table.columnAutoresizingStyle = .noColumnAutoresizing
        table.target = self
        table.doubleAction = #selector(editClicked)
        table.setAccessibilityLabel("Table")
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        layOut()
    }

    // MARK: What is on show

    private var rows: DataDocs.Table { tables[sheet] }
    /// A few empty ones after the last, to write in.
    private var shownRows: Int { rows.count + 20 }

    private func layOut() {
        let count = min((rows.lazy.map(\.count).max() ?? 0) + 3, Self.widest)
        while table.tableColumns.count > count + 1 { table.removeTableColumn(table.tableColumns.last!) }
        for i in table.tableColumns.count..<(count + 1) {
            let column = NSTableColumn(identifier: .init("\(i - 1)"))      // the first has the number of the row
            column.title = i == 0 ? "" : Workbook.column(i - 1)
            column.width = i == 0 ? 48 : 120
            column.minWidth = 30
            table.addTableColumn(column)
        }
        table.reloadData()
    }

    func choose(_ new: Int) {
        guard tables.indices.contains(new), new != sheet else { return }
        finishTyping()
        sheet = new
        layOut()
        table.scrollRowToVisible(0)
    }

    private func value(_ c: Cell) -> String { rows.indices.contains(c.row) && rows[c.row].indices.contains(c.col) ? rows[c.row][c.col] : "" }

    /// Sums and the names of table columns: Excel works them out or depends on them.
    private func isLocked(_ c: Cell) -> Bool {
        let s = loaded.book.sheets[sheet]
        return isExcel && (s.formulas[c] != nil || s.headers.contains(c))
    }

    func numberOfRows(in tableView: NSTableView) -> Int { shownRows }

    func tableView(_ tableView: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
        guard let column, let col = Int(column.identifier.rawValue) else { return nil }
        let id = NSUserInterfaceItemIdentifier(col < 0 ? "number" : "cell")
        let field = tableView.makeView(withIdentifier: id, owner: nil) as? NSTextField ?? {
            let f = NSTextField()
            f.identifier = id
            f.isBordered = false
            f.drawsBackground = false
            f.focusRingType = .none
            f.usesSingleLineMode = true
            f.lineBreakMode = .byTruncatingTail
            f.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
            f.delegate = self
            return f
        }()
        if col < 0 {
            field.stringValue = "\(row + 1)"
            field.isEditable = false
            field.textColor = .secondaryLabelColor
            field.alignment = .right
            return field
        }
        let cell = Cell(row: row, col: col), locked = isLocked(cell)
        field.stringValue = value(cell)
        field.isEditable = !locked
        field.textColor = locked ? .secondaryLabelColor : .labelColor
        field.toolTip = locked ? loaded.book.sheets[sheet].formulas[cell].map { "=" + $0 } ?? "The name of a column in a table" : nil
        field.setAccessibilityLabel("\(Workbook.column(col))\(row + 1)")
        return field
    }

    // MARK: Changes

    func controlTextDidChange(_ notification: Notification) { typing = true }

    func controlTextDidEndEditing(_ notification: Notification) {
        typing = false
        guard let field = notification.object as? NSTextField, let c = cell(of: field), field.stringValue != value(c) else { return }
        enter(field.stringValue, in: c)
    }

    /// What a person typed. In Excel files, a number has to be one for Excel, too.
    func enter(_ text: String, in c: Cell, locale: Locale = .current) {
        let s = loaded.book.sheets[sheet]
        guard isExcel, !s.words.contains(c) else { return set(c, to: text) }
        let old = value(c), date = s.dates.contains(c), new = Workbook.typed(text, date: date, locale: locale)
        if (date || DataDocs.isNumber(old)), !new.isEmpty, !DataDocs.isNumber(new), Workbook.serial(new, date1904: false) == nil {
            Toast.show("“\(new.prefix(30))” isn't a \(date ? "date" : "number"), so sums leave it out", ok: false)
        }
        set(c, to: new)
        // The field still shows what was typed.
        if new != text { table.reloadData(forRowIndexes: [c.row], columnIndexes: IndexSet(0..<table.numberOfColumns)) }
    }

    private func cell(of field: NSTextField) -> Cell? {
        let row = table.row(for: field), column = table.column(for: field)
        guard row >= 0, column > 0 else { return nil }
        return Cell(row: row, col: column - 1)
    }

    @objc private func editClicked() { edit(row: table.clickedRow, column: table.clickedColumn) }

    private func edit(row: Int, column: Int) {
        guard row >= 0, row < shownRows, column > 0, column < table.numberOfColumns else { return }
        table.scrollRowToVisible(row)
        table.scrollColumnToVisible(column)
        if let next = table.view(atColumn: column, row: row, makeIfNecessary: true) as? NSTextField, next.isEditable { table.window?.makeFirstResponder(next) }
    }

    /// Return goes down and Tab goes right, as in every spreadsheet.
    func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
        guard let field = control as? NSTextField, let c = cell(of: field) else { return false }
        let to: (Int, Int)
        switch command {
        case #selector(NSResponder.insertNewline(_:)): to = (c.row + 1, c.col + 1)
        case #selector(NSResponder.insertTab(_:)): to = (c.row, c.col + 2)
        case #selector(NSResponder.insertBacktab(_:)): to = (c.row, c.col)
        default: return false
        }
        table.window?.makeFirstResponder(table)      // this ends the typing
        edit(row: to.0, column: to.1)
        return true
    }

    func set(_ c: Cell, to text: String) {
        let old = rows.indices.contains(c.row) ? rows[c.row] : []
        var new = old
        while new.count <= c.col { new.append("") }
        guard new[c.col] != text else { return }
        new[c.col] = text
        add(.row(c.row, old: old, new: new, count: rows.count))
    }

    private func add(_ what: Step.What) {
        let step = Step(sheet: sheet, what: what)
        history.add(step)
        apply(step, back: false)
    }

    private func apply(_ step: Step, back: Bool) {
        if step.sheet != sheet { sheet = step.sheet; layOut() }
        switch step.what {
        case .all(let old, let new):
            tables[sheet] = back ? old : new
            layOut()
        case .row(let row, let old, let new, let count):
            if back, row >= count { tables[sheet].removeLast(tables[sheet].count - count) } else {
                while tables[sheet].count <= row { tables[sheet].append([]) }
                tables[sheet][row] = back ? old : new
            }
            if max(old.count, new.count) + 1 > table.numberOfColumns || table.numberOfRows != shownRows { layOut() } else {
                table.reloadData(forRowIndexes: [row], columnIndexes: IndexSet(0..<table.numberOfColumns))
            }
        }
    }

    func undo() { finishTyping(); if let step = history.undo() { apply(step, back: true) } }
    func redo() { finishTyping(); if let step = history.redo() { apply(step, back: false) } }

    private func finishTyping() {
        if table.window?.firstResponder is NSTextView { table.window?.makeFirstResponder(table) }
        typing = false
    }

    func restructure(_ change: (inout DataDocs.Table) -> Void) {
        finishTyping()
        var new = rows
        change(&new)
        if new != rows { add(.all(old: rows, new: new)) }
    }

    private func insertRow() {
        let at = min(table.selectedRowIndexes.first ?? rows.count, rows.count)
        restructure { $0.insert([], at: at) }
    }

    private func deleteRows() {
        let gone = table.selectedRowIndexes
        restructure { t in for i in gone.reversed() where t.indices.contains(i) { t.remove(at: i) } }
    }

    private func insertColumn() {
        guard let at = table.selectedColumnIndexes.first.map({ max(0, $0 - 1) }) else { return say() }
        restructure { t in for i in t.indices where t[i].count > at { t[i].insert("", at: at) } }
    }

    private func deleteColumns() {
        let gone = table.selectedColumnIndexes.compactMap { $0 > 0 ? $0 - 1 : nil }
        guard !gone.isEmpty else { return say() }
        restructure { t in for i in t.indices { for c in gone.reversed() where t[i].indices.contains(c) { t[i].remove(at: c) } } }
    }

    private func say() { Toast.show("Click the letter above a column first", ok: false) }

    // MARK: Saving

    /// The cells that aren't what they were in the file.
    nonisolated static func changes(from old: DataDocs.Table, to new: DataDocs.Table) -> [Cell: String] {
        var out: [Cell: String] = [:]
        for r in 0..<max(old.count, new.count) {
            let a = old.indices.contains(r) ? old[r] : [], b = new.indices.contains(r) ? new[r] : []
            if a == b { continue }
            for c in 0..<max(a.count, b.count) {
                let was = a.indices.contains(c) ? a[c] : "", now = b.indices.contains(c) ? b[c] : ""
                if was != now { out[Cell(row: r, col: c)] = now }
            }
        }
        return out
    }

    func output() throws -> (URL) throws -> Void {
        finishTyping()
        let tables = tables, loaded = loaded
        if isExcel {
            return { out in
                var changes: [Int: [Cell: String]] = [:]
                for (i, s) in loaded.book.sheets.enumerated() { changes[i] = Self.changes(from: s.rows, to: tables[i]) }
                try loaded.book.saveChanges(changes, of: loaded.original, to: out)
            }
        }
        if ext == "xlsx" {
            let sheets = zip(loaded.book.sheets, tables).map { (name: $0.name, rows: $1) }
            return { try DataDocs.writeXLSX(sheets).write(to: $0) }
        }
        let (data, same) = loaded.style.data(loaded.csv?.text(tables[0]) ?? "")
        if !same {
            self.loaded.style = TextStyle(newline: nil)
            Toast.show("Saved as UTF-8: the old encoding doesn't have all of these letters")
        }
        return { try data.write(to: $0) }
    }

    // MARK: Views

    var canvas: AnyView { AnyView(Canvas(editor: self)) }
    var panel: AnyView { AnyView(Panel(editor: self)) }
    var sheetNames: [String] { loaded.book.sheets.enumerated().map { $1.name.isEmpty ? "Sheet \($0 + 1)" : $1.name } }

    private struct Canvas: View {
        let editor: TableEditor

        var body: some View {
            VStack(spacing: 8) {
                HostedView(view: editor.scroll)
                if editor.sheetNames.count > 1 {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(Array(editor.sheetNames.enumerated()), id: \.offset) { i, name in
                                Toggle(name, isOn: Binding(get: { editor.sheet == i }, set: { _ in editor.choose(i) })).toggleStyle(.button)
                            }
                        }
                    }
                }
            }
        }
    }

    private struct Panel: View {
        let editor: TableEditor

        var body: some View {
            Card(title: "Table", symbol: "tablecells") {
                if editor.canRestructure {
                    HStack {
                        Button("Insert Row") { editor.insertRow() }
                        Button("Delete Rows") { editor.deleteRows() }
                    }
                    HStack {
                        Button("Insert Column") { editor.insertColumn() }
                        Button("Delete Columns") { editor.deleteColumns() }
                    }
                    Hint("Double-click a cell to change it. Click the number of a row or the letter of a column to select it.")
                } else {
                    Hint("Double-click a cell to change it. Everything else in the workbook stays as it is: colours, charts and formulas. Grey cells are worked out by Excel, which does that again when it opens the file.")
                }
            }
        }
    }
}
