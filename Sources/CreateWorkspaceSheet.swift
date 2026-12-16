import SwiftUI
import AppKit
import Foundation
import UniformTypeIdentifiers
import Bonsplit

// Recents data model, ordering and search live in CreateWorkspaceRecents.swift
// and CreateWorkspacePickerLogic.swift; row, tile and search-field views in
// CreateWorkspacePickerViews.swift (C11-240).

/// Globally-remembered last-picked blueprint id. Pre-selects on next sheet
/// open so power users don't keep re-picking their preferred layout.
enum CreateWorkspaceLastLayout {
    static let key = "createWorkspace.lastBlueprintId"

    static func load(defaults: UserDefaults = .standard) -> String? {
        defaults.string(forKey: key)
    }

    static func save(_ id: String, defaults: UserDefaults = .standard) {
        defaults.set(id, forKey: key)
    }
}

enum RecentsSort: String, CaseIterable {
    case recent
    case opened

    var label: String {
        switch self {
        case .recent:
            return String(localized: "createWorkspace.recents.sort.recent",
                          defaultValue: "Most recent")
        case .opened:
            return String(localized: "createWorkspace.recents.sort.opened",
                          defaultValue: "Most opened")
        }
    }

    var key: RecentsOrdering.Key { self == .recent ? .recent : .opened }

    func toggle() -> RecentsSort { self == .recent ? .opened : .recent }
}

/// Holds the list's scroll proxy so keyboard handlers can scroll without an
/// onChange observer (a click must never scroll).
private final class ScrollProxyBox {
    var proxy: ScrollViewProxy?
}

/// Per-open state that must outlive view re-creation: the existence probe
/// (and what it learned about hung mounts) and whether the window is still open.
private final class PickerSession {
    let probe = DirectoryProbe()
    var isOpen = true
}

private struct ListRow: Identifiable {
    let entry: RecentDirectory
    let match: RecentMatch?
    var kind: RecentRowView.Kind = .recent
    var hasHistory: Bool = true
    var id: String { entry.path }
}

/// The "Cancel" shortcut is Esc only while the query is empty; with a query,
/// Esc clears it first.
private struct CancelShortcut: ViewModifier {
    let active: Bool
    @ViewBuilder
    func body(content: Content) -> some View {
        if active {
            content.keyboardShortcut(.cancelAction)
        } else {
            content
        }
    }
}

/// Shown when File → New Workspace (⌘N) is triggered. Hosted in its own
/// non-modal window (AppDelegate.presentCreateWorkspaceSheet).
@MainActor
struct CreateWorkspaceSheet: View {
    struct Outcome {
        var workingDirectory: String
        var workspaceName: String
        var plan: WorkspaceApplyPlan
        var launchAgent: Bool
    }

    let initialDirectory: String
    /// Rows the list shows (5...16) and the scroll fallback, from the screen
    /// the window is on (recomputed when it moves to another screen).
    @ObservedObject var sizing: CreateWorkspaceSizing
    /// Standardized root directories of the workspaces open in this c11.
    let openRoots: () -> Set<String>
    /// Select the open workspace rooted at this path and close the window.
    let onSwitchToOpen: (String) -> Bool
    let onCancel: () -> Void
    let onCreate: (Outcome) -> Void

    @State private var directory: String
    @State private var workspaceName: String = ""
    @State private var selectionId: String
    @State private var launchAgent: Bool = true
    @State private var entries: [BlueprintEntry] = []
    @State private var recentsState = CreateWorkspaceRecents.State()
    @State private var recentsSort: RecentsSort = .recent
    @State private var query: String = ""
    @State private var selectedPath: String?
    @State private var openRootSet: Set<String> = []
    @State private var missingPaths: Set<String> = []
    @State private var verifiedPaths: Set<String> = []
    @State private var session = PickerSession()
    /// The path an existence check (for create) is waiting on; repeated return
    /// presses do not stack checks.
    @State private var checkingPath: String?
    @State private var pathChildren: [String] = []
    @State private var pathChildrenKey: String = ""
    @State private var pathToken: Int = 0
    @State private var flashPath: String?
    @State private var notice: String?
    @State private var searchFocus = SearchFocusRequest()
    @State private var lastPinChange: Date = .distantPast
    @State private var draggingPin: String?
    @State private var scrollBox = ScrollProxyBox()
    @State private var loadFailureMessage: String?
    @State private var submitting: Bool = false
    @State private var isDropTargeted: Bool = false

    private static let home = FileManager.default.homeDirectoryForCurrentUser.path

    init(
        initialDirectory: String,
        sizing: CreateWorkspaceSizing = CreateWorkspaceSizing(visibleHeight: 900),
        openRoots: @escaping () -> Set<String> = { [] },
        onSwitchToOpen: @escaping (String) -> Bool = { _ in false },
        onCancel: @escaping () -> Void,
        onCreate: @escaping (Outcome) -> Void
    ) {
        self.initialDirectory = initialDirectory
        self.sizing = sizing
        self.openRoots = openRoots
        self.onSwitchToOpen = onSwitchToOpen
        _directory = State(initialValue: initialDirectory)
        let seededEntries = Self.computeEntries()
        _entries = State(initialValue: seededEntries)
        _recentsState = State(initialValue: CreateWorkspaceRecents.loadState())
        _openRootSet = State(initialValue: openRoots())
        let savedLast = CreateWorkspaceLastLayout.load()
        let initial: String
        if let savedLast, seededEntries.contains(where: { $0.id == savedLast }) {
            initial = savedLast
        } else {
            initial = seededEntries.first?.id ?? (BlueprintEntry.starterIds.first ?? "")
        }
        _selectionId = State(initialValue: initial)
        self.onCancel = onCancel
        self.onCreate = onCreate
    }

    var body: some View {
        let content = VStack(alignment: .leading, spacing: 14) {
            header
            baseDirectorySection
            layoutsSection
            footer
        }
        .padding(20)
        .frame(width: 720)

        Group {
            if let maxContentHeight = sizing.maxContentHeight {
                ScrollView(.vertical) { content }
                    .frame(width: 720, height: maxContentHeight)
            } else {
                content.fixedSize(horizontal: false, vertical: true)
            }
        }
        .background(WorkspaceChromePalette.background)
        .environment(\.colorScheme, .dark)
        .background(
            PickerKeyMonitor(
                onPinShortcut: { n in
                    openPin(number: n)
                    return true
                },
                onFocusSearch: { requestSearchFocus(selectAll: true) },
                onClose: { onCancel() },
                onTypeToSearch: { typed in
                    query += typed
                    requestSearchFocus(selectAll: false)
                },
                onArrow: { moveSelection($0) },
                onEscapeOutsideSearch: {
                    guard !trimmedQuery.isEmpty else { return false }
                    query = ""
                    requestSearchFocus(selectAll: false)
                    return true
                }
            )
        )
        .onAppear {
            reloadEntries()
            reloadRecents()
            openRootSet = openRoots()
            refreshMissing()
        }
        .onDisappear { session.isOpen = false }
        .onChange(of: query) { _, _ in queryDidChange() }
        .onReceive(NotificationCenter.default.publisher(for: CreateWorkspaceRecents.didChangeNotification)) { _ in
            // An agent (or this sheet) changed recents or pins: stay in step.
            reloadRecents()
            liveReloadFollowUp()
        }
        .onChange(of: directory) { _, newValue in
            let normalized = RecentsPath.normalize(newValue)
            if selectedPath != normalized {
                selectedPath = recentsState.entries.contains(where: { $0.path == normalized }) ? normalized : nil
            }
        }
    }

