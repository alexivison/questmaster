import Foundation
import Darwin

enum QuestmasterLogicTests {
    static func main() throws {
        if ProcessInfo.processInfo.environment["QM_LOG_PERF_BENCH"] == "1" {
            LogPerformanceBenchmark.run()
            return
        }
        timed("TrackerRendererTests") { TrackerRendererTests.run() }
        timed("TrackerCompanyOutlineTests") { TrackerCompanyOutlineTests.run() }
        timed("TrackerPlateVariantTests") { TrackerPlateVariantTests.run() }
        timed("TrackerShellSectionTests") { TrackerShellSectionTests.run() }
        timed("TrackerAttachedDotTests") { TrackerAttachedDotTests.run() }
        timed("TrackerHealthPipsTests") { TrackerHealthPipsTests.run() }
        timed("HeadlessJumpTests") { HeadlessJumpTests.run() }
        timed("TrackerPullRequestBadgeTests") { TrackerPullRequestBadgeTests.run() }
        timed("TrackerRecolorLogicTests") { TrackerRecolorLogicTests.run() }
        timed("TrackerCommandStateTests") { TrackerCommandStateTests.run() }
        timed("MutationRequestTests") { MutationRequestTests.run() }
timed("ProjectMutationRequestTests") { ProjectMutationRequestTests.run() }
        timed("NavigationLogicTests") { NavigationLogicTests.run() }
        timed("ShellSplitLayoutTests") { ShellSplitLayoutTests.run() }
        timed("TerminalCellSnappingTests") { TerminalCellSnappingTests.run() }
        timed("GhosttyGapDerivationTests") { GhosttyGapDerivationTests.run() }
        timed("DockWidthPreferenceTests") { DockWidthPreferenceTests.run() }
        timed("ServeRecoveryPolicyTests") { ServeRecoveryPolicyTests.run() }
        timed("DaemonConnectionTests") { DaemonConnectionTests.run() }
        timed("ConnectionStateTests") { ConnectionStateTests.run() }
        timed("AttachGenerationTests") { AttachGenerationTests.run() }
        timed("NewSessionLogicTests") { NewSessionLogicTests.run() }
        timed("SessionClassLogicTests") { SessionClassLogicTests.run() }
        timed("ColorFieldTests") { ColorFieldTests.run() }
        timed("PickerFieldKeyTests") { PickerFieldKeyTests.run() }
        timed("FilterFieldKeyTests") { FilterFieldKeyTests.run() }
        timed("FuzzySearchTests") { FuzzySearchTests.run() }
        timed("RoleDefaultsLogicTests") { RoleDefaultsLogicTests.run() }
        timed("NewTerminalLogicTests") { NewTerminalLogicTests.run() }
        timed("DestructiveConfirmationTests") { DestructiveConfirmationTests.run() }
        timed("KeymapTests") { KeymapTests.run() }
        timed("ListKeysTests") { ListKeysTests.run() }
        timed("ModalKeysTests") { ModalKeysTests.run() }
        timed("TrackerSessionShortcutsTests") { TrackerSessionShortcutsTests.run() }
        timed("RuntimeDecoderTests") { RuntimeDecoderTests.run() }
        timed("ContractFixtureTests") { ContractFixtureTests.run() }
        timed("PullRequestModelsTests") { PullRequestModelsTests.run() }
        timed("PullRequestFaceTests") { PullRequestFaceTests.run() }
        timed("PullRequestStoreTests") { PullRequestStoreTests.run() }
        timed("RuntimeStoreTests") { RuntimeStoreTests.run() }
        timed("NavigationStoreTests") { NavigationStoreTests.run() }
        timed("PageVisibilityTests") { PageVisibilityTests.run() }
        timed("DockStateTests") { DockStateTests.run() }
        timed("DisplayClassificationTests") { DisplayClassificationTests.run() }
        timed("ArtifactCoreTests") { ArtifactCoreTests.run() }
        timed("QuestCoreTests") { QuestCoreTests.run() }
        timed("QuestAttachmentKeyboardTests") { QuestAttachmentKeyboardTests.run() }
        timed("QuestTagsTests") { QuestTagsTests.run() }
timed("ProjectOrderTests") { ProjectOrderTests.run() }
        timed("ProjectSettingsTests") { ProjectSettingsTests.run() }
        timed("InstructionsEditTests") { InstructionsEditTests.run() }
        timed("InstructionsSettingsTests") { InstructionsSettingsTests.run() }
        timed("InstructionsDraftsTests") { InstructionsDraftsTests.run() }
        timed("InstructionsEditorTests") { InstructionsEditorTests.run() }
        timed("SettingsSidebarTests") { SettingsSidebarTests.run() }
        timed("SettingsKeysTests") { SettingsKeysTests.run() }
        timed("HealthLimitSettingTests") { HealthLimitSettingTests.run() }
        timed("ShellChromeTests") { ShellChromeTests.run() }
        timed("CaffeineStateTests") { CaffeineStateTests.run() }
        timed("ListEmptyReasonTests") { ListEmptyReasonTests.run() }
        timed("GhosttyConfigParserTests") { GhosttyConfigParserTests.run() }
        timed("TerminalDetachSignalTests") { TerminalDetachSignalTests.run() }
        try timed("TmuxRouteTests") { try TmuxRouteTests.run() }
        try timed("TmuxSettingsModelTests") { try TmuxSettingsModelTests.run() }
        timed("WorkerChatTests") { WorkerChatTests.run() }
        timed("BoundedCacheTests") { BoundedCacheTests.run() }
        timed("PageTransitionTests") { PageTransitionTests.run() }
        timed("DashboardColumnMotionTests") { DashboardColumnMotionTests.run() }
        timed("HeaderPageSwitchTests") { HeaderPageSwitchTests.run() }
        timed("DashboardTests") { DashboardTests.run() }
        timed("DashboardColumnTests") { DashboardColumnTests.run() }
        timed("DashboardPaneCursorTests") { DashboardPaneCursorTests.run() }
        timed("DashboardArtifactCapTests") { DashboardArtifactCapTests.run() }
        timed("PageChromeTests") { PageChromeTests.run() }
        timed("DashboardRebuildTests") { DashboardRebuildTests.run() }
        timed("DashboardPendingSelectionTests") { DashboardPendingSelectionTests.run() }
        timed("DashboardFigureSlotTests") { DashboardFigureSlotTests.run() }
        timed("DashboardComposeFieldTests") { DashboardComposeFieldTests.run() }
        timed("DashboardThinkingDotsTests") { DashboardThinkingDotsTests.run() }
        timed("DashboardPaneArtifactsTests") { DashboardPaneArtifactsTests.run() }
        timed("DashboardRowDrawnTests") { DashboardRowDrawnTests.run() }
        timed("DashboardListLayoutTests") { DashboardListLayoutTests.run() }
        timed("DashboardCardContentTests") { DashboardCardContentTests.run() }
        timed("DashboardCollapsedCardTests") { DashboardCollapsedCardTests.run() }
        timed("NeedsYouTests") { NeedsYouTests.run() }
        timed("DashboardSidebarTests") { DashboardSidebarTests.run() }
        timed("DashboardStatusFilterTests") { DashboardStatusFilterTests.run() }
        timed("ConversationTests") { ConversationTests.run() }
        timed("DashboardShownSessionTests") { DashboardShownSessionTests.run() }
        timed("DashboardChatTests") { DashboardChatTests.run() }
        timed("WorkerLogCompactTests") { WorkerLogCompactTests.run() }
        timed("WorkerLogBurstReadTests") { WorkerLogBurstReadTests.run() }
        timed("WorkerChatScrollTests") { WorkerChatScrollTests.run() }
        timed("WorkerLogFilterTests") { WorkerLogFilterTests.run() }
        timed("WorkerTagTests") { WorkerTagTests.run() }
        timed("TrackerCastTests") { TrackerCastTests.run() }
        timed("TrackerCompactingOverlayTests") { TrackerCompactingOverlayTests.run() }
        timed("TrackerAvatarPoseTests") { TrackerAvatarPoseTests.run() }
        timed("TrackerAvatarFamiliarTests") { TrackerAvatarFamiliarTests.run() }
        timed("TrackerSpriteSizeTests") { TrackerSpriteSizeTests.run() }
        timed("TrackerAvatarEntranceTests") { TrackerAvatarEntranceTests.run() }
        timed("WorkerLogSpritesTests") { WorkerLogSpritesTests.run() }
        timed("WorkerLogAgentStackTests") { WorkerLogAgentStackTests.run() }
        timed("TrackerAvatarDirectorTests") { TrackerAvatarDirectorTests.run() }
        timed("TrackerAvatarEventsTests") { TrackerAvatarEventsTests.run() }
        timed("TrackerShellCommandTests") { TrackerShellCommandTests.run() }
        timed("TrackerAvatarMotionTests") { TrackerAvatarMotionTests.run() }
        timed("TrackerAvatarFidgetsTests") { TrackerAvatarFidgetsTests.run() }
        timed("TrackerAvatarAnimationTests") { TrackerAvatarAnimationTests.run() }
        timed("TrackerAvatarIdleTimelineTests") { TrackerAvatarIdleTimelineTests.run() }
        timed("TrackerTagLayoutTests") { TrackerTagLayoutTests.run() }
        timed("ModalCommandRoutingTests") { ModalCommandRoutingTests.run() }
        timed("InteractionLookTests") { InteractionLookTests.run() }
        timed("SurfaceLevelTests") { SurfaceLevelTests.run() }
        timed("StateRulesScanTests") { StateRulesScanTests.run() }
        timed("SpacingRulesScanTests") { SpacingRulesScanTests.run() }
        timed("MotionTests") { MotionTests.run() }
        timed("MotionRulesScanTests") { MotionRulesScanTests.run() }

        let packageRoot = try findPackageRoot()
        let result = try run(
            executable: "/usr/bin/env",
            arguments: [
                "swift",
                "run",
                "--package-path",
                packageRoot.path,
                "Questmaster",
                "--run-logic-tests",
            ]
        )

        try expect(result.status == 0, "logic tests exited \(result.status)\n\(result.output)")
        try expect(
            !result.output.contains("Questmaster self-tests failed"),
            "logic tests reported a failure\n\(result.output)"
        )
        // Require a non-zero count ([1-9]\d*) so an emptied case table can't pass vacuously.
        try expect(
            result.output.range(
                of: #"Questmaster self-tests: [1-9]\d* passed"#,
                options: .regularExpression
            ) != nil,
            "logic test pass line missing or reported zero tests\n\(result.output)"
        )
        print("QuestmasterLogicTests: process runner passed")
    }

