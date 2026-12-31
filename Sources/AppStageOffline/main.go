package main

import (
	"context"
	"encoding/json"
	"errors"
	"flag"
	"fmt"
	"os"
	"os/exec"
	"os/signal"
	"path/filepath"
	"runtime"
	"strconv"
	"strings"
	"time"
)

type catalog struct {
	SchemaVersion int           `json:"schemaVersion"`
	Host          string        `json:"host"`
	Cases         []offlineCase `json:"cases"`
}

type offlineCase struct {
	ID             string     `json:"id"`
	Executable     string     `json:"executable"`
	Arguments      []string   `json:"arguments"`
	FrameRate      int        `json:"frameRate"`
	TimeoutSeconds int        `json:"timeoutSeconds"`
	Artifacts      []expected `json:"artifacts"`
}

type expected struct {
	Name       string `json:"name"`
	Kind       string `json:"kind"`
	Width      int    `json:"width,omitempty"`
	Height     int    `json:"height,omitempty"`
	FrameCount int    `json:"frameCount,omitempty"`
}

type artifact struct {
	expected
	Bytes  int64  `json:"bytes"`
	SHA256 string `json:"sha256"`
}

type manifest struct {
	SchemaVersion int        `json:"schemaVersion"`
	Producer      string     `json:"producer"`
	Host          string     `json:"host"`
	CaseID        string     `json:"caseID"`
	FrameRate     int        `json:"frameRate"`
	Status        string     `json:"status"`
	Artifacts     []artifact `json:"artifacts"`
	Error         string     `json:"error,omitempty"`
}

func main() {
	options := flag.NewFlagSet("appstage capture-offline", flag.ExitOnError)
	path := options.String("catalog", "", "Host-owned JSON catalog path")
	caseID := options.String("case-id", "", "Exact Case identifier")
	output := options.String("output-dir", "", "New or empty output directory")
	if len(os.Args) < 2 || os.Args[1] != "capture-offline" {
		options.Usage()
		if len(os.Args) == 2 && os.Args[1] == "--help" {
			return
		}
		os.Exit(2)
	}
	options.Parse(os.Args[2:])
	if options.NArg() != 0 || *path == "" || *caseID == "" || *output == "" {
		options.Usage()
		os.Exit(2)
	}
	ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt)
	err := capture(ctx, *path, *caseID, *output)
	stop()
	if err != nil {
		fmt.Fprintln(os.Stderr, err)
		os.Exit(1)
	}
	fmt.Println("Offline Case completed:", *caseID)
}

func (plan catalog) selectCase(id string) (offlineCase, error) {
	if plan.SchemaVersion != 1 || plan.Host == "" || len(plan.Cases) == 0 {
		return offlineCase{}, errors.New("invalid offline catalog metadata")
	}
	seen := make(map[string]bool)
	var selected offlineCase
	for _, entry := range plan.Cases {
		if entry.ID == "" || seen[entry.ID] || !filepath.IsLocal(entry.Executable) ||
			strings.Contains(entry.Executable, ":") || entry.Arguments == nil ||
			entry.FrameRate < 1 || entry.FrameRate > 60 || entry.TimeoutSeconds < 1 ||
			entry.TimeoutSeconds > 600 || len(entry.Artifacts) == 0 {
			return offlineCase{}, fmt.Errorf("invalid or duplicate offline Case %q", entry.ID)
		}
		seen[entry.ID] = true
		names := map[string]bool{"manifest.json": true, "producer.log": true}
		for _, spec := range entry.Artifacts {
			name := strings.ToLower(spec.Name)
			if names[name] || !filepath.IsLocal(name) || strings.ContainsAny(name, "/\\:") ||
				strings.TrimRight(name, ". ") != name {
				return offlineCase{}, fmt.Errorf("invalid or duplicate artifact name %q", spec.Name)
			}
			names[name] = true
			visual := spec.Width > 0 && spec.Height > 0
			switch {
			case spec.Kind == "metadata" && spec.Width == 0 && spec.Height == 0 && spec.FrameCount == 0:
			case spec.Kind == "image" && visual && spec.FrameCount == 0:
			case spec.Kind == "video" && visual && spec.FrameCount > 0:
			default:
				return offlineCase{}, fmt.Errorf("invalid artifact contract for %q", spec.Name)
			}
		}
		if entry.ID == id {
			selected = entry
		}
	}
	if selected.ID == "" {
		return offlineCase{}, fmt.Errorf("unknown offline Case %q", id)
	}
	return selected, nil
}

