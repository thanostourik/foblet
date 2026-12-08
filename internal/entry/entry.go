package entry

import (
	"context"
	"strings"
)

type Entry struct {
	Username string `json:"username,omitempty"`
	Secret   string `json:"secret,omitempty"`
	Note     string `json:"note,omitempty"`
}

type Item struct {
	Name string
	URIs []string
	Entry
}

func Normalize(key string) string {
	return strings.ToLower(strings.TrimRight(strings.TrimSpace(key), "/"))
}

func IsAddress(key string) bool {
	return strings.Contains(key, "://")
}

type Lookup func(ctx context.Context, key string) (found Entry, from string, err error)
