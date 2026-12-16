import AppKit
import QuestmasterCore
import SwiftUI

/// Shared geometry of the artifact, quest and project list cards.
enum ListItemMetrics {
    static let height = ControlHeight.row
    static let spacing = Space.row
    static let textInset = Space.item + Space.row
    static let scoopRadius: CGFloat = 7.5
}

/// The pointer (.agents/skills/app-ui/references/interaction-states.md): it shows the hover look on the row under it, the keys move the
/// cursor, and a click acts. Only in the tracker, while it has the keys, does hover move the cursor; there only real
/// pointer motion counts, so a list that scrolls under a still pointer after a key press keeps its cursor, and the
/// list doesn't scroll to a cursor the pointer moved (`cursor`).
@MainActor
enum PointerHighlight {
    private static var movedAt = Date.distantPast
    /// A hover callback this soon after a pointer move is that move's.
    private static let moveWindow: TimeInterval = 0.1
    private static let monitor: Any? = NSEvent.addLocalMonitorForEvents(matching: .mouseMoved) { event in
        MainActor.assumeIsolated { movedAt = Date() }
        return event
    }

    static func install() {
        _ = monitor
    }

    fileprivate static var pointerIsMoving: Bool {
        install()
        return Date().timeIntervalSince(movedAt) < moveWindow
    }

    /// The cursor change the pointer made in the tracker, which its list doesn't scroll to.
    static var cursor = PointerCursor()
}

extension View {
    /// Calls `highlight` as the pointer moves over this view.
    func highlightOnHover(_ highlight: @escaping () -> Void) -> some View {
        onContinuousHover { phase in
            guard case .active = phase, PointerHighlight.pointerIsMoving else {
                return
            }
            highlight()
        }
    }

    /// A row in its state look. Scooped cards keep a resting fill and border; plain rows show the list's surface.
    /// Hover adds only the look's border cue. The pointer moves no cursor here: a click acts.
    func stateRow(_ look: RowLook, cornerRadius: CGFloat = 0, scoopRadius: CGFloat? = nil) -> some View {
        modifier(StateRowModifier(look: look, cornerRadius: cornerRadius, cornerRadii: nil, scoopRadius: scoopRadius))
    }

    /// A row in its state look with a radius for each corner, for a row whose frame shares a corner with a larger shape (the Battle Report's rows at their
    /// group panel's corners).
    /// `showsHover` false draws the look as given and never adds the pointer's outline (the Battle Report's master row, whose outline is its card's).
    func stateRow(_ look: RowLook, cornerRadii: RectangleCornerRadii, showsHover: Bool = true) -> some View {
        modifier(StateRowModifier(look: look, cornerRadius: 0, cornerRadii: cornerRadii, scoopRadius: nil, showsHover: showsHover))
    }
}

private struct StateRowModifier: ViewModifier {
    let look: RowLook
    let cornerRadius: CGFloat
    let cornerRadii: RectangleCornerRadii?
    let scoopRadius: CGFloat?
    var showsHover = true
    @State private var pointerOver = false
    /// On a raised surface (`SurfaceLevel`) the look's outlines step up with it, so a cursor or hover stays visible against the surface.
    @Environment(\.surfaceLevel) private var surface

    func body(content: Content) -> some View {
        content
            .background {
                if let scoopRadius {
                    let shown = look.listItem(underPointer: pointerOver)
                    // A card's scoop is too small for a stepped one: its step would be a fraction of a point.
                    let shape = ScoopedRectangle(scoopRadius: scoopRadius, step: 0)
                    if let fill = shown.fill {
                        shape.fill(fill.color.swiftUI)
                    }
                    if let outline = shown.outline {
                        shape.stroke(outline.color.swiftUI, lineWidth: Token.Size.divider * 2)
                            .clipShape(shape)
                    }
                } else {
                    let shown = look.onSurface(surface).underPointer(pointerOver && showsHover)
                    if let cornerRadii {
                        let shape = UnevenRoundedRectangle(cornerRadii: cornerRadii)
                        if let fill = shown.fill {
                            shape.fill(fill.color.swiftUI)
                        }
                        if let outline = shown.outline {
                            shape.strokeBorder(outline.color.swiftUI, lineWidth: Token.Size.divider)
                        }
                    } else {
                        if let fill = shown.fill {
                            RoundedRectangle(cornerRadius: cornerRadius).fill(fill.color.swiftUI)
                        }
                        if let outline = shown.outline {
                            RoundedRectangle(cornerRadius: cornerRadius).strokeBorder(outline.color.swiftUI, lineWidth: Token.Size.divider)
                        }
                    }
                }
            }
            .contentShape(Rectangle())
            .onHover { pointerOver = $0 }
    }
}
