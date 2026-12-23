#if DEBUG
import Foundation

/// Dev-only: `--run-benchmarks` runs the benchmark whose environment variable is `1`, then exits.
@MainActor
enum BenchmarkRunner {
    private static let benchmarks: [(variable: String, run: @MainActor () throws -> Void)] = [
        ("QUESTMASTER_TRACKER_UPDATE_BENCHMARK", TrackerRuntimeProjectionBenchmark.run),
        ("QUESTMASTER_RENDER_COST_BENCHMARK", RenderCostBenchmark.run),
        ("QUESTMASTER_DASHBOARD_PANE_BENCHMARK", DashboardPaneBenchmark.run),
        ("QUESTMASTER_DASHBOARD_FIGURE_BENCHMARK", DashboardFigureBenchmark.run),
        ("QUESTMASTER_EVENT_COST_BENCHMARK", TrackerEventCostBenchmark.run),
    ]

    static func runIfRequested() {
        guard CommandLine.arguments.contains("--run-benchmarks") else {
            return
        }
        guard let benchmark = benchmarks.first(where: { ProcessInfo.processInfo.environment[$0.variable] == "1" }) else {
            let choices = benchmarks.map { "\($0.variable)=1" }.joined(separator: ", ")
            fputs("Questmaster: --run-benchmarks needs one of \(choices)\n", stderr)
            exit(64)
        }
        do {
            try benchmark.run()
            exit(0)
        } catch {
            fputs("Questmaster: \(benchmark.variable) failed: \(error)\n", stderr)
            exit(1)
        }
    }
}
#endif
