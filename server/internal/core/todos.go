package core

import (
	"fmt"
	"strconv"
	"strings"
	"time"

	"google.golang.org/protobuf/proto"

	domestiquev1 "github.com/arbarlow/domestique/server/gen/domestique/v1"
	"github.com/arbarlow/domestique/server/internal/store"
)

// A workspace's to-do list and artifacts live on the Workspace message, so every client gets them
// with the rest of the workspace (snapshot, then WorkspaceUpserted) and they persist with it.

const (
	maxTodos         = 200
	maxTodoLen       = 500
	maxArtifacts     = 100
	MaxArtifactBytes = 8 << 20
)

// mutateWorkspace is updateWorkspace for changes that can fail: nothing is saved or published
// when fn returns an error.
func (c *Server) mutateWorkspace(id string, fn func(w *domestiquev1.Workspace) error) (*domestiquev1.Workspace, error) {
	c.mu.Lock()
	defer c.mu.Unlock()
	w, ok := c.workspaces[id]
	if !ok {
		return nil, notFound("workspace", id)
	}
	if w.State == domestiquev1.WorkspaceState_WORKSPACE_STATE_ARCHIVED {
		return nil, fmt.Errorf("%w: workspace is archived", ErrPrecondition)
	}
	next := proto.Clone(w).(*domestiquev1.Workspace)
	if err := fn(next); err != nil {
		return nil, err
	}
	if err := c.store.PutWorkspace(next); err != nil {
		return nil, err
	}
	c.workspaces[id] = next
	c.publishServer(&domestiquev1.Event{Payload: &domestiquev1.Event_WorkspaceUpserted{WorkspaceUpserted: proto.Clone(next).(*domestiquev1.Workspace)}})
	return proto.Clone(next).(*domestiquev1.Workspace), nil
}

// SessionWorkspace returns the id of the workspace a session belongs to.
func (c *Server) SessionWorkspace(sessionID string) (string, error) {
	c.mu.Lock()
	defer c.mu.Unlock()
	m, ok := c.sessionMeta[sessionID]
	if !ok {
		return "", notFound("session", sessionID)
	}
	return m.WorkspaceId, nil
}

// EditTodos lets fn rewrite a workspace's list (a clone; fn may reorder, add and drop). New items
// without an id get one, and every item is validated.
func (c *Server) EditTodos(wsID string, fn func(todos []*domestiquev1.Todo) ([]*domestiquev1.Todo, error)) ([]*domestiquev1.Todo, error) {
	w, err := c.mutateWorkspace(wsID, func(w *domestiquev1.Workspace) error {
		next, err := fn(w.Todos)
		if err != nil {
			return err
		}
		if err := normalizeTodos(next); err != nil {
			return err
		}
		w.Todos = next
		return nil
	})
	if err != nil {
		return nil, err
	}
	return w.Todos, nil
}

// SaveTodos replaces the list (a person editing it).
func (c *Server) SaveTodos(req *domestiquev1.SaveTodos) (*domestiquev1.Workspace, error) {
	now := time.Now().UnixMilli()
	return c.mutateWorkspace(req.WorkspaceId, func(w *domestiquev1.Workspace) error {
		old := map[string]*domestiquev1.Todo{}
		for _, t := range w.Todos {
			old[t.Id] = t
		}
		next := make([]*domestiquev1.Todo, len(req.Todos))
		for i, t := range req.Todos {
			t = proto.Clone(t).(*domestiquev1.Todo)
			// Items the person changed are theirs now; untouched ones keep their author.
			if o := old[t.Id]; o == nil || o.Content != t.Content || o.Status != t.Status || o.Note != t.Note {
				t.SessionId, t.UpdatedAtMs = "", now
			}
			next[i] = t
		}
		if err := normalizeTodos(next); err != nil {
			return err
		}
		w.Todos = next
		return nil
	})
}

