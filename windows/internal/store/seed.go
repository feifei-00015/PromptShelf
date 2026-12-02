package store

import (
	"encoding/json"
	"sort"

	"promptshelf/internal/domain"
)

// The first-launch example data. Two prompts and a pre-arranged workbench are
// written exactly once; deleting them never brings them back (a meta marker
// remembers the installation).
const (
	seedMarkerKey   = "seed"
	seedMarkerValue = "installed"
)

type seedFold struct {
	branch string
	first  string
	last   string
	count  int
}

type seedNode struct {
	key        string
	number     int
	name       string
	summary    string
	details    string
	body       string
	branch     string
	parent     string
	mergedFrom string
	archived   bool
	locked     bool
	daysAgo    float64
}

type seedPrompt struct {
	title         string
	tags          string
	summary       string
	branchOrigins map[string]string
	folds         []seedFold
	headKey       string
	nodes         []seedNode
}

func (s *Store) InstallSeedIfNeeded() error {
	if _, exists, err := s.MetaValue(seedMarkerKey); err != nil {
		return err
	} else if exists {
		return nil
	}
	count, err := s.PromptCount()
	if err != nil {
		return err
	}
	if count > 0 {
		return s.SetMetaValue(seedMarkerKey, seedMarkerValue)
	}
	return s.Database().Transaction(func() error {
		if err := s.installSeed(); err != nil {
			return err
		}
		return s.SetMetaValue(seedMarkerKey, seedMarkerValue)
	})
}

func (s *Store) installSeed() error {
	folderID, err := s.InsertFolder("示例", nil)
	if err != nil {
		return err
	}
	weekly := weeklyReportSeed()
	weeklyID, err := s.buildSeedPrompt(folderID, weekly)
	if err != nil {
		return err
	}
	style := styleRulesSeed()
	styleID, err := s.buildSeedPrompt(folderID, style)
	if err != nil {
		return err
	}
	if err := s.seedWorkbench(weeklyID, weekly.headBody(), styleID, style.headBody()); err != nil {
		return err
	}
	return s.seedQuickBall(weeklyID, styleID)
}

func (p seedPrompt) headBody() string {
	for _, node := range p.nodes {
		if node.key == p.headKey {
			return node.body
		}
	}
	return ""
}

func (s *Store) buildSeedPrompt(folderID int64, seed seedPrompt) (int64, error) {
	ordered := append([]seedNode(nil), seed.nodes...)
	sort.SliceStable(ordered, func(i, j int) bool { return ordered[i].number < ordered[j].number })
	if len(ordered) == 0 {
		return 0, domain.InvalidInput("示例数据为空")
	}
	last := ordered[len(ordered)-1]
	head := ordered[len(ordered)-1]
	for _, node := range ordered {
		if node.key == seed.headKey {
			head = node
			break
		}
	}
	now := nowSeconds()
	timeFor := func(daysAgo float64) float64 { return now - daysAgo*86400 }

	promptID, err := s.InsertSeedPrompt(&folderID, seed.title, head.body, seed.tags,
		seed.summary, "PromptShelf 示例", timeFor(head.daysAgo))
	if err != nil {
		return 0, err
	}

	mainBranchID, err := s.insertBranchTx(promptID, "main", nil, nil)
	if err != nil {
		return 0, err
	}
	branchIDs := map[string]int64{"main": mainBranchID}
	revisionIDs := map[string]int64{}

	for index := range ordered {
		if ordered[index].branch == "" {
			ordered[index].branch = "main"
		}
		node := ordered[index]
		branchID, exists := branchIDs[node.branch]
		if !exists {
			originKey, hasOrigin := seed.branchOrigins[node.branch]
			if !hasOrigin {
				return 0, domain.InvalidInput("示例分支缺少起点")
			}
			originID, hasRevision := revisionIDs[originKey]
			if !hasRevision {
				return 0, domain.InvalidInput("示例分支缺少起点")
			}
			created, err := s.insertBranchTx(promptID, node.branch, &originID, &originID)
			if err != nil {
				return 0, err
			}
			branchIDs[node.branch] = created
			branchID = created
		}
		var parentID *int64
		if node.parent != "" {
			if value, ok := revisionIDs[node.parent]; ok {
				parentID = &value
			}
		}
		var mergedFrom *int64
		if node.mergedFrom != "" {
			if value, ok := revisionIDs[node.mergedFrom]; ok {
				mergedFrom = &value
			}
		}
		revisionID, err := s.insertRevisionTx(promptID, node.number, seed.title, node.body,
			seed.tags, timeFor(node.daysAgo), parentID, &branchID, node.name, node.summary,
			node.details, []domain.PlaceholderStyle{}, node.locked, mergedFrom, false)
		if err != nil {
			return 0, err
		}
		revisionIDs[node.key] = revisionID
		if node.archived {
			if err := s.SetArchived(revisionID, true); err != nil {
				return 0, err
			}
		}
	}

	for name, branchID := range branchIDs {
		tipKey := ""
		tipNumber := -1
		for _, node := range ordered {
			if node.branch == name && !node.archived && node.number > tipNumber {
				tipNumber = node.number
				tipKey = node.key
			}
		}
		if tipID, ok := revisionIDs[tipKey]; ok {
			if err := s.UpdateBranchTip(branchID, tipID); err != nil {
				return 0, err
			}
		}
	}

	for _, fold := range seed.folds {
		branchID, okBranch := branchIDs[fold.branch]
		firstID, okFirst := revisionIDs[fold.first]
		lastID, okLast := revisionIDs[fold.last]
		if !okBranch || !okFirst || !okLast {
			continue
		}
		if err := s.InsertFoldGroup(promptID, branchID, firstID, lastID, fold.count); err != nil {
			return 0, err
		}
	}

	headID, ok := revisionIDs[seed.headKey]
	if !ok {
		return 0, domain.InvalidInput("示例缺少定稿节点")
	}
	if err := s.SetPromptHead(promptID, mainBranchID, headID, last.number+1); err != nil {
		return 0, err
	}
	return promptID, nil
}

