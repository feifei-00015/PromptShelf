import Foundation

/// 首次启动写入的示例提示词。
///
/// 一共两条：
/// 1.「周报生成」—— 从一句话长成带分支、合并、灰色节点和多段占位符的版本树，用来演示真实的演化过程；
/// 2.「风格与禁止事项」—— 前两条卡片已经在工作台里，直接点「生成预览」就能看到拼接效果。
///
/// 示例数据随安装写入一次，用户删除后不会再出现（`meta` 表里留一个标记）。
enum SeedData {
    static let markerKey = "seed"
    static let markerValue = "installed"

    /// 只在首次启动时写入。测试与冒烟启动不会经过这里。
    static func installIfNeeded(in repository: PromptRepository) throws {
        if try repository.metaValue(markerKey) != nil { return }
        guard try repository.promptCount() == 0 else {
            try repository.setMetaValue(markerKey, markerValue)
            return
        }
        try repository.transaction {
            try install(in: repository)
            try repository.setMetaValue(markerKey, markerValue)
        }
    }

    // MARK: - 写入

    private static func install(in repository: PromptRepository) throws {
        let folderID = try repository.insertFolder(name: "示例", parentID: nil)
        let weekly = WeeklyReport.data
        let weeklyID = try buildPrompt(in: repository, folderID: folderID,
                                       title: weekly.title, tags: weekly.tags,
                                       promptSummary: weekly.summary,
                                       branchOrigins: weekly.branchOrigins,
                                       folds: weekly.folds, headKey: weekly.headKey,
                                       nodes: weekly.nodes)
        let style = StyleRules.data
        let styleID = try buildPrompt(in: repository, folderID: folderID,
                                      title: style.title, tags: style.tags,
                                      promptSummary: style.summary,
                                      branchOrigins: style.branchOrigins,
                                      folds: style.folds, headKey: style.headKey,
                                      nodes: style.nodes)
        try seedWorkbench(in: repository,
                          weeklyID: weeklyID, weeklyBody: weekly.headBody,
                          styleID: styleID, styleBody: style.headBody)
        try seedQuickBall(in: repository, weeklyID: weeklyID, styleID: styleID)
    }

    private struct PromptSeed {
        var title: String
        var tags: String
        var summary: String
        var branchOrigins: [String: String]
        var folds: [FoldSeed]
        var headKey: String
        var nodes: [Node]
        var headBody: String { nodes.first { $0.key == headKey }?.body ?? "" }
    }

    private struct FoldSeed {
        var branch: String
        var first: String
        var last: String
        var count: Int
    }

    private struct Node {
        var key: String
        var number: Int
        var name: String
        var summary: String
        var details: String
        var body: String
        var branch: String
        var parent: String?
        var archived: Bool
        var locked: Bool
        var mergedFrom: String?
        /// 距离安装时间多少天，用来造出自然的提交时间线。
        var daysAgo: Double

        init(key: String, number: Int, name: String, summary: String, details: String,
             body: String, branch: String = "main", parent: String? = nil,
             archived: Bool = false, locked: Bool = false, mergedFrom: String? = nil,
             daysAgo: Double) {
            self.key = key
            self.number = number
            self.name = name
            self.summary = summary
            self.details = details
            self.body = body
            self.branch = branch
            self.parent = parent
            self.archived = archived
            self.locked = locked
            self.mergedFrom = mergedFrom
            self.daysAgo = daysAgo
        }
    }

