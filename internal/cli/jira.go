package cli

import (
	"bytes"
	"encoding/json"
	"errors"
	"flag"
	"fmt"
	"io"
	"mime/multipart"
	"net/http"
	"net/url"
	"os"
	"path/filepath"
	"slices"
	"strconv"
	"strings"
	"text/tabwriter"
	"time"

	"github.com/andygrunwald/go-jira"

	"github.com/thanostourik/foblet/internal/forward"
	"github.com/thanostourik/foblet/internal/module"
)

const jiraUsage = `usage: foblet jira --url <jira address> [--json] <command>

  search <jql> [--max <n>]          the issues that match, at most 50 unless --max says otherwise
  view <key>                        one issue, with its links, attachments and comments
  create --project <key> --type <name> --summary <text> [--description <text>] [--field <id>=<value>]...
  edit <key> [--summary <text>] [--description <text>] [--field <id>=<value>]...
  comment <key> <text>
  transition <key> [<name>] [--field <id>=<value>]...
                                    move the issue by a transition or status name; with no name,
                                    list the issue's transitions
  assign <key> <user>               a username, or an account id on Jira Cloud; "none" unassigns
  link <key> <type> <other key>     "link PROJ-1 Blocks PROJ-2" makes PROJ-1 block PROJ-2
  attachment download <key> [<id or file name>...] [--to <folder>]
                                    all attachments, or the ones named, into the current folder
  attachment upload <key> <file>...
  api <method> <path> [--data <json>]
                                    any other Jira call, such as: api GET /rest/api/2/myself

A --description, a comment's text or --data given as "-" is read from standard input. Put --
before a text or file name that starts with "-". The <value> of --field is JSON, such as 5,
"text" or ["a","b"], and a value that is not JSON is taken as text.

--json prints JSON instead of plain text. Self-hosted Jira logs in with a session, with the
username and secret of the entry for --url. Jira Cloud (*.atlassian.net) takes the entry's username
as the account's email and its secret as an API token.`

var (
	searchFields = []string{"summary", "status", "issuetype", "priority", "assignee", "updated"}
	shownFields  = append([]string{"resolution", "reporter", "created", "labels", "components", "parent", "description",
		"issuelinks", "subtasks", "attachment", "comment"}, searchFields...)
)

type jiraRun struct {
	url    string
	asJSON bool
	base   *url.URL
	web    *http.Client
	client *jira.Client
	cloud  bool
}

func jiraCommand(args []string) error {
	run := &jiraRun{}
	top := run.flags("jira")
	if err := top.Parse(args); err != nil {
		return errReported
	}
	rest := top.Args()
	if len(rest) > 1 && rest[0] == "attachment" {
		rest = append([]string{rest[0] + " " + rest[1]}, rest[2:]...)
	}
	commands := map[string]func([]string) error{
		"search":              run.search,
		"view":                run.view,
		"create":              run.create,
		"edit":                run.edit,
		"comment":             run.comment,
		"transition":          run.transition,
		"assign":              run.assign,
		"link":                run.link,
		"attachment download": run.download,
		"attachment upload":   run.upload,
		"api":                 run.api,
	}
	if len(rest) == 0 || commands[rest[0]] == nil {
		return errors.New(jiraUsage)
	}
	return commands[rest[0]](rest[1:])
}

func (j *jiraRun) flags(name string) *flag.FlagSet {
	flags := flag.NewFlagSet(name, flag.ContinueOnError)
	flags.StringVar(&j.url, "url", j.url, "the address of the Jira")
	flags.BoolVar(&j.asJSON, "json", j.asJSON, "print JSON")
	flags.Usage = func() { fmt.Fprintln(os.Stderr, jiraUsage) }
	return flags
}

func fieldFlag(flags *flag.FlagSet, into map[string]any) {
	flags.Func("field", "a field as <id>=<value>", func(text string) error {
		id, value, ok := strings.Cut(text, "=")
		if !ok || id == "" {
			return fmt.Errorf("give a field as <id>=<value>, got %q", text)
		}
		if json.Valid([]byte(value)) {
			into[id] = json.RawMessage(value)
		} else {
			into[id] = value
		}
		return nil
	})
}

