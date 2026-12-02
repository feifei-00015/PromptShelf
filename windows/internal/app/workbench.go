package app

import (
	"promptshelf/internal/domain"
)

// Structural workbench operations run in Go so the group/order invariants live
// in one place. Text edits are saved as a whole state; they cannot change the
// structure, so the frontend may apply them locally before the debounced save.

type WorkbenchCardRequest struct {
	CardID string `json:"cardID"`
}

type WorkbenchAddPromptRequest struct {
	PromptID string `json:"promptID"`
	Index    *int   `json:"index"`
}

type WorkbenchFillRequest struct {
	CardID   string `json:"cardID"`
	PromptID string `json:"promptID"`
}

type WorkbenchGroupRequest struct {
	GroupID string `json:"groupID"`
}

type WorkbenchGroupCardsRequest struct {
	IDs []string `json:"ids"`
}

type WorkbenchPairRequest struct {
	CardID   string `json:"cardID"`
	TargetID string `json:"targetID"`
	After    bool   `json:"after"`
}

type WorkbenchMoveRequest struct {
	CardID       string `json:"cardID"`
	TargetID     string `json:"targetID"`
	After        bool   `json:"after"`
	LeavingGroup bool   `json:"leavingGroup"`
}

type WorkbenchMoveGroupRequest struct {
	GroupID  string `json:"groupID"`
	TargetID string `json:"targetID"`
	After    bool   `json:"after"`
}

type WorkbenchSetCollapsedRequest struct {
	Collapsed bool `json:"collapsed"`
}

func (s *Service) mutateWorkbench(fn func(*domain.WorkbenchState)) (domain.WorkbenchState, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	state, err := s.store.LoadWorkbench()
	if err != nil {
		return domain.WorkbenchState{}, err
	}
	fn(&state)
	if err := s.store.SaveWorkbench(state); err != nil {
		return domain.WorkbenchState{}, err
	}
	s.emit("workbench:changed", nil)
	return state, nil
}

func (s *Service) AddWorkbenchCard(defaultName string) (domain.WorkbenchState, error) {
	return s.mutateWorkbench(func(state *domain.WorkbenchState) { state.Add(defaultName) })
}

func (s *Service) WorkbenchAddPrompt(req WorkbenchAddPromptRequest) (domain.WorkbenchState, error) {
	promptID, err := parseID(req.PromptID)
	if err != nil {
		return domain.WorkbenchState{}, err
	}
	s.mu.Lock()
	var prompt *domain.Prompt
	for i := range s.store.Prompts {
		if s.store.Prompts[i].ID == promptID {
			prompt = &s.store.Prompts[i]
			break
		}
	}
	s.mu.Unlock()
	if prompt == nil {
		return domain.WorkbenchState{}, domain.InvalidInput("提示词不存在")
	}
	return s.mutateWorkbench(func(state *domain.WorkbenchState) {
		state.AddFromPrompt(*prompt, req.Index)
	})
}

func (s *Service) WorkbenchFillCard(req WorkbenchFillRequest) (domain.WorkbenchState, error) {
	promptID, err := parseID(req.PromptID)
	if err != nil {
		return domain.WorkbenchState{}, err
	}
	s.mu.Lock()
	var prompt *domain.Prompt
	for i := range s.store.Prompts {
		if s.store.Prompts[i].ID == promptID {
			prompt = &s.store.Prompts[i]
			break
		}
	}
	s.mu.Unlock()
	if prompt == nil {
		return domain.WorkbenchState{}, domain.InvalidInput("提示词不存在")
	}
	return s.mutateWorkbench(func(state *domain.WorkbenchState) {
		state.Fill(req.CardID, *prompt)
	})
}

func (s *Service) WorkbenchDuplicate(req WorkbenchCardRequest) (domain.WorkbenchState, error) {
	return s.mutateWorkbench(func(state *domain.WorkbenchState) { state.Duplicate(req.CardID, "") })
}

func (s *Service) WorkbenchToggleCollapse(req WorkbenchCardRequest) (domain.WorkbenchState, error) {
	return s.mutateWorkbench(func(state *domain.WorkbenchState) { state.ToggleCollapse(req.CardID) })
}

func (s *Service) WorkbenchSetCollapsed(req WorkbenchSetCollapsedRequest) (domain.WorkbenchState, error) {
	return s.mutateWorkbench(func(state *domain.WorkbenchState) { state.SetCollapsed(req.Collapsed) })
}

func (s *Service) WorkbenchDeleteCard(req WorkbenchCardRequest) (domain.WorkbenchState, error) {
	return s.mutateWorkbench(func(state *domain.WorkbenchState) { state.Delete(req.CardID) })
}

func (s *Service) WorkbenchDeleteGroup(req WorkbenchGroupRequest) (domain.WorkbenchState, error) {
	return s.mutateWorkbench(func(state *domain.WorkbenchState) { state.DeleteGroup(req.GroupID) })
}

func (s *Service) WorkbenchUngroup(req WorkbenchGroupRequest) (domain.WorkbenchState, error) {
	return s.mutateWorkbench(func(state *domain.WorkbenchState) { state.Ungroup(req.GroupID) })
}

func (s *Service) WorkbenchUngroupCard(req WorkbenchCardRequest) (domain.WorkbenchState, error) {
	return s.mutateWorkbench(func(state *domain.WorkbenchState) { state.UngroupCard(req.CardID) })
}

func (s *Service) WorkbenchGroupCards(req WorkbenchGroupCardsRequest) (domain.WorkbenchState, error) {
	return s.mutateWorkbench(func(state *domain.WorkbenchState) { state.GroupCards(req.IDs) })
}

func (s *Service) WorkbenchGroup(req WorkbenchPairRequest) (domain.WorkbenchState, error) {
	return s.mutateWorkbench(func(state *domain.WorkbenchState) {
		state.Group(req.CardID, req.TargetID, req.After)
	})
}

func (s *Service) WorkbenchMove(req WorkbenchMoveRequest) (domain.WorkbenchState, error) {
	return s.mutateWorkbench(func(state *domain.WorkbenchState) {
		state.Move(req.CardID, req.TargetID, req.After, req.LeavingGroup)
	})
}

func (s *Service) WorkbenchMoveGroup(req WorkbenchMoveGroupRequest) (domain.WorkbenchState, error) {
	return s.mutateWorkbench(func(state *domain.WorkbenchState) {
		state.MoveGroup(req.GroupID, req.TargetID, req.After)
	})
}