    private static func buildPrompt(in repository: PromptRepository, folderID: Int,
                                    title: String, tags: String, promptSummary: String,
                                    branchOrigins: [String: String], folds: [FoldSeed],
                                    headKey: String, nodes: [Node]) throws -> Int {
        let ordered = nodes.sorted { $0.number < $1.number }
        guard let last = ordered.last else { throw StoreError.invalidInput("示例数据为空") }
        let now = Date()
        func time(_ daysAgo: Double) -> Date { now.addingTimeInterval(-daysAgo * 86_400) }

        // 草稿停在工作起点（定稿节点）上，而不是版本号最大的那个支线节点。
        let head = ordered.first { $0.key == headKey } ?? last
        let promptID = try repository.insertSeedPrompt(
            folderID: folderID, title: title, body: head.body, tags: tags,
            summary: promptSummary, author: "PromptShelf 示例", savedAt: time(head.daysAgo))

        let mainBranchID = try repository.insertBranch(promptID: promptID, name: "main", tipID: nil, originID: nil)
        var branchIDs: [String: Int] = ["main": mainBranchID]
        var revisionIDs: [String: Int] = [:]

        for node in ordered {
            var branchID = branchIDs[node.branch]
            if branchID == nil {
                guard let originKey = branchOrigins[node.branch],
                      let originID = revisionIDs[originKey] else {
                    throw StoreError.invalidInput("示例分支缺少起点")
                }
                let created = try repository.insertBranch(promptID: promptID, name: node.branch,
                                                          tipID: originID, originID: originID)
                branchIDs[node.branch] = created
                branchID = created
            }
            let parentID = node.parent.flatMap { revisionIDs[$0] }
            let revisionID = try repository.insertRevision(
                promptID: promptID, number: node.number, title: title, body: node.body, tags: tags,
                createdAt: time(node.daysAgo), parentID: parentID, branchID: branchID,
                versionName: node.name, summary: node.summary, details: node.details,
                styles: [], locked: node.locked,
                mergedFromID: node.mergedFrom.flatMap { revisionIDs[$0] }, pending: false)
            revisionIDs[node.key] = revisionID
            if node.archived { try repository.setArchived(revisionID: revisionID, archived: true) }
        }

        for (name, branchID) in branchIDs {
            guard let tip = ordered.last(where: { $0.branch == name && !$0.archived }),
                  let tipID = revisionIDs[tip.key] else { continue }
            try repository.updateBranchTip(branchID: branchID, tipID: tipID)
        }

        for fold in folds {
            guard let branchID = branchIDs[fold.branch],
                  let firstID = revisionIDs[fold.first],
                  let lastID = revisionIDs[fold.last] else { continue }
            try repository.insertFoldGroup(promptID: promptID, branchID: branchID,
                                           firstID: firstID, lastID: lastID, count: fold.count)
        }

        guard let headID = revisionIDs[headKey] else { throw StoreError.invalidInput("示例缺少定稿节点") }
        try repository.setPromptHead(promptID: promptID, branchID: mainBranchID,
                                     baseRevisionID: headID, nextNumber: last.number + 1)
        return promptID
    }

    private static func seedWorkbench(in repository: PromptRepository,
                                      weeklyID: Int, weeklyBody: String,
                                      styleID: Int, styleBody: String) throws {
        let cards = [
            WorkbenchModule(name: "周报生成", color: WorkbenchState.colors[0],
                            body: weeklyBody, sourceID: weeklyID),
            WorkbenchModule(name: "风格与禁止事项", color: WorkbenchState.colors[1],
                            body: styleBody, sourceID: styleID)
        ]
        let data = try JSONEncoder().encode(WorkbenchState(cards: cards))
        try repository.saveWorkbenchJSON(String(decoding: data, as: UTF8.self))
    }

    private static func seedQuickBall(in repository: PromptRepository,
                                      weeklyID: Int, styleID: Int) throws {
        let settings = QuickBallSettings(enabled: true, slots: [weeklyID, styleID])
        let data = try JSONEncoder().encode(settings)
        try repository.saveQuickBallJSON(String(decoding: data, as: UTF8.self))
    }

    // MARK: - 示例一：周报生成

    private enum WeeklyReport {
        static let title = "周报生成"
        static let tags = "写作, 汇报"
        static let summary = "把一周的零散工作整理成一份能直接发给上级的周报：分结果、进度、风险，需要人填的地方留成占位符。"
        static let headKey = "v13"
        static let branchOrigins = ["管理者版": "v08", "一页版": "v13", "表格版": "v02"]
        static let folds = [
            FoldSeed(branch: "main", first: "v03", last: "v04", count: 2),
            FoldSeed(branch: "管理者版", first: "v09", last: "v10", count: 2)
        ]

        static let simple = """
        帮我写一份这周的周报，分成三部分：本周完成、进行中、下周计划。
        语气客观，不夸大成绩，不写“赋能”“闭环”这类套话。
        """

        static let withLimit = simple + "\n每一部分不超过四条，每条一句话。"

        static let withPlaceholders = """
        我是【姓名（c2）】，负责【项目名（c3）】。请根据我本周的工作内容，帮我写一份【汇报周期（c4）】的周报，分成三部分：本周完成、进行中、下周计划。
        语气客观，不夸大成绩，不写“赋能”“闭环”这类套话。
        每一部分不超过四条，每条一句话。
        """

        static let withNumbers = """
        我是【姓名（c2）】，负责【项目名（c3）】。请根据我本周的工作内容，帮我写一份【汇报周期（c4）】的周报，分成三部分：本周完成、进行中、下周计划。

        要求：
        1. 语气客观，不夸大成绩，不写“赋能”“闭环”这类套话。
        2. 每一部分不超过四条，每条一句话。
        3. 用具体数字和结果代替“积极推进”“大幅提升”这类形容词。
        """