func (j *jiraRun) parse(flags *flag.FlagSet, args []string, usage string, valid func(n int) bool) ([]string, error) {
	positional, err := parse(flags, args)
	if err != nil {
		return nil, err
	}
	if !valid(len(positional)) {
		return nil, errors.New("usage: foblet jira --url <jira address> " + usage)
	}
	if j.url == "" {
		return nil, errors.New("name the Jira with --url, such as --url https://jira.example.com")
	}
	base, err := url.Parse(strings.TrimRight(j.url, "/"))
	if err != nil || base.Scheme != "https" || !module.ValidHost(base.Host) || base.User != nil || base.RawQuery != "" || base.ForceQuery || base.Fragment != "" {
		return nil, fmt.Errorf("--url must look like https://jira.example.com or https://example.com/jira, got %q", j.url)
	}
	j.base, j.cloud = base, forward.JiraCloud(base.String())
	j.web = jiraHTTPClient(base)
	j.client, err = jira.NewClient(j.web, base.String())
	return positional, err
}

func exactly(count int) func(int) bool { return func(n int) bool { return n == count } }

func text(value string) (string, error) {
	if value != "-" {
		return value, nil
	}
	data, err := io.ReadAll(os.Stdin)
	return string(data), err
}

func (j *jiraRun) print(value any, plain func(w *tabwriter.Writer)) error {
	if j.asJSON {
		encoder := json.NewEncoder(os.Stdout)
		encoder.SetIndent("", "  ")
		return encoder.Encode(value)
	}
	w := tabwriter.NewWriter(os.Stdout, 0, 0, 2, ' ', 0)
	plain(w)
	return w.Flush()
}

func (j *jiraRun) do(method, path string, payload any, into any) error {
	request, err := j.client.NewRequest(method, path, payload)
	if err != nil {
		return err
	}
	response, err := j.client.Do(request, into)
	if err != nil {
		return jiraFailure(response, err)
	}
	return nil
}

func issuePath(key string, rest ...string) string {
	return "rest/api/2/issue/" + strings.Join(append([]string{url.PathEscape(key)}, rest...), "/")
}

func (j *jiraRun) browse(key string) string {
	return j.base.String() + "/browse/" + url.PathEscape(key)
}

type userOut struct {
	DisplayName string `json:"displayName"`
	Name        string `json:"name,omitempty"`
	AccountID   string `json:"accountId,omitempty"`
}

func userOf(user *jira.User) *userOut {
	if user == nil || (user.DisplayName == "" && user.Name == "" && user.AccountID == "") {
		return nil
	}
	return &userOut{DisplayName: user.DisplayName, Name: user.Name, AccountID: user.AccountID}
}

func (u *userOut) String() string {
	if u == nil {
		return "-"
	}
	id := u.Name
	if id == "" {
		id = u.AccountID
	}
	switch {
	case id == "":
		return u.DisplayName
	case u.DisplayName == "":
		return id
	}
	return u.DisplayName + " (" + id + ")"
}

func named[T any](value *T, name func(*T) string) string {
	if value == nil {
		return ""
	}
	return name(value)
}

func when(value jira.Time) string {
	if time.Time(value).IsZero() {
		return ""
	}
	return time.Time(value).Format(time.RFC3339)
}

func whenText(value string) string {
	parsed, err := time.Parse("2006-01-02T15:04:05.000-0700", value)
	if err != nil {
		return value
	}
	return parsed.Format(time.RFC3339)
}

func cell(value string) string {
	return strings.NewReplacer("\t", " ", "\n", " ", "\r", " ").Replace(value)
}

func orDash(value string) string {
	if value == "" {
		return "-"
	}
	return value
}

type issueLine struct {
	Key      string   `json:"key"`
	Summary  string   `json:"summary"`
	Status   string   `json:"status"`
	Type     string   `json:"type"`
	Priority string   `json:"priority,omitempty"`
	Assignee *userOut `json:"assignee"`
	Updated  string   `json:"updated,omitempty"`
}

func lineOf(issue jira.Issue) issueLine {
	fields := issue.Fields
	if fields == nil {
		fields = &jira.IssueFields{}
	}
	return issueLine{
		Key:      issue.Key,
		Summary:  fields.Summary,
		Status:   named(fields.Status, func(s *jira.Status) string { return s.Name }),
		Type:     fields.Type.Name,
		Priority: named(fields.Priority, func(p *jira.Priority) string { return p.Name }),
		Assignee: userOf(fields.Assignee),
		Updated:  when(fields.Updated),
	}
}

