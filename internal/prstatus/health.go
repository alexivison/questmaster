package prstatus

import (
	"sort"
	"time"

	"github.com/alexivison/questmaster/internal/state"
)

// HostHealth is how polling one host goes: when it last worked, and what stops it now. It lives in
// memory, so a restarted or upgraded daemon has no last success until its first good poll.
type HostHealth struct {
	Host            string `json:"host"`
	LastSuccessUnix int64  `json:"last_success_unix,omitempty"`
	Error           string `json:"error,omitempty"`      // the latest poll's failure; empty once a poll works
	RetryUnix       int64  `json:"retry_unix,omitempty"` // when an error or rate limit lets the next poll run
}

// Health lists the hosts being polled, by name. It reads what the last polls left and starts none.
func (j *Job) Health() []HostHealth {
	j.mu.Lock()
	defer j.mu.Unlock()
	hosts := make([]HostHealth, 0, len(j.health))
	for _, health := range j.health {
		hosts = append(hosts, health)
	}
	sort.Slice(hosts, func(a, b int) bool { return hosts[a].Host < hosts[b].Host })
	return hosts
}

// recordHealth keeps the results of the hosts just fetched and drops hosts no live watch needs. The caller holds mu.
func (j *Job) recordHealth(watched map[string][]state.PullRequest, fetched map[string]bool, now time.Time) {
	for host := range j.health {
		if len(watched[host]) == 0 {
			delete(j.health, host)
		}
	}
	for host := range fetched {
		health := HostHealth{Host: host, LastSuccessUnix: j.health[host].LastSuccessUnix, Error: j.last[host].Error}
		if health.Error == "" {
			health.LastSuccessUnix = now.Unix()
		}
		if until := j.blocked[host]; until.After(now) {
			health.RetryUnix = until.Unix()
		}
		j.health[host] = health
	}
}