func (s *Store) seedWorkbench(weeklyID int64, weeklyBody string, styleID int64, styleBody string) error {
	cards := []domain.WorkbenchModule{
		{ID: domain.NewUUID(), Name: "周报生成", Color: domain.WorkbenchColors[0],
			Body: weeklyBody, SourceID: &weeklyID, Styles: []domain.PlaceholderStyle{}},
		{ID: domain.NewUUID(), Name: "风格与禁止事项", Color: domain.WorkbenchColors[1],
			Body: styleBody, SourceID: &styleID, Styles: []domain.PlaceholderStyle{}},
	}
	state := domain.WorkbenchState{Cards: cards}
	data, err := json.Marshal(state)
	if err != nil {
		return err
	}
	return s.SaveWorkbenchJSON(string(data))
}

func (s *Store) seedQuickBall(weeklyID, styleID int64) error {
	settings := domain.NewQuickBallSettings()
	settings.SetPromptID(&weeklyID, 0)
	settings.SetPromptID(&styleID, 1)
	data, err := json.Marshal(settings)
	if err != nil {
		return err
	}
	return s.SaveQuickBallJSON(string(data))
}

func weeklyReportSeed() seedPrompt {
	simple := "帮我写一份这周的周报，分成三部分：本周完成、进行中、下周计划。\n" +
		"语气客观，不夸大成绩，不写“赋能”“闭环”这类套话。"
	withLimit := simple + "\n每一部分不超过四条，每条一句话。"
	withPlaceholders := "我是【姓名（c2）】，负责【项目名（c3）】。请根据我本周的工作内容，帮我写一份【汇报周期（c4）】的周报，分成三部分：本周完成、进行中、下周计划。\n" +
		"语气客观，不夸大成绩，不写“赋能”“闭环”这类套话。\n" +
		"每一部分不超过四条，每条一句话。"
	withNumbers := "我是【姓名（c2）】，负责【项目名（c3）】。请根据我本周的工作内容，帮我写一份【汇报周期（c4）】的周报，分成三部分：本周完成、进行中、下周计划。\n\n" +
		"要求：\n" +
		"1. 语气客观，不夸大成绩，不写“赋能”“闭环”这类套话。\n" +
		"2. 每一部分不超过四条，每条一句话。\n" +
		"3. 用具体数字和结果代替“积极推进”“大幅提升”这类形容词。"
	withRisk := "我是【姓名（c2）】，负责【项目名（c3）】。请根据我本周的工作内容，帮我写一份【汇报周期（c4）】的周报。\n\n" +
		"结构：\n" +
		"1. 本周完成\n" +
		"2. 进行中\n" +
		"3. 下周计划\n" +
		"4. 风险与需要协调的事项\n\n" +
		"要求：\n" +
		"1. 语气客观，不夸大成绩，不写“赋能”“闭环”这类套话。\n" +
		"2. 每一部分不超过四条，每条一句话。\n" +
		"3. 用具体数字和结果代替“积极推进”“大幅提升”这类形容词。"
	manager := "我是【姓名（c2）】，负责【项目名（c3）】。请根据我本周的工作内容，帮我写一份【汇报周期（c4）】的周报，读者是我的直属上级。\n\n" +
		"结构：\n" +
		"1. 本周完成（只写结果，不写过程）\n" +
		"2. 进行中（写清预计完成时间）\n" +
		"3. 风险与阻塞（每条附当前状态）\n" +
		"4. 需要你支持或决策的事项\n\n" +
		"要求：\n" +
		"1. 语气客观，不夸大成绩，不写“赋能”“闭环”这类套话。\n" +
		"2. 每一部分不超过四条，每条一句话。\n" +
		"3. 用具体数字和结果代替“积极推进”“大幅提升”这类形容词。"
	managerRisk := manager + "\n\n4. 风险按高 / 中 / 低标注，并说明如果不管会有什么后果。"
	managerDecision := managerRisk + "\n5. 最后单独列出“需要你决策”：每项写清选项 A / B 和我倾向哪一个。"
	final := "我是【姓名（c2）】，负责【项目名（c3）】。请根据我本周的工作内容，帮我写一份【汇报周期（c4）】的周报，读者是我的直属上级，会抄送给项目组。\n\n" +
		"结构：\n" +
		"1. 本周完成：只写结果，用具体数字说明。\n" +
		"2. 进行中：写清当前进度和预计完成时间。\n" +
		"3. 下周计划：不超过四条。\n" +
		"4. 风险与阻塞：按高 / 中 / 低标注，并说明如果不管会有什么后果。\n" +
		"5. 需要决策：每项给出选项 A / B 和我倾向的一个。\n\n" +
		"要求：\n" +
		"1. 语气客观，不夸大成绩，不写“赋能”“闭环”“抓手”这类套话。\n" +
		"2. 每一部分不超过四条，每条一句话。\n" +
		"3. 没写清楚的地方用【待补充（c5）】占位，不要替我编造数据。"
	onePager := "我是【姓名（c2）】，负责【项目名（c3）】。请把下面的内容压缩成一页以内的摘要，给只看一分钟的领导：\n" +
		"1. 三件最重要的结果\n" +
		"2. 一个最大的风险\n" +
		"3. 一件需要他决策的事\n\n" +
		"（在这里粘贴我的周报草稿）"
	conclusionOnly := "我是【姓名（c2）】，负责【项目名（c3）】。请只输出结论，不要前言，也不要总结：\n" +
		"1. 三件最重要的结果\n" +
		"2. 一个最大的风险\n" +
		"3. 一件待决策的事\n" +
		"每项一行，不超过 60 字。"
	tableVersion := "帮我写一份这周的周报，用表格输出，三列：本周完成、进行中、下周计划。\n" +
		"语气客观，不夸大成绩，不写套话。"

	return seedPrompt{
		title: "周报生成", tags: "写作, 汇报",
		summary:       "把一周的零散工作整理成一份能直接发给上级的周报：分结果、进度、风险，需要人填的地方留成占位符。",
		headKey:       "v13",
		branchOrigins: map[string]string{"管理者版": "v08", "一页版": "v13", "表格版": "v02"},
		folds: []seedFold{
			{branch: "main", first: "v03", last: "v04", count: 2},
			{branch: "管理者版", first: "v09", last: "v10", count: 2},
		},
		nodes: []seedNode{
			{key: "v01", number: 1, name: "初版", summary: "先把需求记下来",
				details: "只有一句话，每次都要重新交代格式。",
				body:    "帮我写一份这周的周报。", daysAgo: 22},
			{key: "v02", number: 2, name: "三段", summary: "固定成三段结构",
				details: "从“随便写”改成固定三段：本周完成、进行中、下周计划，省掉每次的交代。",
				body:    "帮我写一份这周的周报，分成三部分：本周完成、进行中、下周计划。",
				parent:  "v01", daysAgo: 21},
			{key: "v03", number: 3, name: "语气", summary: "加一句语气要求",
				details: "之前生成的周报太爱用形容词，补一句约束。",
				body:    simple, parent: "v02", daysAgo: 20},
			{key: "v04", number: 4, name: "限字数", summary: "限制每部分条数",
				details: "条数太多上级不会看，加上篇幅限制。",
				body:    withLimit, parent: "v03", daysAgo: 19},
			{key: "v05", number: 5, name: "表格版", summary: "试过表格输出，放弃",
				details: "从「三段」拉了个分支试表格，贴进飞书会散架，放弃；节点变灰留在这里当记录。",
				body:    tableVersion, branch: "表格版", parent: "v02", archived: true, daysAgo: 18},
			{key: "v06", number: 6, name: "占位符", summary: "姓名、项目、周期改成占位符",
				details: "复制出去再填，不用每次改死文字。",
				body:    withPlaceholders, parent: "v04", daysAgo: 17},
			{key: "v07", number: 7, name: "用数字", summary: "要求写数字，不写形容词",
				details: "加第 3 条，逼它给出可核对的结果。",
				body:    withNumbers, parent: "v06", daysAgo: 16},
			{key: "v08", number: 8, name: "风险栏", summary: "补一栏风险和需要协调的事",
				details: "只写成绩不像周报，加第四部分；这一版之后拉出了「管理者版」分支。",
				body:    withRisk, parent: "v07", daysAgo: 14},
			{key: "v09", number: 9, name: "管理者", summary: "换个读者，重写结构",
				details: "同一份内容给上级看，要按“结果 + 阻塞”组织。",
				body:    manager, branch: "管理者版", parent: "v08", daysAgo: 12},
			{key: "v10", number: 10, name: "分级", summary: "风险标注等级",
				details: "不标等级，上级分不清哪条要马上处理。",
				body:    managerRisk, branch: "管理者版", parent: "v09", daysAgo: 11},
			{key: "v11", number: 11, name: "决策", summary: "决策事项单独列一段",
				details: "决策项埋在段落里容易被漏掉，提到最后一段。",
				body:    managerDecision, branch: "管理者版", parent: "v10", daysAgo: 10},
			{key: "v12", number: 12, name: "并入", summary: "把管理者版并回主线",
				details: "三处改动并回来：只写结果、风险分级、决策单列。",
				body:    managerDecision, parent: "v08", locked: true, mergedFrom: "v11", daysAgo: 8},
			{key: "v13", number: 13, name: "定稿", summary: "定稿",
				details: "合并后统一措辞，补一条“不许编数据”。",
				body:    final, parent: "v12", daysAgo: 6},
			{key: "v14", number: 14, name: "一页版", summary: "给“只要一页纸”的领导拉了新分支",
				details: "他不看过程，只想一分钟知道结果、风险和要他拍板的事。",
				body:    onePager, branch: "一页版", parent: "v13", daysAgo: 4},
			{key: "v15", number: 15, name: "只结论", summary: "去掉铺垫，只留结论",
				details: "上一版还有客套，这版直接删掉。",
				body:    conclusionOnly, branch: "一页版", parent: "v14", daysAgo: 2},
		},
	}
}