func (j *jiraRun) search(args []string) error {
	flags := j.flags("search")
	most := flags.Int("max", 50, "the most issues to print")
	positional, err := j.parse(flags, args, "search <jql> [--max <n>]", exactly(1))
	if err != nil {
		return err
	}
	if *most < 1 {
		return errors.New("--max must be 1 or more")
	}
	jql := positional[0]
	var found []jira.Issue
	var total *int
	more := false
	if j.cloud {
		token := ""
		for len(found) < *most {
			page, response, err := j.client.Issue.SearchV2JQL(jql, &jira.SearchOptionsV2{NextPageToken: token,
				MaxResults: min(*most-len(found), 100), Fields: searchFields})
			if err != nil {
				return jiraFailure(response, err)
			}
			found = append(found, page...)
			// Jira Cloud may answer a page with no issues that is not the last one
			more = !response.IsLast && response.NextPageToken != "" && response.NextPageToken != token
			if !more {
				break
			}
			token = response.NextPageToken
		}
		if len(found) > *most {
			found, more = found[:*most], true
		}
	} else {
		for {
			page, response, err := j.client.Issue.Search(jql, &jira.SearchOptions{StartAt: len(found),
				MaxResults: min(*most-len(found), 100), Fields: searchFields})
			if err != nil {
				return jiraFailure(response, err)
			}
			found = append(found, page...)
			total = &response.Total
			if len(page) == 0 || len(found) >= *total || len(found) >= *most {
				break
			}
		}
		found = found[:min(len(found), *most)]
		more = len(found) < *total
	}
	lines := make([]issueLine, 0, len(found))
	for _, issue := range found {
		lines = append(lines, lineOf(issue))
	}
	result := struct {
		Issues []issueLine `json:"issues"`
		Total  *int        `json:"total,omitempty"`
		More   bool        `json:"more"`
	}{lines, total, more}
	return j.print(result, func(w *tabwriter.Writer) {
		for _, line := range lines {
			fmt.Fprintf(w, "%s\t%s\t%s\t%s\t%s\n", line.Key, cell(line.Status), cell(line.Type), cell(line.Assignee.String()), cell(line.Summary))
		}
		switch {
		case total != nil:
			fmt.Fprintf(w, "%d of %s\n", len(lines), issueCount(*total))
		case more:
			fmt.Fprintf(w, "%s, and more match: raise --max to see them\n", issueCount(len(lines)))
		default:
			fmt.Fprintf(w, "%s\n", issueCount(len(lines)))
		}
	})
}

func issueCount(count int) string {
	if count == 1 {
		return "1 issue"
	}
	return fmt.Sprintf("%d issues", count)
}

type linkOut struct {
	Relation string `json:"relation"`
	Key      string `json:"key"`
	Summary  string `json:"summary,omitempty"`
	Status   string `json:"status,omitempty"`
}

type attachmentOut struct {
	ID       string   `json:"id"`
	Filename string   `json:"filename"`
	Size     int      `json:"size"`
	MimeType string   `json:"mimeType,omitempty"`
	Created  string   `json:"created,omitempty"`
	Author   *userOut `json:"author,omitempty"`
}

type commentOut struct {
	ID      string   `json:"id"`
	Author  *userOut `json:"author"`
	Created string   `json:"created"`
	Body    string   `json:"body"`
}

type issueOut struct {
	issueLine
	URL         string                     `json:"url"`
	Resolution  string                     `json:"resolution,omitempty"`
	Reporter    *userOut                   `json:"reporter"`
	Created     string                     `json:"created,omitempty"`
	Labels      []string                   `json:"labels"`
	Components  []string                   `json:"components"`
	Parent      string                     `json:"parent,omitempty"`
	Description string                     `json:"description"`
	Links       []linkOut                  `json:"links"`
	Subtasks    []issueLine                `json:"subtasks"`
	Attachments []attachmentOut            `json:"attachments"`
	Comments    []commentOut               `json:"comments"`
	Fields      map[string]json.RawMessage `json:"fields"`
}

