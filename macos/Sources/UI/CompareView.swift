import SwiftUI

/// 版本预览里的左右对照。默认关闭，只在用户切到「对照」时出现。
struct CompareView: View {
    let old: Revision
    let new: Revision
    let title: String
    let onClose: () -> Void

    private let result: CompareResult

    init(old: Revision, new: Revision, title: String = "", onClose: @escaping () -> Void) {
        self.old = old
        self.new = new
        self.title = title
        self.onClose = onClose
        self.result = TextDiff.compare(old: old.body, new: new.body)
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            if result.rows.isEmpty {
                ContentUnavailableView("正文相同", systemImage: "equal.circle",
                                       description: Text("两版正文没有差异"))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                GeometryReader { geometry in
                    let cellWidth = max(110, (geometry.size.width - 56 - 1) / 2)
                    VStack(spacing: 0) {
                        columnHeader(cellWidth: cellWidth)
                        Divider()
                        ScrollView {
                            VStack(spacing: 0) {
                                ForEach(result.rows) { row in
                                    CompareRowView(row: row, cellWidth: cellWidth)
                                }
                            }
                            .padding(.vertical, 6)
                            .frame(maxWidth: .infinity, alignment: .topLeading)
                        }
                        .scrollIndicators(.visible)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Color(nsColor: .textBackgroundColor))
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                if !title.isEmpty {
                    Text(title)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                Text("对照").font(.headline)
                Text("#\(old.number) → #\(new.number)")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Text("\(result.rows.count) 个对照行 · A 共 \(result.oldLineCount) 行 · B 共 \(result.newLineCount) 行")
                    .font(.caption2)
                    .foregroundStyle(result.complete ? Color.green : Color.red)
                Spacer()
                Button("退出对照") { onClose() }
                    .buttonStyle(.plain)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            HStack(spacing: 12) {
                legend("~", "小改", .orange)
                legend("±", "标题/格式", .blue)
                legend("⇄", "改写", .secondary)
                legend("+", "新增", .green)
                Spacer()
                Text("向下滚动查看全部")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 9)
        .background(Color(nsColor: .textBackgroundColor))
    }

    private func columnHeader(cellWidth: CGFloat) -> some View {
        HStack(spacing: 0) {
            Color.clear.frame(width: 56, height: 1)
            Text("旧 #\(old.number)\(old.versionName.isEmpty ? "" : " · \(old.versionName)")")
                .padding(.horizontal, 10)
                .frame(width: cellWidth, alignment: .leading)
                .help(old.createdAt.formatted(date: .abbreviated, time: .shortened))
            Rectangle().fill(Color.primary.opacity(0.08)).frame(width: 1, height: 16)
            Text("新 #\(new.number)\(new.versionName.isEmpty ? "" : " · \(new.versionName)")")
                .padding(.horizontal, 10)
                .frame(width: cellWidth, alignment: .leading)
                .help(new.createdAt.formatted(date: .abbreviated, time: .shortened))
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .padding(.vertical, 6)
        .background(Color.primary.opacity(0.035))
    }

    private func legend(_ symbol: String, _ label: String, _ color: Color) -> some View {
        HStack(spacing: 4) {
            Text(symbol).font(.caption.bold()).foregroundStyle(color)
            Text(label).font(.caption2).foregroundStyle(.secondary)
        }
    }
}

private struct CompareRowView: View {
    let row: CompareRow
    let cellWidth: CGFloat

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            gutter
                .frame(width: 56)
            cell(row.old)
                .frame(width: cellWidth, alignment: .leading)
            cell(row.new)
                .frame(width: cellWidth, alignment: .leading)
        }
        .overlay(alignment: .leading) {
            Rectangle()
                .fill(Color.primary.opacity(0.08))
                .frame(width: 1)
                .offset(x: 56 + cellWidth)
        }
        .background(background)
        .overlay(alignment: .top) {
            Rectangle().fill(Color.primary.opacity(0.06)).frame(height: 1)
        }
    }

    private var gutter: some View {
        VStack(spacing: 4) {
            Text(row.status.rawValue)
                .font(.caption.bold())
                .foregroundStyle(statusColor)
                .frame(width: 24, height: 24)
                .background(statusColor.opacity(0.14), in: RoundedRectangle(cornerRadius: 6))
            Text(LocalizedStringKey(row.status.label))
                .font(.system(size: 9))
                .foregroundStyle(.secondary)
            Text(ids(row.old))
                .font(.system(size: 8, design: .monospaced))
                .foregroundStyle(.tertiary)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            Text(ids(row.new))
                .font(.system(size: 8, design: .monospaced))
                .foregroundStyle(.tertiary)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity)
    }

    private func cell(_ lines: [CompareLine]) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            if lines.isEmpty {
                Text("（无）")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            } else {
                ForEach(lines) { line in
                    lineView(line)
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func lineView(_ line: CompareLine) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 2) {
            if !line.marker.isEmpty {
                Text(line.marker)
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(.tertiary)
            }
            Text(attributed(line))
                .font(.system(size: 12))
                .textSelection(.enabled)
            if !line.trailing.isEmpty {
                Text(line.trailing)
                    .font(.system(size: 12))
                    .foregroundStyle(.tertiary)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private func attributed(_ line: CompareLine) -> AttributedString {
        var result = AttributedString()
        for segment in line.segments {
            var part = AttributedString(segment.text)
            switch segment.kind {
            case .equal:
                break
            case .deletion:
                part.backgroundColor = Color.red.opacity(0.16)
                part.foregroundColor = .red
            case .insertion:
                part.backgroundColor = Color.green.opacity(0.16)
                part.foregroundColor = .green
            }
            result += part
        }
        return result
    }

    private func ids(_ lines: [CompareLine]) -> String {
        guard let first = lines.first else { return "—" }
        guard lines.count > 1, let last = lines.last else { return first.id }
        return "\(first.id)–\(last.id)"
    }

    private var statusColor: Color {
        switch row.status {
        case .same: .secondary
        case .modified: .orange
        case .format: .blue
        case .rewrite: .secondary
        case .deleted: .red
        case .inserted: .green
        }
    }

    private var background: Color {
        switch row.status {
        case .same: .clear
        case .modified: Color.orange.opacity(0.035)
        case .format: Color.blue.opacity(0.035)
        case .rewrite: Color.primary.opacity(0.022)
        case .deleted: Color.red.opacity(0.04)
        case .inserted: Color.green.opacity(0.04)
        }
    }
}
