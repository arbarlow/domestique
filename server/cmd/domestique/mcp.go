package main

import (
	"bufio"
	"context"
	"encoding/json"
	"errors"
	"flag"
	"fmt"
	"io"
	"log/slog"
	"os"
	"slices"
	"sync"

	domestiquev1 "github.com/arbarlow/domestique/server/gen/domestique/v1"
	"github.com/arbarlow/domestique/server/client"
	"github.com/arbarlow/domestique/server/internal/tools"
)

// mcpCmd serves Domestique's agent tools as a stdio MCP server. The server starts agents with it
// (see the ToolServer option in serve), one per session:
//
//	domestique mcp --url unix:///path/server.sock --session <id>
//
// It only speaks MCP; every tool call goes to the server as CallAgentTool.
func mcpCmd(args []string) error {
	fs := flag.NewFlagSet("mcp", flag.ExitOnError)
	u := fs.String("url", "", "the server: unix:///path.sock or ws(s)://host:port (default: local socket, or $DOMESTIQUE_SERVER_URL)")
	token := fs.String("token", serverEnv("TOKEN"), "token (TCP only)")
	session := fs.String("session", "", "the session the tools act for (required)")
	_ = fs.Parse(args)
	if *session == "" {
		return errors.New("--session is required")
	}
	url := *u
	if url == "" {
		url = serverEnv("URL")
	}
	if url == "" {
		url = "unix://" + defaultSocket(homeDir())
	}
	m := &mcpServer{url: url, token: *token, session: *session, out: bufio.NewWriter(os.Stdout)}
	defer m.close()
	return m.serve(os.Stdin)
}

type mcpServer struct {
	url, token, session string

	outMu sync.Mutex
	out   *bufio.Writer

	clientMu sync.Mutex
	client   *client.Client
}

type rpcMessage struct {
	JSONRPC string          `json:"jsonrpc"`
	ID      json.RawMessage `json:"id,omitempty"`
	Method  string          `json:"method,omitempty"`
	Params  json.RawMessage `json:"params,omitempty"`
}

type rpcError struct {
	Code    int    `json:"code"`
	Message string `json:"message"`
}

// Versions this server speaks, newest first. Any of them works for a tools-only server.
var mcpVersions = []string{"2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05"}

func (m *mcpServer) serve(in io.Reader) error {
	sc := bufio.NewScanner(in)
	sc.Buffer(make([]byte, 64<<10), 16<<20)
	var wg sync.WaitGroup
	defer wg.Wait()
	for sc.Scan() {
		line := sc.Bytes()
		if len(line) == 0 {
			continue
		}
		var msg rpcMessage
		if err := json.Unmarshal(line, &msg); err != nil {
			m.reply(nil, nil, &rpcError{Code: -32700, Message: "parse error"})
			continue
		}
		if len(msg.ID) == 0 {
			continue // notifications: initialized, cancelled, ...
		}
		switch msg.Method {
		case "initialize":
			var p struct {
				ProtocolVersion string `json:"protocolVersion"`
			}
			_ = json.Unmarshal(msg.Params, &p)
			version := mcpVersions[1]
			if slices.Contains(mcpVersions, p.ProtocolVersion) {
				version = p.ProtocolVersion
			}
			m.reply(msg.ID, map[string]any{
				"protocolVersion": version,
				"capabilities":    map[string]any{"tools": map[string]any{"listChanged": false}},
				"serverInfo":      map[string]any{"name": tools.Name, "title": "Domestique", "version": version},
				"instructions":    tools.Instructions,
			}, nil)
		case "ping":
			m.reply(msg.ID, map[string]any{}, nil)
		case "tools/list":
			m.reply(msg.ID, map[string]any{"tools": tools.All()}, nil)
		case "tools/call":
			wg.Add(1)
			go func(msg rpcMessage) {
				defer wg.Done()
				m.call(msg)
			}(msg)
		default:
			m.reply(msg.ID, nil, &rpcError{Code: -32601, Message: "method not found: " + msg.Method})
		}
	}
	return sc.Err()
}

func (m *mcpServer) call(msg rpcMessage) {
	var p struct {
		Name      string          `json:"name"`
		Arguments json.RawMessage `json:"arguments"`
	}
	if err := json.Unmarshal(msg.Params, &p); err != nil {
		m.reply(msg.ID, nil, &rpcError{Code: -32602, Message: "invalid params"})
		return
	}
	text, isError := m.run(p.Name, string(p.Arguments))
	m.reply(msg.ID, map[string]any{
		"content": []map[string]any{{"type": "text", "text": text}},
		"isError": isError,
	}, nil)
}

func (m *mcpServer) run(name, args string) (string, bool) {
	ctx := context.Background()
	c, err := m.connect(ctx)
	if err != nil {
		return fmt.Sprintf("Couldn't reach the Domestique server: %v", err), true
	}
	resp, err := c.Do(ctx, &domestiquev1.Request{Command: &domestiquev1.Request_CallAgentTool{CallAgentTool: &domestiquev1.CallAgentTool{
		SessionId: m.session, Name: name, ArgumentsJson: args,
	}}})
	if err != nil {
		return fmt.Sprintf("The Domestique server couldn't run %s: %v", name, err), true
	}
	if e := resp.GetError(); e != nil {
		return fmt.Sprintf("The Domestique server couldn't run %s: %s", name, e.Message), true
	}
	r := resp.GetAgentToolResult()
	return r.GetText(), r.GetIsError()
}

// connect dials on first use, so a server that's restarting doesn't stop the agent starting; the
// client reconnects by itself after that.
func (m *mcpServer) connect(ctx context.Context) (*client.Client, error) {
	m.clientMu.Lock()
	defer m.clientMu.Unlock()
	if m.client != nil {
		return m.client, nil
	}
	// The agent shows an MCP server's stderr in its logs; keep the client's reconnect chatter out of them.
	c, err := client.Dial(ctx, m.url, client.WithToken(m.token), client.WithClientName("domestique mcp "+version),
		client.WithLogger(slog.New(slog.NewTextHandler(io.Discard, nil))))
	if err != nil {
		return nil, err
	}
	m.client = c
	return c, nil
}

func (m *mcpServer) close() {
	m.clientMu.Lock()
	defer m.clientMu.Unlock()
	if m.client != nil {
		m.client.Close()
	}
}

func (m *mcpServer) reply(id json.RawMessage, result any, rerr *rpcError) {
	out := map[string]any{"jsonrpc": "2.0", "id": id}
	if id == nil {
		out["id"] = nil
	}
	if rerr != nil {
		out["error"] = rerr
	} else {
		out["result"] = result
	}
	b, err := json.Marshal(out)
	if err != nil {
		return
	}
	m.outMu.Lock()
	defer m.outMu.Unlock()
	m.out.Write(b)
	m.out.WriteByte('\n')
	m.out.Flush()
}
