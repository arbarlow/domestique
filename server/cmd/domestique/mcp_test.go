package main

import (
	"bufio"
	"context"
	"encoding/json"
	"io"
	"log/slog"
	"net"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"sync"
	"testing"
	"time"

	domestiquev1 "github.com/arbarlow/domestique/server/gen/domestique/v1"
	"github.com/arbarlow/domestique/server/client"
	"github.com/arbarlow/domestique/server/internal/core"
	"github.com/arbarlow/domestique/server/internal/rpc"
	"github.com/arbarlow/domestique/server/internal/store"
	"github.com/arbarlow/domestique/server/internal/tools"
)

// TestMcpOverStdio drives the real `domestique mcp` binary the way an agent does.
func TestMcpOverStdio(t *testing.T) {
	bin := domestiqueBinary(t)
	dir, err := os.MkdirTemp("", "tcm")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { os.RemoveAll(dir) })
	dir, _ = filepath.EvalSymlinks(dir)
	repo := filepath.Join(dir, "repo")
	for _, args := range [][]string{{"init", "-b", "main", repo}, {"-C", repo, "commit", "--allow-empty", "-m", "init"}} {
		cmd := exec.Command("git", args...)
		cmd.Env = append(os.Environ(), "GIT_AUTHOR_NAME=t", "GIT_AUTHOR_EMAIL=t@t", "GIT_COMMITTER_NAME=t", "GIT_COMMITTER_EMAIL=t@t")
		if out, err := cmd.CombinedOutput(); err != nil {
			t.Fatalf("git %v: %v\n%s", args, err, out)
		}
	}

	quiet := slog.New(slog.NewTextHandler(io.Discard, nil))
	st, err := store.Open(filepath.Join(dir, "tc.sqlite"))
	if err != nil {
		t.Fatal(err)
	}
	server, err := core.New(core.Options{Name: "mcp-test", Version: "test", Store: st, Log: quiet,
		WorkspacesRoot: filepath.Join(dir, "ws"), ReposRoot: filepath.Join(dir, "repos")})
	if err != nil {
		t.Fatal(err)
	}
	srv := rpc.NewServer(server, st, quiet)
	sock := filepath.Join(dir, "s.sock")
	ul, err := net.Listen("unix", sock)
	if err != nil {
		t.Fatal(err)
	}
	ctx, cancel := context.WithTimeout(context.Background(), 30*time.Second)
	var wg sync.WaitGroup
	wg.Add(1)
	go func() { defer wg.Done(); _ = srv.Serve(ctx, ul, true) }()
	t.Cleanup(func() { cancel(); wg.Wait(); server.Shutdown(); st.Close() })

	c, err := client.Dial(ctx, "unix://"+sock, client.WithLogger(quiet))
	if err != nil {
		t.Fatal(err)
	}
	defer c.Close()
	r, err := c.AddRepository(ctx, &domestiquev1.AddRepository{Path: repo})
	if err != nil {
		t.Fatal(err)
	}
	ws, err := c.CreateWorkspace(ctx, &domestiquev1.CreateWorkspace{RepositoryId: r.Id})
	if err != nil {
		t.Fatal(err)
	}
	if _, err := c.WaitWorkspace(ctx, ws.Id); err != nil {
		t.Fatal(err)
	}
	session, err := c.OpenSession(ctx, &domestiquev1.OpenSession{WorkspaceId: ws.Id})
	if err != nil {
		t.Fatal(err)
	}

	cmd := exec.CommandContext(ctx, bin, "mcp", "--url", "unix://"+sock, "--session", session.Id)
	stdin, _ := cmd.StdinPipe()
	stdout, _ := cmd.StdoutPipe()
	if err := cmd.Start(); err != nil {
		t.Fatal(err)
	}
	defer func() { stdin.Close(); _ = cmd.Wait() }()
	out := bufio.NewScanner(stdout)
	out.Buffer(make([]byte, 1<<20), 1<<20)
	ask := func(id int, method string, params any) map[string]any {
		t.Helper()
		b, _ := json.Marshal(map[string]any{"jsonrpc": "2.0", "id": id, "method": method, "params": params})
		stdin.Write(append(b, '\n'))
		if !out.Scan() {
			t.Fatalf("%s: no answer (%v)", method, out.Err())
		}
		var resp map[string]any
		if err := json.Unmarshal(out.Bytes(), &resp); err != nil {
			t.Fatalf("%s: %v: %s", method, err, out.Bytes())
		}
		if resp["id"] != float64(id) {
			t.Fatalf("%s: answered %v", method, resp)
		}
		return resp
	}

	init := ask(1, "initialize", map[string]any{"protocolVersion": "2025-06-18", "capabilities": map[string]any{}, "clientInfo": map[string]any{"name": "test"}})
	res := init["result"].(map[string]any)
	if res["protocolVersion"] != "2025-06-18" || !strings.Contains(res["instructions"].(string), "todo_start") {
		t.Fatalf("initialize = %v", init)
	}
	stdin.Write([]byte(`{"jsonrpc":"2.0","method":"notifications/initialized"}` + "\n"))

	list := ask(2, "tools/list", map[string]any{})["result"].(map[string]any)["tools"].([]any)
	if len(list) != len(tools.All()) {
		t.Fatalf("tools/list has %d tools", len(list))
	}

	call := ask(3, "tools/call", map[string]any{"name": "todo_set", "arguments": map[string]any{"items": []string{"One", "Two"}}})["result"].(map[string]any)
	text := call["content"].([]any)[0].(map[string]any)["text"].(string)
	if call["isError"] != false || !strings.Contains(text, "t2: Two") {
		t.Fatalf("tools/call = %v", call)
	}
	if todos, _ := server.Todos(ws.Id); len(todos) != 2 {
		t.Fatalf("server todos = %v", todos)
	}

	if e := ask(4, "resources/list", map[string]any{})["error"]; e == nil {
		t.Fatal("unknown methods should be errors")
	}
}