func (j *jiraRun) view(args []string) error {
	flags := j.flags("view")
	positional, err := j.parse(flags, args, "view <key>", exactly(1))
	if err != nil {
		return err
	}
	var raw json.RawMessage
	if err := j.do(http.MethodGet, issuePath(positional[0]), nil, &raw); err != nil {
		return err
	}
	var issue jira.Issue
	var sent struct {
		Fields map[string]json.RawMessage `json:"fields"`
	}
	if err := json.Unmarshal(raw, &issue); err != nil {
		return err
	}
	if err := json.Unmarshal(raw, &sent); err != nil {
		return err
	}
	fields := issue.Fields
	if fields == nil {
		fields = &jira.IssueFields{}
	}
	out := issueOut{
		issueLine:   lineOf(issue),
		URL:         j.browse(issue.Key),
		Resolution:  named(fields.Resolution, func(r *jira.Resolution) string { return r.Name }),
		Reporter:    userOf(fields.Reporter),
		Created:     when(fields.Created),
		Labels:      append([]string{}, fields.Labels...),
		Components:  []string{},
		Parent:      named(fields.Parent, func(p *jira.Parent) string { return p.Key }),
		Description: fields.Description,
		Links:       []linkOut{},
		Subtasks:    []issueLine{},
		Attachments: []attachmentOut{},
		Comments:    []commentOut{},
		Fields:      map[string]json.RawMessage{},
	}
	for _, component := range fields.Components {
		out.Components = append(out.Components, component.Name)
	}
	for _, link := range fields.IssueLinks {
		relation, other := link.Type.Outward, link.OutwardIssue
		if other == nil {
			relation, other = link.Type.Inward, link.InwardIssue
		}
		if other == nil {
			continue
		}
		line := lineOf(*other)
		out.Links = append(out.Links, linkOut{Relation: relation, Key: line.Key, Summary: line.Summary, Status: line.Status})
	}
	for _, subtask := range fields.Subtasks {
		out.Subtasks = append(out.Subtasks, lineOf(jira.Issue{Key: subtask.Key, Fields: &subtask.Fields}))
	}
	for _, attachment := range fields.Attachments {
		out.Attachments = append(out.Attachments, attachmentOut{ID: attachment.ID, Filename: attachment.Filename,
			Size: attachment.Size, MimeType: attachment.MimeType, Created: whenText(attachment.Created), Author: userOf(attachment.Author)})
	}
	comments, err := j.allComments(issue, sent.Fields["comment"])
	if err != nil {
		return err
	}
	for _, comment := range comments {
		out.Comments = append(out.Comments, commentOut{ID: comment.ID, Author: userOf(&comment.Author),
			Created: whenText(comment.Created), Body: comment.Body})
	}
	for id, value := range sent.Fields {
		if !slices.Contains(shownFields, id) && string(value) != "null" {
			out.Fields[id] = value
		}
	}
	return j.print(out, func(w *tabwriter.Writer) {
		fmt.Fprintf(w, "%s  %s\n%s\n\n", out.Key, cell(out.Summary), out.URL)
		fmt.Fprintf(w, "type\t%s\nstatus\t%s\n", cell(out.Type), cell(out.Status))
		if out.Resolution != "" {
			fmt.Fprintf(w, "resolution\t%s\n", out.Resolution)
		}
		fmt.Fprintf(w, "priority\t%s\nassignee\t%s\nreporter\t%s\ncreated\t%s\nupdated\t%s\n", orDash(out.Priority),
			out.Assignee, out.Reporter, out.Created, out.Updated)
		if len(out.Labels) > 0 {
			fmt.Fprintf(w, "labels\t%s\n", strings.Join(out.Labels, ", "))
		}
		if len(out.Components) > 0 {
			fmt.Fprintf(w, "components\t%s\n", strings.Join(out.Components, ", "))
		}
		if out.Parent != "" {
			fmt.Fprintf(w, "parent\t%s\n", out.Parent)
		}
		if len(out.Links) > 0 {
			fmt.Fprintln(w, "\nlinks")
			for _, link := range out.Links {
				fmt.Fprintf(w, "  %s\t%s\t%s\t%s\n", cell(link.Relation), link.Key, cell(link.Status), cell(link.Summary))
			}
		}
		if len(out.Subtasks) > 0 {
			fmt.Fprintln(w, "\nsubtasks")
			for _, subtask := range out.Subtasks {
				fmt.Fprintf(w, "  %s\t%s\t%s\n", subtask.Key, cell(subtask.Status), cell(subtask.Summary))
			}
		}
		if len(out.Attachments) > 0 {
			fmt.Fprintln(w, "\nattachments")
			for _, attachment := range out.Attachments {
				fmt.Fprintf(w, "  %s\t%s\t%d bytes\t%s\n", attachment.ID, cell(attachment.Filename), attachment.Size, attachment.MimeType)
			}
		}
		w.Flush()
		if out.Description != "" {
			fmt.Printf("\ndescription\n%s\n", out.Description)
		}
		for _, comment := range out.Comments {
			fmt.Printf("\ncomment %s by %s, %s\n%s\n", comment.ID, comment.Author, comment.Created, comment.Body)
		}
	})
}

