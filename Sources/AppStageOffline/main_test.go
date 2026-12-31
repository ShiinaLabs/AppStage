package main

import (
	"bytes"
	"context"
	"crypto/sha256"
	"encoding/json"
	"fmt"
	"image"
	"image/png"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

func TestMain(suite *testing.M) {
	if len(os.Args) != 4 || os.Args[1] != "--fixture" {
		os.Exit(suite.Run())
	}
	mode, output := os.Args[2], os.Args[3]
	fmt.Println("fixture", mode)
	if mode == "timeout" {
		time.Sleep(30 * time.Second)
	}
	if mode == "fail" {
		os.Exit(3)
	}
	data := []byte(`{"seed":42}`)
	if mode == "invalid" {
		data = []byte("[]")
	}
	if err := os.WriteFile(filepath.Join(output, "state.json"), data, 0600); err != nil {
		panic(err)
	}
	var buffer bytes.Buffer
	if err := png.Encode(&buffer, image.NewRGBA(image.Rect(0, 0, 8, 4))); err != nil {
		panic(err)
	}
	if err := os.WriteFile(filepath.Join(output, "still.png"), buffer.Bytes(), 0600); err != nil {
		panic(err)
	}
}

func TestOfflineCapture(t *testing.T) {
	root := filepath.Join(t.TempDir(), "Host with spaces")
	if err := os.Mkdir(root, 0755); err != nil {
		t.Fatal(err)
	}
	source, err := os.Executable()
	if err != nil {
		t.Fatal(err)
	}
	data, err := os.ReadFile(source)
	if err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(root, "producer.exe"), data, 0755); err != nil {
		t.Fatal(err)
	}
	path := filepath.Join(root, "catalog.json")
	plan := catalog{SchemaVersion: 1, Host: "fixture"}
	for _, mode := range []string{"ok", "fail", "invalid", "timeout"} {
		timeout := 10
		if mode == "timeout" {
			timeout = 1
		}
		plan.Cases = append(plan.Cases, offlineCase{
			ID: mode, Executable: "producer.exe", Arguments: []string{"--fixture", mode},
			FrameRate: 30, TimeoutSeconds: timeout,
			Artifacts: []expected{{Name: "state.json", Kind: "metadata"}, {Name: "still.png", Kind: "image", Width: 8, Height: 4}},
		})
	}
	encoded, err := json.Marshal(plan)
	if err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(path, encoded, 0600); err != nil {
		t.Fatal(err)
	}

	for _, test := range []struct{ id, failure string }{
		{"ok", ""}, {"fail", "producer failed"}, {"invalid", "JSON object"}, {"timeout", "timed out"},
	} {
		t.Run(test.id, func(t *testing.T) {
			output := filepath.Join(root, "素材 "+test.id)
			start := time.Now()
			err := capture(context.Background(), path, test.id, output)
			if test.id == "timeout" && time.Since(start) > 6*time.Second {
				t.Fatal("producer shutdown exceeded deadline and grace period")
			}
			log, readErr := os.ReadFile(filepath.Join(output, "producer.log"))
			if readErr != nil || !strings.Contains(string(log), "fixture "+test.id) {
				t.Fatalf("missing producer log: %s %v", log, readErr)
			}
			content, readErr := os.ReadFile(filepath.Join(output, "manifest.json"))
			if readErr != nil {
				t.Fatal(readErr)
			}
			var report manifest
			if decodeErr := json.Unmarshal(content, &report); decodeErr != nil {
				t.Fatal(decodeErr)
			}
			if report.SchemaVersion != 4 || report.Producer != "offline-host" || report.CaseID != test.id ||
				report.Host != plan.Host || report.FrameRate != 30 {
				t.Fatalf("incorrect manifest: %s", content)
			}
			if test.failure != "" {
				if err == nil || report.Status != "failed" || !strings.Contains(report.Error, test.failure) {
					t.Fatalf("expected %q: %v %s", test.failure, err, content)
				}
				return
			}
			if err != nil || report.Status != "completed" || len(report.Artifacts) != 2 || report.Artifacts[1].Width != 8 {
				t.Fatalf("capture failed: %v %s", err, content)
			}
			for _, item := range report.Artifacts {
				file, err := os.ReadFile(filepath.Join(output, item.Name))
				if err != nil || item.Bytes != int64(len(file)) || item.SHA256 != fmt.Sprintf("%x", sha256.Sum256(file)) {
					t.Fatalf("invalid artifact: %v %v", item, err)
				}
			}
			if err := capture(context.Background(), path, test.id, output); err == nil {
				t.Fatal("reused nonempty output")
			}
		})
	}
	missing := filepath.Join(root, "missing")
	if err := capture(context.Background(), path, "o*", missing); err == nil {
		t.Fatal("accepted a non-exact Case ID")
	}
	if _, err := os.Stat(missing); !os.IsNotExist(err) {
		t.Fatal("created output for an unknown Case")
	}
}

