package app

import (
	"errors"

	"promptshelf/internal/store"
)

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
	path := s.store.Path()
	s.mu.Unlock()
	worker, err := store.OpenStore(path, false)
	if err != nil {
		return SyncStatusResult{}, err
	}
	defer worker.Close()
	return syncStatusForStore(worker)
}

func (s *Service) syncStatusLocked() (SyncStatusResult, error) {
	return syncStatusForStore(s.store)
}

func syncStatusForStore(current *store.Store) (SyncStatusResult, error) {
	var result SyncStatusResult
	var err error
	result.Channels, err = current.SyncChannels()
	if err != nil {
		return result, err
	}
	result.Active, err = current.ActiveSyncChannel()
	if err != nil {
		return result, err
	}
	result.Health = store.SyncFolderStatus(result.Active)
	result.Incoming, err = current.SyncIncomingV2()
	return result, err
}

func (s *Service) SyncChooseDirectory() (string, error) {
	if s.host == nil {
		return "", nil
	}
	return s.host.PickDirectory("选择同步目录")
}

func (s *Service) SyncConfigure(req SyncConfigureRequest) (SyncStatusResult, error) {
	s.mu.Lock()
	path := s.store.Path()
	s.mu.Unlock()
	worker, err := store.OpenStore(path, false)
	if err != nil {
		return SyncStatusResult{}, err
	}
	defer worker.Close()
	if _, err := worker.ConfigureSync(req.Kind, req.Path); err != nil {
		return SyncStatusResult{}, err
	}
	return syncStatusForStore(worker)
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
	if !s.syncScanMu.TryLock() {
		return store.SyncScanResult{}, errors.New("同步检查仍在进行，请稍后")
	}
	defer s.syncScanMu.Unlock()
	s.mu.Lock()
	path := s.store.Path()
	s.mu.Unlock()
	worker, err := store.OpenStore(path, false)
	if err != nil {
		return store.SyncScanResult{}, err
	}
	defer worker.Close()
	return worker.ScanSyncV2()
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