func normalizeTodos(todos []*domestiquev1.Todo) error {
	if len(todos) > maxTodos {
		return invalid("a to-do list holds at most %d items", maxTodos)
	}
	next := 1
	seen := map[string]bool{}
	for _, t := range todos {
		if n, ok := todoNumber(t.Id); ok && n >= next {
			next = n + 1
		}
	}
	for _, t := range todos {
		t.Content = strings.TrimSpace(t.Content)
		if t.Content == "" {
			return invalid("a to-do needs some text")
		}
		if len(t.Content) > maxTodoLen {
			t.Content = t.Content[:maxTodoLen]
		}
		if t.Status == domestiquev1.TodoStatus_TODO_STATUS_UNSPECIFIED {
			t.Status = domestiquev1.TodoStatus_TODO_STATUS_PENDING
		}
		if t.Id == "" || seen[t.Id] {
			t.Id = "t" + strconv.Itoa(next)
			next++
		}
		seen[t.Id] = true
		if t.UpdatedAtMs == 0 {
			t.UpdatedAtMs = time.Now().UnixMilli()
		}
	}
	return nil
}

func todoNumber(id string) (int, bool) {
	rest, ok := strings.CutPrefix(id, "t")
	if !ok {
		return 0, false
	}
	n, err := strconv.Atoi(rest)
	return n, err == nil
}

// Todos returns a workspace's list.
func (c *Server) Todos(wsID string) ([]*domestiquev1.Todo, error) {
	w, err := c.Workspace(wsID)
	if err != nil {
		return nil, err
	}
	return w.Todos, nil
}

// PutArtifact shows a new artifact (a.Id empty) or a new version of an existing one.
func (c *Server) PutArtifact(wsID string, a *domestiquev1.Artifact, data []byte) (*domestiquev1.Artifact, error) {
	if len(data) > MaxArtifactBytes {
		return nil, invalid("artifact is %d bytes; the limit is %d", len(data), MaxArtifactBytes)
	}
	a = proto.Clone(a).(*domestiquev1.Artifact)
	a.Title = strings.TrimSpace(a.Title)
	if a.Title == "" {
		return nil, invalid("an artifact needs a title")
	}
	a.Size = int64(len(data))
	a.UpdatedAtMs = time.Now().UnixMilli()
	var saved *domestiquev1.Artifact
	// The content is written before the metadata is published: a client that sees the new
	// version fetches it straight away.
	_, err := c.mutateWorkspace(wsID, func(w *domestiquev1.Workspace) error {
		idx := -1
		if a.Id != "" {
			for i, x := range w.Artifacts {
				if x.Id == a.Id {
					idx = i
				}
			}
			if idx < 0 {
				return notFound("artifact", a.Id)
			}
			a.Version = w.Artifacts[idx].Version + 1
		} else {
			if len(w.Artifacts) >= maxArtifacts {
				return invalid("this workspace already has %d artifacts; update or remove one", maxArtifacts)
			}
			n := 1
			for _, x := range w.Artifacts {
				if v, err := strconv.Atoi(strings.TrimPrefix(x.Id, "a")); err == nil && v >= n {
					n = v + 1
				}
			}
			a.Id, a.Version = "a"+strconv.Itoa(n), 1
		}
		if err := c.store.PutArtifactContent(wsID, a.Id, data); err != nil {
			return err
		}
		if idx >= 0 {
			w.Artifacts[idx] = a
		} else {
			w.Artifacts = append(w.Artifacts, a)
		}
		saved = proto.Clone(a).(*domestiquev1.Artifact)
		return nil
	})
	if err != nil {
		return nil, err
	}
	return saved, nil
}

// ArtifactContent returns an artifact's metadata and content.
func (c *Server) ArtifactContent(wsID, id string) (*domestiquev1.Artifact, []byte, error) {
	w, err := c.Workspace(wsID)
	if err != nil {
		return nil, nil, err
	}
	for _, a := range w.Artifacts {
		if a.Id == id {
			data, err := c.store.ArtifactContent(wsID, id)
			if err == store.ErrNotFound {
				data, err = nil, nil
			}
			return a, data, err
		}
	}
	return nil, nil, notFound("artifact", id)
}

func (c *Server) RemoveArtifact(wsID, id string) error {
	_, err := c.mutateWorkspace(wsID, func(w *domestiquev1.Workspace) error {
		for i, a := range w.Artifacts {
			if a.Id == id {
				w.Artifacts = append(w.Artifacts[:i], w.Artifacts[i+1:]...)
				return c.store.DeleteArtifactContent(wsID, id)
			}
		}
		return notFound("artifact", id)
	})
	return err
}
