package cli

import (
	"bytes"
	"cmp"
	"crypto/ed25519"
	"crypto/sha256"
	"crypto/x509"
	_ "embed"
	"encoding/hex"
	"encoding/json"
	"encoding/pem"
	"errors"
	"fmt"
	"io"
	"net/http"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"runtime"
	"slices"
	"strings"
	"time"
)

const latestReleaseURL = "https://api.github.com/repos/thanostourik/foblet/releases/latest"

var version = "dev"

var versionPattern = regexp.MustCompile(`^v(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)(-rc\.(0|[1-9][0-9]*))?$`)

//go:embed release-key.pem
var releaseKeyFile []byte

var releaseClient = &http.Client{Timeout: 5 * time.Minute}

type release struct {
	Tag    string `json:"tag_name"`
	Assets []struct {
		Name string `json:"name"`
		URL  string `json:"browser_download_url"`
	} `json:"assets"`
}

func showVersion(args []string) error {
	if len(args) != 0 {
		return errors.New("usage: foblet version")
	}
	fmt.Println(version)
	return nil
}

func update(args []string) error {
	if len(args) != 0 {
		return errors.New("usage: sudo foblet update")
	}
	if err := needRoot("update"); err != nil {
		return err
	}
	key, err := releaseKey()
	if err != nil {
		return err
	}
	if !runningInstalledCopy() {
		return fmt.Errorf("update replaces an installed foblet: install foblet first, or run sudo %s update", binaryPath)
	}
	latest, err := latestRelease()
	if err != nil {
		return err
	}
	latestVersion, ok := parseVersion(latest.Tag)
	if !ok {
		return fmt.Errorf("the latest release has a version foblet does not understand: %q", latest.Tag)
	}
	if installed, ok := parseVersion(version); ok && compareVersions(latestVersion, installed) <= 0 {
		return nil
	}
	program, err := latest.fetchProgram(key)
	if err != nil {
		return refused(latest.Tag, err)
	}
	if err := installProgram(latest.Tag, program); err != nil {
		return err
	}
	fmt.Printf("foblet updated from %s to %s\n", version, latest.Tag)
	return nil
}

func refused(tag string, reason error) error {
	return fmt.Errorf("%s: %w. Nothing was changed", tag, reason)
}

func runningInstalledCopy() bool {
	running, err := os.Stat("/proc/self/exe")
	if err != nil {
		return false
	}
	installed, err := os.Stat(binaryPath)
	return err == nil && os.SameFile(running, installed)
}

func releaseKey() (ed25519.PublicKey, error) {
	block, _ := pem.Decode(releaseKeyFile)
	if block == nil {
		return nil, errors.New("this foblet was built without a release key, so it cannot check a release")
	}
	parsed, err := x509.ParsePKIXPublicKey(block.Bytes)
	if err != nil {
		return nil, fmt.Errorf("the release key built into foblet is broken: %w", err)
	}
	key, ok := parsed.(ed25519.PublicKey)
	if !ok {
		return nil, errors.New("the release key built into foblet is not an Ed25519 key")
	}
	return key, nil
}

func latestRelease() (release, error) {
	var latest release
	request, err := http.NewRequest(http.MethodGet, latestReleaseURL, nil)
	if err != nil {
		return latest, err
	}
	request.Header.Set("Accept", "application/vnd.github+json")
	response, err := releaseClient.Do(request)
	if err != nil {
		return latest, fmt.Errorf("asking GitHub for the latest release: %w", err)
	}
	defer response.Body.Close()
	if response.StatusCode != http.StatusOK {
		return latest, fmt.Errorf("asking GitHub for the latest release: %s", response.Status)
	}
	return latest, json.NewDecoder(response.Body).Decode(&latest)
}

func (r release) fetchProgram(key ed25519.PublicKey) ([]byte, error) {
	sums, err := r.download("SHA256SUMS")
	if err != nil {
		return nil, err
	}
	signature, err := r.download("SHA256SUMS.sig")
	if err != nil {
		return nil, err
	}
	if !ed25519.Verify(key, sums, signature) {
		return nil, errors.New("the signature of SHA256SUMS does not match foblet's release key")
	}
	name := "foblet-linux-" + runtime.GOARCH
	program, err := r.download(name)
	if err != nil {
		return nil, err
	}
	if !listedIn(sums, name, program) {
		return nil, fmt.Errorf("%s does not match its checksum in SHA256SUMS", name)
	}
	return program, nil
}

func (r release) download(name string) ([]byte, error) {
	for _, asset := range r.Assets {
		if asset.Name != name {
			continue
		}
		response, err := releaseClient.Get(asset.URL)
		if err != nil {
			return nil, fmt.Errorf("downloading %s: %w", name, err)
		}
		defer response.Body.Close()
		if response.StatusCode != http.StatusOK {
			return nil, fmt.Errorf("downloading %s: %s", name, response.Status)
		}
		return io.ReadAll(io.LimitReader(response.Body, 200<<20))
	}
	return nil, fmt.Errorf("the release has no file %s", name)
}

func listedIn(sums []byte, name string, program []byte) bool {
	checksum := sha256.Sum256(program)
	for line := range strings.Lines(string(sums)) {
		fields := strings.Fields(line)
		if len(fields) == 2 && fields[1] == name {
			return fields[0] == hex.EncodeToString(checksum[:])
		}
	}
	return false
}

func installProgram(tag string, program []byte) error {
	folder, err := os.MkdirTemp(filepath.Dir(binaryPath), ".foblet-update-")
	if err != nil {
		return err
	}
	defer os.RemoveAll(folder)
	staged := filepath.Join(folder, "foblet")
	if err := os.WriteFile(staged, program, 0o700); err != nil {
		return err
	}
	// a umask such as 0177 drops the execute bit from the mode WriteFile asks for
	if err := os.Chmod(staged, 0o700); err != nil {
		return err
	}
	said, err := exec.Command(staged, "version").Output()
	if err != nil {
		return refused(tag, fmt.Errorf("the program does not run on this machine: %w", err))
	}
	if reported := strings.TrimSpace(string(said)); reported != tag {
		return refused(tag, fmt.Errorf("the program says it is version %q", reported))
	}
	if err := run(staged, "install"); err != nil {
		if installed, _ := os.ReadFile(binaryPath); !bytes.Equal(installed, program) {
			return fmt.Errorf("%w. foblet was not replaced", err)
		}
		return fmt.Errorf("%w. Once it is fixed, run \"sudo foblet install\", then \"sudo systemctl restart foblet\"", err)
	}
	return nil
}

const (
	rankCandidate = "0"
	rankRelease   = "1"
)

func parseVersion(text string) ([]string, bool) {
	match := versionPattern.FindStringSubmatch(text)
	if match == nil {
		return nil, false
	}
	if match[5] == "" {
		return []string{match[1], match[2], match[3], rankRelease}, true
	}
	return []string{match[1], match[2], match[3], rankCandidate, match[5]}, true
}

func compareVersions(a, b []string) int {
	return slices.CompareFunc(a, b, func(x, y string) int {
		return cmp.Or(cmp.Compare(len(x), len(y)), strings.Compare(x, y))
	})
}