    // MARK: - Derived

    private var trimmedQuery: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var pins: [String] { recentsState.pins }

    private var isPathMode: Bool { RecentsPathMode.isPathQuery(query) }

    private var rows: [ListRow] {
        if isPathMode { return pathModeRows }
        if trimmedQuery.isEmpty {
            return RecentsOrdering.sorted(recentsState.entries, by: recentsSort.key)
                .map { ListRow(entry: $0, match: nil) }
        }
        return RecentsFuzzy.rank(query: trimmedQuery, entries: recentsState.entries, home: Self.home)
            .map { ListRow(entry: $0.entry, match: $0.match) }
    }

    /// Path mode: the typed path first, then the directories under it.
    private var pathModeRows: [ListRow] {
        let resolution = RecentsPathMode.resolve(query: trimmedQuery)
        let key = resolution.listDirectory + "\n" + resolution.namePrefix
        let byPath = Dictionary(recentsState.entries.map { ($0.path, $0) }, uniquingKeysWith: { first, _ in first })
        return RecentsPathMode.rows(
            resolution: resolution,
            children: pathChildrenKey == key ? pathChildren : [],
            recents: recentsState.entries
        ).map { row in
            ListRow(
                entry: byPath[row.path]
                    ?? RecentDirectory(path: row.path, lastOpenedAt: .distantPast, openCount: 0, pinned: false),
                match: nil,
                kind: row.kind == .typed ? .typed : .child,
                hasHistory: row.isRecent
            )
        }
    }

    private func displayPath(_ path: String) -> String {
        RecentsPath.displayPath(path, home: Self.home)
    }

    private func isOpen(_ path: String) -> Bool { openRootSet.contains(RecentsPath.normalize(path)) }

    private func isMissing(_ path: String) -> Bool { missingPaths.contains(path) }

    // MARK: - Header

    private var header: some View {
        HStack(alignment: .firstTextBaseline, spacing: 16) {
            Text(String(localized: "createWorkspace.title", defaultValue: "New Workspace"))
                .font(.c12(size: 18, weight: .semibold))
                .foregroundStyle(WorkspaceChromePalette.text)
                .lineLimit(1)
            Spacer(minLength: 8)
            Text(String(
                localized: "createWorkspace.subtitle",
                defaultValue: "Pick a working directory and a blueprint to start from."
            ))
            .font(.c12(size: 12))
            .foregroundStyle(WorkspaceChromePalette.text.opacity(0.66))
            .lineLimit(1)
        }
    }

    // MARK: - Base directory (path, pins, search, list)

    private var baseDirectorySection: some View {
        let currentRows = rows
        return VStack(spacing: 0) {
            HStack(alignment: .top, spacing: 16) {
                VStack(alignment: .leading, spacing: 10) {
                    Text(String(
                        localized: "createWorkspace.baseDirectory.label",
                        defaultValue: "Base directory for your new workspace"
                    ))
                    .font(.c12(size: 13, weight: .semibold))
                    .foregroundStyle(WorkspaceChromePalette.text)
                    .lineLimit(1)

                    HStack(spacing: 8) {
                        TextField("", text: $directory)
                            .textFieldStyle(.roundedBorder)
                            .font(.c12(size: 12, design: .monospaced))
                            .onSubmit { activate(directory, alt: NSEvent.modifierFlags.contains(.option)) }
                        Button {
                            chooseDirectory()
                        } label: {
                            Label(
                                String(localized: "createWorkspace.browse", defaultValue: "Browse…"),
                                c12Symbol: "folder"
                            )
                            .labelStyle(.titleAndIcon)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.large)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                VStack(alignment: .leading, spacing: 10) {
                    Text(String(localized: "createWorkspace.name", defaultValue: "Workspace name"))
                        .font(.c12(size: 13, weight: .semibold))
                        .foregroundStyle(WorkspaceChromePalette.text)
                        .lineLimit(1)
                    TextField(
                        "",
                        text: $workspaceName,
                        prompt: Text(defaultWorkspaceName)
                            .foregroundStyle(WorkspaceChromePalette.text.opacity(0.4))
                    )
                    .textFieldStyle(.roundedBorder)
                    .font(.c12(size: 12))
                    .controlSize(.large)
                    .onSubmit {
                        // Same guards as every other way to create: no-match,
                        // missing directory and option-to-switch all apply.
                        guard canSubmit else { NSSound.beep(); return }
                        activateCurrent(alt: NSEvent.modifierFlags.contains(.option))
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .help(String(
                    localized: "createWorkspace.name.hint",
                    defaultValue: "Defaults to the directory name. Override to give this workspace a custom label."
                ))
            }
            .padding(.horizontal, 14)
            .padding(.top, 12)
            .padding(.bottom, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                LinearGradient(
                    colors: [WorkspaceChromePalette.text.opacity(0.02), .clear],
                    startPoint: .top,
                    endPoint: .bottom
                )
            )

            if recentsState.entries.isEmpty {
                recentsEmptyState
            } else {
                pinsSection
                searchBar(matchCount: currentRows.count)
                recentsList(currentRows)
                recentsFooter
            }
        }
        .background(
            RoundedRectangle(cornerRadius: 8)
                .fill(WorkspaceChromePalette.raised)
        )
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke(
                    isDropTargeted ? WorkspaceChromePalette.accent : WorkspaceChromePalette.rule,
                    lineWidth: 1
                )
        )
        .overlay {
            if isDropTargeted {
                RoundedRectangle(cornerRadius: 8)
                    .fill(WorkspaceChromePalette.background.opacity(0.78))
                    .overlay(
                        Text(String(
                            localized: "createWorkspace.dropTarget",
                            defaultValue: "Drop folder to set base directory"
                        ))
                        .font(.c12(size: 13, weight: .semibold))
                        .foregroundStyle(WorkspaceChromePalette.accent)
                    )
                    .allowsHitTesting(false)
            }
        }
        .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
            handleDrop(providers: providers)
        }
    }

    // MARK: Pins

    private var pinsSection: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(String(localized: "createWorkspace.pins.caption", defaultValue: "PINNED"))
                    .font(.c12(size: 10, weight: .semibold))
                    .tracking(0.8)
                    .foregroundStyle(WorkspaceChromePalette.text.opacity(0.45))
                Spacer()
                if !pins.isEmpty {
                    Text(String(
                        localized: "createWorkspace.pins.aside",
                        defaultValue: "Drag to reorder · ⌘1–⌘9 opens"
                    ))
                    .font(.c12(size: 10.5))
                    .foregroundStyle(WorkspaceChromePalette.text.opacity(0.32))
                }
            }
            .padding(.trailing, 14)

            if pins.isEmpty {
                HStack(spacing: 6) {
                    Image(c12Symbol: "star")
                        .font(.c12(size: 11))
                    Text(String(
                        localized: "createWorkspace.pins.empty",
                        defaultValue: "Star a recent directory to pin it here"
                    ))
                    .font(.c12(size: 11))
                }
                .foregroundStyle(WorkspaceChromePalette.text.opacity(0.4))
                .frame(maxWidth: .infinity)
                .frame(height: PinTileView.height - 26)
                .overlay(
                    RoundedRectangle(cornerRadius: 9)
                        .stroke(WorkspaceChromePalette.rule, style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                )
                .padding(.trailing, 14)
            } else {
                pinGrid
            }
        }
        .padding(.top, 9)
        .padding(.bottom, 10)
        .padding(.leading, 14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(WorkspaceChromePalette.background.opacity(0.25))
        .overlay(alignment: .top) {
            Rectangle().fill(WorkspaceChromePalette.rule).frame(height: 1)
        }
    }

    private var pinGrid: some View {
        let pinRows = PinGridShape.rowsOfPins(pins)
        let columns = PinGridShape.columns(forPinCount: pins.count)
        let gridHeight = CGFloat(pinRows.count) * PinTileView.height + CGFloat(max(0, pinRows.count - 1)) * 8 + 10
        return ScrollView(.horizontal, showsIndicators: true) {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(Array(pinRows.enumerated()), id: \.offset) { rowIdx, rowPins in
                    HStack(spacing: 8) {
                        ForEach(Array(rowPins.enumerated()), id: \.element) { colIdx, path in
                            pinTile(path: path, index: rowIdx * columns + colIdx)
                        }
                    }
                }
            }
            .padding(.trailing, 14)
            .padding(.bottom, 8)
        }
        .frame(height: gridHeight)
    }

