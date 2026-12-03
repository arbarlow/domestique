package rpc

import (
	"context"
	"errors"
	"sync"
	"time"

	"github.com/google/uuid"

	domestiquev1 "github.com/arbarlow/domestique/server/gen/domestique/v1"
	"github.com/arbarlow/domestique/server/internal/tools"
)

// CapClientActions is the Hello capability of a client that carries out ClientActions.
const CapClientActions = "client-actions"

// Variable so tests can shorten it. Opening a pull request or waiting on a slow restart can take
// minutes; anything longer means the client lost the request.
var actionTimeout = 10 * time.Minute

// actions routes ClientActions to clients and their answers back.
//
// A client takes actions while it has a server subscription open and said "client-actions" in
// Hello. Each action goes to the one that connected most recently: the run dock and pull request
// state live in that client, so it must not run twice.
type actions struct {
	mu      sync.Mutex
	clients []*actionClient
	pending map[string]chan *domestiquev1.CompleteClientAction
}

type actionClient struct {
	ch   chan *domestiquev1.ClientAction
	gone chan struct{}
}

func newActions() *actions {
	return &actions{pending: map[string]chan *domestiquev1.CompleteClientAction{}}
}

// register adds a client; call the returned func when its server subscription ends.
func (a *actions) register() (*actionClient, func()) {
	ac := &actionClient{ch: make(chan *domestiquev1.ClientAction, 16), gone: make(chan struct{})}
	a.mu.Lock()
	a.clients = append(a.clients, ac)
	a.mu.Unlock()
	return ac, func() {
		a.mu.Lock()
		for i, c := range a.clients {
			if c == ac {
				a.clients = append(a.clients[:i], a.clients[i+1:]...)
				break
			}
		}
		a.mu.Unlock()
		close(ac.gone)
	}
}

// ask sends an action to a client and waits for CompleteClientAction.
func (a *actions) ask(ctx context.Context, act *domestiquev1.ClientAction) (*domestiquev1.CompleteClientAction, error) {
	act.Id = uuid.NewString()
	reply := make(chan *domestiquev1.CompleteClientAction, 1)
	a.mu.Lock()
	if len(a.clients) == 0 {
		a.mu.Unlock()
		return nil, tools.ErrNoClient
	}
	target := a.clients[len(a.clients)-1]
	a.pending[act.Id] = reply
	a.mu.Unlock()
	defer func() {
		a.mu.Lock()
		delete(a.pending, act.Id)
		a.mu.Unlock()
	}()
	select {
	case target.ch <- act:
	case <-target.gone:
		return nil, errors.New("the Domestique app disconnected")
	case <-ctx.Done():
		return nil, ctx.Err()
	}
	timer := time.NewTimer(actionTimeout)
	defer timer.Stop()
	select {
	case r := <-reply:
		return r, nil
	case <-target.gone:
		return nil, errors.New("the Domestique app disconnected before it answered")
	case <-timer.C:
		return nil, errors.New("the Domestique app didn't answer in time")
	case <-ctx.Done():
		return nil, ctx.Err()
	}
}

// complete delivers a client's answer. false = no such action (answered already, or timed out).
func (a *actions) complete(r *domestiquev1.CompleteClientAction) bool {
	a.mu.Lock()
	reply, ok := a.pending[r.Id]
	delete(a.pending, r.Id)
	a.mu.Unlock()
	if ok {
		reply <- r
	}
	return ok
}
