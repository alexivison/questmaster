import AppKit
import QuestmasterCore
import SwiftUI

/// The Projects section's own layout: the empty list's room.
enum SettingsProjectsMetrics {
    /// The empty list's room, under the header.
    static let emptyHeight: CGFloat = 300
}

/// Settings > Projects: the page header with its subtitle and icons, then the projects in the user's order. The header's icons
/// arrange the list and add a project; arranging swaps them for cancel and save. A project opens its settings page from a click or
/// Return, and nothing in the list edits it; Add Project is a child modal over Settings.
struct SettingsProjectsView: View {
    @ObservedObject var model: SettingsProjectsModel

    var body: some View {
        SettingsPage(scrollID: model.highlightIndex) {
            SettingsPageHeader(
                title: "Projects",
                subtitle: "Order and colour of the tracker's projects. Open one for its own settings."
            ) {
                headerIcons
            }
            projectList
        }
        .frame(width: SettingsMetrics.columnWidth, alignment: .topLeading)
        .inWindowSheet(item: $model.editing) { presentation in
            ProjectEditSheetView(presentation: presentation) {
                model.editing = nil
            }
        }
    }

    private var headerIcons: some View {
        HStack(spacing: Space.item) {
            if model.isArranging {
                ChromeIconButton(glyph: .icon(.dockCloseCross), accessibilityLabel: "Cancel arranging", tooltip: "Cancel (Esc)", tint: AppPalette.gitRed, action: model.cancelArrange)
                ChromeIconButton(glyph: .icon(.settingsSaveCheck), accessibilityLabel: "Save order", tooltip: "Save order (Return)", tint: AppPalette.gitGreen, action: model.saveArrange)
            } else {
                ChromeIconButton(glyph: .icon(.settingsArrangeArrows), accessibilityLabel: "Arrange projects", tooltip: "Arrange projects (R)", action: model.beginArrange)
                ChromeIconButton(glyph: .icon(.settingsAddPlus), accessibilityLabel: "Add project", tooltip: "Add project (n)", action: model.addProject)
            }
        }
    }

    @ViewBuilder
    private var projectList: some View {
        if model.entries.isEmpty {
            EmptyState()
                .frame(width: SettingsMetrics.columnWidth, height: SettingsProjectsMetrics.emptyHeight)
        } else {
            let metas = model.rowMetas()
            let dirty = model.dirtyProjectIDs
            VStack(alignment: .leading, spacing: 0) {
                VStack(spacing: ProjectRowMetrics.rowSpacing) {
                    ForEach(Array(model.projectRows.enumerated()), id: \.element.id) { index, project in
                        SettingsProjectRow(
                            project: project,
                            look: .project(highlighted: index == model.highlightIndex),
                            meta: metas[project.id] ?? "",
                            hasDraft: dirty.contains(project.id),
                            arranging: model.isArranging,
                            onSelect: { model.highlightRow(index) },
                            onOpen: { model.editRow(at: index) },
                            onMove: { model.moveArrangedRow(at: index, by: $0) }
                        )
                        .id(index)
                    }
                }
                .padding(.bottom, SettingsMetrics.groupGap)
                folderSection
            }
            .frame(width: SettingsMetrics.columnWidth, alignment: .topLeading)
        }
    }

    /// Folders that hold sessions but belong to no project. Their rows follow the projects in the one highlight order, so
    /// a folder's index starts after the last project's.
    @ViewBuilder
    private var folderSection: some View {
        let folders = model.folderRows
        if !folders.isEmpty {
            SettingsGroup(title: "Folders without a project", note: "Sessions ran here") {
                VStack(spacing: ProjectRowMetrics.rowSpacing) {
                    ForEach(Array(folders.enumerated()), id: \.element.id) { offset, folder in
                        let index = model.projectRows.count + offset
                        SettingsFolderRow(
                            folder: folder,
                            look: .folder(highlighted: index == model.highlightIndex),
                            onSelect: { model.highlightRow(index) },
                            onAdd: { model.editRow(at: index) }
                        )
                        .id(index)
                    }
                }
                .padding(.top, Space.item)
            }
        }
    }
}