    private func pinTile(path: String, index: Int) -> some View {
        PinTileView(
            path: path,
            index: index,
            displayPath: displayPath(path),
            isSelected: selectedPath == path,
            isOpen: isOpen(path),
            isMissing: isMissing(path),
            isFlashing: flashPath == path,
            actions: actions(for: path),
            onClick: { select(path) },
            onDoubleClick: { alt in doubleClicked(path, alt: alt) },
            onUnpin: { setPinned(path, false) }
        )
        .onDrag {
            draggingPin = path
            return NSItemProvider(object: PinReorderDropDelegate.payload(for: path) as NSString)
        }
        .onDrop(
            of: [.plainText],
            delegate: PinReorderDropDelegate(
                target: path,
                dragging: $draggingPin,
                pins: { pins },
                move: { moved, to in movePin(moved, to: to) }
            )
        )
    }

    // MARK: Search + sort

    private func searchBar(matchCount: Int) -> some View {
        HStack(spacing: 8) {
            PickerSearchField(
                text: $query,
                placeholder: String(
                    format: String(
                        localized: "createWorkspace.search.placeholder",
                        defaultValue: "Search %d recent directories"
                    ),
                    recentsState.entries.count
                ),
                focusRequest: searchFocus,
                onMove: { moveSelection($0) },
                onSubmit: { alt in activateCurrent(alt: alt) },
                onEscape: { onCancel() },
                onTab: { completeSelection() }
            )
            .frame(height: 26)

            Group {
                if trimmedQuery.isEmpty {
                    kbdGlyph("⌘F")
                } else if isPathMode {
                    Text(String(localized: "createWorkspace.search.pathMode", defaultValue: "path"))
                        .font(.c12(size: 10.5))
                        .foregroundStyle(WorkspaceChromePalette.accent)
                } else {
                    Text(String(
                        format: String(localized: "createWorkspace.search.count", defaultValue: "%d of %d"),
                        matchCount,
                        recentsState.entries.count
                    ))
                    .font(.c12(size: 10.5).monospacedDigit())
                    .foregroundStyle(WorkspaceChromePalette.text.opacity(0.55))
                }
            }
            .frame(width: 64, alignment: .trailing)

            Button {
                recentsSort = recentsSort.toggle()
            } label: {
                HStack(spacing: 6) {
                    Text(recentsSort.label)
                        .font(.c12(size: 11))
                    Spacer(minLength: 0)
                    Image(c12Symbol: "chevron.down")
                        .font(.c12(size: 9, weight: .semibold))
                }
                .padding(.horizontal, 8)
                .frame(width: 112, height: 26)
                .background(
                    RoundedRectangle(cornerRadius: 5)
                        .fill(WorkspaceChromePalette.raisedStrong)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 5)
                        .stroke(WorkspaceChromePalette.rule, lineWidth: 0.5)
                )
                .opacity(trimmedQuery.isEmpty ? 1 : 0.4)
            }
            .buttonStyle(.plain)
            .disabled(!trimmedQuery.isEmpty)
            .help(trimmedQuery.isEmpty
                  ? ""
                  : String(
                    localized: "createWorkspace.search.sortDisabled",
                    defaultValue: "Search results are ranked by match"
                  ))
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 7)
        .background(WorkspaceChromePalette.background.opacity(0.25))
        .overlay(alignment: .top) {
            Rectangle().fill(WorkspaceChromePalette.rule).frame(height: 1)
        }
    }

    // MARK: List

    private func recentsList(_ currentRows: [ListRow]) -> some View {
        let height = CGFloat(sizing.listRows) * RecentRowView.height
        return Group {
            if currentRows.isEmpty {
                VStack(spacing: 4) {
                    Text(String(
                        format: String(
                            localized: "createWorkspace.search.noMatch",
                            defaultValue: "No recent directory matches “%@”."
                        ),
                        trimmedQuery
                    ))
                    Text(String(
                        localized: "createWorkspace.search.noMatchHint",
                        defaultValue: "Type a path in the field above, or Browse…"
                    ))
                    .opacity(0.7)
                }
                .font(.c12(size: 12))
                .foregroundStyle(WorkspaceChromePalette.text.opacity(0.5))
                .multilineTextAlignment(.center)
                .padding(.horizontal, 20)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { proxy in
                    ScrollView(.vertical, showsIndicators: true) {
                        LazyVStack(spacing: 0) {
                            ForEach(currentRows) { row in
                                RecentRowView(
                                    kind: row.kind,
                                    hasHistory: row.hasHistory,
                                    recent: row.entry,
                                    displayPath: displayPath(row.entry.path),
                                    match: row.match,
                                    isSelected: selectedPath == row.entry.path,
                                    isOpen: isOpen(row.entry.path),
                                    isMissing: isMissing(row.entry.path),
                                    isFlashing: flashPath == row.entry.path,
                                    actions: actions(for: row.entry.path),
                                    onClick: { select(row.entry.path) },
                                    onDoubleClick: { alt in doubleClicked(row.entry.path, alt: alt) },
                                    onTogglePin: { setPinned(row.entry.path, !row.entry.pinned) }
                                )
                                .id(row.entry.path)
                            }
                        }
                    }
                    .onAppear { scrollBox.proxy = proxy }
                }
            }
        }
        .frame(height: height)
        .overlay(alignment: .top) {
            Rectangle().fill(WorkspaceChromePalette.rule).frame(height: 1)
        }
    }

    private var recentsFooter: some View {
        HStack(spacing: 6) {
            if let checkingPath {
                Text(String(
                    format: String(localized: "createWorkspace.notice.checking", defaultValue: "Checking “%@”…"),
                    RecentsPath.lastComponent(checkingPath)
                ))
                .font(.c12(size: 11))
                .foregroundStyle(WorkspaceChromePalette.accent)
                .lineLimit(1)
            } else if let notice {
                Text(notice)
                    .font(.c12(size: 11))
                    .foregroundStyle(WorkspaceChromePalette.accent)
                    .lineLimit(1)
            } else if isPathMode {
                kbdGlyph("⇥")
                Text(String(localized: "createWorkspace.hint.pathComplete", defaultValue: "completes the highlighted folder"))
                dotSeparator
                kbdGlyph("⏎")
                Text(String(localized: "createWorkspace.hint.pathCreate", defaultValue: "creates in the highlighted path"))
                dotSeparator
                kbdGlyph("↑↓")
                Text(String(localized: "createWorkspace.hint.move", defaultValue: "move"))
            } else {
                Text(String(localized: "createWorkspace.hint.click", defaultValue: "Click selects"))
                dotSeparator
                Text(String(localized: "createWorkspace.hint.doubleClickOr", defaultValue: "double-click or"))
                kbdGlyph("⏎")
                Text(String(localized: "createWorkspace.hint.creates", defaultValue: "creates"))
                dotSeparator
                kbdGlyph("↑↓")
                Text(String(localized: "createWorkspace.hint.move", defaultValue: "move"))
                dotSeparator
                kbdGlyph("⌘1")
                Text("–")
                kbdGlyph("⌘9")
                Text(String(localized: "createWorkspace.hint.openPin", defaultValue: "open a pin"))
            }
            Spacer(minLength: 0)
        }
        .font(.c12(size: 11))
        .foregroundStyle(WorkspaceChromePalette.text.opacity(0.45))
        .padding(.horizontal, 14)
        .frame(height: 30)
        .background(WorkspaceChromePalette.background.opacity(0.25))
        .overlay(alignment: .top) {
            Rectangle().fill(WorkspaceChromePalette.rule).frame(height: 1)
        }
    }

    private var dotSeparator: some View {
        Text("·").foregroundStyle(WorkspaceChromePalette.text.opacity(0.3))
    }

    private var recentsEmptyState: some View {
        VStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 6)
                    .stroke(
                        WorkspaceChromePalette.text.opacity(0.30),
                        style: StrokeStyle(lineWidth: 1, dash: [3, 2])
                    )
                Image(c12Symbol: "plus")
                    .font(.c12(size: 16, weight: .semibold))
                    .foregroundStyle(WorkspaceChromePalette.text.opacity(0.45))
            }
            .frame(width: 38, height: 38)
            Text(String(
                localized: "createWorkspace.recents.empty.title",
                defaultValue: "No recent directories yet"
            ))
            .font(.c12(size: 13, weight: .medium))
            .foregroundStyle(WorkspaceChromePalette.text)
            Text(String(
                localized: "createWorkspace.recents.empty.hint",
                defaultValue: "Pick a directory above, browse to one, or drag a folder here."
            ))
            .font(.c12(size: 11))
            .foregroundStyle(WorkspaceChromePalette.text.opacity(0.55))
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 32)
        .overlay(alignment: .top) {
            Rectangle().fill(WorkspaceChromePalette.rule).frame(height: 1)
        }
    }

    @ViewBuilder
    private func kbdGlyph(_ text: String) -> some View {
        Text(text)
            .font(.c12(size: 10, weight: .semibold, design: .monospaced))
            .foregroundStyle(WorkspaceChromePalette.text.opacity(0.78))
            .padding(.horizontal, 4)
            .padding(.vertical, 1)
            .background(
                RoundedRectangle(cornerRadius: 3)
                    .fill(WorkspaceChromePalette.raisedStrong)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 3)
                    .stroke(WorkspaceChromePalette.rule, lineWidth: 0.5)
            )
    }

    // MARK: - Selection and activation

    private func requestSearchFocus(selectAll: Bool) {
        searchFocus = SearchFocusRequest(id: searchFocus.id + 1, selectAll: selectAll)
    }

    /// A click selects and fills the path field. It never scrolls.
    private func select(_ path: String, scrollIntoView: Bool = false) {
        selectedPath = path
        directory = path
        if scrollIntoView {
            scrollBox.proxy?.scrollTo(path, anchor: nil)
        }
    }

    /// ↑↓ move the selection through the visible list and scroll only as far
    /// as needed to keep it in view.
    private func moveSelection(_ delta: Int) {
        let currentRows = rows
        guard !currentRows.isEmpty else { return }
        let current = selectedPath.flatMap { p in currentRows.firstIndex(where: { $0.id == p }) }
        var next: Int
        if let current {
            next = current + delta
        } else {
            next = delta > 0 ? 0 : currentRows.count - 1
        }
        next = max(0, min(currentRows.count - 1, next))
        select(currentRows[next].id, scrollIntoView: true)
    }

    private func queryDidChange() {
        guard !trimmedQuery.isEmpty else { return }
        if isPathMode {
            refreshPathChildren()
            select(RecentsPathMode.resolve(query: trimmedQuery).typedPath)
            scrollBox.proxy?.scrollTo(RecentsPathMode.resolve(query: trimmedQuery).typedPath, anchor: .top)
            return
        }
        let currentRows = rows
        if let top = currentRows.first {
            select(top.id)
            scrollBox.proxy?.scrollTo(top.id, anchor: .top)
        } else {
            selectedPath = nil
        }
    }

    /// Real filesystem children of the typed path, listed off the main thread;
    /// the typed path is stat'ed through the probe too, so a missing path shows
    /// as missing and a hung mount is skipped after its first timeout.
    private func refreshPathChildren() {
        let resolution = RecentsPathMode.resolve(query: trimmedQuery)
        let key = resolution.listDirectory + "\n" + resolution.namePrefix
        pathToken += 1
        let token = pathToken
        let session = self.session
        session.probe.check(resolution.typedPath) { result in
            guard session.isOpen, token == pathToken else { return }
            switch result {
            case .exists:
                missingPaths.remove(resolution.typedPath)
                verifiedPaths.insert(resolution.typedPath)
            case .missing:
                verifiedPaths.remove(resolution.typedPath)
                missingPaths.insert(resolution.typedPath)
            case .timedOut:
                break
            }
        }
        session.probe.check(resolution.listDirectory) { result in
            guard session.isOpen, token == pathToken, result == .exists else { return }
            DispatchQueue.global(qos: .userInitiated).async {
                let kids = RecentsPathMode.listChildren(of: resolution.listDirectory, prefix: resolution.namePrefix)
                DispatchQueue.main.async {
                    guard session.isOpen, token == pathToken else { return }
                    pathChildren = kids
                    pathChildrenKey = key
                }
            }
        }
    }

    /// Tab in path mode completes the highlighted folder (the first one when
    /// the typed row is highlighted), leaving the caret after a trailing slash.
    private func completeSelection() -> Bool {
        guard isPathMode else { return false }
        let currentRows = rows
        let highlighted = selectedPath.flatMap { p in currentRows.first(where: { $0.id == p && $0.kind == .child }) }
        guard let target = highlighted ?? currentRows.first(where: { $0.kind == .child }) else { return true }
        query = RecentsPathMode.completion(of: target.id, forQuery: query, home: Self.home)
        requestSearchFocus(selectAll: false)
        return true
    }

    /// The top hit is auto-selected while searching, so ⏎ opens it.
    private func activateCurrent(alt: Bool) {
        let target: String
        if !trimmedQuery.isEmpty {
            guard let path = selectedPath ?? rows.first?.id else {
                NSSound.beep()
                return
            }
            target = path
        } else {
            target = selectedPath ?? directory
        }
        activate(target, alt: alt)
    }

    private func doubleClicked(_ path: String, alt: Bool) {
        // A click on a star or × changes the layout under the cursor; a second
        // click landing within 400 ms belongs to the old layout.
        guard Date().timeIntervalSince(lastPinChange) > 0.4 else { return }
        select(path)
        activate(path, alt: alt)
    }

    private func openPin(number: Int) {
        guard number >= 1, number <= pins.count else { return }
        let path = pins[number - 1]
        select(path)
        activate(path, alt: false)
    }

    private func activate(_ rawPath: String, alt: Bool) {
        let path = RecentsPath.normalize(rawPath)
        guard !path.isEmpty else { return }
        if alt, openRootSet.contains(path), onSwitchToOpen(path) {
            return
        }
        if missingPaths.contains(path) {
            flash(path)
            showNotice(String(
                format: String(
                    localized: "createWorkspace.notice.missing",
                    defaultValue: "“%@” no longer exists, so no workspace was created."
                ),
                RecentsPath.lastComponent(path)
            ))
            return
        }
        if !verifiedPaths.contains(path) {
            verifyThenActivate(path: path, rawPath: rawPath, alt: alt)
            return
        }
        directory = rawPath.hasPrefix("~") ? rawPath : path
        submit()
    }

    /// Not stat'ed yet (a path typed a moment ago): check through the probe
    /// (2 s deadline, off the main thread), show the checking state, and decide.
    /// Repeated presses do not stack checks; a result that arrives after the
    /// window closed is ignored.
    private func verifyThenActivate(path: String, rawPath: String, alt: Bool) {
        guard checkingPath == nil else { return }
        checkingPath = path
        let session = self.session
        session.probe.check(path, timeout: 2) { result in
            guard session.isOpen else { return }
            checkingPath = nil
            switch result {
            case .exists:
                verifiedPaths.insert(path)
                activate(rawPath, alt: alt)
            case .missing:
                missingPaths.insert(path)
                activate(rawPath, alt: alt)
            case .timedOut:
                showNotice(String(
                    format: String(
                        localized: "createWorkspace.notice.unreachable",
                        defaultValue: "Could not check “%@” (the volume is not answering), so no workspace was created."
                    ),
                    RecentsPath.lastComponent(path)
                ))
            }
        }
    }

    private func flash(_ path: String) {
        flashPath = path
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 900_000_000)
            if flashPath == path { flashPath = nil }
        }
    }

    private func showNotice(_ message: String) {
        notice = message
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 3_500_000_000)
            if notice == message { notice = nil }
        }
    }

    // MARK: - Recents mutations

    private func reloadRecents() {
        recentsState = CreateWorkspaceRecents.loadState()
    }

    private func setPinned(_ path: String, _ pinned: Bool) {
        lastPinChange = Date()
        let ok = CreateWorkspaceRecents.mutate { state in
            if pinned { state.pin(path) } else { state.unpin(path) }
        }
        if !ok { showNotice(unreadableNotice) }
        reloadRecents()
    }

    private func movePin(_ path: String, to index: Int) {
        lastPinChange = Date()
        CreateWorkspaceRecents.movePin(path, to: index)
        reloadRecents()
    }

    private func removeRecent(_ path: String) {
        lastPinChange = Date()
        let ok = CreateWorkspaceRecents.mutate { $0.remove(path) }
        if !ok { showNotice(unreadableNotice) }
        if selectedPath == path { selectedPath = nil }
        reloadRecents()
    }

    private var unreadableNotice: String {
        String(
            localized: "createWorkspace.notice.unreadable",
            defaultValue: "Saved recents could not be read, so nothing was changed."
        )
    }

    private func actions(for path: String) -> RecentActions {
        RecentActions(
            isPinned: pins.contains(path),
            isOpen: isOpen(path),
            isMissing: isMissing(path),
            create: { select(path); activate(path, alt: false) },
            switchToOpen: {
                if !onSwitchToOpen(RecentsPath.normalize(path)) { NSSound.beep() }
            },
            togglePin: { setPinned(path, !pins.contains(path)) },
            reveal: { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)]) },
            copyPath: {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(path, forType: .string)
            },
            remove: { removeRecent(path) }
        )
    }

    /// Stat every recent through the probe (a small fixed pool, off the main
    /// thread, a deadline per path, nothing further under a hung mount). Results
    /// are cached for this open of the sheet.
    private func refreshMissing(paths: [String]? = nil) {
        let session = self.session
        for path in paths ?? recentsState.entries.map(\.path) {
            guard !verifiedPaths.contains(path), !missingPaths.contains(path) else { continue }
            session.probe.check(path) { result in
                guard session.isOpen else { return }
                switch result {
                case .exists: verifiedPaths.insert(path)
                case .missing: missingPaths.insert(path)
                case .timedOut: break
                }
            }
        }
    }

    /// After a live reload (an agent changed recents): drop a selection that is
    /// no longer listed, check the existence of paths that just appeared, and
    /// refresh which directories have an open workspace.
    private func liveReloadFollowUp() {
        if let selectedPath, !rows.contains(where: { $0.id == selectedPath }) {
            self.selectedPath = nil
        }
        openRootSet = openRoots()
        refreshMissing()
    }

    private func handleDrop(providers: [NSItemProvider]) -> Bool {
        guard let provider = providers.first else { return false }
        _ = provider.loadObject(ofClass: URL.self) { url, _ in
            guard let url else { return }
            Task { @MainActor in
                var isDir: ObjCBool = false
                if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir),
                   isDir.boolValue {
                    directory = url.path
                }
            }
        }
        return true
    }

    // MARK: - Workspace name (the right half of the panel head)

    private var defaultWorkspaceName: String {
        let trimmed = directory.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return "Workspace" }
        let expanded = (trimmed as NSString).expandingTildeInPath
        let last = URL(fileURLWithPath: expanded).lastPathComponent
        return last.isEmpty ? "Workspace" : last
    }

    private var effectiveWorkspaceName: String {
        let trimmed = workspaceName.trimmingCharacters(in: .whitespaces)
        return trimmed.isEmpty ? defaultWorkspaceName : trimmed
    }

    private func chooseDirectory() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.title = String(
            localized: "createWorkspace.browse.panelTitle",
            defaultValue: "Choose Working Directory"
        )
        if !directory.isEmpty {
            let expanded = (directory as NSString).expandingTildeInPath
            panel.directoryURL = URL(fileURLWithPath: expanded)
        }
        if panel.runModal() == .OK, let url = panel.url {
            directory = url.path
        }
    }

    // MARK: - Layouts (the four standard layouts; custom blueprints are CLI-only)

    private var layoutsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text(String(localized: "createWorkspace.layouts", defaultValue: "Layouts"))
                    .font(.c12(size: 13, weight: .semibold))
                    .foregroundStyle(WorkspaceChromePalette.text)
                Spacer()
            }

            DragScrollView {
                HStack(spacing: 10) {
                    ForEach(starterEntries) { entry in
                        blueprintCard(entry, showLetters: true)
                    }
                }
                .padding(.vertical, 4)
                .padding(.horizontal, 2)
            }
            .frame(height: 118)

            HStack(spacing: 12) {
                HStack(spacing: 5) {
                    Image(c12Symbol: "cursorarrow.click.2")
                        .font(.c12(size: 11, weight: .semibold))
                    Text(String(
                        localized: "createWorkspace.layouts.doubleClickHint",
                        defaultValue: "Double-click a layout to create instantly"
                    ))
                    .font(.c12(size: 11))
                }
                .foregroundStyle(WorkspaceChromePalette.text.opacity(0.45))
                Spacer()
                legendBadge("A", String(localized: "createWorkspace.legend.agent", defaultValue: "agent"))
                legendBadge("T", String(localized: "createWorkspace.legend.terminal", defaultValue: "terminal"))
                legendBadge("B", String(localized: "createWorkspace.legend.browser", defaultValue: "browser"))
                legendBadge("M", String(localized: "createWorkspace.legend.markdown", defaultValue: "markdown"))
            }

            if let loadFailureMessage {
                Text(loadFailureMessage)
                    .font(.c12(size: 10))
                    .foregroundStyle(WorkspaceChromePalette.text.opacity(0.5))
            }
        }
    }

    @ViewBuilder
    private func legendBadge(_ letter: String, _ word: String) -> some View {
        HStack(spacing: 4) {
            Text(letter)
                .font(.c12(size: 10, weight: .semibold, design: .monospaced))
                .foregroundStyle(WorkspaceChromePalette.text.opacity(0.85))
                .padding(.horizontal, 4)
                .padding(.vertical, 1)
                .background(
                    RoundedRectangle(cornerRadius: 3)
                        .fill(WorkspaceChromePalette.raisedStrong)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 3)
                        .stroke(WorkspaceChromePalette.rule, lineWidth: 0.5)
                )
            Text(word)
                .font(.c12(size: 10, design: .monospaced))
                .foregroundStyle(WorkspaceChromePalette.text.opacity(0.5))
        }
    }

    // MARK: - Blueprint card (shared by default + custom)

    @ViewBuilder
    private func blueprintCard(_ entry: BlueprintEntry, showLetters: Bool) -> some View {
        let isSelected = entry.id == selectionId
        VStack(alignment: .center, spacing: 8) {
            if showLetters, let topology = entry.shape.letterTopology {
                LetterCellIcon(topology: topology)
                    .frame(width: 60, height: 38)
            } else {
                OutlineShapeIcon(shape: entry.shape)
                    .frame(width: 60, height: 38)
            }
            Text(entry.label)
                .font(.c12(size: 12, weight: .semibold))
                .foregroundStyle(WorkspaceChromePalette.text)
                .lineLimit(1)
                .truncationMode(.tail)
        }
        .padding(.top, 4)
        .frame(width: 80, height: 80, alignment: .center)
        .padding(8)
        .frame(width: 96, height: 96)
        .background(
            RoundedRectangle(cornerRadius: 10)
                .fill(isSelected ? WorkspaceChromePalette.accentFaint : WorkspaceChromePalette.raised)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .stroke(
                    isSelected ? WorkspaceChromePalette.accent : WorkspaceChromePalette.rule,
                    lineWidth: isSelected ? 1.5 : 0.5
                )
        )
        .contentShape(RoundedRectangle(cornerRadius: 10))
        .help(entry.description ?? entry.label)
        // Single-click selects, double-click selects and submits. A SwiftUI
        // Button swallows the second click, so the card is a plain View with
        // composed taps.
        .gesture(
            TapGesture(count: 2).onEnded {
                selectionId = entry.id
                CreateWorkspaceLastLayout.save(entry.id)
                submit()
            }
        )
        .simultaneousGesture(
            TapGesture(count: 1).onEnded {
                selectionId = entry.id
                CreateWorkspaceLastLayout.save(entry.id)
            }
        )
    }

    private var starterEntries: [BlueprintEntry] {
        entries.filter { $0.kind == .starter }
    }

    // MARK: - Footer

    private var footer: some View {
        HStack {
            Toggle(isOn: $launchAgent) {
                Text(String(
                    localized: "createWorkspace.launchAgent",
                    defaultValue: "Launch your default coding agent in the first area"
                ))
                .font(.c12(size: 11))
                .foregroundStyle(WorkspaceChromePalette.text.opacity(0.75))
            }
            .toggleStyle(.checkbox)
            Spacer()
            Button(String(localized: "common.cancel", defaultValue: "Cancel")) {
                onCancel()
            }
            .modifier(CancelShortcut(active: trimmedQuery.isEmpty))

            Button {
                activateCurrent(alt: NSEvent.modifierFlags.contains(.option))
            } label: {
                HStack(spacing: 8) {
                    Text(String(
                        localized: "createWorkspace.createWorkspace",
                        defaultValue: "Create Workspace"
                    ))
                    Text("\u{23CE}")
                        .font(.c12(size: 11, weight: .semibold))
                        .opacity(0.55)
                }
            }
            .buttonStyle(NewWorkspaceCTAButtonStyle())
            .keyboardShortcut(.defaultAction)
            .disabled(!canSubmit)
        }
    }

    /// With a query and no match there is nothing to create: disable Create so
    /// ⏎ never creates in a stale directory.
    private var canSubmit: Bool {
        !submitting
            && checkingPath == nil
            && !directory.trimmingCharacters(in: .whitespaces).isEmpty
            && entries.contains(where: { $0.id == selectionId })
            && (trimmedQuery.isEmpty || selectedPath != nil || !rows.isEmpty)
    }

    private func submit() {
        guard !submitting else { return }
        guard let entry = entries.first(where: { $0.id == selectionId }) else { return }
        submitting = true
        let plan: WorkspaceApplyPlan
        do {
            plan = try entry.loadPlan()
        } catch {
            loadFailureMessage = String(
                format: String(
                    localized: "createWorkspace.loadFailed",
                    defaultValue: "Could not load blueprint: %@"
                ),
                "\(error)"
            )
            submitting = false
            return
        }
        let resolvedDir = (directory as NSString).expandingTildeInPath
        CreateWorkspaceLastLayout.save(entry.id)
        onCreate(Outcome(
            workingDirectory: resolvedDir,
            workspaceName: effectiveWorkspaceName,
            plan: plan,
            launchAgent: launchAgent
        ))
    }

    // MARK: - Loading

    private func reloadEntries() {
        let collected = Self.computeEntries()
        entries = collected
        if !entries.contains(where: { $0.id == selectionId }) {
            if let savedLast = CreateWorkspaceLastLayout.load(),
               entries.contains(where: { $0.id == savedLast }) {
                selectionId = savedLast
            } else {
                selectionId = entries.first?.id ?? ""
            }
        }
    }

    private static func computeEntries() -> [BlueprintEntry] {
        let store = WorkspaceBlueprintStore()
        var collected: [BlueprintEntry] = []
        let starterDefs = BlueprintEntry.starterDefinitions
        for def in starterDefs {
            if let match = store.builtInEntry(named: def.fileName) {
                collected.append(BlueprintEntry(
                    id: def.starterId,
                    kind: .starter,
                    label: def.label,
                    description: def.description,
                    shape: def.shape,
                    sourceBadge: nil,
                    loader: .index(match)
                ))
            }
        }
        return collected
    }
}