    private static func timed<T>(_ name: String, _ body: () throws -> T) rethrows -> T {
        let started = Date()
        print("RUN \(name)")
        fflush(stdout)
        let watchdog = DispatchWorkItem {
            fputs("TIMEOUT \(name) after 120 seconds\n", stderr)
            exit(1)
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + 120, execute: watchdog)
        defer { watchdog.cancel() }
        let result = try body()
        print(String(format: "PASS %@ %.2fs", name, Date().timeIntervalSince(started)))
        fflush(stdout)
        return result
    }

    private static func run(executable: String, arguments: [String]) throws -> (status: Int32, output: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments

        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()

        // Longer than the child's own 120 s limit on a case, whose timer may fire late (GCD allows it a tenth): the child
        // ends a hung run itself, with a summary of the failures before it, and this is for a child that cannot.
        let inactivityLimit: TimeInterval = 150
        let progressLock = NSLock()
        var lastOutput = ProcessInfo.processInfo.systemUptime
        var lastRun = "none"
        let watchdog = DispatchSource.makeTimerSource(queue: .global())
        watchdog.schedule(deadline: .now() + 1, repeating: .seconds(1))
        watchdog.setEventHandler {
            progressLock.lock()
            let inactive = ProcessInfo.processInfo.systemUptime - lastOutput
            let test = lastRun
            progressLock.unlock()
            if inactive >= inactivityLimit {
                fputs("TIMEOUT Questmaster self-tests: no output for \(Int(inactivityLimit)) seconds (last RUN \(test))\n", stderr)
                if process.isRunning {
                    process.terminate()
                    let deadline = ProcessInfo.processInfo.systemUptime + 2
                    while process.isRunning && ProcessInfo.processInfo.systemUptime < deadline {
                        Thread.sleep(forTimeInterval: 0.05)
                    }
                    if process.isRunning {
                        _ = Darwin.kill(process.processIdentifier, SIGKILL)
                    }
                }
                exit(1)
            }
        }
        watchdog.resume()
        defer { watchdog.cancel() }

        // Drain before waiting: a child that fills the pipe blocks on write until someone reads.
        var data = Data()
        var pendingLine = ""
        while true {
            let chunk = pipe.fileHandleForReading.availableData
            if chunk.isEmpty { break }
            data.append(chunk)
            pendingLine += String(decoding: chunk, as: UTF8.self)
            let lines = pendingLine.split(separator: "\n", omittingEmptySubsequences: false)
            pendingLine = String(lines.last ?? "")
            progressLock.lock()
            lastOutput = ProcessInfo.processInfo.systemUptime
            for line in lines.dropLast() where line.hasPrefix("RUN ") {
                lastRun = String(line.dropFirst(4))
            }
            progressLock.unlock()
            FileHandle.standardOutput.write(chunk)
        }
        process.waitUntilExit()
        return (process.terminationStatus, String(decoding: data, as: UTF8.self))
    }

    private static func findPackageRoot() throws -> URL {
        var url = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        let nested = url.appendingPathComponent("app").appendingPathComponent("Package.swift")
        if FileManager.default.fileExists(atPath: nested.path) {
            return nested.deletingLastPathComponent()
        }
        for _ in 0..<8 {
            if FileManager.default.fileExists(atPath: url.appendingPathComponent("Package.swift").path) {
                return url
            }
            url.deleteLastPathComponent()
        }

        url = URL(fileURLWithPath: #filePath)
        for _ in 0..<8 {
            if FileManager.default.fileExists(atPath: url.appendingPathComponent("Package.swift").path) {
                return url
            }
            url.deleteLastPathComponent()
        }

        throw TestFailure("could not find app Package.swift")
    }

    private static func expect(_ condition: Bool, _ message: String) throws {
        if !condition {
            throw TestFailure(message)
        }
    }
}

private struct TestFailure: Error, CustomStringConvertible {
    var description: String

    init(_ description: String) {
        self.description = description
    }
}

try QuestmasterLogicTests.main()
