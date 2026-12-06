package cli

import (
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
	"math"
	"net/http"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"slices"
	"strconv"
	"strings"
	"time"
)

const latestReleaseURL = "https://api.github.com/repos/thanostourik/foblet/releases/latest"

var version = "dev"

//go:embed release-key.pem
var releaseKeyFile []byte

type release struct {
	Tag    string `json:"tag_name"`
	Assets []struct {
		Name string `json:"name"`
		URL  string `json:"browser_download_url"`
	} `json:"assets"`
}

var releaseClient = &http.Client{Timeout: 5 * time.Minute}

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
	if !runsAsInstalled() {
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
	if installed, ok := parseVersion(version); ok && slices.Compare(latestVersion, installed) <= 0 {
		return nil
	}

	refuse := func(reason string, args ...any) error {
		return fmt.Errorf("%s: %s. Nothing was changed", latest.Tag, fmt.Sprintf(reason, args...))
	}
	sums, err := latest.download("SHA256SUMS")
	if err != nil {
		return refuse("%v", err)
	}
	signature, err := latest.download("SHA256SUMS.sig")
	if err != nil {
		return refuse("%v", err)
	}
	if !ed25519.Verify(key, sums, signature) {
		return refuse("the signature of SHA256SUMS does not match foblet's release key")
	}
	name := "foblet-linux-" + runtime.GOARCH
	program, err := latest.download(name)
	if err != nil {
		return refuse("%v", err)
	}
	if !listedIn(sums, name, program) {
		return refuse("%s does not match its checksum in SHA256SUMS", name)
	}

	file, err := os.CreateTemp(filepath.Dir(binaryPath), "foblet-update-")
	if err != nil {
		return err
	}
	defer os.Remove(file.Name())
	if _, err := file.Write(program); err != nil {
		file.Close()
		return err
	}
	if err := file.Chmod(0o700); err != nil {
		file.Close()
		return err
	}
	if err := file.Close(); err != nil {
		return err
	}
	said, err := exec.Command(file.Name(), "version").Output()
	if err != nil {
		return refuse("%s does not run on this machine: %v", name, err)
	}
	if strings.TrimSpace(string(said)) != latest.Tag {
		return refuse("%s says it is version %q", name, strings.TrimSpace(string(said)))
	}
	if err := run(file.Name(), "install"); err != nil {
		if runsAsInstalled() {
			return fmt.Errorf("%w. foblet was not replaced", err)
		}
		return fmt.Errorf("%w. Once it is fixed, run \"sudo foblet install\", then \"sudo systemctl restart foblet\"", err)
	}
	fmt.Printf("foblet updated from %s to %s\n", version, latest.Tag)
	return nil
}

func runsAsInstalled() bool {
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

const notACandidate = math.MaxInt

func parseVersion(text string) ([]int, bool) {
	numbers, found := strings.CutPrefix(text, "v")
	core, candidate, isCandidate := strings.Cut(numbers, "-rc.")
	parts := strings.Split(core, ".")
	if !found || len(parts) != 3 {
		return nil, false
	}
	if !isCandidate {
		candidate = strconv.Itoa(notACandidate)
	}
	var parsed []int
	for _, part := range append(parts, candidate) {
		number, err := strconv.Atoi(part)
		if err != nil || number < 0 {
			return nil, false
		}
		parsed = append(parsed, number)
	}
	return parsed, true
}