// MARK: - Gold CTA button style

/// The standard c11 gold button (solid gold fill, void-black content) sized
/// up as a sheet's primary call to action. Module-internal so other sheets
/// (e.g. the agent-config editor, C11-182) reuse the exact gold-CTA idiom.
struct GoldCTAButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.c12(size: 13, weight: .semibold))
            .foregroundStyle(
                isEnabled ? BrandColors.blackSwiftUI : BrandColors.whiteSwiftUI.opacity(0.35)
            )
            .padding(.horizontal, 26)
            .padding(.vertical, 10)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(
                        isEnabled
                        ? BrandColors.goldSwiftUI.opacity(configuration.isPressed ? 0.82 : 1.0)
                        : BrandColors.surface3SwiftUI
                    )
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .stroke(
                        isEnabled ? BrandColors.goldSwiftUI : BrandColors.ruleSwiftUI,
                        lineWidth: isEnabled ? 0.75 : 1
                    )
            )
            .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
}

// MARK: - New Workspace CTA button style

/// The New Workspace sheet's primary call to action: the gold CTA's shape
/// in the workspace highlight colour (Solarized blue fill, base03 ink).
struct NewWorkspaceCTAButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.c12(size: 13, weight: .semibold))
            .foregroundStyle(
                isEnabled ? WorkspaceChromePalette.ink : WorkspaceChromePalette.text.opacity(0.35)
            )
            .padding(.horizontal, 26)
            .padding(.vertical, 10)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(
                        isEnabled
                        ? WorkspaceChromePalette.accent.opacity(configuration.isPressed ? 0.82 : 1.0)
                        : WorkspaceChromePalette.raisedStrong
                    )
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .stroke(
                        isEnabled ? WorkspaceChromePalette.accent : WorkspaceChromePalette.rule,
                        lineWidth: isEnabled ? 0.75 : 1
                    )
            )
            .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
}