        static let withRisk = """
        我是【姓名（c2）】，负责【项目名（c3）】。请根据我本周的工作内容，帮我写一份【汇报周期（c4）】的周报。

        结构：
        1. 本周完成
        2. 进行中
        3. 下周计划
        4. 风险与需要协调的事项

        要求：
        1. 语气客观，不夸大成绩，不写“赋能”“闭环”这类套话。
        2. 每一部分不超过四条，每条一句话。
        3. 用具体数字和结果代替“积极推进”“大幅提升”这类形容词。
        """

        static let manager = """
        我是【姓名（c2）】，负责【项目名（c3）】。请根据我本周的工作内容，帮我写一份【汇报周期（c4）】的周报，读者是我的直属上级。

        结构：
        1. 本周完成（只写结果，不写过程）
        2. 进行中（写清预计完成时间）
        3. 风险与阻塞（每条附当前状态）
        4. 需要你支持或决策的事项

        要求：
        1. 语气客观，不夸大成绩，不写“赋能”“闭环”这类套话。
        2. 每一部分不超过四条，每条一句话。
        3. 用具体数字和结果代替“积极推进”“大幅提升”这类形容词。
        """

        static let managerRisk = manager + """

        4. 风险按高 / 中 / 低标注，并说明如果不管会有什么后果。
        """

        static let managerDecision = managerRisk + """
        5. 最后单独列出“需要你决策”：每项写清选项 A / B 和我倾向哪一个。
        """

        static let final = """
        我是【姓名（c2）】，负责【项目名（c3）】。请根据我本周的工作内容，帮我写一份【汇报周期（c4）】的周报，读者是我的直属上级，会抄送给项目组。

        结构：
        1. 本周完成：只写结果，用具体数字说明。
        2. 进行中：写清当前进度和预计完成时间。
        3. 下周计划：不超过四条。
        4. 风险与阻塞：按高 / 中 / 低标注，并说明如果不管会有什么后果。
        5. 需要决策：每项给出选项 A / B 和我倾向的一个。

        要求：
        1. 语气客观，不夸大成绩，不写“赋能”“闭环”“抓手”这类套话。
        2. 每一部分不超过四条，每条一句话。
        3. 没写清楚的地方用【待补充（c5）】占位，不要替我编造数据。
        """

        static let onePager = """
        我是【姓名（c2）】，负责【项目名（c3）】。请把下面的内容压缩成一页以内的摘要，给只看一分钟的领导：
        1. 三件最重要的结果
        2. 一个最大的风险
        3. 一件需要他决策的事

        （在这里粘贴我的周报草稿）
        """

        static let conclusionOnly = """
        我是【姓名（c2）】，负责【项目名（c3）】。请只输出结论，不要前言，也不要总结：
        1. 三件最重要的结果
        2. 一个最大的风险
        3. 一件待决策的事
        每项一行，不超过 60 字。
        """