// allComments fetches the comments again, page by page, when the issue holds fewer than Jira counts:
// Jira Cloud puts only some of them in an issue.
func (j *jiraRun) allComments(issue jira.Issue, sent json.RawMessage) ([]*jira.Comment, error) {
	var embedded struct {
		Comments []*jira.Comment `json:"comments"`
		Total    int             `json:"total"`
	}
	if len(sent) > 0 {
		if err := json.Unmarshal(sent, &embedded); err != nil {
			return nil, err
		}
	}
	if len(embedded.Comments) >= embedded.Total {
		return embedded.Comments, nil
	}
	var all []*jira.Comment
	for len(all) < embedded.Total {
		var page struct {
			Comments []*jira.Comment `json:"comments"`
		}
		path := fmt.Sprintf("%s?startAt=%d&maxResults=100", issuePath(issue.Key, "comment"), len(all))
		if err := j.do(http.MethodGet, path, nil, &page); err != nil {
			return nil, err
		}
		if len(page.Comments) == 0 {
			break
		}
		all = append(all, page.Comments...)
	}
	return all, nil
}

func (j *jiraRun) create(args []string) error {
	flags := j.flags("create")
	project := flags.String("project", "", "the project key")
	kind := flags.String("type", "", "the issue type, such as Task")
	summary := flags.String("summary", "", "the summary")
	description := flags.String("description", "", "the description")
	fields := map[string]any{}
	fieldFlag(flags, fields)
	usage := "create --project <key> --type <name> --summary <text> [--description <text>] [--field <id>=<value>]..."
	if _, err := j.parse(flags, args, usage, exactly(0)); err != nil {
		return err
	}
	if *project == "" || *kind == "" || *summary == "" {
		return errors.New("usage: foblet jira --url <jira address> " + usage)
	}
	fields["project"] = map[string]string{"key": *project}
	fields["issuetype"] = map[string]string{"name": *kind}
	fields["summary"] = *summary
	if *description != "" {
		value, err := text(*description)
		if err != nil {
			return err
		}
		fields["description"] = value
	}
	var created struct {
		ID  string `json:"id"`
		Key string `json:"key"`
	}
	if err := j.do(http.MethodPost, "rest/api/2/issue", map[string]any{"fields": fields}, &created); err != nil {
		return err
	}
	result := struct {
		Key string `json:"key"`
		ID  string `json:"id"`
		URL string `json:"url"`
	}{created.Key, created.ID, j.browse(created.Key)}
	return j.print(result, func(w *tabwriter.Writer) { fmt.Fprintf(w, "created %s %s\n", result.Key, result.URL) })
}

func (j *jiraRun) edit(args []string) error {
	flags := j.flags("edit")
	fields := map[string]any{}
	flags.Func("summary", "the new summary", func(value string) error { fields["summary"] = value; return nil })
	description := flags.String("description", "", "the new description")
	fieldFlag(flags, fields)
	usage := "edit <key> [--summary <text>] [--description <text>] [--field <id>=<value>]..."
	positional, err := j.parse(flags, args, usage, exactly(1))
	if err != nil {
		return err
	}
	flags.Visit(func(f *flag.Flag) {
		if f.Name == "description" {
			fields["description"], err = text(*description)
		}
	})
	if err != nil {
		return err
	}
	if len(fields) == 0 {
		return errors.New("nothing to change: give --summary, --description or --field")
	}
	key := positional[0]
	if err := j.do(http.MethodPut, issuePath(key), map[string]any{"fields": fields}, nil); err != nil {
		return err
	}
	return j.print(map[string]string{"key": key}, func(w *tabwriter.Writer) { fmt.Fprintf(w, "updated %s\n", key) })
}

func (j *jiraRun) comment(args []string) error {
	flags := j.flags("comment")
	positional, err := j.parse(flags, args, "comment <key> <text>", exactly(2))
	if err != nil {
		return err
	}
	key := positional[0]
	body, err := text(positional[1])
	if err != nil {
		return err
	}
	if strings.TrimSpace(body) == "" {
		return errors.New("the comment is empty")
	}
	var added jira.Comment
	if err := j.do(http.MethodPost, issuePath(key, "comment"), map[string]string{"body": body}, &added); err != nil {
		return err
	}
	result := map[string]string{"key": key, "id": added.ID}
	return j.print(result, func(w *tabwriter.Writer) { fmt.Fprintf(w, "added comment %s to %s\n", added.ID, key) })
}