// MARK: - Internal blueprint entry model

private struct BlueprintEntry: Identifiable {
    enum Kind { case starter, saved }
    enum Loader {
        case index(WorkspaceBlueprintIndex)
    }

    let id: String
    let kind: Kind
    let label: String
    let description: String?
    let shape: BlueprintShape
    let sourceBadge: String?
    let loader: Loader

    func loadPlan() throws -> WorkspaceApplyPlan {
        switch loader {
        case .index(let index):
            let url = URL(fileURLWithPath: index.url)
            let file = try WorkspaceBlueprintStore().read(url: url)
            return file.plan
        }
    }

    struct Definition {
        let starterId: String
        let label: String
        let description: String
        let fileName: String
        let shape: BlueprintShape
    }

    static let starterDefinitions: [Definition] = [
        Definition(
            starterId: "starter:one-column",
            label: String(localized: "createWorkspace.starter.single.label", defaultValue: "Single"),
            description: String(
                localized: "createWorkspace.starter.single.description",
                defaultValue: "One terminal area filling the workspace."
            ),
            fileName: "basic-terminal",
            shape: .oneColumn
        ),
        Definition(
            starterId: "starter:two-columns",
            label: String(localized: "createWorkspace.starter.twoColumns.label", defaultValue: "Two columns"),
            description: String(
                localized: "createWorkspace.starter.twoColumns.description",
                defaultValue: "Two terminals split side by side. Agent left, terminal right."
            ),
            fileName: "side-by-side",
            shape: .twoColumns
        ),
        Definition(
            starterId: "starter:quad",
            label: String(localized: "createWorkspace.starter.quad.label", defaultValue: "2 × 2"),
            description: String(
                localized: "createWorkspace.starter.quad.description",
                defaultValue: "Four terminal areas in a 2 × 2 grid. Agent in the top-left."
            ),
            fileName: "quad-terminal",
            shape: .quad
        ),
        Definition(
            starterId: "starter:two-by-three",
            label: String(localized: "createWorkspace.starter.twoByThree.label", defaultValue: "2 × 3"),
            description: String(
                localized: "createWorkspace.starter.twoByThree.description",
                defaultValue: "Six terminal areas in 2 columns, 3 rows. External 27-inch+ monitor suggested."
            ),
            fileName: "two-by-three",
            shape: .twoByThree
        ),
    ]