func (report manifest) write(output string) error {
	data, err := json.MarshalIndent(report, "", "  ")
	if err != nil {
		return err
	}
	temp, err := os.CreateTemp(output, ".manifest-*")
	if err != nil {
		return err
	}
	defer os.Remove(temp.Name())
	_, err = temp.Write(data)
	closeErr := temp.Close()
	if err != nil || closeErr != nil {
		return errors.Join(err, closeErr)
	}
	return os.Rename(temp.Name(), filepath.Join(output, "manifest.json"))
}

func capture(ctx context.Context, path, id, directory string) error {
	data, err := os.ReadFile(path)
	if err != nil {
		return err
	}
	var plan catalog
	if err := json.Unmarshal(data, &plan); err != nil {
		return err
	}
	entry, err := plan.selectCase(id)
	if err != nil {
		return err
	}
	root, err := filepath.Abs(filepath.Dir(path))
	if err != nil {
		return err
	}
	producer, err := os.OpenInRoot(root, entry.Executable)
	if err != nil {
		return fmt.Errorf("producer must be local to the catalog: %w", err)
	}
	info, err := producer.Stat()
	producer.Close()
	if err != nil || !info.Mode().IsRegular() {
		return errors.New("producer must be a regular file")
	}
	executable := filepath.Join(root, entry.Executable)
	if runtime.GOOS == "windows" && !strings.EqualFold(filepath.Ext(executable), ".exe") {
		return errors.New("Windows requires a native .exe producer")
	}
	if _, err := exec.LookPath(executable); err != nil {
		return err
	}
	output, err := filepath.Abs(directory)
	if err != nil {
		return err
	}
	if err := os.MkdirAll(output, 0755); err != nil {
		return err
	}
	files, err := os.ReadDir(output)
	if err != nil {
		return err
	}
	if len(files) != 0 {
		return errors.New("output directory must be empty")
	}
	report := manifest{
		SchemaVersion: 4, Producer: "offline-host", Host: plan.Host, CaseID: id,
		FrameRate: entry.FrameRate, Status: "running", Artifacts: []artifact{},
	}
	if err := report.write(output); err != nil {
		return err
	}
	err = runProducer(ctx, entry, executable, root, output)
	if err == nil {
		for _, spec := range entry.Artifacts {
			item, validationErr := validate(ctx, output, spec, entry.FrameRate)
			if validationErr != nil {
				err = fmt.Errorf("%s: %w", spec.Name, validationErr)
				break
			}
			report.Artifacts = append(report.Artifacts, item)
		}
	}
	if err != nil {
		report.Status, report.Error = "failed", err.Error()
		return errors.Join(err, report.write(output))
	}
	report.Status = "completed"
	return report.write(output)
}

func runProducer(ctx context.Context, entry offlineCase, executable, root, output string) error {
	log, err := os.Create(filepath.Join(output, "producer.log"))
	if err != nil {
		return err
	}
	defer log.Close()
	deadline, cancel := context.WithTimeout(ctx, time.Duration(entry.TimeoutSeconds)*time.Second)
	defer cancel()
	command := exec.CommandContext(deadline, executable, append(entry.Arguments, output)...)
	command.Dir, command.Stdout, command.Stderr = root, log, log
	if runtime.GOOS == "windows" {
		command.Cancel = func() error {
			shutdown, stop := context.WithTimeout(context.Background(), 2*time.Second)
			defer stop()
			kill := exec.CommandContext(shutdown, "taskkill.exe", "/PID", strconv.Itoa(command.Process.Pid), "/T", "/F")
			kill.Stdout, kill.Stderr = log, log
			if err := kill.Run(); err != nil {
				return command.Process.Kill()
			}
			return nil
		}
		command.WaitDelay = time.Second
	}
	err = command.Run()
	if deadline.Err() == context.DeadlineExceeded {
		return errors.New("offline producer timed out")
	}
	if ctx.Err() != nil {
		return ctx.Err()
	}
	if err != nil {
		return fmt.Errorf("offline producer failed: %w (see producer.log)", err)
	}
	return nil
}
