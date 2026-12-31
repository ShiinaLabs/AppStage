package main

import (
	"bytes"
	"context"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"image"
	_ "image/jpeg"
	_ "image/png"
	"io"
	"math"
	"math/big"
	"os"
	"os/exec"
	"path/filepath"
	"strconv"
	"time"
)

func validate(ctx context.Context, output string, spec expected, rate int) (artifact, error) {
	path := filepath.Join(output, spec.Name)
	info, err := os.Lstat(path)
	if err != nil {
		return artifact{}, err
	}
	if !info.Mode().IsRegular() || info.Size() == 0 {
		return artifact{}, errors.New("expected a nonempty regular file")
	}
	file, err := os.Open(path)
	if err != nil {
		return artifact{}, err
	}
	defer file.Close()
	hash := sha256.New()
	reader := io.TeeReader(file, hash)
	switch spec.Kind {
	case "metadata":
		data, err := io.ReadAll(reader)
		if err != nil {
			return artifact{}, err
		}
		if !json.Valid(data) || bytes.TrimSpace(data)[0] != '{' {
			return artifact{}, errors.New("metadata must be a JSON object")
		}
	case "image":
		still, _, err := image.Decode(reader)
		if err != nil {
			return artifact{}, err
		}
		if still.Bounds().Dx() != spec.Width || still.Bounds().Dy() != spec.Height {
			return artifact{}, fmt.Errorf("unexpected image size %v", still.Bounds().Size())
		}
	case "video":
		deadline, cancel := context.WithTimeout(ctx, 10*time.Minute)
		defer cancel()
		probe := exec.CommandContext(deadline, "ffprobe", "-v", "error", "-select_streams", "v:0",
			"-show_frames", "-show_entries", "stream=avg_frame_rate:frame=width,height,pts_time",
			"-of", "json", path)
		var diagnostics bytes.Buffer
		probe.Stderr = &diagnostics
		data, err := probe.Output()
		if err != nil {
			return artifact{}, fmt.Errorf("ffprobe: %w %s", err, diagnostics.String())
		}
		if diagnostics.Len() != 0 {
			return artifact{}, fmt.Errorf("video decode failed: %s", diagnostics.String())
		}
		if err := validateFrames(data, spec, rate); err != nil {
			return artifact{}, err
		}
	}
	if _, err := io.Copy(io.Discard, reader); err != nil {
		return artifact{}, err
	}
	return artifact{expected: spec, Bytes: info.Size(), SHA256: hex.EncodeToString(hash.Sum(nil))}, nil
}

func validateFrames(data []byte, spec expected, rate int) error {
	var result struct {
		Streams []struct {
			Rate string `json:"avg_frame_rate"`
		} `json:"streams"`
		Frames []struct {
			Width  int    `json:"width"`
			Height int    `json:"height"`
			PTS    string `json:"pts_time"`
		} `json:"frames"`
	}
	if err := json.Unmarshal(data, &result); err != nil {
		return err
	}
	if len(result.Streams) != 1 {
		return errors.New("missing video track")
	}
	ratio, ok := new(big.Rat).SetString(result.Streams[0].Rate)
	if !ok {
		return errors.New("invalid frame rate")
	}
	actual, _ := ratio.Float64()
	if math.Abs(actual-float64(rate)) >= 0.01 {
		return fmt.Errorf("unexpected frame rate %g, expected %d", actual, rate)
	}
	if len(result.Frames) != spec.FrameCount {
		return fmt.Errorf("decoded %d frames, expected %d", len(result.Frames), spec.FrameCount)
	}
	var origin float64
	for index, frame := range result.Frames {
		if frame.Width != spec.Width || frame.Height != spec.Height {
			return fmt.Errorf("frame %d has unexpected size %dx%d", index, frame.Width, frame.Height)
		}
		pts, err := strconv.ParseFloat(frame.PTS, 64)
		if err != nil || math.IsNaN(pts) || math.IsInf(pts, 0) {
			return fmt.Errorf("missing or invalid timestamp for frame %d", index)
		}
		if index == 0 {
			origin = pts
		}
		if math.Abs(pts-origin-float64(index)/float64(rate)) >= 0.001 {
			return fmt.Errorf("unexpected timestamp %vs for frame %d", frame.PTS, index)
		}
	}
	return nil
}