    static let starterIds: [String] = starterDefinitions.map(\.starterId)
}

// MARK: - Shape model

enum BlueprintShape {
    case oneColumn
    case twoColumns
    case quad
    case twoByThree
    case custom

    /// Returns the cell topology (rows of letter cells) for default-layout
    /// icons. Custom blueprints return nil and are rendered with the
    /// outline-only fallback.
    var letterTopology: LetterTopology? {
        switch self {
        case .oneColumn:
            return LetterTopology(rows: [["A"]])
        case .twoColumns:
            return LetterTopology(rows: [["A", "T"]])
        case .quad:
            return LetterTopology(rows: [
                ["A", "T"],
                ["T", "T"],
            ])
        case .twoByThree:
            return LetterTopology(rows: [
                ["A", "T"],
                ["T", "T"],
                ["T", "T"],
            ])
        case .custom:
            return nil
        }
    }
}

struct LetterTopology {
    let rows: [[String]]
}

// MARK: - Letter-cell icon (default layouts)

private struct LetterCellIcon: View {
    let topology: LetterTopology

    var body: some View {
        let stroke = WorkspaceChromePalette.text.opacity(0.55)
        VStack(spacing: 1) {
            ForEach(Array(topology.rows.enumerated()), id: \.offset) { _, row in
                HStack(spacing: 1) {
                    ForEach(Array(row.enumerated()), id: \.offset) { _, letter in
                        ZStack {
                            Rectangle()
                                .fill(WorkspaceChromePalette.raised)
                            Text(letter)
                                .font(.c12(size: 9, weight: .semibold, design: .monospaced))
                                .foregroundStyle(stroke)
                        }
                    }
                }
            }
        }
        .background(stroke)
        .clipShape(RoundedRectangle(cornerRadius: 3))
        .overlay(
            RoundedRectangle(cornerRadius: 3)
                .stroke(stroke, lineWidth: 0.5)
        )
    }
}