func TestCatalogBoundaries(t *testing.T) {
	entry := offlineCase{
		ID: "sample", Executable: "build/producer.exe", Arguments: []string{},
		FrameRate: 30, TimeoutSeconds: 60, Artifacts: []expected{{Name: "file.json", Kind: "metadata"}},
	}
	plan := catalog{SchemaVersion: 1, Host: "fixture", Cases: []offlineCase{entry}}
	if _, err := plan.selectCase("sample"); err != nil {
		t.Fatal(err)
	}
	for _, name := range []string{"../data", `..\data`, "C:stream", "MANIFEST.json", "producer.log.", "FILE.json"} {
		plan.Cases[0].Artifacts = append(entry.Artifacts, expected{Name: name, Kind: "metadata"})
		if _, err := plan.selectCase("sample"); err == nil {
			t.Errorf("accepted artifact %q", name)
		}
	}
	plan.Cases = []offlineCase{entry, entry}
	if _, err := plan.selectCase("sample"); err == nil {
		t.Fatal("accepted duplicate Cases")
	}
	plan.Cases = []offlineCase{entry}
	plan.Cases[0].Executable = "../other.exe"
	if _, err := plan.selectCase("sample"); err == nil {
		t.Fatal("accepted an external producer")
	}
}

func TestDecodedFrames(t *testing.T) {
	spec := expected{Width: 16, Height: 8, FrameCount: 2}
	valid := `{"streams":[{"avg_frame_rate":"30/1"}],"frames":[
		{"width":16,"height":8,"pts_time":"1.000000"},
		{"width":16,"height":8,"pts_time":"1.033333"}]}`
	if err := validateFrames([]byte(valid), spec, 30); err != nil {
		t.Fatal(err)
	}
	for _, change := range [][2]string{
		{"30/1", "24/1"}, {"1.033333", "1.000000"}, {"1.033333", "1.066667"},
		{"1.033333", "NaN"}, {"pts_time", "missing"}, {`"height":8`, `"height":9`},
	} {
		if err := validateFrames([]byte(strings.Replace(valid, change[0], change[1], 1)), spec, 30); err == nil {
			t.Errorf("accepted %v", change)
		}
	}
	spec.FrameCount++
	if err := validateFrames([]byte(valid), spec, 30); err == nil {
		t.Fatal("accepted missing final frame")
	}
}

func TestOfflineVideo(t *testing.T) {
	for _, tool := range []string{"ffmpeg", "ffprobe"} {
		if _, err := exec.LookPath(tool); err != nil {
			t.Skipf("%s is needed for media integration", tool)
		}
	}
	output := t.TempDir()
	spec := expected{Name: "sample.mov", Kind: "video", Width: 32, Height: 24, FrameCount: 3}
	path := filepath.Join(output, spec.Name)
	encoder := exec.Command("ffmpeg", "-nostdin", "-v", "error", "-f", "lavfi", "-i",
		"testsrc2=size=32x24:rate=30", "-frames:v", "3", "-c:v", "mpeg4", path)
	if log, err := encoder.CombinedOutput(); err != nil {
		t.Fatalf("encode fixture: %v %s", err, log)
	}
	clip, err := validate(context.Background(), output, spec, 30)
	if err != nil {
		t.Fatal(err)
	}
	if err := os.Truncate(path, clip.Bytes/2); err != nil {
		t.Fatal(err)
	}
	if _, err := validate(context.Background(), output, spec, 30); err == nil {
		t.Fatal("accepted truncated movie")
	}
}
