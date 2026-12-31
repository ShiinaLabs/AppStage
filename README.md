# AppStage

AppStage is a product-neutral test runner for repeatable macOS app experiences.
Host apps register Cases and own deterministic behavior; AppStage selects and
executes Cases and coordinates output Artifacts such as PNG and MOV files.

For **Windows offline rendering**, the standalone Go runner executes
`appstage.exe capture-offline` with the same Host catalog and artifact manifest
as the Swift command. The [Godot example](docs/windows-godot.md) produces a
four-second H.264 MOV, a PNG still and JSON metadata.

## What it does

- Runs deterministic demo scenarios.
- Shows cursor movement and interaction feedback.
- Uses real macOS Accessibility actions for visible UI controls.
- Captures screenshots and MOV recordings.
- Composes recordings onto a custom video canvas.
- Runs UI work sequentially with process isolation where required.
- Validates recorded MOV outputs with `appstage verify`.

Current batch commands still discover through a launched Host process and route
recording and snapshots through separate workflows. These are documented gaps;
see [Architecture](docs/architecture.md).

## How it works

`register Cases → select by suite/filter → execute selected Cases → produce Artifacts → report results`

See [Architecture](docs/architecture.md) for the Case, Scenario, Artifact, and
Run model, including current implementation gaps.

## Example

```sh
appstage record --app "/Applications/Example.app" --scenario walkthrough \
  --output ./Artifacts/walkthrough.mov

appstage capture-all --app "/Applications/Example.app" \
  --output-dir ./Artifacts/batch

appstage verify --app "/Applications/Example.app" \
  --iterations 1 --retain-movies failures \
  --output ~/Desktop/AppStage-Verify
```

## Documentation

- [Architecture](docs/architecture.md)
- [Getting started](docs/getting-started.md)
- [Designing scenarios](docs/scenarios.md)
- [Capture commands and output](docs/capture.md)
- [AppStage Reliability Validation](docs/reliability.md)

## Requirements

The Swift runner requires macOS 26 or later and Swift tools 6.2 or later to build.
Screen Recording permission is required for capture, and Accessibility
permission is required for real AX interaction.

The Windows offline runner builds with Go 1.24 or later. Video verification
requires `ffprobe`. The example Host also uses Godot 4.6 and FFmpeg with libx264.

## License

AppStage is licensed under the Apache License 2.0. See LICENSE.
