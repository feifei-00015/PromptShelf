// Command psfixture creates and edits an isolated v11 database for the
// cross-platform check. It is a development tool, not part of the app.
package main

import (
	"fmt"
	"os"

	"promptshelf/internal/domain"
	"promptshelf/internal/store"
)

func main() {
	if len(os.Args) < 3 {
		fmt.Fprintln(os.Stderr, "usage: psfixture create|json|report|edit <path>")
		os.Exit(2)
	}
	action, path := os.Args[1], os.Args[2]
	s, err := store.OpenStore(path, action == "create")
	check(err)
	defer s.Close()
	switch action {
	case "create":
		report(s)
	case "json":
		writeJSONFixture(s)
		report(s)
	case "edit":
		report(s)
		weekly := int64(0)
		for _, prompt := range s.Prompts {
			if prompt.Title == "周报生成" {
				weekly = prompt.ID
			}
		}
		if weekly == 0 {
			check(fmt.Errorf("weekly prompt missing"))
		}
		check(s.LoadRevisions(&weekly))
		prompt, _ := findPrompt(s, weekly)
		_, err := s.SaveDraft(weekly, prompt.Title, prompt.Body+"\nWindows 追加一行。", prompt.Tags, prompt.PlaceholderStyles)
		check(err)
		id, err := s.Commit(weekly, "Windows 验证", "跨端验证", "Go 写入")
		check(err)
		fmt.Println("windows_committed", id)
		report(s)
	case "report":
		report(s)
	default:
		check(fmt.Errorf("unknown action %q", action))
	}
}

func writeJSONFixture(s *store.Store) {
	id, err := s.CreateDraftPrompt(nil, "")
	check(err)
	body := "访问【网页网址（c1）】与😀"
	styles := []domain.PlaceholderStyle{{Location: 2, Length: 10, Color: "#E85D5D"}}
	_, err = s.SaveDraft(id, "跨端样式", body, "测试", styles)
	check(err)
	_, err = s.Commit(id, "样式版", "UTF-16 偏移", "emoji 在前")
	check(err)
	board := domain.NewWorkbenchState()
	a := board.Add("组一")
	b := board.Add("组二")
	board.Edit(a, "开头【项目背景】。", []domain.PlaceholderStyle{{Location: 2, Length: 6, Color: "#5DADE2"}})
	_, _ = board.GroupCards([]string{a, b})
	check(s.SaveWorkbench(board))
	settings := domain.NewQuickBallSettings()
	settings.SetPromptID(&id, 3)
	check(s.SaveQuickBall(settings))
}

func report(s *store.Store) {
	fmt.Println("prompts", len(s.Prompts), "folders", len(s.Folders), "trashed", len(s.TrashedFolders))
	integrity, err := s.IntegrityCheck()
	check(err)
	fmt.Println("integrity", integrity)
	fk, err := s.ForeignKeyCheck()
	check(err)
	fmt.Println("foreign_key_check", len(fk))
	board, err := s.LoadWorkbench()
	check(err)
	fmt.Println("workbench_cards", len(board.Cards), "groups", len(board.GroupIDs()))
	ball, err := s.LoadQuickBall()
	check(err)
	fmt.Println("quickball_slots", ball.AssignedCount(), "hotkey", ball.Hotkey.DisplayString())
	for _, prompt := range s.Prompts {
		check(s.LoadRevisions(&prompt.ID))
		fmt.Println("prompt", prompt.ID, prompt.Title, "revs", len(s.Revisions), "styles", len(prompt.PlaceholderStyles))
	}
}

func findPrompt(s *store.Store, id int64) (domain.Prompt, bool) {
	for _, prompt := range s.Prompts {
		if prompt.ID == id {
			return prompt, true
		}
	}
	return domain.Prompt{}, false
}

func check(err error) {
	if err != nil {
		fmt.Fprintln(os.Stderr, "error:", err)
		os.Exit(1)
	}
}
