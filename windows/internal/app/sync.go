package app

import "promptshelf/internal/store"

type SyncConfigureRequest struct {
	Kind string `json:"kind"`
	Path string `json:"path"`
}

type SyncApplyRequest struct {
	EventID      string   `json:"eventID"`
	RemoteFields []string `json:"remoteFields"`
}

type SyncStatusResult struct {
	Channels []store.SyncChannel  `json:"channels"`
	Active   *store.SyncChannel   `json:"active"`
	Incoming []store.SyncIncoming `json:"incoming"`
	Health   string               `json:"health"`
}

func (s *Service) SyncStatus() (SyncStatusResult, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.syncStatusLocked()
}

func (s *Service) syncStatusLocked() (SyncStatusResult, error) {
	var result SyncStatusResult
	var err error
	result.Channels, err = s.store.SyncChannels()
	if err != nil {
		return result, err
	}
	result.Active, err = s.store.ActiveSyncChannel()
	if err != nil {
		return result, err
	}
	result.Health = store.SyncFolderStatus(result.Active)
	result.Incoming, err = s.store.SyncIncomingV2()
	return result, err
}

func (s *Service) SyncChooseDirectory() (string, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.host == nil {
		return "", nil
	}
	return s.host.PickDirectory("选择同步目录")
}

func (s *Service) SyncConfigure(req SyncConfigureRequest) (SyncStatusResult, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	if _, err := s.store.ConfigureSync(req.Kind, req.Path); err != nil {
		return SyncStatusResult{}, err
	}
	return s.syncStatusLocked()
}

func (s *Service) SyncDeactivate() (SyncStatusResult, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	if err := s.store.DeactivateSync(); err != nil {
		return SyncStatusResult{}, err
	}
	return s.syncStatusLocked()
}

func (s *Service) SyncScan() (store.SyncScanResult, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.store.ScanSyncV2()
}

func (s *Service) SyncApply(req SyncApplyRequest) (SyncStatusResult, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	if err := s.store.ApplySync(req.EventID, req.RemoteFields); err != nil {
		return SyncStatusResult{}, err
	}
	s.emit("library:changed", "sync")
	return s.syncStatusLocked()
}

func (s *Service) SyncReject(eventID string) (SyncStatusResult, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	if err := s.store.RejectSync(eventID); err != nil {
		return SyncStatusResult{}, err
	}
	return s.syncStatusLocked()
}
