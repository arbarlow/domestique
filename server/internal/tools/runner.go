package tools

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"mime"
	"net/url"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"time"

	domestiquev1 "github.com/arbarlow/domestique/server/gen/domestique/v1"
	"github.com/arbarlow/domestique/server/internal/core"
)

// ErrNoClient means no connected client can carry out a client action.
var ErrNoClient = errors.New("no Domestique app is connected to this server")

// Asker sends a ClientAction to a client and waits for its answer.
type Asker func(ctx context.Context, a *domestiquev1.ClientAction) (*domestiquev1.CompleteClientAction, error)

// Runner carries out tool calls for sessions on one server.
type Runner struct {
	Server *core.Server
	Ask    Asker
}

func result(format string, a ...any) *domestiquev1.AgentToolResult {
	return &domestiquev1.AgentToolResult{Text: fmt.Sprintf(format, a...)}
}

func failure(format string, a ...any) *domestiquev1.AgentToolResult {
	return &domestiquev1.AgentToolResult{Text: fmt.Sprintf(format, a...), IsError: true}
}

// Run executes one tool call. Problems are reported to the agent as error results, never as Go
// errors, so it can read them and adjust.
func (r *Runner) Run(ctx context.Context, sessionID, name, argsJSON string) *domestiquev1.AgentToolResult {
	tool, ok := lookup(name)
	if !ok {
		return failure("Unknown tool %q.", name)
	}
	wsID, err := r.Server.SessionWorkspace(sessionID)
	if err != nil {
		return failure("This session isn't known to the Domestique server (%v).", err)
	}
	if strings.TrimSpace(argsJSON) == "" {
		argsJSON = "{}"
	}
	var args map[string]any
	if err := json.Unmarshal([]byte(argsJSON), &args); err != nil {
		return failure("Arguments must be a JSON object: %v", err)
	}
	if tool.clientKind != "" {
		return r.ask(ctx, wsID, sessionID, tool.clientKind, argsJSON)
	}
	switch name {
	case "show_artifact":
		return r.showArtifact(wsID, sessionID, args)
	default:
		return r.todo(wsID, sessionID, name, args)
	}
}

func (r *Runner) ask(ctx context.Context, wsID, sessionID, kind, argsJSON string) *domestiquev1.AgentToolResult {
	if r.Ask == nil {
		return r.noClient(ctx, wsID, kind)
	}
	done, err := r.Ask(ctx, &domestiquev1.ClientAction{WorkspaceId: wsID, SessionId: sessionID, Kind: kind, ArgumentsJson: argsJSON})
	if errors.Is(err, ErrNoClient) {
		return r.noClient(ctx, wsID, kind)
	}
	if err != nil {
		return failure("Domestique couldn't do that: %v", err)
	}
	return &domestiquev1.AgentToolResult{Text: done.Text, IsError: done.IsError}
}

// noClient answers what the server can on its own when no app is connected.
func (r *Runner) noClient(ctx context.Context, wsID, kind string) *domestiquev1.AgentToolResult {
	const why = "The Domestique app isn't connected to this server right now, so the run dock and pull request tools aren't available. Carry on without them, or ask the user to open Domestique."
	if kind != "git.status" {
		return failure("%s", why)
	}
	ws, err := r.Server.Workspace(wsID)
	if err != nil {
		return failure("%v", err)
	}
	d, err := r.Server.Diff(ctx, wsID, "")
	if err != nil {
		return failure("%s\n\ngit: %v", why, err)
	}
	var b strings.Builder
	fmt.Fprintf(&b, "Branch %s, based on %s. %d commit(s) ahead, %d behind.\n", ws.Branch, ws.BaseBranch, d.Ahead, d.Behind)
	if ws.PrUrl != "" {
		fmt.Fprintf(&b, "Pull request: %s\n", ws.PrUrl)
	}
	fmt.Fprintf(&b, "%d file(s) differ from the base:\n", len(d.Files))
	for i, f := range d.Files {
		if i == 50 {
			fmt.Fprintf(&b, "... and %d more\n", len(d.Files)-50)
			break
		}
		fmt.Fprintf(&b, "  %s +%d -%d\n", f.Path, f.Additions, f.Deletions)
	}
	b.WriteString("\n(Pull request checks aren't available: the Domestique app isn't connected.)")
	return result("%s", b.String())
}