func (j *jiraRun) transition(args []string) error {
	flags := j.flags("transition")
	fields := map[string]any{}
	fieldFlag(flags, fields)
	positional, err := j.parse(flags, args, "transition <key> [<name>] [--field <id>=<value>]...",
		func(n int) bool { return n == 1 || n == 2 })
	if err != nil {
		return err
	}
	key := positional[0]
	transitions, response, err := j.client.Issue.GetTransitions(url.PathEscape(key))
	if err != nil {
		return jiraFailure(response, err)
	}
	type transitionOut struct {
		ID   string `json:"id"`
		Name string `json:"name"`
		To   string `json:"to"`
	}
	available := make([]transitionOut, 0, len(transitions))
	for _, t := range transitions {
		available = append(available, transitionOut{ID: t.ID, Name: t.Name, To: t.To.Name})
	}
	list := func(w *tabwriter.Writer) {
		for _, t := range available {
			fmt.Fprintf(w, "%s\t%s\t-> %s\n", t.ID, t.Name, t.To)
		}
	}
	if len(positional) == 1 {
		return j.print(available, list)
	}
	name := positional[1]
	var matches []transitionOut
	for _, by := range []func(transitionOut) string{
		func(t transitionOut) string { return t.ID },
		func(t transitionOut) string { return t.Name },
		func(t transitionOut) string { return t.To },
	} {
		for _, t := range available {
			if strings.EqualFold(by(t), name) {
				matches = append(matches, t)
			}
		}
		if len(matches) > 0 {
			break
		}
	}
	if len(matches) != 1 {
		var names strings.Builder
		w := tabwriter.NewWriter(&names, 0, 0, 2, ' ', 0)
		list(w)
		w.Flush()
		problem := "no transition of %s is or leads to %q"
		if len(matches) > 1 {
			problem = "more than one transition of %s matches %q: give its id"
		}
		return fmt.Errorf(problem+". The transitions are:\n%s", key, name, strings.TrimRight(names.String(), "\n"))
	}
	chosen := matches[0]
	payload := map[string]any{"transition": map[string]string{"id": chosen.ID}}
	if len(fields) > 0 {
		payload["fields"] = fields
	}
	if err := j.do(http.MethodPost, issuePath(key, "transitions"), payload, nil); err != nil {
		return err
	}
	result := map[string]string{"key": key, "transition": chosen.Name, "status": chosen.To}
	return j.print(result, func(w *tabwriter.Writer) { fmt.Fprintf(w, "moved %s to %s\n", key, chosen.To) })
}

func (j *jiraRun) assign(args []string) error {
	flags := j.flags("assign")
	positional, err := j.parse(flags, args, "assign <key> <user>", exactly(2))
	if err != nil {
		return err
	}
	key, user := positional[0], positional[1]
	field := "name"
	if j.cloud {
		field = "accountId"
	}
	var value any = user
	if user == "none" {
		value = nil
	}
	if err := j.do(http.MethodPut, issuePath(key, "assignee"), map[string]any{field: value}, nil); err != nil {
		return err
	}
	return j.print(map[string]any{"key": key, "assignee": value}, func(w *tabwriter.Writer) {
		if value == nil {
			fmt.Fprintf(w, "unassigned %s\n", key)
			return
		}
		fmt.Fprintf(w, "assigned %s to %s\n", key, user)
	})
}

func (j *jiraRun) link(args []string) error {
	flags := j.flags("link")
	positional, err := j.parse(flags, args, "link <key> <type> <other key>", exactly(3))
	if err != nil {
		return err
	}
	key, kind, other := positional[0], positional[1], positional[2]
	// Jira's issueLink names the issue that does the outward verb ("blocks") inwardIssue
	payload := map[string]any{"type": map[string]string{"name": kind},
		"inwardIssue": map[string]string{"key": key}, "outwardIssue": map[string]string{"key": other}}
	if err := j.do(http.MethodPost, "rest/api/2/issueLink", payload, nil); err != nil {
		return err
	}
	result := map[string]string{"key": key, "type": kind, "other": other}
	return j.print(result, func(w *tabwriter.Writer) { fmt.Fprintf(w, "linked %s to %s (%s)\n", key, other, kind) })
}

type savedOut struct {
	ID       string `json:"id"`
	Filename string `json:"filename"`
	Path     string `json:"path"`
	Size     int64  `json:"size"`
}

