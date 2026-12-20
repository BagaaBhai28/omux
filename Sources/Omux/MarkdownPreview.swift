import SwiftUI

struct MarkdownPreview: View {
    let text: String
    @ViewState private var blocks: [Block] = []

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                ForEach(blocks.indices, id: \.self) { index in
                    blockView(blocks[index])
                }
            }
            .frame(maxWidth: 750, alignment: .leading)
            .padding(20)
            .frame(maxWidth: .infinity)
        }
        .textSelection(.enabled)
        .environment(\.openURL, OpenURLAction { url in
            Self.shouldOpenLinkInSystem(url) ? .systemAction : .discarded
        })
        .task(id: text) {
            let update = await Self.parse(text)
            if !Task.isCancelled { blocks = update }
        }
    }

    nonisolated static func shouldOpenLinkInSystem(_ url: URL) -> Bool {
        ["http", "https", "mailto"].contains(url.scheme?.lowercased() ?? "")
    }

    struct Block: Sendable {
        let identity: Int?
        let kind: PresentationIntent.Kind?
        let listMarker: String?
        let nestedLists: Int
        let quoted: Bool
        var content: AttributedString
        var tableRows: [TableRow] = []
    }

    struct TableRow: Sendable {
        let identity: Int
        let isHeader: Bool
        var cells: [AttributedString]
    }

    @ViewBuilder
    private func blockView(_ block: Block) -> some View {
        switch block.kind {
        case .header(let level):
            Text(block.content)
                .font(level == 1 ? .largeTitle : level == 2 ? .title2 : .headline)
                .fontWeight(.semibold)
                .accessibilityAddTraits(.isHeader)
        case .codeBlock:
            ScrollView(.horizontal) {
                Text(block.content)
                    .font(.system(.body, design: .monospaced))
                    .fixedSize(horizontal: true, vertical: false)
                    .padding(10)
            }
            .background(Palette.chrome, in: RoundedRectangle(cornerRadius: 5))
        case .thematicBreak: Divider()
        default:
            HStack(alignment: .firstTextBaseline, spacing: 7) {
                if block.quoted { Text("│").foregroundStyle(Palette.muted) }
                if let marker = block.listMarker { Text(marker).foregroundStyle(Palette.muted) }
                if case .table(let columns) = block.kind {
                    tableView(rows: block.tableRows, columns: columns)
                } else {
                    Text(block.content).lineSpacing(4)
                }
            }
            .padding(.leading, CGFloat(max(0, block.nestedLists - 1)) * 14)
        }
    }

    private func tableView(rows: [TableRow], columns: [PresentationIntent.TableColumn]) -> some View {
        ScrollView(.horizontal) {
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 20, verticalSpacing: 8) {
                ForEach(rows, id: \.identity) { row in
                    GridRow {
                        ForEach(columns.indices, id: \.self) { column in
                            Text(row.cells[column])
                                .fontWeight(row.isHeader ? .semibold : nil)
                                .accessibilityAddTraits(row.isHeader ? .isHeader : [])
                                .gridColumnAlignment(columnAlignment(columns[column]))
                        }
                    }
                    if row.isHeader {
                        Divider().gridCellUnsizedAxes(.horizontal)
                    }
                }
            }
            .fixedSize(horizontal: true, vertical: false)
            .padding(10)
        }
        .background(Palette.chrome, in: RoundedRectangle(cornerRadius: 5))
    }

    private func columnAlignment(_ column: PresentationIntent.TableColumn) -> HorizontalAlignment {
        switch column.alignment {
        case .center: .center
        case .right: .trailing
        default: .leading
        }
    }

    @concurrent
    static func parse(_ text: String) async -> [Block] {
        guard let markdown = try? AttributedString(markdown: text) else {
            return [Block(identity: nil, kind: nil, listMarker: nil, nestedLists: 0, quoted: false,
                          content: AttributedString(text))]
        }
        var blocks: [Block] = []
        var listItems: Set<Int> = []
        for run in markdown.runs {
            let components = run.presentationIntent?.components ?? []
            let first = components.first
            let content = AttributedString(markdown[run.range])
            if case .tableCell(let column) = first?.kind, components.count >= 3,
               case .table(let columns) = components[2].kind, columns.indices.contains(column) {
                let row = components[1]
                let table = components[2]
                if blocks.last?.identity != table.identity {
                    blocks.append(Block(identity: table.identity, kind: table.kind, listMarker: nil, nestedLists: 0,
                                        quoted: components.contains { $0.kind == .blockQuote }, content: AttributedString()))
                }
                let index = blocks.count - 1
                if blocks[index].tableRows.last?.identity != row.identity {
                    blocks[index].tableRows.append(TableRow(identity: row.identity, isHeader: row.kind == .tableHeaderRow,
                                                           cells: Array(repeating: AttributedString(), count: columns.count)))
                }
                let rowIndex = blocks[index].tableRows.count - 1
                blocks[index].tableRows[rowIndex].cells[column] += content
                continue
            }
            if let index = blocks.indices.last, blocks[index].identity == first?.identity {
                blocks[index].content += content
                continue
            }
            let lists = components.filter { $0.kind == .orderedList || $0.kind == .unorderedList }
            let item = components.first { if case .listItem = $0.kind { return true }; return false }
            let marker: String?
            if let item, case .listItem(let ordinal) = item.kind, listItems.insert(item.identity).inserted {
                marker = lists.first?.kind == .orderedList ? "\(ordinal)." : "•"
            } else { marker = nil }
            blocks.append(Block(identity: first?.identity, kind: first?.kind, listMarker: marker,
                                nestedLists: lists.count, quoted: components.contains { $0.kind == .blockQuote },
                                content: content))
        }
        return blocks
    }
}