// ---- to-dos

func argString(args map[string]any, key string) (string, bool) {
	v, ok := args[key].(string)
	return strings.TrimSpace(v), ok
}

func parseStatus(s string) (domestiquev1.TodoStatus, bool) {
	switch strings.ToLower(strings.ReplaceAll(s, " ", "_")) {
	case "pending", "todo":
		return domestiquev1.TodoStatus_TODO_STATUS_PENDING, true
	case "in_progress", "in-progress", "active":
		return domestiquev1.TodoStatus_TODO_STATUS_IN_PROGRESS, true
	case "done", "completed", "complete":
		return domestiquev1.TodoStatus_TODO_STATUS_DONE, true
	case "blocked":
		return domestiquev1.TodoStatus_TODO_STATUS_BLOCKED, true
	}
	return 0, false
}

func (r *Runner) todo(wsID, sessionID, name string, args map[string]any) *domestiquev1.AgentToolResult {
	if name == "todo_list" {
		todos, err := r.Server.Todos(wsID)
		if err != nil {
			return failure("%v", err)
		}
		return result("%s", RenderTodos(todos))
	}
	now := time.Now().UnixMilli()
	touch := func(t *domestiquev1.Todo) { t.SessionId, t.UpdatedAtMs = sessionID, now }
	var userErr error
	fail := func(format string, a ...any) error {
		userErr = fmt.Errorf(format, a...)
		return userErr
	}
	todos, err := r.Server.EditTodos(wsID, func(todos []*domestiquev1.Todo) ([]*domestiquev1.Todo, error) {
		find := func() (int, error) {
			id, _ := argString(args, "id")
			if id == "" {
				return -1, fail("id is required")
			}
			for i, t := range todos {
				if t.Id == id {
					return i, nil
				}
			}
			return -1, fail("There's no to-do with id %q. Call todo_list to see the current ids.", id)
		}
		switch name {
		case "todo_set":
			raw, _ := args["items"].([]any)
			var next []*domestiquev1.Todo
			for _, v := range raw {
				if s, ok := v.(string); ok && strings.TrimSpace(s) != "" {
					t := &domestiquev1.Todo{Content: s, Status: domestiquev1.TodoStatus_TODO_STATUS_PENDING}
					touch(t)
					next = append(next, t)
				}
			}
			if len(next) == 0 {
				return nil, fail("items must be a non-empty list of strings")
			}
			return next, nil
		case "todo_add":
			content, _ := argString(args, "content")
			if content == "" {
				return nil, fail("content is required")
			}
			t := &domestiquev1.Todo{Content: content, Status: domestiquev1.TodoStatus_TODO_STATUS_PENDING}
			touch(t)
			at := len(todos)
			if after, _ := argString(args, "after_id"); after != "" {
				i := slices.IndexFunc(todos, func(t *domestiquev1.Todo) bool { return t.Id == after })
				if i < 0 {
					return nil, fail("There's no to-do with id %q.", after)
				}
				at = i + 1
			}
			return slices.Insert(todos, at, t), nil
		case "todo_start":
			i, err := find()
			if err != nil {
				return nil, err
			}
			for j, t := range todos {
				// One item in progress per session; other sessions' work stays as it is.
				if j != i && t.Status == domestiquev1.TodoStatus_TODO_STATUS_IN_PROGRESS && t.SessionId == sessionID {
					t.Status = domestiquev1.TodoStatus_TODO_STATUS_PENDING
					touch(t)
				}
			}
			todos[i].Status = domestiquev1.TodoStatus_TODO_STATUS_IN_PROGRESS
			touch(todos[i])
			return todos, nil
		case "todo_done":
			i, err := find()
			if err != nil {
				return nil, err
			}
			todos[i].Status = domestiquev1.TodoStatus_TODO_STATUS_DONE
			if note, ok := argString(args, "note"); ok {
				todos[i].Note = note
			}
			touch(todos[i])
			return todos, nil
		case "todo_update":
			i, err := find()
			if err != nil {
				return nil, err
			}
			if rm, _ := args["remove"].(bool); rm {
				return slices.Delete(todos, i, i+1), nil
			}
			t := todos[i]
			if c, ok := argString(args, "content"); ok && c != "" {
				t.Content = c
			}
			if s, ok := argString(args, "status"); ok && s != "" {
				st, valid := parseStatus(s)
				if !valid {
					return nil, fail("status must be pending, in_progress, done or blocked")
				}
				t.Status = st
			}
			if n, ok := argString(args, "note"); ok {
				t.Note = n
			}
			touch(t)
			return todos, nil
		}
		return nil, fail("unknown to-do tool %s", name)
	})
	if userErr != nil {
		return failure("%v", userErr)
	}
	if err != nil {
		return failure("%v", err)
	}
	return result("%s", RenderTodos(todos))
}