func (j *jiraRun) download(args []string) error {
	flags := j.flags("attachment download")
	folder := flags.String("to", ".", "the folder to save into")
	positional, err := j.parse(flags, args, "attachment download <key> [<id or file name>...] [--to <folder>]",
		func(n int) bool { return n >= 1 })
	if err != nil {
		return err
	}
	key, wanted := positional[0], positional[1:]
	issue, response, err := j.client.Issue.Get(url.PathEscape(key), &jira.GetQueryOptions{Fields: "attachment"})
	if err != nil {
		return jiraFailure(response, err)
	}
	var all []*jira.Attachment
	if issue.Fields != nil {
		all = issue.Fields.Attachments
	}
	chosen := all
	if len(wanted) > 0 {
		chosen = nil
		for _, name := range wanted {
			var matches []*jira.Attachment
			for _, byID := range []bool{true, false} {
				for _, attachment := range all {
					if (byID && attachment.ID == name) || (!byID && attachment.Filename == name) {
						matches = append(matches, attachment)
					}
				}
				if len(matches) > 0 {
					break
				}
			}
			switch {
			case len(matches) == 0:
				return fmt.Errorf("%s has no attachment with the id or file name %q", key, name)
			case len(matches) > 1:
				var ids []string
				for _, attachment := range matches {
					ids = append(ids, attachment.ID)
				}
				return fmt.Errorf("%s has %d attachments named %q: name one by its id (%s)", key, len(matches), name, strings.Join(ids, ", "))
			}
			if !slices.Contains(chosen, matches[0]) {
				chosen = append(chosen, matches[0])
			}
		}
	}
	if len(chosen) == 0 {
		return fmt.Errorf("%s has no attachments", key)
	}
	names := map[string]string{}
	for _, attachment := range chosen {
		name := filepath.Base(attachment.Filename)
		if name == "." || name == ".." || name == "/" {
			return fmt.Errorf("attachment %s has a file name that cannot be saved: %q", attachment.ID, attachment.Filename)
		}
		if other, taken := names[name]; taken && other != attachment.ID {
			return fmt.Errorf("attachments %s and %s are both named %q: download them one at a time, by id, into different folders",
				other, attachment.ID, name)
		}
		names[name] = attachment.ID
	}
	var saved []savedOut
	for _, attachment := range chosen {
		path := filepath.Join(*folder, filepath.Base(attachment.Filename))
		size, err := j.save(attachment, path)
		if err != nil {
			return err
		}
		saved = append(saved, savedOut{ID: attachment.ID, Filename: attachment.Filename, Path: path, Size: size})
	}
	return j.print(saved, func(w *tabwriter.Writer) {
		for _, file := range saved {
			fmt.Fprintf(w, "saved %s (%d bytes)\n", file.Path, file.Size)
		}
	})
}

func (j *jiraRun) save(attachment *jira.Attachment, path string) (int64, error) {
	link, err := url.Parse(attachment.Content)
	if err != nil || !forward.Covers(j.base, link.Host, link.EscapedPath()) || link.Scheme != "https" {
		return 0, fmt.Errorf("the link of attachment %s, %q, is not under --url %s", attachment.ID, attachment.Content, j.base)
	}
	request, err := http.NewRequest(http.MethodGet, attachment.Content, nil)
	if err != nil {
		return 0, err
	}
	response, err := j.web.Do(request)
	if err != nil {
		return 0, jiraFailure(nil, err)
	}
	defer response.Body.Close()
	if response.StatusCode != http.StatusOK {
		return 0, jiraFailure(&jira.Response{Response: response}, nil)
	}
	file, err := os.OpenFile(path, os.O_WRONLY|os.O_CREATE|os.O_EXCL, 0o644)
	if err != nil {
		return 0, err
	}
	size, err := io.Copy(file, response.Body)
	if closeErr := file.Close(); err == nil {
		err = closeErr
	}
	if err == nil && size != int64(attachment.Size) {
		err = fmt.Errorf("attachment %s came with %d bytes, but Jira says it has %d", attachment.ID, size, attachment.Size)
	}
	if err != nil {
		os.Remove(path)
		return 0, err
	}
	return size, nil
}

func (j *jiraRun) upload(args []string) error {
	flags := j.flags("attachment upload")
	positional, err := j.parse(flags, args, "attachment upload <key> <file>...", func(n int) bool { return n >= 2 })
	if err != nil {
		return err
	}
	key := positional[0]
	var done []attachmentOut
	var failed error
	for _, path := range positional[1:] {
		added, err := j.attach(key, path)
		if err != nil {
			failed = err
			break
		}
		for _, attachment := range added {
			done = append(done, attachmentOut{ID: string(attachment.ID), Filename: attachment.Filename, Size: attachment.Size,
				MimeType: attachment.MimeType, Created: attachment.Created.when(), Author: userOf(attachment.Author)})
		}
	}
	if len(done) == 0 {
		return failed
	}
	// the files Jira already took are shown before the error, so a second try leaves them out
	if err := j.print(done, func(w *tabwriter.Writer) {
		for _, attachment := range done {
			fmt.Fprintf(w, "uploaded %s to %s as attachment %s (%d bytes)\n", attachment.Filename, key, attachment.ID, attachment.Size)
		}
	}); err != nil {
		return err
	}
	return failed
}

