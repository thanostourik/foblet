package main

import (
	"archive/zip"
	"bytes"
	"encoding/json"
	"io"
	"net/http"
	"regexp"
	"strings"
)

const (
	githubUploads  = "uploads.github.com"
	githubCodeload = "codeload.github.com"
	githubAssets   = "release-assets.githubusercontent.com"
	githubLogs     = "productionresultssa0.blob.core.windows.net"
	githubRepo     = "/repos/octo/demo"
	githubLogin    = "verify-octocat"
)

var (
	githubDownloads = []string{githubCodeload, githubAssets, githubLogs}
	operationName   = regexp.MustCompile(`(?m)^\s*(?:query|mutation)\s+(\w+)`)
	assetPath       = regexp.MustCompile(`^` + githubRepo + `/releases/assets/7$`)
)

func bearerOf(r *http.Request) string {
	scheme, token, _ := strings.Cut(r.Header.Get("Authorization"), " ")
	if !strings.EqualFold(scheme, "bearer") && !strings.EqualFold(scheme, "token") {
		return ""
	}
	return token
}

// githubDownload answers as the hosts GitHub redirects downloads to: with a signed address, and never with a login.
func (s *stub) githubDownload(w http.ResponseWriter, r *http.Request, host string) {
	if r.Header.Get("Authorization") != "" || r.Header.Get("Cookie") != "" {
		http.Error(w, "stub: a login was sent to "+host, http.StatusBadRequest)
		return
	}
	if r.URL.Query().Get("sig") != "verify-signature" {
		http.Error(w, "stub: the address is not signed", http.StatusForbidden)
		return
	}
	switch host {
	case githubAssets:
		w.Header().Set("Content-Type", "application/octet-stream")
		io.WriteString(w, "verify release asset\n")
	case githubLogs:
		w.Header().Set("Content-Type", "application/zip")
		w.Write(zipOf(map[string]string{"build/1_Run tests.txt": "2026-01-01T00:00:00.0000000Z verify log line\n"}))
	case githubCodeload:
		// gh asks for the address without "legacy.", which names the archive after the tag
		name := "demo-1.0.0.zip"
		if strings.Contains(r.URL.Path, "legacy.") {
			name = "octo-demo-legacy.zip"
		}
		w.Header().Set("Content-Type", "application/zip")
		w.Header().Set("Content-Disposition", "attachment; filename="+name)
		w.Write(zipOf(map[string]string{"demo-1.0.0/README.md": "# demo\n"}))
	}
}

func zipOf(files map[string]string) []byte {
	var buffer bytes.Buffer
	archive := zip.NewWriter(&buffer)
	for name, text := range files {
		file, _ := archive.Create(name)
		io.WriteString(file, text)
	}
	archive.Close()
	return buffer.Bytes()
}

// githubAPIServe answers the calls gh makes about the repository octo/demo, for a token set with "stub github".
func (s *stub) githubAPIServe(w http.ResponseWriter, r *http.Request, host string, body []byte) {
	s.mu.Lock()
	known := s.githubTokens[bearerOf(r)]
	s.mu.Unlock()
	if !known {
		writeJSON(w, http.StatusUnauthorized, map[string]any{"message": "Bad credentials"})
		return
	}
	w.Header().Set("X-OAuth-Scopes", "repo, read:org")
	redirect := func(to string) { http.Redirect(w, r, "https://"+to+"?sig=verify-signature", http.StatusFound) }
	api := "https://" + githubAPI + githubRepo
	run := map[string]any{"id": 5, "name": "ci", "display_title": "ci", "status": "completed", "conclusion": "success", "run_attempt": 1,
		"workflow_id": 3, "head_branch": "main", "event": "push", "jobs_url": api + "/actions/runs/5/jobs", "url": api + "/actions/runs/5",
		"created_at": "2026-01-01T00:00:00Z", "updated_at": "2026-01-01T00:00:00Z", "run_started_at": "2026-01-01T00:00:00Z",
		"repository": map[string]any{"name": "demo", "owner": map[string]any{"login": "octo"}}, "head_repository": map[string]any{"name": "demo", "owner": map[string]any{"login": "octo"}}}
	asset := map[string]any{"id": 7, "name": "demo.txt", "size": 21, "state": "uploaded", "url": api + "/releases/assets/7"}
	switch path := r.URL.Path; {
	case host == githubUploads && r.Method == http.MethodPost && path == githubRepo+"/releases/9/assets":
		writeJSON(w, http.StatusCreated, map[string]any{"id": 8, "name": r.URL.Query().Get("name"), "size": len(body), "state": "uploaded"})
	case host == githubUploads:
		writeJSON(w, http.StatusNotFound, map[string]any{"message": "Not Found"})
	case path == "/" || path == "/user":
		writeJSON(w, http.StatusOK, map[string]any{"login": githubLogin})
	case path == "/stub/echo-login":
		w.Header().Set("X-Stub-Login", r.Header.Get("Authorization"))
		writeJSON(w, http.StatusOK, map[string]any{"authorization": r.Header.Get("Authorization"), "token": bearerOf(r)})
	case path == "/graphql":
		githubGraphQL(w, body)
	case path == "/repos/octo/renamed":
		http.Redirect(w, r, api, http.StatusMovedPermanently)
	case path == githubRepo:
		writeJSON(w, http.StatusOK, map[string]any{"name": "demo", "full_name": "octo/demo", "default_branch": "main"})
	case path == githubRepo+"/pulls/1" && strings.Contains(r.Header.Get("Accept"), "diff"):
		w.Header().Set("Content-Type", "application/vnd.github.v3.diff; charset=utf-8")
		io.WriteString(w, "diff --git a/README.md b/README.md\n--- a/README.md\n+++ b/README.md\n@@ -1 +1 @@\n-# demo\n+# verify diff line\n")
	case path == githubRepo+"/actions/runs/5" || path == githubRepo+"/actions/runs/5/attempts/1":
		writeJSON(w, http.StatusOK, run)
	case strings.HasPrefix(path, githubRepo+"/actions/runs/5") && strings.HasSuffix(path, "/jobs"):
		writeJSON(w, http.StatusOK, map[string]any{"total_count": 1, "jobs": []any{map[string]any{"id": 6, "run_id": 5, "name": "build",
			"status": "completed", "conclusion": "success", "started_at": "2026-01-01T00:00:00Z", "completed_at": "2026-01-01T00:01:00Z",
			"steps": []any{map[string]any{"name": "Run tests", "number": 1, "status": "completed", "conclusion": "success"}}}}})
	case strings.HasPrefix(path, githubRepo+"/actions/runs/5") && strings.HasSuffix(path, "/logs"):
		redirect(githubLogs + "/actions-results/logs.zip")
	case path == githubRepo+"/actions/workflows/3":
		writeJSON(w, http.StatusOK, map[string]any{"id": 3, "name": "ci", "path": ".github/workflows/ci.yml", "state": "active"})
	case path == githubRepo+"/releases/tags/v1.0.0":
		writeJSON(w, http.StatusOK, map[string]any{"id": 9, "tag_name": "v1.0.0", "name": "v1.0.0", "url": api + "/releases/9",
			"upload_url":  "https://" + githubUploads + githubRepo + "/releases/9/assets{?name,label}",
			"zipball_url": api + "/zipball/v1.0.0", "tarball_url": api + "/tarball/v1.0.0", "assets": []any{asset}})
	case assetPath.MatchString(path):
		redirect(githubAssets + "/github-production-release-asset/7")
	case path == githubRepo+"/zipball/v1.0.0":
		redirect(githubCodeload + "/octo/demo/legacy.zip/refs/tags/v1.0.0")
	default:
		writeJSON(w, http.StatusNotFound, map[string]any{"message": "Not Found"})
	}
}

