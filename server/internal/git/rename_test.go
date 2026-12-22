package git

import (
	"context"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"
)

func gitT(t *testing.T, dir string, args ...string) string {
	t.Helper()
	cmd := exec.Command("git", args...)
	cmd.Dir = dir
	cmd.Env = append(cmd.Environ(), "GIT_AUTHOR_NAME=t", "GIT_AUTHOR_EMAIL=t@t", "GIT_COMMITTER_NAME=t", "GIT_COMMITTER_EMAIL=t@t")
	out, err := cmd.CombinedOutput()
	if err != nil {
		t.Fatalf("git %v: %v\n%s", args, err, out)
	}
	return strings.TrimSpace(string(out))
}

func TestRenameBranchMovesWorktreeAndDropsUpstream(t *testing.T) {
	ctx := context.Background()
	root := t.TempDir()
	repo := filepath.Join(root, "repo")
	gitT(t, root, "init", "-q", "-b", "main", repo)
	gitT(t, repo, "commit", "-q", "--allow-empty", "-m", "init")
	wt := filepath.Join(root, "wt")
	if _, err := CreateWorktree(ctx, repo, wt, "alex/galibier", "main"); err != nil {
		t.Fatal(err)
	}
	gitT(t, repo, "branch", "other")
	gitT(t, wt, "branch", "--set-upstream-to=main")

	if err := RenameBranch(ctx, repo, "alex/galibier", "other"); err == nil {
		t.Fatal("renaming onto an existing branch should fail")
	}
	if err := RenameBranch(ctx, repo, "alex/galibier", "alex/fix-login"); err != nil {
		t.Fatal(err)
	}
	if got := gitT(t, wt, "rev-parse", "--abbrev-ref", "HEAD"); got != "alex/fix-login" {
		t.Fatalf("worktree is on %q", got)
	}
	if succeeds(ctx, wt, "rev-parse", "--abbrev-ref", "@{upstream}") {
		t.Fatal("upstream should be unset after a rename")
	}
}
