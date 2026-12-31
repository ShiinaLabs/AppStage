# Godot offline capture on Windows

Use the standalone Go build of AppStage for `capture-offline`. It runs one
exact Case per invocation. The Swift CLI continues to provide macOS window
capture, Accessibility, controlled sessions and batch workflows.

## Run the example

Use a Windows desktop with a working graphics driver. Install the standard
Godot 4.6 editor (the example was authored with 4.6.1) and put `ffmpeg.exe`
and `ffprobe.exe` on PATH. FFmpeg needs the libx264 encoder. The runner and
producer are native executables and need no Swift or Go installation at runtime.

From the extracted Windows x64 bundle, run these commands in PowerShell.
Set `GODOT_BIN` to your editor executable, or omit the assignment when
`godot.exe` is on PATH.

```powershell
$env:GODOT_BIN = 'C:\Tools\Godot\Godot_v4.6.1-stable_win64.exe'
.\appstage.exe capture-offline --catalog .\GodotHost\catalog.json --case-id beacon --output-dir .\Artifacts\beacon
Get-Content .\Artifacts\beacon\manifest.json -Raw | ConvertFrom-Json
```

Pick a new or empty output directory on every run. Godot opens a render window
and writes a fixed-rate PNG sequence using [Movie Maker](https://docs.godotengine.org/en/4.6/tutorials/animation/creating_movies.html).
Keep the graphics session available during capture. No desktop pixels are read.
The Host checks the scene completion marker, engine log and numbered frames,
then encodes the frames and removes its scratch directory.

A successful run exits with code zero and writes `status: completed` in
`manifest.json`. Expect three verified artifacts and a separate `producer.log`.

| Artifact | Contents |
| --- | --- |
| `beacon.mov` | Silent H.264 video at 1280×720, 30 fps, 120 frames |
| `beacon.png` | Original 1280×720 PNG at zero-based frame 60 |
| `host-metadata.json` | Case, renderer, frame count and still frame index |

If capture fails, inspect the manifest error and `producer.log`. A missing
`ffprobe` can fail verification after successful encoding. A forced timeout
can leave scratch files. Only consume artifacts from a completed run.

## Build from source

Run from the AppStage checkout with Go 1.24 or newer. The runner and fixture
use the Go standard library. The following commands build directly on Windows.
Set `GODOT_BIN` as above before rendering.

```powershell
go test ./...
go build -trimpath -o .build/appstage.exe ./Sources/AppStageOffline
go build -trimpath -o Fixtures/AppStageGodot/build/producer.exe ./Fixtures/AppStageGodot
.\.build\appstage.exe capture-offline --catalog .\Fixtures\AppStageGodot\catalog.json --case-id beacon --output-dir .\.build\beacon
```

To cross-compile, set `GOOS=windows` and `GOARCH=amd64` for both build commands.
Keep the Windows producer separate from any locally built fixture when switching
architectures. The bundle uses the fixture directory under the name `GodotHost`
and places `appstage.exe` at the root.

## Connect another game

Use [the offline catalog contract](capture.md#offline-renderer-hosts) and the
example in `Fixtures/AppStageGodot`. A catalog launches local code, so use a
trusted Host. Give it a catalog-relative producer executable, such as
`build/producer.exe`. AppStage starts it in the catalog directory with the
declared argument list followed by the absolute output directory. Arguments
are passed directly, without shell expansion.

The Host owns the Godot project, startup state, renderer, capture timing,
metadata and encoding. Replace the example scene and producer with the
game's deterministic entry point. Build any native extensions for Windows.
The example uses a self-contained scene with no asset import step. For a
game with imported assets, finish asset import before capture.

The runner checks catalog v1, PNG or JPEG decoding, JSON object metadata,
and decoded video frames via [ffprobe](https://ffmpeg.org/ffprobe.html).
It checks dimensions, frame count, frame rate and presentation timestamps.
Manifest v4 records the original Case identity, file sizes and SHA-256 hashes.
A nonzero producer exit, timeout or invalid artifact fails the Case.
