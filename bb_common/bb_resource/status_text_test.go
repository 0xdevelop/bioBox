package bb_resource

import (
	"errors"
	"strings"
	"testing"
)

func TestFormatNotReadyDistinguishesStates(t *testing.T) {
	s := MisconfiguredSnapshot("protenix.v1", errors.New("unresolved runtime prefix placeholder: /tmp/protenix.env still contains @PREFIX@"))
	msg := FormatNotReady(s)
	if s.State != "misconfigured" || !strings.Contains(msg, "@PREFIX@") || strings.Contains(msg, "inspect configured manifest/integrity") {
		t.Fatalf("misconfigured message=%q", msg)
	}
	s = Snapshot{Set: "protenix.v1", State: "download_disabled", Missing: []string{"/prefix/data/checkpoint/model.pt"}}
	msg = FormatNotReady(s)
	if !strings.Contains(msg, "download is disabled") || !strings.Contains(msg, "/prefix/data/checkpoint/model.pt") {
		t.Fatalf("download_disabled message=%q", msg)
	}
}
