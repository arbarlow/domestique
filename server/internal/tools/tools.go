// Package tools is Domestique's own MCP tool set for agents: the workspace's to-do list, artifacts,
// the run dock, and the git and ship flow. `domestique mcp` serves the definitions over stdio and
// sends every call to the server (CallAgentTool), where Runner carries it out. Things a client
// owns (the run dock and pull request status live in the Mac app) go to it as a ClientAction.
package tools

// Name is the MCP server name agents know these tools by (mcp__domestique__todo_start).
const Name = "domestique"

// Instructions go to the agent in the MCP initialize result; Claude Code shows them to the model
// as the server's usage notes.
const Instructions = `You are running inside Domestique, a Mac app that runs coding agents in isolated git worktrees. The user watches this workspace in Domestique while you work, and these tools drive what they see there.

To-do list: for any task with more than a couple of steps, plan it with todo_set before you start. Call todo_start right before you begin an item and todo_done as soon as it is finished; don't batch updates up at the end. Keep exactly one item in progress. Add items with todo_add when you discover more work, and mark an item blocked with todo_update when you can't continue it. The user can edit the list too: call todo_list when you resume work or after a long pause, and treat items they added as part of the task.

Artifacts: use show_artifact to put something in front of the user in Domestique's side panel: an HTML page or report, a Markdown document, an SVG or image (a diagram, a screenshot), or a live URL such as the dev server. Show it again with the same id to update it.

Run dock: the user's dev stack (domestique.toml tasks) runs in Domestique on this workspace's own ports. Use run_status, run_start, run_stop, run_restart and run_logs to control and inspect it instead of starting the same servers yourself in the shell, which would fight it for the ports.

Git and shipping: git_status tells you the branch, what's ahead of the base, the pull request and its checks. When asked to ship, open a PR or push, call ship_instructions first and follow them. After you open a pull request yourself, call link_pull_request so Domestique tracks it. Only merge with merge_pull_request when the user asks you to.`

// Tool is one MCP tool definition.
type Tool struct {
	Name        string         `json:"name"`
	Description string         `json:"description"`
	InputSchema map[string]any `json:"inputSchema"`
	// Carried out by a client (ClientAction kind); empty = the server handles it.
	clientKind string
	// Safe to call without asking, even in Ask mode.
	autoApprove bool
}

func object(required []string, props map[string]any) map[string]any {
	s := map[string]any{"type": "object", "properties": props, "additionalProperties": false}
	if len(required) > 0 {
		s["required"] = required
	}
	return s
}

func str(desc string) map[string]any { return map[string]any{"type": "string", "description": desc} }

func enum(desc string, values ...string) map[string]any {
	return map[string]any{"type": "string", "description": desc, "enum": values}
}

var taskArg = str("A task id from domestique.toml (see run_status). Omit for the default stack.")