func styleRulesSeed() seedPrompt {
	initial := "风格：\n" +
		"1. 用短句，一句话说一件事。\n" +
		"2. 先给结论，再给理由。\n\n" +
		"禁止：\n" +
		"1. 不使用“赋能”“闭环”“抓手”“颗粒度”这类黑话。\n" +
		"2. 不编造数据，不确定就标【待核实（c5）】。"
	full := "风格：\n" +
		"1. 用短句，一句话说一件事。\n" +
		"2. 先给结论，再给理由。\n" +
		"3. 数据优先：能用数字说明的地方不用形容词。\n" +
		"4. 中文全角标点，中英文之间留一个空格。\n\n" +
		"禁止：\n" +
		"1. 不使用“赋能”“闭环”“抓手”“颗粒度”这类黑话。\n" +
		"2. 不编造数据、不虚构引用来源；不确定就写【待核实（c5）】。\n" +
		"3. 不做无根据的褒奖，不用“非常”“极其”这类程度词。\n" +
		"4. 不写开场寒暄和结尾总结。"
	return seedPrompt{
		title: "风格与禁止事项", tags: "通用, 约束",
		summary:       "写东西前先贴在前面的一段：要求短句、结论先行、数据优先，并列出不能说的话。工作台里已经和「周报生成」拼在一起。",
		headKey:       "s02",
		branchOrigins: map[string]string{},
		folds:         []seedFold{},
		nodes: []seedNode{
			{key: "s01", number: 1, name: "初版", summary: "先列最基本的几条",
				details: "从自己的写作习惯里抄下来，先能用。",
				body:    initial, daysAgo: 13},
			{key: "s02", number: 2, name: "补齐", summary: "补标点规范和禁止事项",
				details: "中文标点、中英文之间留空格；禁止事项补到四条。",
				body:    full, parent: "s01", daysAgo: 7},
		},
	}
}