// RenderTodos is the list as the agent reads it back.
func RenderTodos(todos []*domestiquev1.Todo) string {
	if len(todos) == 0 {
		return "The to-do list is empty."
	}
	done := 0
	for _, t := range todos {
		if t.Status == domestiquev1.TodoStatus_TODO_STATUS_DONE {
			done++
		}
	}
	var b strings.Builder
	fmt.Fprintf(&b, "To-do list (%d of %d done):\n", done, len(todos))
	for _, t := range todos {
		mark, suffix := "[ ]", ""
		switch t.Status {
		case domestiquev1.TodoStatus_TODO_STATUS_DONE:
			mark = "[x]"
		case domestiquev1.TodoStatus_TODO_STATUS_IN_PROGRESS:
			mark, suffix = "[>]", " (in progress)"
		case domestiquev1.TodoStatus_TODO_STATUS_BLOCKED:
			mark, suffix = "[!]", " (blocked)"
		}
		if t.SessionId == "" {
			suffix += " (added or edited by the user)"
		}
		fmt.Fprintf(&b, "%s %s: %s%s\n", mark, t.Id, t.Content, suffix)
		if t.Note != "" {
			fmt.Fprintf(&b, "      note: %s\n", t.Note)
		}
	}
	return strings.TrimRight(b.String(), "\n")
}

// ---- artifacts

var imageTypes = map[string]string{".png": "image/png", ".jpg": "image/jpeg", ".jpeg": "image/jpeg", ".gif": "image/gif", ".webp": "image/webp"}

func (r *Runner) showArtifact(wsID, sessionID string, args map[string]any) *domestiquev1.AgentToolResult {
	title, _ := argString(args, "title")
	path, _ := argString(args, "path")
	urlArg, _ := argString(args, "url")
	content, hasContent := args["content"].(string)
	format, _ := argString(args, "format")
	id, _ := argString(args, "id")
	given := 0
	for _, set := range []bool{path != "", urlArg != "", hasContent && content != ""} {
		if set {
			given++
		}
	}
	if given != 1 {
		return failure("Give exactly one of path, content or url.")
	}
	a := &domestiquev1.Artifact{Id: id, Title: title, SessionId: sessionID}
	var data []byte
	switch {
	case urlArg != "":
		u, err := url.Parse(urlArg)
		if err != nil || (u.Scheme != "http" && u.Scheme != "https") {
			return failure("url must be an http:// or https:// URL.")
		}
		a.Format, a.Url = domestiquev1.ArtifactFormat_ARTIFACT_FORMAT_URL, urlArg
	case path != "":
		ws, err := r.Server.Workspace(wsID)
		if err != nil {
			return failure("%v", err)
		}
		full := path
		if !filepath.IsAbs(full) {
			full = filepath.Join(ws.Path, full)
		}
		st, err := os.Stat(full)
		if err != nil {
			return failure("Can't read %s: %v", path, err)
		}
		if st.IsDir() {
			return failure("%s is a directory; give a file.", path)
		}
		if st.Size() > core.MaxArtifactBytes {
			return failure("%s is %d bytes; artifacts can be at most %d.", path, st.Size(), core.MaxArtifactBytes)
		}
		if data, err = os.ReadFile(full); err != nil {
			return failure("Can't read %s: %v", path, err)
		}
		a.SourcePath = path
		a.Format, a.MediaType = formatForPath(full, format)
		if a.Title == "" {
			a.Title = filepath.Base(full)
		}
	default:
		data = []byte(content)
		a.Format, a.MediaType = formatForContent(content, format)
	}
	if a.Format == domestiquev1.ArtifactFormat_ARTIFACT_FORMAT_IMAGE && a.MediaType == "" {
		return failure("Images must be a .png, .jpg, .gif or .webp file.")
	}
	saved, err := r.Server.PutArtifact(wsID, a, data)
	if err != nil {
		return failure("%v", err)
	}
	verb := "Showing"
	if saved.Version > 1 {
		verb = fmt.Sprintf("Updated to version %d:", saved.Version)
	}
	return result("%s %q in Domestique's side panel (artifact id %s). To change it, call show_artifact again with id %q.", verb, saved.Title, saved.Id, saved.Id)
}