func githubGraphQL(w http.ResponseWriter, body []byte) {
	var sent struct {
		Query string `json:"query"`
	}
	json.Unmarshal(body, &sent)
	operation := ""
	if match := operationName.FindStringSubmatch(sent.Query); match != nil {
		operation = match[1]
	}
	pull := map[string]any{"id": "PR_1", "number": 1, "title": "verify pull request", "state": "OPEN", "body": "verify pull body",
		"url": "https://github.com/octo/demo/pull/1", "headRefName": "topic", "baseRefName": "main", "author": map[string]any{"login": githubLogin},
		"createdAt": "2026-01-01T00:00:00Z", "headRepositoryOwner": map[string]any{"login": "octo"},
		"statusCheckRollup": map[string]any{"nodes": []any{map[string]any{"commit": map[string]any{"statusCheckRollup": map[string]any{
			"contexts": map[string]any{"pageInfo": map[string]any{}, "nodes": []any{map[string]any{"__typename": "CheckRun", "name": "verify check",
				"status": "COMPLETED", "conclusion": "SUCCESS", "detailsUrl": "https://github.com/octo/demo/actions/runs/5"}}}}}}}}}
	issue := map[string]any{"__typename": "Issue", "id": "I_2", "number": 2, "title": "verify issue", "state": "OPEN", "body": "verify issue body",
		"url": "https://github.com/octo/demo/issues/2", "author": map[string]any{"login": githubLogin}, "createdAt": "2026-01-01T00:00:00Z",
		"updatedAt": "2026-01-01T00:00:00Z"}
	repository := map[string]any{"id": "R_1", "name": "demo", "owner": map[string]any{"login": "octo"}, "hasIssuesEnabled": true,
		"viewerPermission": "WRITE", "defaultBranchRef": map[string]any{"name": "main"}}
	data := map[string]any{}
	switch operation {
	case "UserCurrent", "Me":
		data["viewer"] = map[string]any{"login": githubLogin}
	case "RepositoryInfo", "IssueRepositoryInfo":
		data["repository"] = repository
	case "PullRequestList":
		repository["pullRequests"] = map[string]any{"totalCount": 1, "nodes": []any{pull}}
		data["repository"] = repository
	case "PullRequestByNumber":
		repository["pullRequest"] = pull
		data["repository"] = repository
	case "PullRequestStatusChecks":
		data["node"] = map[string]any{"statusCheckRollup": pull["statusCheckRollup"]}
	case "PullRequestCreate":
		data["createPullRequest"] = map[string]any{"pullRequest": pull}
	case "IssueList":
		repository["issues"] = map[string]any{"totalCount": 1, "nodes": []any{issue}}
		data["repository"] = repository
	case "IssueByNumber":
		repository["issue"] = issue
		data["repository"] = repository
	case "IssueCreate":
		data["createIssue"] = map[string]any{"issue": issue}
	}
	writeJSON(w, http.StatusOK, map[string]any{"data": data})
}
