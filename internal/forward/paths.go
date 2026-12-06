package forward

import "strings"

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