func formatForPath(path, format string) (domestiquev1.ArtifactFormat, string) {
	ext := strings.ToLower(filepath.Ext(path))
	if f, ok := parseFormat(format); ok {
		if f == domestiquev1.ArtifactFormat_ARTIFACT_FORMAT_IMAGE {
			return f, imageTypes[ext]
		}
		return f, mediaType(f, ext)
	}
	switch ext {
	case ".html", ".htm":
		return domestiquev1.ArtifactFormat_ARTIFACT_FORMAT_HTML, "text/html"
	case ".md", ".markdown", ".mdx":
		return domestiquev1.ArtifactFormat_ARTIFACT_FORMAT_MARKDOWN, "text/markdown"
	case ".svg":
		return domestiquev1.ArtifactFormat_ARTIFACT_FORMAT_SVG, "image/svg+xml"
	}
	if t, ok := imageTypes[ext]; ok {
		return domestiquev1.ArtifactFormat_ARTIFACT_FORMAT_IMAGE, t
	}
	return domestiquev1.ArtifactFormat_ARTIFACT_FORMAT_TEXT, "text/plain"
}

func formatForContent(content, format string) (domestiquev1.ArtifactFormat, string) {
	if f, ok := parseFormat(format); ok {
		return f, mediaType(f, "")
	}
	head := strings.ToLower(strings.TrimSpace(content))
	switch {
	case strings.HasPrefix(head, "<!doctype html"), strings.HasPrefix(head, "<html"):
		return domestiquev1.ArtifactFormat_ARTIFACT_FORMAT_HTML, "text/html"
	case strings.HasPrefix(head, "<svg"), strings.HasPrefix(head, "<?xml") && strings.Contains(head, "<svg"):
		return domestiquev1.ArtifactFormat_ARTIFACT_FORMAT_SVG, "image/svg+xml"
	}
	return domestiquev1.ArtifactFormat_ARTIFACT_FORMAT_MARKDOWN, "text/markdown"
}

func parseFormat(s string) (domestiquev1.ArtifactFormat, bool) {
	switch strings.ToLower(s) {
	case "html":
		return domestiquev1.ArtifactFormat_ARTIFACT_FORMAT_HTML, true
	case "markdown", "md":
		return domestiquev1.ArtifactFormat_ARTIFACT_FORMAT_MARKDOWN, true
	case "svg":
		return domestiquev1.ArtifactFormat_ARTIFACT_FORMAT_SVG, true
	case "image":
		return domestiquev1.ArtifactFormat_ARTIFACT_FORMAT_IMAGE, true
	case "text":
		return domestiquev1.ArtifactFormat_ARTIFACT_FORMAT_TEXT, true
	}
	return 0, false
}

func mediaType(f domestiquev1.ArtifactFormat, ext string) string {
	switch f {
	case domestiquev1.ArtifactFormat_ARTIFACT_FORMAT_HTML:
		return "text/html"
	case domestiquev1.ArtifactFormat_ARTIFACT_FORMAT_MARKDOWN:
		return "text/markdown"
	case domestiquev1.ArtifactFormat_ARTIFACT_FORMAT_SVG:
		return "image/svg+xml"
	}
	if t := mime.TypeByExtension(ext); t != "" {
		return t
	}
	return "text/plain"
}
