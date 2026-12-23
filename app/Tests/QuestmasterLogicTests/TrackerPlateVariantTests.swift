import Foundation
import QuestmasterCore
import Testing

struct TrackerPlateVariantTests {
    @Test static func mastersUseTheTopLevelPlate() {
        expect(TrackerPlateVariant(role: .master) == .topLevel, "master should use the top-level plate")
    }

    @Test static func workersUseTheWorkerPlate() {
        expect(TrackerPlateVariant(role: .worker) == .worker, "worker should use the worker plate")
    }

    /// Whatever the shell rows take has no plate, so the two never disagree about a row.
    @Test static func shellRowsDrawNoPlate() {
        for role in SessionRoleKind.allCases {
            let session = TrackerSession(id: "s", title: "s", repoName: "r", role: role.rawValue)
            expect(
                (TrackerPlateVariant(role: role) == nil) == TrackerShellSection.isShellRow(session),
                "\(role) should draw a plate exactly when it is not a shell-section row"
            )
        }
        for role in [SessionRoleKind.shell, .tmux, .orphan] {
            expect(TrackerPlateVariant(role: role) == nil, "\(role) should have no plate")
        }
    }
}