// MARK: - Outline-only icon (custom blueprints)

private struct OutlineShapeIcon: View {
    let shape: BlueprintShape

    var body: some View {
        let stroke = WorkspaceChromePalette.text.opacity(0.55)
        GeometryReader { geo in
            ZStack {
                RoundedRectangle(cornerRadius: 3)
                    .stroke(stroke, lineWidth: 1)
                Rectangle()
                    .fill(stroke.opacity(0.45))
                    .frame(width: geo.size.width * 0.4, height: 1)
            }
        }
    }
}

// MARK: - Brand color shims

extension BrandColors {
    /// Fields and tiles: Solarized base02 mixed halfway toward base03 (c11: #1f1f22).
    static var surface2SwiftUI: Color { Color(.sRGB, red: 0x04 / 255, green: 0x31 / 255, blue: 0x3c / 255) }
    /// Chips and disabled buttons: Solarized base02 (c11: #2d2d32).
    static var surface3SwiftUI:  Color { Color(.sRGB, red: 0x07 / 255, green: 0x36 / 255, blue: 0x42 / 255) }
}

// MARK: - Workspace chrome palette

/// c12: colours for windows that should look like the workspace chrome (the
/// stage11 theme on Solarized) rather than c11's brand black and gold: the
/// New Workspace window and the text-input card (Rename Workspace, Rename
/// Panel, custom colour). c11's gold becomes the highlight blue, as
/// everywhere else in c12; the shared `GoldCTAButtonStyle` and surface shims
/// stay as they are for the agent-config editor in Settings.
enum WorkspaceChromePalette {
    /// The workspace background (stage11 void; c11: #0a0a0a).
    static let background = rgb(0x24, 0x27, 0x2D)
    /// Workspace text, Solarized base1 (c11: #e8e8e8).
    static let text = rgb(0x93, 0xA1, 0xA1)
    /// Ink on the highlight colour, Solarized base03 (c11: black).
    static let ink = rgb(0x00, 0x2B, 0x36)
    /// The highlight colour, Solarized blue (c11: gold #c9a84c).
    static let accent = rgb(0x26, 0x8B, 0xD2)
    static let accentFaint = rgb(0x26, 0x8B, 0xD2, alpha: 0x33)
    /// Fields and tiles: base02 mixed halfway toward the background
    /// (c11: #1f1f23).
    static let raised = rgb(0x16, 0x2E, 0x38)
    /// Chips, disabled buttons and tile tops: base02, the workspace
    /// surface (c11: #2d2d32).
    static let raisedStrong = rgb(0x07, 0x36, 0x42)
    /// Rules and outlines: base01 mixed 45% toward the background
    /// (c11: #333333).
    static let rule = rgb(0x40, 0x4E, 0x55)
    /// Hovered outlines, Solarized base00 (c11: 37% white).
    static let ruleStrong = rgb(0x65, 0x7B, 0x83)
    /// The open-workspace dot, Solarized green (c11: #80c48a).
    static let green = rgb(0x85, 0x99, 0x00)
    /// The refusal flash, Solarized red (c11: #bf4f4c).
    static let red = rgb(0xDC, 0x32, 0x2F)

