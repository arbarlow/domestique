package claude

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"strconv"
	"strings"
	"sync"
	"time"

	domestiquev1 "github.com/arbarlow/domestique/server/gen/domestique/v1"
	"github.com/arbarlow/domestique/server/internal/agent/lineproc"
)

// releasesURL is where Claude Code's own installer and `claude update` look for releases: a plain
// version string per channel ("latest", "stable").
const releasesURL = "https://downloads.claude.ai/claude-code-releases/"

// latestTTL is how long a release check is reused; Status(refresh: true) skips it.
const latestTTL = time.Hour

// cli checks and updates the installed `claude`.
type cli struct{}

var latestCache struct {
	sync.Mutex
	channel, version string
	at               time.Time
}

func (cli) Status(ctx context.Context, executable string, refresh bool) *domestiquev1.AgentCli {
	out := &domestiquev1.AgentCli{Provider: domestiquev1.Provider_PROVIDER_CLAUDE}
	installed, err := InstalledVersion(ctx, executable)
	if err != nil {
		out.Error = err.Error()
		return out
	}
	out.InstalledVersion = installed
	latest, err := LatestVersion(ctx, refresh)
	if err != nil {
		out.Error = err.Error()
		return out
	}
	out.LatestVersion = latest
	out.UpdateAvailable = VersionLess(installed, latest)
	return out
}

func (cli) Update(ctx context.Context, executable string) error {
	exe, err := lineproc.LookPath(executable, "claude")
	if err != nil {
		return err
	}
	ctx, cancel := context.WithTimeout(ctx, 5*time.Minute)
	defer cancel()
	cmd := exec.CommandContext(ctx, exe, "update")
	cmd.Dir = os.TempDir()
	cmd.Env = lineproc.Environ(nil)
	output, err := cmd.CombinedOutput()
	// The models the new version offers differ, so the next listing must ask it again.
	invalidateModels()
	if err != nil {
		text := strings.TrimSpace(StripANSI(string(output)))
		if text == "" {
			text = err.Error()
		}
		return fmt.Errorf("claude update failed: %s", suffix(text, 1000))
	}
	return nil
}

var versionRE = regexp.MustCompile(`\d+\.\d+\.\d+`)

// InstalledVersion runs `claude --version` ("2.1.341 (Claude Code)").
func InstalledVersion(ctx context.Context, executable string) (string, error) {
	exe, err := lineproc.LookPath(executable, "claude")
	if err != nil {
		return "", err
	}
	ctx, cancel := context.WithTimeout(ctx, 20*time.Second)
	defer cancel()
	cmd := exec.CommandContext(ctx, exe, "--version")
	cmd.Dir = os.TempDir()
	cmd.Env = lineproc.Environ(nil)
	output, err := cmd.Output()
	if err != nil {
		return "", fmt.Errorf("couldn't run claude --version: %w", err)
	}
	v := versionRE.FindString(string(output))
	if v == "" {
		return "", fmt.Errorf("couldn't read a version from claude --version: %q", strings.TrimSpace(string(output)))
	}
	return v, nil
}

// LatestVersion is the newest release on the channel this user's Claude Code updates from.
func LatestVersion(ctx context.Context, refresh bool) (string, error) {
	channel := updateChannel()
	latestCache.Lock()
	if !refresh && latestCache.channel == channel && time.Since(latestCache.at) < latestTTL {
		v := latestCache.version
		latestCache.Unlock()
		return v, nil
	}
	latestCache.Unlock()

	ctx, cancel := context.WithTimeout(ctx, 15*time.Second)
	defer cancel()
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, releasesURL+channel, nil)
	if err != nil {
		return "", err
	}
	resp, err := http.DefaultClient.Do(req)
	if err != nil {
		return "", fmt.Errorf("couldn't check for Claude Code releases: %w", err)
	}
	defer resp.Body.Close()
	body, _ := io.ReadAll(io.LimitReader(resp.Body, 4096))
	if resp.StatusCode != http.StatusOK {
		return "", fmt.Errorf("couldn't check for Claude Code releases: HTTP %d", resp.StatusCode)
	}
	v := versionRE.FindString(string(body))
	if v == "" {
		return "", errors.New("the Claude Code release channel didn't name a version")
	}
	latestCache.Lock()
	latestCache.channel, latestCache.version, latestCache.at = channel, v, time.Now()
	latestCache.Unlock()
	return v, nil
}

// updateChannel reads autoUpdatesChannel from ~/.claude/settings.json ("latest" unless set to "stable").
func updateChannel() string {
	home, err := os.UserHomeDir()
	if err != nil {
		return "latest"
	}
	dir := os.Getenv("CLAUDE_CONFIG_DIR")
	if dir == "" {
		dir = filepath.Join(home, ".claude")
	}
	data, err := os.ReadFile(filepath.Join(dir, "settings.json"))
	if err != nil {
		return "latest"
	}
	var settings struct {
		AutoUpdatesChannel string `json:"autoUpdatesChannel"`
	}
	if json.Unmarshal(data, &settings) == nil && settings.AutoUpdatesChannel == "stable" {
		return "stable"
	}
	return "latest"
}

// VersionLess compares dotted numeric versions ("2.1.9" < "2.1.10").
func VersionLess(a, b string) bool {
	pa, pb := strings.Split(a, "."), strings.Split(b, ".")
	for i := range max(len(pa), len(pb)) {
		var x, y int
		if i < len(pa) {
			x, _ = strconv.Atoi(pa[i])
		}
		if i < len(pb) {
			y, _ = strconv.Atoi(pb[i])
		}
		if x != y {
			return x < y
		}
	}
	return false
}

func invalidateModels() {
	modelCache.Lock()
	modelCache.models = nil
	modelCache.Unlock()
}
