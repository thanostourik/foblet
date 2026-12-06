package forward

import (
	"net/url"
	"strings"

	"github.com/thanostourik/foblet/internal/module"
)

// PathSegments reads a path the way the most forgiving servers do: Tomcat drops what follows a ";"
// in a segment and ignores empty segments, and some take "\" as "/".
func PathSegments(path string) []string {
	var segments []string
	for _, segment := range strings.Split(strings.ReplaceAll(path, "\\", "/"), "/") {
		segment, _, _ = strings.Cut(segment, ";")
		if segment != "" && segment != "." {
			segments = append(segments, segment)
		}
	}
	return segments
}

func Covers(address *url.URL, host, path string) bool {
	base := strings.TrimRight(address.EscapedPath(), "/")
	return module.HostKey(address.Host) == module.HostKey(host) && (path == base || strings.HasPrefix(path, base+"/"))
}

func ValidAddress(address *url.URL) bool {
	return address.Scheme == "https" && module.ValidHost(address.Host) && address.User == nil &&
		address.RawQuery == "" && !address.ForceQuery && address.Fragment == ""
}
