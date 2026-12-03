package client_test

import (
	"context"
	"encoding/json"
	"os"
	"path/filepath"
	"strings"
	"testing"

	domestiquev1 "github.com/arbarlow/domestique/server/gen/domestique/v1"
	"github.com/arbarlow/domestique/server/client"
	"github.com/arbarlow/domestique/server/internal/rpc"
)

func callTool(t *testing.T, c *client.Client, sessionID, name string, args any) *domestiquev1.AgentToolResult {
	t.Helper()
	b, _ := json.Marshal(args)
	r, err := c.CallAgentTool(ctx(t), sessionID, name, string(b))
	if err != nil {
		t.Fatalf("%s: %v", name, err)
	}
	return r
}

func workspace(t *testing.T, c *client.Client, id string) *domestiquev1.Workspace {
	t.Helper()
	list, err := c.Workspaces(ctx(t), "", false)
	if err != nil {
		t.Fatal(err)
	}
	for _, w := range list {
		if w.Id == id {
			return w
		}
	}
	t.Fatalf("workspace %s not listed", id)
	return nil
}

func TestAgentTodos(t *testing.T) {
	e := newEnv(t)
	c := e.dial()
	ws, s := setup(t, e, c)

	r := callTool(t, c, s.Id, "todo_set", map[string]any{"items": []string{"Plan", "Build", "Test"}})
	if r.IsError || !strings.Contains(r.Text, "t3: Test") {
		t.Fatalf("todo_set = %v", r)
	}
	callTool(t, c, s.Id, "todo_start", map[string]any{"id": "t2"})
	r = callTool(t, c, s.Id, "todo_start", map[string]any{"id": "t3"})
	if !strings.Contains(r.Text, "[ ] t2") || !strings.Contains(r.Text, "[>] t3") {
		t.Fatalf("starting t3 should put t2 back: %s", r.Text)
	}
	callTool(t, c, s.Id, "todo_done", map[string]any{"id": "t3", "note": "all green"})
	callTool(t, c, s.Id, "todo_add", map[string]any{"content": "Docs", "after_id": "t1"})
	if r := callTool(t, c, s.Id, "todo_start", map[string]any{"id": "t99"}); !r.IsError {
		t.Fatalf("unknown id should fail: %v", r)
	}

	got := workspace(t, c, ws.Id).Todos
	var order []string
	for _, td := range got {
		order = append(order, td.Id+"="+td.Status.String())
	}
	want := "t1=TODO_STATUS_PENDING t4=TODO_STATUS_PENDING t2=TODO_STATUS_PENDING t3=TODO_STATUS_DONE"
	if strings.Join(order, " ") != want {
		t.Fatalf("todos = %s, want %s", strings.Join(order, " "), want)
	}
	if got[3].Note != "all green" || got[3].SessionId != s.Id {
		t.Fatalf("t3 = %v", got[3])
	}

	// A person edits one item: it becomes theirs, the others keep their author.
	got[0].Content = "Plan it properly"
	got = append(got, &domestiquev1.Todo{Content: "Ship"})
	saved, err := c.SaveTodos(ctx(t), ws.Id, got)
	if err != nil {
		t.Fatal(err)
	}
	if saved.Todos[0].SessionId != "" || saved.Todos[1].SessionId != s.Id || saved.Todos[4].Id != "t5" {
		t.Fatalf("saved = %v", saved.Todos)
	}
	r = callTool(t, c, s.Id, "todo_list", map[string]any{})
	if !strings.Contains(r.Text, "t1: Plan it properly (added or edited by the user)") {
		t.Fatalf("todo_list = %s", r.Text)
	}
	if _, err := c.SaveTodos(ctx(t), ws.Id, []*domestiquev1.Todo{{Content: "  "}}); err == nil {
		t.Fatal("an empty to-do was accepted")
	}
}

