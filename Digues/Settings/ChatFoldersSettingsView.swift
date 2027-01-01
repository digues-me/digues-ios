import SwiftUI

/// Settings -> Chat Folders: manage folders, reorder (including All Chats), add recommended presets,
/// and toggle folder tags in the chat list.
struct ChatFoldersSettingsView: View {
    let folderStore: ChatFolderStore
    let chatListStore: ChatListStore
    var startEditing = false

    @Environment(\.diguesTheme) private var theme
    @State private var editMode = EditMode.inactive
    @State private var editorTarget: EditorTarget?

    private enum EditorTarget: Identifiable {
        case create
        case edit(ChatFolder)

        var id: String {
            switch self {
            case .create: "create"
            case .edit(let folder): folder.id.uuidString
            }
        }
    }

    var body: some View {
        List {
            Group {
                headerSection
                foldersSection
                if !folderStore.availableRecommended.isEmpty {
                    recommendedSection
                }
                tagsSection
            }
            .listRowBackground(theme.list.blockCardBackground)
        }
        .listStyle(.insetGrouped)
        .listSectionSpacing(DiguesMetrics.Settings.sectionSpacing)
        .scrollContentBackground(.hidden)
        .background(theme.list.blocksBackground)
        .environment(\.editMode, $editMode)
        .navigationTitle("Chat Folders")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { toolbar }
        .onAppear {
            if startEditing, folderStore.hasFolders {
                editMode = .active
            }
        }
        .onChange(of: folderStore.hasFolders) { _, hasFolders in
            if !hasFolders, editMode.isEditing {
                withAnimation(DiguesMotion.settingsEdit) { editMode = .inactive }
            }
        }
        .sheet(item: $editorTarget) { target in
            switch target {
            case .create:
                ChatFolderEditorSheet(folderStore: folderStore, chatListStore: chatListStore, editing: nil)
            case .edit(let folder):
                ChatFolderEditorSheet(folderStore: folderStore, chatListStore: chatListStore, editing: folder)
            }
        }
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .topBarTrailing) {
            if editMode.isEditing {
                Button {
                    withAnimation(DiguesMotion.settingsEdit) { editMode = .inactive }
                } label: {
                    Image(systemName: "checkmark")
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 34, height: 34)
                        .background(theme.accentFill, in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Done")
            } else {
                Button("Edit") {
                    withAnimation(DiguesMotion.settingsEdit) { editMode = .active }
                }
                .disabled(!folderStore.hasFolders)
            }
        }
    }

    // MARK: Sections

    private var headerSection: some View {
        Section {
            Image("FoldersHeader")
                .resizable()
                .scaledToFit()
                .frame(height: 82)
                .accessibilityHidden(true)
                .frame(maxWidth: .infinity)
                .padding(.top, 4)
                .padding(.bottom, 6)
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets())
                .listRowSeparator(.hidden)
        }
    }

    private var foldersSection: some View {
        Section {
            Button {
                editorTarget = .create
            } label: {
                Label {
                    Text("Create a Folder")
                        .font(DiguesTypography.listRowTitle)
                        .foregroundStyle(theme.accent)
                } icon: {
                    Image(systemName: "folder.badge.plus")
                        .font(.system(size: 20))
                        .foregroundStyle(theme.accent)
                        .frame(width: DiguesMetrics.List.settingsIconSize)
                }
                .labelStyle(.settingsRow)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .deleteDisabled(true)
            .moveDisabled(true)

            ForEach(folderStore.orderedTabs) { tab in
                folderRow(for: tab)
            }
            .onMove { source, destination in
                folderStore.moveTabs(fromOffsets: source, toOffset: destination)
            }
            .onDelete { offsets in
                let tabs = folderStore.orderedTabs
                for index in offsets {
                    if case .folder(let id) = tabs[index] {
                        folderStore.delete(id)
                    }
                }
            }
        } header: {
            Text("Folders")
        }
    }

    @ViewBuilder
    private func folderRow(for tab: ChatFolderTabId) -> some View {
        switch tab {
        case .allChats:
            Label {
                Text("All Chats")
                    .font(DiguesTypography.listRowTitle)
                    .foregroundStyle(theme.list.primaryText)
            } icon: {
                SettingsIconBadge(systemName: "tray.full.fill", color: .blue)
            }
            .labelStyle(.settingsRow)
            .deleteDisabled(true)
        case .folder(let id):
            if let folder = folderStore.folder(id: id) {
                Button {
                    guard !editMode.isEditing else { return }
                    editorTarget = .edit(folder)
                } label: {
                    HStack(spacing: 10) {
                        Label {
                            Text(folder.title)
                                .font(DiguesTypography.listRowTitle)
                                .foregroundStyle(theme.list.primaryText)
                                .lineLimit(1)
                        } icon: {
                            SettingsIconBadge(
                                systemName: "folder.fill",
                                background: folder.color.map { $0.color(isDark: theme.isDark) }
                                    ?? SettingsIconColor.cyan.color)
                        }
                        .labelStyle(.settingsRow)
                        Spacer(minLength: 8)
                        if !editMode.isEditing {
                            Image(systemName: "chevron.forward")
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(.tertiary)
                                .accessibilityHidden(true)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }

    private var recommendedSection: some View {
        Section {
            ForEach(folderStore.availableRecommended) { preset in
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(preset.title)
                            .font(DiguesTypography.listRowTitle)
                            .foregroundStyle(theme.list.primaryText)
                        Text(preset.subtitle)
                            .font(DiguesTypography.contactSubtitle)
                            .foregroundStyle(theme.list.secondaryText)
                    }
                    Spacer(minLength: 8)
                    Button {
                        DiguesHaptics.impact(.light)
                        withAnimation(DiguesMotion.standardSpring) {
                            folderStore.addRecommended(preset)
                        }
                    } label: {
                        Text("Add")
                            // Pixel-locked font for the fixed 28pt capsule pill.
                            .font(DiguesSystemFont.font(size: 13, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 14)
                            .frame(height: 28)
                            .background(theme.accentFill, in: Capsule())
                    }
                    .buttonStyle(.pressDim)
                }
                .padding(.vertical, 2)
            }
        } header: {
            Text("Recommended Folders")
        }
    }

    private var tagsSection: some View {
        Section {
            Toggle(isOn: Bindable(folderStore).showFolderTags) {
                Text("Show Folder Tags")
                    .font(DiguesTypography.listRowTitle)
                    .foregroundStyle(theme.list.primaryText)
            }
            .tint(theme.list.switchOn)
        }
    }
}