var all = []Tool{
	{
		Name:        "todo_set",
		Description: "Replace this workspace's to-do list with a fresh plan (every item pending). Use it at the start of a multi-step task, or to re-plan. It discards the current list, so call todo_list first if the user may have added items.",
		InputSchema: object([]string{"items"}, map[string]any{
			"items": map[string]any{"type": "array", "minItems": 1, "items": map[string]any{"type": "string"}, "description": "The steps, in order. Short and concrete, e.g. \"Add the artifacts table to the store\"."},
		}),
		autoApprove: true,
	},
	{
		Name:        "todo_add",
		Description: "Add one item to the to-do list (pending). Appended at the end unless after_id is given.",
		InputSchema: object([]string{"content"}, map[string]any{
			"content":  str("What needs doing."),
			"after_id": str("Insert after this item's id."),
		}),
		autoApprove: true,
	},
	{
		Name:        "todo_start",
		Description: "Mark an item as what you're working on now. The user sees it live. Any other item you had in progress goes back to pending.",
		InputSchema: object([]string{"id"}, map[string]any{"id": str("The item's id, e.g. \"t3\".")}),
		autoApprove: true,
	},
	{
		Name:        "todo_done",
		Description: "Mark an item as finished. Call it as soon as the item is done.",
		InputSchema: object([]string{"id"}, map[string]any{
			"id":   str("The item's id."),
			"note": str("Optional one-line note on the outcome."),
		}),
		autoApprove: true,
	},
	{
		Name:        "todo_update",
		Description: "Change an item: its text, its status (e.g. blocked, with a note saying why), or remove it.",
		InputSchema: object([]string{"id"}, map[string]any{
			"id":      str("The item's id."),
			"content": str("New text."),
			"status":  enum("New status.", "pending", "in_progress", "done", "blocked"),
			"note":    str("A note shown under the item (why it's blocked, what was done). Empty string clears it."),
			"remove":  map[string]any{"type": "boolean", "description": "Delete the item."},
		}),
		autoApprove: true,
	},
	{
		Name:        "todo_list",
		Description: "Show the current to-do list with ids and statuses, including any changes the user made.",
		InputSchema: object(nil, map[string]any{}),
		autoApprove: true,
	},
	{
		Name: "show_artifact",
		Description: "Show the user something in Domestique's side panel and open it there. Give exactly one of path (a file you wrote: .html, .md, .svg, .png, .jpg, .gif, .webp or text), content (inline text, HTML, Markdown or SVG) or url (a live page, e.g. http://localhost:$DOMESTIQUE_PORT). " +
			"HTML is shown in a web view without access to other local files, so inline its CSS, JS and images (scripts from public CDNs work). To update an artifact, call this again with its id.",
		InputSchema: object([]string{"title"}, map[string]any{
			"title":   str("A short name shown on its tab."),
			"path":    str("A file to show: absolute, or relative to the worktree."),
			"content": str("Inline content to show."),
			"url":     str("A URL to show live."),
			"format":  enum("Usually inferred from the file extension or content.", "html", "markdown", "svg", "image", "text", "url"),
			"id":      str("Update this artifact (from an earlier show_artifact) instead of adding a new one."),
		}),
		autoApprove: true,
	},
	{
		Name:        "run_status",
		Description: "The run dock: each domestique.toml task with its state, the ports it listens on and URLs to open, plus this workspace's port range.",
		InputSchema: object(nil, map[string]any{}),
		clientKind:  "run.status",
		autoApprove: true,
	},
	{
		Name:        "run_start",
		Description: "Start a task in the run dock, or the default stack when no task is given. Returns once it's started; check run_logs or run_status to see it come up.",
		InputSchema: object(nil, map[string]any{"task": taskArg}),
		clientKind:  "run.start",
		autoApprove: true,
	},
	{
		Name:        "run_stop",
		Description: "Stop a task in the run dock, or everything that's running when no task is given.",
		InputSchema: object(nil, map[string]any{"task": str("A task id. Omit to stop everything.")}),
		clientKind:  "run.stop",
		autoApprove: true,
	},
	{
		Name:        "run_restart",
		Description: "Restart a task in the run dock (e.g. after changing server code or config), or every running task (the default stack if nothing is running) when no task is given.",
		InputSchema: object(nil, map[string]any{"task": str("A task id. Omit to restart what's running.")}),
		clientKind:  "run.restart",
		autoApprove: true,
	},
	{
		Name:        "run_logs",
		Description: "The latest output of a task in the run dock.",
		InputSchema: object([]string{"task"}, map[string]any{
			"task":  str("A task id (see run_status), or \"setup\" for the setup script."),
			"lines": map[string]any{"type": "integer", "minimum": 1, "maximum": 2000, "description": "How many lines from the end (default 200)."},
		}),
		clientKind:  "run.logs",
		autoApprove: true,
	},
	{
		Name:        "git_status",
		Description: "Where this workspace stands: branch, base, how to ship (pull request or straight to the default branch), commits ahead and behind, uncommitted changes, and the pull request with its checks and review state.",
		InputSchema: object(nil, map[string]any{}),
		clientKind:  "git.status",
		autoApprove: true,
	},
	{
		Name:        "ship_instructions",
		Description: "The user's instructions for shipping from this workspace (commit message and PR style, checks to run first). Call it before you commit and push, open a pull request, or ship to the default branch, and follow what it says.",
		InputSchema: object([]string{"kind"}, map[string]any{
			"kind": enum("What you're about to do.", "create_pr", "push", "trunk"),
		}),
		clientKind:  "ship.instructions",
		autoApprove: true,
	},
	{
		Name:        "link_pull_request",
		Description: "Tell Domestique about a pull request you opened for this branch, so it tracks its checks and offers merge.",
		InputSchema: object([]string{"url"}, map[string]any{"url": str("The pull request's URL.")}),
		clientKind:  "ship.link_pr",
		autoApprove: true,
	},
	{
		Name:        "merge_pull_request",
		Description: "Merge this branch's pull request, or have it merge as soon as checks pass. Only when the user asked you to merge.",
		InputSchema: object(nil, map[string]any{
			"method":     enum("Default: squash.", "squash", "merge", "rebase"),
			"when_ready": map[string]any{"type": "boolean", "description": "Merge once required checks and reviews pass instead of now."},
		}),
		clientKind: "ship.merge",
	},
	{
		Name:        "ci_failures",
		Description: "The failing checks on this branch's pull request, with the tail of each failing log.",
		InputSchema: object(nil, map[string]any{}),
		clientKind:  "ship.ci_failures",
		autoApprove: true,
	},
	{
		Name:        "notify",
		Description: "Send the user a notification from Domestique, e.g. when you need their input or a long task finished. Use sparingly.",
		InputSchema: object([]string{"message"}, map[string]any{
			"message": str("One or two sentences."),
			"title":   str("Optional short title."),
		}),
		clientKind:  "notify",
		autoApprove: true,
	},
}

// All returns every tool definition, in display order.
func All() []Tool { return all }

// AutoApproved returns the names of the tools an agent may call without asking.
func AutoApproved() []string {
	var out []string
	for _, t := range all {
		if t.autoApprove {
			out = append(out, t.Name)
		}
	}
	return out
}

func lookup(name string) (Tool, bool) {
	for _, t := range all {
		if t.Name == name {
			return t, true
		}
	}
	return Tool{}, false
}