        static let nodes: [Node] = [
            Node(key: "v01", number: 1, name: "初版",
                 summary: "先把需求记下来",
                 details: "只有一句话，每次都要重新交代格式。",
                 body: "帮我写一份这周的周报。", daysAgo: 22),

            Node(key: "v02", number: 2, name: "三段",
                 summary: "固定成三段结构",
                 details: "从“随便写”改成固定三段：本周完成、进行中、下周计划，省掉每次的交代。",
                 body: "帮我写一份这周的周报，分成三部分：本周完成、进行中、下周计划。",
                 parent: "v01", daysAgo: 21),

            Node(key: "v03", number: 3, name: "语气",
                 summary: "加一句语气要求",
                 details: "之前生成的周报太爱用形容词，补一句约束。",
                 body: simple, parent: "v02", daysAgo: 20),

            Node(key: "v04", number: 4, name: "限字数",
                 summary: "限制每部分条数",
                 details: "条数太多上级不会看，加上篇幅限制。",
                 body: withLimit, parent: "v03", daysAgo: 19),

            Node(key: "v05", number: 5, name: "表格版",
                 summary: "试过表格输出，放弃",
                 details: "从「三段」拉了个分支试表格，贴进飞书会散架，放弃；节点变灰留在这里当记录。",
                 body: """
                 帮我写一份这周的周报，用表格输出，三列：本周完成、进行中、下周计划。
                 语气客观，不夸大成绩，不写套话。
                 """,
                 branch: "表格版", parent: "v02", archived: true, daysAgo: 18),

            Node(key: "v06", number: 6, name: "占位符",
                 summary: "姓名、项目、周期改成占位符",
                 details: "复制出去再填，不用每次改死文字。",
                 body: withPlaceholders, parent: "v04", daysAgo: 17),

            Node(key: "v07", number: 7, name: "用数字",
                 summary: "要求写数字，不写形容词",
                 details: "加第 3 条，逼它给出可核对的结果。",
                 body: withNumbers, parent: "v06", daysAgo: 16),

            Node(key: "v08", number: 8, name: "风险栏",
                 summary: "补一栏风险和需要协调的事",
                 details: "只写成绩不像周报，加第四部分；这一版之后拉出了「管理者版」分支。",
                 body: withRisk, parent: "v07", daysAgo: 14),

            Node(key: "v09", number: 9, name: "管理者",
                 summary: "换个读者，重写结构",
                 details: "同一份内容给上级看，要按“结果 + 阻塞”组织。",
                 body: manager, branch: "管理者版", parent: "v08", daysAgo: 12),

            Node(key: "v10", number: 10, name: "分级",
                 summary: "风险标注等级",
                 details: "不标等级，上级分不清哪条要马上处理。",
                 body: managerRisk, branch: "管理者版", parent: "v09", daysAgo: 11),

            Node(key: "v11", number: 11, name: "决策",
                 summary: "决策事项单独列一段",
                 details: "决策项埋在段落里容易被漏掉，提到最后一段。",
                 body: managerDecision, branch: "管理者版", parent: "v10", daysAgo: 10),

            Node(key: "v12", number: 12, name: "并入",
                 summary: "把管理者版并回主线",
                 details: "三处改动并回来：只写结果、风险分级、决策单列。",
                 body: managerDecision, parent: "v08", locked: true,
                 mergedFrom: "v11", daysAgo: 8),

            Node(key: "v13", number: 13, name: "定稿",
                 summary: "定稿",
                 details: "合并后统一措辞，补一条“不许编数据”。",
                 body: final, parent: "v12", daysAgo: 6),

            Node(key: "v14", number: 14, name: "一页版",
                 summary: "给“只要一页纸”的领导拉了新分支",
                 details: "他不看过程，只想一分钟知道结果、风险和要他拍板的事。",
                 body: onePager, branch: "一页版", parent: "v13", daysAgo: 4),

            Node(key: "v15", number: 15, name: "只结论",
                 summary: "去掉铺垫，只留结论",
                 details: "上一版还有客套，这版直接删掉。",
                 body: conclusionOnly, branch: "一页版", parent: "v14", daysAgo: 2)
        ]

        static let data = PromptSeed(title: title, tags: tags, summary: summary,
                                     branchOrigins: branchOrigins, folds: folds,
                                     headKey: headKey, nodes: nodes)
    }

    // MARK: - 示例二：风格与禁止事项

    private enum StyleRules {
        static let title = "风格与禁止事项"
        static let tags = "通用, 约束"
        static let summary = "写东西前先贴在前面的一段：要求短句、结论先行、数据优先，并列出不能说的话。工作台里已经和「周报生成」拼在一起。"
        static let headKey = "s02"
        static let branchOrigins: [String: String] = [:]
        static let folds: [FoldSeed] = []

        static let nodes: [Node] = [
            Node(key: "s01", number: 1, name: "初版",
                 summary: "先列最基本的几条",
                 details: "从自己的写作习惯里抄下来，先能用。",
                 body: """
                 风格：
                 1. 用短句，一句话说一件事。
                 2. 先给结论，再给理由。

                 禁止：
                 1. 不使用“赋能”“闭环”“抓手”“颗粒度”这类黑话。
                 2. 不编造数据，不确定就标【待核实（c5）】。
                 """,
                 daysAgo: 13),

            Node(key: "s02", number: 2, name: "补齐",
                 summary: "补标点规范和禁止事项",
                 details: "中文标点、中英文之间留空格；禁止事项补到四条。",
                 body: """
                 风格：
                 1. 用短句，一句话说一件事。
                 2. 先给结论，再给理由。
                 3. 数据优先：能用数字说明的地方不用形容词。
                 4. 中文全角标点，中英文之间留一个空格。

                 禁止：
                 1. 不使用“赋能”“闭环”“抓手”“颗粒度”这类黑话。
                 2. 不编造数据、不虚构引用来源；不确定就写【待核实（c5）】。
                 3. 不做无根据的褒奖，不用“非常”“极其”这类程度词。
                 4. 不写开场寒暄和结尾总结。
                 """,
                 parent: "s01", daysAgo: 7)
        ]

        static let data = PromptSeed(title: title, tags: tags, summary: summary,
                                     branchOrigins: branchOrigins, folds: folds,
                                     headKey: headKey, nodes: nodes)
    }
}