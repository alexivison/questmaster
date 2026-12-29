//go:build linux || darwin

package daemon

import (
	"testing"
	"time"

	"github.com/alexivison/questmaster/internal/prstatus"
	"github.com/alexivison/questmaster/internal/serve"
)

func TestProcessStarted(t *testing.T) {
	t.Parallel()
	started, err := processStarted()
	if err != nil {
		t.Fatal(err)
	}
	if age := time.Since(time.Unix(started, 0)); age < -2*time.Second || age > time.Hour {
		t.Fatalf("this test process started %s ago", age)
	}
}

// Only the daemon that runs the jobs knows how polling goes, so another one reports no hosts rather than an empty list of its own.
func TestStatusReportsPRHostsOnlyFromTheJobsDaemon(t *testing.T) {
	t.Parallel()
	job := prstatus.NewJob(t.TempDir(), nil, nil)
	for _, jobs := range []bool{true, false} {
		s := &server{config: Config{Jobs: []Job{job}}, record: Record{Jobs: jobs}}
		record := s.statusResponse(serve.Request{Method: "status"}, false).Data.(Record)
		if (record.PRHosts != nil) != jobs {
			t.Fatalf("jobs=%t: hosts=%#v", jobs, record.PRHosts)
		}
	}
}