    private static func rgb(_ r: Int, _ g: Int, _ b: Int, alpha a: Int = 0xFF) -> Color {
        Color(.sRGB, red: Double(r) / 255, green: Double(g) / 255, blue: Double(b) / 255,
              opacity: Double(a) / 255)
    }
}

// MARK: - Horizontal scroll with click-and-drag

/// Horizontal scroll container that supports click-and-drag panning alongside
/// trackpad/scroll-wheel gestures. The drag handling uses an application-level
/// NSEvent monitor (more robust than NSPanGestureRecognizer, which has been
/// observed to wedge after a scroll-wheel event interrupts its state machine).
/// A visible horizontal scrollbar is always shown so the affordance is
/// explicit even before the user attempts to scroll.
private struct DragScrollView<Content: View>: NSViewRepresentable {
    let content: Content

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSScrollView()
        scrollView.drawsBackground = false
        scrollView.hasHorizontalScroller = true
        scrollView.hasVerticalScroller = false
        scrollView.horizontalScrollElasticity = .allowed
        scrollView.verticalScrollElasticity = .none
        scrollView.usesPredominantAxisScrolling = false
        scrollView.scrollerStyle = .overlay
        scrollView.autohidesScrollers = false

        let hosting = NSHostingView(rootView: content)
        hosting.translatesAutoresizingMaskIntoConstraints = false
        scrollView.documentView = hosting

        if let documentView = scrollView.documentView, let contentView = scrollView.contentView as NSClipView? {
            NSLayoutConstraint.activate([
                documentView.topAnchor.constraint(equalTo: contentView.topAnchor),
                documentView.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
                documentView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            ])
        }

        context.coordinator.scrollView = scrollView
        context.coordinator.installMonitor()
        return scrollView
    }

    func updateNSView(_ nsView: NSScrollView, context: Context) {
        if let hosting = nsView.documentView as? NSHostingView<Content> {
            hosting.rootView = content
        }
    }

    static func dismantleNSView(_ nsView: NSScrollView, coordinator: Coordinator) {
        coordinator.removeMonitor()
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    final class Coordinator: NSObject {
        weak var scrollView: NSScrollView?
        private var monitor: Any?
        private var pressLocation: NSPoint?
        private var lastLocation: NSPoint?
        private var didPan = false
        private let threshold: CGFloat = 4

        deinit { removeMonitor() }

        func removeMonitor() {
            if let m = monitor {
                NSEvent.removeMonitor(m)
                monitor = nil
            }
        }

        func installMonitor() {
            guard monitor == nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(
                matching: [.leftMouseDown, .leftMouseDragged, .leftMouseUp]
            ) { [weak self] event in
                guard let self else { return event }
                return self.process(event)
            }
        }

        private func process(_ event: NSEvent) -> NSEvent? {
            guard let sv = scrollView,
                  let window = sv.window,
                  event.window === window else {
                return event
            }
            let pointInSv = sv.convert(event.locationInWindow, from: nil)
            let inside = sv.bounds.contains(pointInSv)

            switch event.type {
            case .leftMouseDown:
                if inside {
                    pressLocation = event.locationInWindow
                    lastLocation = event.locationInWindow
                    didPan = false
                } else {
                    pressLocation = nil
                    lastLocation = nil
                    didPan = false
                }
                return event

            case .leftMouseDragged:
                guard let start = pressLocation, let last = lastLocation else {
                    return event
                }
                let dx = event.locationInWindow.x - start.x
                let dy = event.locationInWindow.y - start.y
                if !didPan && hypot(dx, dy) > threshold {
                    didPan = true
                }
                if didPan {
                    let stepDx = event.locationInWindow.x - last.x
                    let origin = sv.contentView.bounds.origin
                    let docWidth = sv.documentView?.bounds.width ?? 0
                    let viewWidth = sv.contentView.bounds.width
                    let maxX = max(0, docWidth - viewWidth)
                    let nextX = min(maxX, max(0, origin.x - stepDx))
                    sv.contentView.scroll(to: NSPoint(x: nextX, y: origin.y))
                    sv.reflectScrolledClipView(sv.contentView)
                    lastLocation = event.locationInWindow
                    return nil
                }
                return event

            case .leftMouseUp:
                let panned = didPan
                pressLocation = nil
                lastLocation = nil
                didPan = false
                return panned ? nil : event

            default:
                return event
            }
        }
    }
}
