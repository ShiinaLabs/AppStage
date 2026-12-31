package main

import (
	"bytes"
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
)

func main() {
	if len(os.Args) != 2 {
		fmt.Fprintln(os.Stderr, "Expected the AppStage output directory")
		os.Exit(2)
	}
	if err := render(os.Args[1]); err != nil {
		fmt.Fprintln(os.Stderr, err)
		os.Exit(1)
	}
}

func render(output string) error {
	scratch, err := os.MkdirTemp(output, ".frames-")
	if err != nil {
		return err
	}
	defer os.RemoveAll(scratch)
	engine := os.Getenv("GODOT_BIN")
	if engine == "" {
		engine = "godot"
	}
	logPath := filepath.Join(scratch, "engine.log")
	metadataPath := filepath.Join(scratch, "host-metadata.json")
	godot := exec.Command(engine, "--path", "project", "--windowed", "--resolution", "1280x720",
		"--audio-driver", "Dummy", "--disable-vsync", "--log-file", filepath.ToSlash(logPath),
		"--write-movie", filepath.ToSlash(filepath.Join(scratch, "frame.png")),
		"--fixed-fps", "30", "--quit-after", "120", "--", filepath.ToSlash(metadataPath))
	godot.Stdout, godot.Stderr = os.Stdout, os.Stderr
	if err := godot.Run(); err != nil {
		return fmt.Errorf("Godot: %w", err)
	}
	log, err := os.ReadFile(logPath)
	if err != nil {
		return err
	}
	if bytes.Contains(log, []byte("ERROR:")) {
		return fmt.Errorf("Godot reported errors: %s", log)
	}
	data, err := os.ReadFile(metadataPath)
	if err != nil {
		return fmt.Errorf("scene did not finish: %w", err)
	}
	var scene struct {
		Case       string `json:"case"`
		FrameCount int    `json:"frameCount"`
		StillFrame int    `json:"stillFrame"`
	}
	if err := json.Unmarshal(data, &scene); err != nil {
		return err
	}
	if scene.Case != "beacon" || scene.FrameCount != 120 || scene.StillFrame != 60 {
		return errors.New("unexpected scene or frame range")
	}
	frames, err := os.ReadDir(scratch)
	if err != nil {
		return err
	}
	count := 0
	for _, frame := range frames {
		if filepath.Ext(frame.Name()) == ".png" {
			if frame.Name() != fmt.Sprintf("frame%08d.png", count) {
				return fmt.Errorf("unexpected frame %s at index %d", frame.Name(), count)
			}
			count++
		}
	}
	if count != scene.FrameCount {
		return fmt.Errorf("Godot wrote %d of %d frames", count, scene.FrameCount)
	}
	encoder := exec.Command("ffmpeg", "-nostdin", "-v", "error", "-xerror", "-n",
		"-framerate", "30", "-start_number", "0", "-i", "frame%08d.png", "-an",
		"-c:v", "libx264", "-crf", "15", "-pix_fmt", "yuv420p", "-movflags", "+faststart",
		filepath.Join(output, "beacon.mov"))
	encoder.Dir = scratch
	encoder.Stdout, encoder.Stderr = os.Stdout, os.Stderr
	if err := encoder.Run(); err != nil {
		return fmt.Errorf("FFmpeg: %w", err)
	}
	still := filepath.Join(scratch, fmt.Sprintf("frame%08d.png", scene.StillFrame))
	if err := os.Rename(still, filepath.Join(output, "beacon.png")); err != nil {
		return err
	}
	return os.Rename(metadataPath, filepath.Join(output, "host-metadata.json"))
}
