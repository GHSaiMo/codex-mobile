package main

import (
	"slices"
	"strings"
	"testing"
)

func TestReorderRequiresEntireUnchangedQueue(t *testing.T) {
	q := pending{Items: []queuedMessage{{ID: "first", Version: "one"}, {ID: "second", Version: "rich"}, {ID: "last", Version: "three"}}}
	a := action{Kind: "moveQueuedUp", Thread: "session", Turn: "current", RequestID: random(16), Entry: "second", Version: q.orderVersion()}
	if a.validate() != nil || a.check(rawTurn{ID: "current", Status: "inProgress"}) != nil || a.check(rawTurn{ID: "later"}) != errChanged {
		t.Fatal("unexpected turn check")
	}
	ids, e := q.move(a)
	if e != nil || !slices.Equal(ids, []string{"second", "first", "last"}) {
		t.Fatal(ids, e)
	}
	a.Kind = "moveQueuedDown"
	ids, e = q.move(a)
	if e != nil || !slices.Equal(ids, []string{"first", "last", "second"}) {
		t.Fatal(ids, e)
	}
	for _, change := range []func(*pending){
		func(q *pending) { q.More = true }, func(q *pending) { q.Items = q.Items[:2] },
		func(q *pending) { q.Items[0].Version = "updated" }, func(q *pending) { q.Items[0].ID = q.Items[1].ID },
		func(q *pending) { q.Items[0], q.Items[2] = q.Items[2], q.Items[0] },
	} {
		next := q
		next.Items = slices.Clone(q.Items)
		change(&next)
		if _, err := next.move(a); err != errChanged {
			t.Error("accepted stale or incomplete queue")
		}
	}
	a.Entry = "last"
	if _, err := q.move(a); err != errChanged {
		t.Fatal("moved beyond end")
	}
	a.Entry = "second"
	a.Text = "overwrite"
	if a.validate() != errInput {
		t.Fatal("accepted replacement text")
	}
	a.Text = ""
	a.Version = strings.Repeat("0", 64)
	if _, err := q.move(a); err != errChanged {
		t.Fatal("invalid order")
	}
}
