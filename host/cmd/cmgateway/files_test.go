package main

import (
	"net/http/httptest"
	"os"
	"path/filepath"
	"slices"
	"testing"
)

func fileProject(id, dir string) projectRecord {
	return projectRecord{Project: Project{ID: id}, Roots: []struct{ Path string }{{dir}}}
}

func TestProjectAliasesAndSearchScope(t *testing.T) {
	dir := canonicalIfPresent(t.TempDir())
	link := filepath.Join(t.TempDir(), "alias")
	if err := os.Symlink(dir, link); err != nil {
		t.Fatal(err)
	}
	projects := []projectRecord{fileProject("workspace", link)}
	if got, e := searchRoot(dir, "", projects); e != nil || got != dir {
		t.Fatalf("search %q %v", got, e)
	}
	if projectID("", dir, projects) != "workspace" || projectID("", link, projects) != "workspace" {
		t.Fatal("alias in project or thread not resolved")
	}
	for _, row := range []struct {
		cwd, explicit string
		ps            []projectRecord
	}{
		{dir, "wrong", projects}, {dir, "workspace", nil}, {t.TempDir(), "workspace", projects}, {dir, "", append(projects, fileProject("other", dir))}, {dir, "", []projectRecord{fileProject("root", "/")}},
	} {
		if _, e := searchRoot(row.cwd, row.explicit, row.ps); e != errDenied {
			t.Error("accepted wrong or ambiguous folder")
		}
	}
	t.Setenv("HOME", dir)
	t.Setenv("USERPROFILE", dir)
	if _, e := searchRoot(dir, "", projects); e != errDenied {
		t.Error("accepted home folder")
	}
}

func TestSearchFileNamesOnly(t *testing.T) {
	dir := t.TempDir()
	if err := os.Mkdir(filepath.Join(dir, "docs"), 0700); err != nil {
		t.Fatal(err)
	}
	if err := os.Symlink("docs", filepath.Join(dir, "alias")); err != nil {
		t.Fatal(err)
	}
	good := "docs/release 说明.md"
	if err := os.WriteFile(filepath.Join(dir, good), []byte("private"), 0600); err != nil {
		t.Fatal(err)
	}
	if err := os.Symlink(good, filepath.Join(dir, "note")); err != nil {
		t.Fatal(err)
	}
	hits := []fileHit{{dir, "docs", "file"}, {dir, "missing", "file"}, {dir, "note", "file"}, {dir, "alias/release 说明.md", "file"}, {dir, good, "directory"}, {"/other", good, "file"}}
	for _, s := range []string{"", ".", "..", "../file", "docs/../file", "/outside", "docs/.hidden", "file.key", "a.PEM", "doc\nfoo", "dir\\file", "vendor/pkg", "name\u202efile", "auth.json", "\"file\"", "docs//file"} {
		if safeRelative(s) {
			t.Errorf("allowed %q", s)
		}
	}
	if got, e := visibleFiles(dir, hits); e != nil || len(got) != 0 {
		t.Fatalf("unexpected %v %v", got, e)
	}
	hits = append(hits, fileHit{dir, good, "file"}, fileHit{dir, good, "file"})
	if got, e := visibleFiles(dir, hits); e != nil || !slices.Equal(got, []string{good}) {
		t.Fatalf("unexpected %v %v", got, e)
	}
}

func TestFilesRequiresSeparateGrant(t *testing.T) {
	for _, scope := range []string{"", "one", "*"} {
		g := gateway{peers: []device{{ID: "mobile", Access: access{Account: "acct", Scope: scope, Changes: true, Goals: true, Review: true}}}}
		w := httptest.NewRecorder()
		g.conversations(w, httptest.NewRequest("GET", "/v1/files?thread=one&q=search", nil), "mobile")
		if w.Code != 403 {
			t.Errorf("%q: %d", scope, w.Code)
		}
	}
}
