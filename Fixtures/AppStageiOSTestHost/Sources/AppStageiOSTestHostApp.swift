import AppStage
import AppStageControl
import Observation
import SwiftUI

@main
struct AppStageiOSTestHostApp: App {
    @State private var runtime: IOSProofRuntime

    init() {
        let arguments = ProcessInfo.processInfo.arguments
        fputs("AppStageiOSTestHost arguments: \(arguments.joined(separator: " "))\n", stderr)
        fputs("AppStageiOSTestHost pid: \(getpid())\n", stderr)
        let launch: StageLaunchConfiguration
        do {
            launch = try StageLaunchConfiguration(arguments: arguments)
        } catch {
            launch = try! StageLaunchConfiguration(arguments: [])
            fputs("AppStageiOSTestHost launch parse failed: \(error)\n", stderr)
        }
        let runtime = IOSProofRuntime(launch: launch, arguments: arguments)
        _runtime = State(initialValue: runtime)
        Task { await runtime.connectIfControlled() }
    }

    var body: some Scene {
        WindowGroup {
            IOSProofContentView(runtime: runtime)
        }
    }
}

@MainActor
@Observable
final class IOSProofRuntime: StageScenarioControlling {
    static let scenarioID = StageScenarioID("ios-proof")

    let launch: StageLaunchConfiguration
    let arguments: [String]
    let pid: Int32
    var isUIReady = false
    var controlStatus = "Not connected"
    var playbackStatus = "Idle"
    var progress = 0.0
    var receivedScenarioID: String = "none"

    private let eventStream: AsyncStream<StageControlEvent>
    private let eventContinuation: AsyncStream<StageControlEvent>.Continuation
    private var client: StageControlClient?
    private var loaded = false
    private var playTask: Task<Void, Never>?

    init(launch: StageLaunchConfiguration, arguments: [String]) {
        self.launch = launch
        self.arguments = arguments
        self.pid = getpid()
        self.receivedScenarioID = launch.scenarioID?.rawValue ?? "none"
        var continuation: AsyncStream<StageControlEvent>.Continuation!
        eventStream = AsyncStream { continuation = $0 }
        eventContinuation = continuation
    }

    func connectIfControlled() async {
        guard let port = launch.controlPort,
              let token = launch.controlToken,
              let sessionID = launch.controlSession,
              let bundleID = Bundle.main.bundleIdentifier else {
            controlStatus = "Launch arguments missing control endpoint"
            fputs("AppStageiOSTestHost missing control endpoint\n", stderr)
            return
        }
        do {
            let client = StageControlClient(host: self)
            self.client = client
            try await client.connect(
                port: port,
                token: token,
                sessionID: sessionID,
                bundleIdentifier: bundleID,
                pid: pid
            )
            controlStatus = "Connected"
            fputs("AppStageiOSTestHost handshake connected pid=\(pid) port=\(port)\n", stderr)
        } catch {
            controlStatus = "Failed: \(error.localizedDescription)"
            fputs("AppStageiOSTestHost Control connect failed: \(error.localizedDescription)\n", stderr)
        }
    }

    func markUIReady() { isUIReady = true }

    func loadCase(_ id: StageCaseID) async throws -> StageScenarioID {
        guard id.rawValue == Self.scenarioID.rawValue else {
            throw StageControlError.remoteFailure("Unknown fixture Case: \(id.rawValue)")
        }
        try await loadScenario(Self.scenarioID)
        return Self.scenarioID
    }

    func loadScenario(_ id: StageScenarioID) async throws {
        guard id == Self.scenarioID else {
            throw StageControlError.remoteFailure("Unknown fixture Scenario: \(id.rawValue)")
        }
        loaded = true
        progress = 0
        playbackStatus = "Loaded"
        receivedScenarioID = id.rawValue
    }

    func prepareScenario() async throws {
        guard loaded else { throw StageControlError.invalidState("iOS proof Scenario was not loaded") }
        let deadline = ContinuousClock.now.advanced(by: .seconds(10))
        while !isUIReady {
            if ContinuousClock.now >= deadline {
                throw StageControlError.timedOut("iOS proof UI ready")
            }
            try await Task.sleep(for: .milliseconds(25))
        }
        playbackStatus = "Ready"
    }

    func prepareCapture(at pointID: StageCapturePointID) async throws {
        throw StageControlError.unsupported("iOS proof Host has no capture points")
    }

    func playScenario() async throws {
        guard loaded else { throw StageControlError.invalidState("iOS proof Scenario is not ready") }
        playbackStatus = "Playing"
        playTask = Task { [weak self] in
            guard let self else { return }
            do {
                for step in 1...30 {
                    try Task.checkCancellation()
                    try await Task.sleep(for: .milliseconds(100))
                    self.progress = Double(step) / 30
                }
                self.playbackStatus = "Finished"
                self.eventContinuation.yield(.init(kind: .finished, scenarioID: Self.scenarioID))
            } catch is CancellationError {
                self.playbackStatus = "Paused"
            } catch {
                self.playbackStatus = "Failed"
                self.eventContinuation.yield(
                    .init(kind: .failed, scenarioID: Self.scenarioID, error: error.localizedDescription)
                )
            }
        }
    }

    func pauseScenario() async throws {
        playTask?.cancel()
        playbackStatus = "Paused"
    }

    func resetScenario() async throws {
        playTask?.cancel()
        progress = 0
        playbackStatus = "Idle"
    }

    func performAction(_ action: StageAction) async throws {
        throw StageControlError.unsupported("iOS proof Host has no semantic actions")
    }

    func captureCatalog() async -> StageCaptureCatalog {
        StageCaptureCatalog(cases: [StageCaseMetadata(
            id: StageCaseID(Self.scenarioID.rawValue),
            scenarioID: Self.scenarioID,
            displayName: "iOS Proof"
        )])
    }

    func availableScenarios() async -> [StageScenarioMetadata] {
        [StageScenarioMetadata(
            id: Self.scenarioID,
            displayName: "iOS Proof",
            durationMilliseconds: 3_000
        )]
    }

    func events() async -> AsyncStream<StageControlEvent> { eventStream }

    func controlDisconnected() async {
        playTask?.cancel()
        eventContinuation.finish()
    }
}

@MainActor
private struct IOSProofContentView: View {
    @Bindable var runtime: IOSProofRuntime

    var body: some View {
        VStack(spacing: 20) {
            Text("AppStage iOS Proof")
                .font(.largeTitle.bold())
            Text("Scenario: \(runtime.receivedScenarioID)")
                .accessibilityIdentifier("ios-proof.scenario")
            Text("PID: \(runtime.pid)")
                .accessibilityIdentifier("ios-proof.pid")
            Text("Control: \(runtime.controlStatus)")
                .accessibilityIdentifier("ios-proof.control")
            Text("Playback: \(runtime.playbackStatus)")
                .accessibilityIdentifier("ios-proof.playback")
            ProgressView(value: runtime.progress)
                .padding(.horizontal, 32)
            RoundedRectangle(cornerRadius: 16)
                .fill(.blue.opacity(0.75))
                .frame(width: 80 + runtime.progress * 180, height: 72)
            Text(runtime.arguments.dropFirst().joined(separator: " "))
                .font(.caption2)
                .multilineTextAlignment(.center)
                .padding(.horizontal)
                .accessibilityIdentifier("ios-proof.arguments")
        }
        .padding(24)
        .onAppear { runtime.markUIReady() }
    }
}
