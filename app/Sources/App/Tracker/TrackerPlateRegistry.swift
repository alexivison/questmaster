import AppKit
import SwiftUI

/// Where the tracker's plates and circles stand, for the page flight (the counterpart of the list's `DashboardListScroller`, which knows the rows).
/// Each master's plate row and each master's workers' circle row has an invisible `TrackerPlateProbe` behind it, and so has each master's portrait,
/// inside the view that draws it (`TrackerNameplateBackground`); the probe registers with this while it is in a window, and the frames are read when
/// a flight needs them, converted into the flight's own coordinates. The Battle Report's portraits report through a second registry of this kind.
@MainActor
final class TrackerPlateRegistry {
    private final class Entry {
        weak var probe: TrackerPlateProbeView?
        init(_ probe: TrackerPlateProbeView) { self.probe = probe }
    }

    private var entries: [String: Entry] = [:]

    /// The key of a master's workers' circle row, beside the master's own.
    static func circlesKey(_ masterID: String) -> String { masterID + "#circles" }

    /// The key of a master's portrait: the circle its picture is drawn in. The Battle Report's rows register theirs in `DashboardListScroller.portraits`,
    /// a registry of the same kind, under the session's own id.
    static func portraitKey(_ sessionID: String) -> String { sessionID + "#portrait" }

    func register(_ probe: TrackerPlateProbeView) {
        entries[probe.key] = Entry(probe)
    }

    func unregister(_ probe: TrackerPlateProbeView) {
        if entries[probe.key]?.probe === probe {
            entries[probe.key] = nil
        }
    }

    /// The probes' frames in `view`'s coordinates: a master's plate row (its plate is the top of it) and the circle rows.
    func frames(in view: NSView) -> [String: CGRect] {
        entries.compactMapValues { entry in
            guard let probe = entry.probe, probe.window != nil else { return nil }
            return probe.convert(probe.bounds, to: view)
        }
    }

    /// The tracker list's visible rectangle in `view`'s coordinates, nil while no plate is laid out.
    func viewport(in view: NSView) -> CGRect? {
        entries.values.lazy.compactMap { $0.probe?.enclosingScrollView }.first.map { $0.convert($0.bounds, to: view) }
    }
}

/// Reports where a tracker row stands. `key` is a session id, or `TrackerPlateRegistry.circlesKey` for a master's workers' circle row.
struct TrackerPlateProbe: NSViewRepresentable {
    let key: String
    let registry: TrackerPlateRegistry?

    func makeNSView(context: Context) -> TrackerPlateProbeView { TrackerPlateProbeView(key: key, registry: registry) }
    func updateNSView(_ view: TrackerPlateProbeView, context: Context) {}
}

final class TrackerPlateProbeView: NSView {
    let key: String
    private weak var registry: TrackerPlateRegistry?

    init(key: String, registry: TrackerPlateRegistry?) {
        self.key = key
        self.registry = registry
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        MainActor.assumeIsolated {
            if window != nil {
                registry?.register(self)
            } else {
                registry?.unregister(self)
            }
        }
    }
}

private struct TrackerPlateRegistryKey: EnvironmentKey {
    static let defaultValue: TrackerPlateRegistry? = nil
}

extension EnvironmentValues {
    var trackerPlateRegistry: TrackerPlateRegistry? {
        get { self[TrackerPlateRegistryKey.self] }
        set { self[TrackerPlateRegistryKey.self] = newValue }
    }
}
