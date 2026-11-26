import SwiftUI

/// 悬浮在资源管理器提示词上时显示的只读预览：标签、简介与作者。
struct PromptPreviewCard: View {
    let prompt: Prompt

    private var tags: [String] { TagText.list(prompt.tags) }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(prompt.title)
                .font(.headline)
                .lineLimit(2)

            if tags.isEmpty {
                Text("暂无标签")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            } else {
                FlowLayout(spacing: 5) {
                    ForEach(tags, id: \.self) { tag in
                        Text(tag)
                            .font(.caption2)
                            .foregroundStyle(contrastColor(for: TagStyle.hex(for: tag)))
                            .padding(.leading, 7)
                            .padding(.trailing, 11)
                            .padding(.vertical, 3)
                            .background(TagStyle.color(for: tag), in: TagBadgeShape())
                    }
                }
            }

            Divider()

            if prompt.summary.isEmpty {
                Text("暂无简介")
                    .font(.caption)
                    .italic()
                    .foregroundStyle(.tertiary)
            } else {
                Text(prompt.summary)
                    .font(.callout.italic())
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if !prompt.author.isEmpty {
                Text("作者：\(prompt.author)")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(14)
        .frame(width: 260, alignment: .leading)
    }
}