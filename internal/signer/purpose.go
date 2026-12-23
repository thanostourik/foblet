package signer

import (
	"bytes"
	"strings"

	"golang.org/x/crypto/ssh"
)

const userAuthRequest = 50

var fileSignature = []byte("SSHSIG")

func purpose(data []byte) []any {
	if signed, ok := bytes.CutPrefix(data, fileSignature); ok {
		var file struct {
			Namespace string
			Reserved  string
			Hash      string
			Digest    []byte
		}
		if ssh.Unmarshal(signed, &file) == nil {
			if file.Namespace == "git" {
				return []any{"for", "git commit or tag"}
			}
			return []any{"for", "file", "namespace", file.Namespace}
		}
	}
	var login struct {
		Session   []byte
		Message   byte
		User      string
		Service   string
		Method    string
		Signed    bool
		Algorithm string
		Key       []byte
		Rest      []byte `ssh:"rest"`
	}
	if ssh.Unmarshal(data, &login) != nil || login.Message != userAuthRequest || !strings.HasPrefix(login.Method, "publickey") {
		return []any{"for", "unknown"}
	}
	attributes := []any{"for", "ssh login", "user", login.User}
	var server struct{ Key []byte }
	if ssh.Unmarshal(login.Rest, &server) == nil {
		if key, err := ssh.ParsePublicKey(server.Key); err == nil {
			if certificate, ok := key.(*ssh.Certificate); ok {
				key = certificate.Key
			}
			attributes = append(attributes, "server", ssh.FingerprintSHA256(key))
		}
	}
	return attributes
}