type uploaded struct {
	ID       textOrNumber `json:"id"`
	Filename string       `json:"filename"`
	Size     int          `json:"size"`
	MimeType string       `json:"mimeType"`
	Created  textOrNumber `json:"created"`
	Author   *jira.User   `json:"author"`
}

// textOrNumber takes a value Jira sends as text or, in Jira Cloud's answer to an upload, as a
// number: the id, and the time in milliseconds.
type textOrNumber string

func (t *textOrNumber) UnmarshalJSON(data []byte) error {
	var text string
	if json.Unmarshal(data, &text) == nil {
		*t = textOrNumber(text)
		return nil
	}
	var number json.Number
	if err := json.Unmarshal(data, &number); err != nil {
		return err
	}
	*t = textOrNumber(number)
	return nil
}

func (t textOrNumber) when() string {
	if millis, err := strconv.ParseInt(string(t), 10, 64); err == nil {
		return time.UnixMilli(millis).UTC().Format(time.RFC3339)
	}
	return whenText(string(t))
}

func (j *jiraRun) attach(key, path string) ([]uploaded, error) {
	// opening a named pipe would wait for a writer
	if info, err := os.Stat(path); err == nil && !info.Mode().IsRegular() {
		return nil, fmt.Errorf("%s is not a file", path)
	}
	file, err := os.Open(path)
	if err != nil {
		return nil, err
	}
	defer file.Close()
	info, err := file.Stat()
	if err != nil {
		return nil, err
	}
	if !info.Mode().IsRegular() {
		return nil, fmt.Errorf("%s is not a file", path)
	}
	var head bytes.Buffer
	form := multipart.NewWriter(&head)
	if _, err := form.CreateFormFile("file", filepath.Base(path)); err != nil {
		return nil, err
	}
	// what form.Close would write after the file, written here so the file streams from disk
	tail := "\r\n--" + form.Boundary() + "--\r\n"
	body := io.MultiReader(&head, file, strings.NewReader(tail))
	request, err := http.NewRequest(http.MethodPost, j.base.String()+"/"+issuePath(key, "attachments"), body)
	if err != nil {
		return nil, err
	}
	request.ContentLength = int64(head.Len()) + info.Size() + int64(len(tail))
	request.Header.Set("Content-Type", form.FormDataContentType())
	request.Header.Set("X-Atlassian-Token", "no-check")
	request.Header.Set("Accept", "application/json")
	response, err := j.web.Do(request)
	if err != nil {
		return nil, jiraFailure(nil, err)
	}
	defer response.Body.Close()
	if response.StatusCode < 200 || response.StatusCode > 299 {
		return nil, jiraFailure(&jira.Response{Response: response}, nil)
	}
	var added []uploaded
	return added, json.NewDecoder(response.Body).Decode(&added)
}

func (j *jiraRun) api(args []string) error {
	flags := j.flags("api")
	data := flags.String("data", "", "the JSON body to send")
	positional, err := j.parse(flags, args, "api <method> <path> [--data <json>]", exactly(2))
	if err != nil {
		return err
	}
	method, path := strings.ToUpper(positional[0]), positional[1]
	if !strings.HasPrefix(path, "/") {
		return fmt.Errorf("the path starts with /, such as /rest/api/2/myself, got %q", path)
	}
	var body io.Reader
	if *data != "" {
		value, err := text(*data)
		if err != nil {
			return err
		}
		body = strings.NewReader(value)
	}
	request, err := http.NewRequest(method, j.base.String()+path, body)
	if err != nil {
		return err
	}
	request.Header.Set("Accept", "application/json")
	if body != nil {
		request.Header.Set("Content-Type", "application/json")
	}
	response, err := j.web.Do(request)
	if err != nil {
		return jiraFailure(nil, err)
	}
	defer response.Body.Close()
	if response.StatusCode < 200 || response.StatusCode > 299 {
		return jiraFailure(&jira.Response{Response: response}, nil)
	}
	_, err = io.Copy(os.Stdout, response.Body)
	return err
}
