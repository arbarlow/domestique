package git

import (
	"context"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"strings"
)

// An archived worktree is kept as one commit under refs/domestique/archived/<id>: its parent is the
// worktree's HEAD, its tree is every tracked and untracked (not ignored) file as it was on disk, and
// its message is the branch that was checked out (empty when detached). The ref also keeps the
// commits alive if the branch is deleted while the workspace is archived.

func archiveRef(id string) string { return "refs/domestique/archived/" + id }

// Plumbing commits need an identity even where the user hasn't configured one.
var archiveIdentity = []string{"-c", "user.name=Domestique", "-c", "user.email=domestique@localhost"}

// SaveArchive records the worktree at path, uncommitted changes included, so RestoreArchive can
// bring it back. The worktree itself isn't touched. Does nothing when there's no worktree at path.
func SaveArchive(ctx context.Context, repoPath, path, id string) error {
	if _, err := os.Stat(filepath.Join(path, ".git")); errors.Is(err, os.ErrNotExist) {
		return nil
	}
	// A broken worktree (its admin files are gone) has nothing git can save.
	if !succeeds(ctx, path, "rev-parse", "--verify", "--quiet", "HEAD^{commit}") {
		return nil
	}
	tmp, err := os.MkdirTemp("", "domestique-archive")
	if err != nil {
		return err
	}
	defer os.RemoveAll(tmp)
	// Stage into a copy of the index: the copy's stat cache keeps this quick in large repositories.
	index := filepath.Join(tmp, "index")
	real, err := output(ctx, path, "rev-parse", "--path-format=absolute", "--git-path", "index")
	if err != nil {
		return err
	}
	if data, err := os.ReadFile(real); err == nil {
		if err := os.WriteFile(index, data, 0o600); err != nil {
			return err
		}
	} else if !errors.Is(err, os.ErrNotExist) {
		return err
	}
	env := []string{"GIT_INDEX_FILE=" + index}
	if _, err := outputEnv(ctx, path, env, "add", "-A", "."); err != nil {
		return err
	}
	tree, err := outputEnv(ctx, path, env, "write-tree")
	if err != nil {
		return err
	}
	branch := ""
	if r, err := run(ctx, path, "symbolic-ref", "--quiet", "--short", "HEAD"); err != nil {
		return err
	} else if r.code == 0 {
		branch = strings.TrimSpace(r.stdout)
	}
	commit, err := output(ctx, path, append(archiveIdentity, "commit-tree", tree, "-p", "HEAD", "-m", branch)...)
	if err != nil {
		return err
	}
	_, err = Run(ctx, repoPath, "update-ref", archiveRef(id), commit)
	return err
}

// DeleteArchive forgets what SaveArchive recorded.
func DeleteArchive(ctx context.Context, repoPath, id string) error {
	_, err := Run(ctx, repoPath, "update-ref", "-d", archiveRef(id))
	return err
}

// RestoreArchive recreates an archived worktree at path, with its uncommitted changes (unstaged).
// A branch deleted since comes back where it was; one that moved on is checked out as it is now and
// the changes are merged in, leaving conflict markers where they clash. Worktrees archived without
// SaveArchive get just branch, from origin if it's no longer here.
func RestoreArchive(ctx context.Context, repoPath, path, branch, id string) error {
	if _, err := os.Stat(path); err == nil {
		return fmt.Errorf("%s already exists", path)
	}
	if err := os.MkdirAll(filepath.Dir(path), 0o755); err != nil {
		return err
	}
	// The directory may have been deleted by hand, leaving git thinking the branch is in use.
	_, _ = run(ctx, repoPath, "worktree", "prune")

	ref := archiveRef(id)
	saved := succeeds(ctx, repoPath, "show-ref", "--verify", "--quiet", ref)
	start := ""
	if saved {
		start = ref + "^"
		b, err := output(ctx, repoPath, "log", "-1", "--format=%B", ref)
		if err != nil {
			return err
		}
		branch = b
	}
	var args []string
	switch {
	case branch == "":
		args = []string{"worktree", "add", "--detach", path, start}
	case succeeds(ctx, repoPath, "show-ref", "--verify", "--quiet", "refs/heads/"+branch):
		args = []string{"worktree", "add", path, branch}
	default:
		if !saved {
			if _, err := Run(ctx, repoPath, "fetch", "origin", "+refs/heads/"+branch+":refs/remotes/origin/"+branch); err != nil {
				return fmt.Errorf("the branch %s no longer exists here or on origin", branch)
			}
			start = "refs/remotes/origin/" + branch
		}
		args = []string{"worktree", "add", "--no-track", "-b", branch, path, start}
	}
	if _, err := Run(ctx, repoPath, args...); err != nil {
		return err
	}
	if !saved {
		return nil
	}
	if !succeeds(ctx, repoPath, "diff", "--quiet", ref+"^", ref) {
		pick := append(append([]string{}, archiveIdentity...), "cherry-pick", "--no-commit", ref)
		if _, err := Run(ctx, path, pick...); err != nil {
			if unmerged, _ := output(ctx, path, "ls-files", "--unmerged"); unmerged == "" {
				_ = RemoveWorktree(ctx, repoPath, path, true)
				return err
			}
			// Conflicts are left in the files to resolve; the saved copy stays until the next archive.
			return nil
		}
		if _, err := Run(ctx, path, "reset", "--quiet"); err != nil {
			return err
		}
	}
	// Back on disk, so the copy has done its job. A leftover ref is harmless.
	_ = DeleteArchive(ctx, repoPath, id)
	return nil
}
