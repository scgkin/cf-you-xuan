package main

import (
	"encoding/json"
	"os"
	"path/filepath"
	"sync"
)

type HistoryEntry struct {
	ID        string   `json:"id"`
	Time      int64    `json:"time"`
	Preset    string   `json:"preset"`
	Params    Params   `json:"params"`
	Results   []Result `json:"results"`
	ProxyWarn bool     `json:"proxyWarn"`
}

type Store struct {
	mu      sync.Mutex
	path    string
	entries []HistoryEntry
}

func NewStore(dataDir string) *Store {
	s := &Store{path: filepath.Join(dataDir, "history.json")}
	if b, err := os.ReadFile(s.path); err == nil {
		_ = json.Unmarshal(b, &s.entries)
	}
	if s.entries == nil {
		s.entries = []HistoryEntry{}
	}
	return s
}

func (s *Store) Add(e HistoryEntry) {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.entries = append([]HistoryEntry{e}, s.entries...)
	if len(s.entries) > 50 {
		s.entries = s.entries[:50]
	}
	b, _ := json.MarshalIndent(s.entries, "", "  ")
	tmp := s.path + ".tmp"
	if os.WriteFile(tmp, b, 0o644) == nil {
		_ = os.Rename(tmp, s.path)
	}
}

func (s *Store) List() []HistoryEntry {
	s.mu.Lock()
	defer s.mu.Unlock()
	out := make([]HistoryEntry, len(s.entries))
	copy(out, s.entries)
	return out
}

func (s *Store) Clear() {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.entries = []HistoryEntry{}
	_ = os.Remove(s.path)
}
