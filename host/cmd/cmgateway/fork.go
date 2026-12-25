package main

import (
	"errors"
	"path/filepath"
)

// Fork through a selected finished turn. The phone cannot submit a path,
// choose another permission profile, or start work in the new conversation.
func (g *gateway) fork(c *rpc, device string, grant access, a action) (response, error) {
	var none response
	if grant.Scope != "*" || !grant.permits(a.Thread) {
		return none, errDenied
	}
	var parent struct{ Thread struct{ ID, Cwd string } }
	if err := c.call("thread/read", wire{"threadId": a.Thread, "includeTurns": false}, &parent); err != nil {
		return none, err
	}
	if parent.Thread.ID != a.Thread || !filepath.IsAbs(parent.Thread.Cwd) {
		return none, errChanged
	}
	if err := g.checkOwner(c, device, grant); err != nil {
		return none, err
	}
	params := wire{"threadId": a.Thread, "lastTurnId": a.Turn, "cwd": parent.Thread.Cwd, "deferGoalContinuation": true, "excludeTurns": true}
	var child struct {
		Thread struct{ ID, ForkedFromID string }
	}
	defer g.invalidate()
	if err := c.call("thread/fork", params, &child); err != nil {
		return none, err
	}
	// A mutation may already have succeeded at this point. Never retry if
	// an older server ignored lastTurnId or the new thread isn't visible yet.
	id := child.Thread.ID
	incomplete := errors.New("unverified fork result")
	if id == "" || id == a.Thread || child.Thread.ForkedFromID != a.Thread {
		return none, incomplete
	}
	var latest struct{ Data []rawTurn }
	if err := c.call("thread/turns/list", wire{"threadId": id, "limit": 1, "sortDirection": "desc", "itemsView": "notLoaded"}, &latest); err != nil {
		return none, err
	}
	if len(latest.Data) != 1 || latest.Data[0].ID != a.Turn || latest.Data[0].Status != "completed" || !c.visible(id) || g.access(device) != grant {
		return none, incomplete
	}
	g.rememberThread(id, grant.Account)
	return response{Thread: id, Turn: a.Turn}, nil
}