func TestAgentArtifacts(t *testing.T) {
	e := newEnv(t)
	c := e.dial()
	ws, s := setup(t, e, c)

	r := callTool(t, c, s.Id, "show_artifact", map[string]any{"title": "Plan", "content": "# Plan\n\n- one"})
	if r.IsError || !strings.Contains(r.Text, `id "a1"`) {
		t.Fatalf("show_artifact = %v", r)
	}
	r = callTool(t, c, s.Id, "show_artifact", map[string]any{"title": "Plan", "content": "# Plan v2", "id": "a1"})
	if !strings.Contains(r.Text, "version 2") {
		t.Fatalf("update = %v", r)
	}
	os.WriteFile(filepath.Join(ws.Path, "report.html"), []byte("<!doctype html><p>hi</p>"), 0o644)
	callTool(t, c, s.Id, "show_artifact", map[string]any{"title": "Report", "path": "report.html"})
	callTool(t, c, s.Id, "show_artifact", map[string]any{"title": "App", "url": "http://localhost:41000"})
	for _, bad := range []map[string]any{
		{"title": "x", "content": "a", "path": "report.html"},
		{"title": "x"},
		{"title": "x", "path": "missing.png"},
		{"title": "x", "url": "file:///etc/passwd"},
		{"title": "x", "content": "a", "id": "a42"},
	} {
		if r := callTool(t, c, s.Id, "show_artifact", bad); !r.IsError {
			t.Fatalf("%v should fail: %v", bad, r)
		}
	}

	arts := workspace(t, c, ws.Id).Artifacts
	if len(arts) != 3 || arts[0].Version != 2 || arts[0].Format != domestiquev1.ArtifactFormat_ARTIFACT_FORMAT_MARKDOWN ||
		arts[1].Format != domestiquev1.ArtifactFormat_ARTIFACT_FORMAT_HTML || arts[2].Url != "http://localhost:41000" {
		t.Fatalf("artifacts = %v", arts)
	}
	got, err := c.Artifact(ctx(t), ws.Id, "a1")
	if err != nil || string(got.Data) != "# Plan v2" {
		t.Fatalf("artifact = %v, %v", got, err)
	}
	if err := c.RemoveArtifact(ctx(t), ws.Id, "a1"); err != nil {
		t.Fatal(err)
	}
	if _, err := c.Artifact(ctx(t), ws.Id, "a1"); !client.IsNotFound(err) {
		t.Fatalf("removed artifact: %v", err)
	}
}

func TestClientActions(t *testing.T) {
	e := newEnv(t)
	c := e.dial()
	ws, s := setup(t, e, c)

	// No app connected: client tools say so; git_status falls back to what the server sees.
	if r := callTool(t, c, s.Id, "run_status", map[string]any{}); !r.IsError || !strings.Contains(r.Text, "isn't connected") {
		t.Fatalf("run_status without an app = %v", r)
	}
	if r := callTool(t, c, s.Id, "git_status", map[string]any{}); r.IsError || !strings.Contains(r.Text, "Branch "+ws.Branch) {
		t.Fatalf("git_status fallback = %v", r)
	}

	// An app that takes actions.
	app := e.dial(client.WithCapabilities(rpc.CapClientActions))
	sub, err := app.SubscribeServer(ctx(t))
	if err != nil {
		t.Fatal(err)
	}
	defer sub.Close()
	// The client is registered by the time its snapshot arrives.
	waitSnapshot(t, sub)
	got := make(chan *domestiquev1.ClientAction, 1)
	go func() {
		for ev := range sub.Events() {
			a := ev.GetClientAction()
			if a == nil {
				continue
			}
			got <- a
			_ = app.CompleteClientAction(context.Background(), a.Id, "web: running on :41000", false)
		}
	}()

	r := callTool(t, c, s.Id, "run_restart", map[string]any{"task": "web"})
	if r.IsError || r.Text != "web: running on :41000" {
		t.Fatalf("run_restart = %v", r)
	}
	a := <-got
	if a.Kind != "run.restart" || a.WorkspaceId != ws.Id || a.SessionId != s.Id || !strings.Contains(a.ArgumentsJson, `"web"`) {
		t.Fatalf("action = %v", a)
	}
	if err := app.CompleteClientAction(ctx(t), a.Id, "late", false); !client.IsNotFound(err) {
		t.Fatalf("a second answer should be rejected: %v", err)
	}
}

// waitSnapshot drains the first event (the snapshot) so later ones are live.
func waitSnapshot(t *testing.T, sub *client.Subscription) {
	t.Helper()
	select {
	case ev := <-sub.Events():
		if ev.GetServerSnapshot() == nil {
			t.Fatalf("first event = %v", ev)
		}
	case <-ctx(t).Done():
		t.Fatal("no snapshot")
	}
}

func TestAgentToolScopes(t *testing.T) {
	e := newEnv(t)
	c := e.dial()
	_, s := setup(t, e, c)
	read := dialScope(t, "ws://"+e.tcpAddr, e.st, domestiquev1.TokenScope_TOKEN_SCOPE_READ)
	if _, err := read.CallAgentTool(ctx(t), s.Id, "todo_list", "{}"); client.Code(err) != domestiquev1.ErrorCode_ERROR_CODE_PERMISSION_DENIED {
		t.Fatalf("READ called a tool: %v", err)
	}
	if r := callTool(t, c, "no-such-session", "todo_list", map[string]any{}); !r.IsError {
		t.Fatalf("unknown session = %v", r)
	}
}
