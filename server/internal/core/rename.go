package core

import (
	"context"
	"fmt"
	"strings"
	"unicode/utf8"

	domestiquev1 "github.com/arbarlow/domestique/server/gen/domestique/v1"
	"github.com/arbarlow/domestique/server/internal/git"
)

const maxTitleLen = 100

// RenameWorkspace changes a workspace's title and/or branch. The worktree folder keeps its name, so
// running agents and processes are undisturbed.
func (c *Server) RenameWorkspace(ctx context.Context, req *domestiquev1.RenameWorkspace) (*domestiquev1.Workspace, error) {
	ws, repo, err := c.workspaceAndRepo(req.WorkspaceId)
	if err != nil {
		return nil, err
	}
	var title string
	if req.Title != nil {
		title = strings.Join(strings.Fields(*req.Title), " ")
		if utf8.RuneCountInString(title) > maxTitleLen {
			return nil, invalid("a workspace name is at most %d characters", maxTitleLen)
		}
	}
	branch := ws.Branch
	if req.Branch != nil {
		branch = strings.TrimSpace(*req.Branch)
	}
	if branch != ws.Branch {
		switch {
		case ws.State == domestiquev1.WorkspaceState_WORKSPACE_STATE_ARCHIVED:
			return nil, fmt.Errorf("%w: restore the workspace before renaming its branch", ErrPrecondition)
		case ws.State != domestiquev1.WorkspaceState_WORKSPACE_STATE_READY && ws.State != domestiquev1.WorkspaceState_WORKSPACE_STATE_FAILED:
			return nil, fmt.Errorf("%w: the workspace is still being set up", ErrPrecondition)
		case ws.PrNumber != 0:
			return nil, fmt.Errorf("%w: pull request #%d is tied to branch %s", ErrPrecondition, ws.PrNumber, ws.Branch)
		case !git.ValidBranchName(ctx, branch):
			return nil, invalid("%q isn't a valid branch name", branch)
		}
		if err := git.RenameBranch(ctx, repo.Path, ws.Branch, branch); err != nil {
			return nil, err
		}
	}
	// Not mutateWorkspace: an archived workspace can still be renamed.
	c.updateWorkspace(ws.Id, func(w *domestiquev1.Workspace) {
		if req.Title != nil {
			w.Title = title
		}
		w.Branch = branch
	})
	return c.Workspace(ws.Id)
}
