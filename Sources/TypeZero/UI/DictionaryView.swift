import SwiftUI
import AppKit

// MARK: - Personal Dictionary View (List-First + Modal Import & Quick Add)

struct DictionaryView: View {
    @ObservedObject var appState: AppState
    @ObservedObject var lexiconStore: PersonalLexiconStore

    @State private var searchFilter: String = ""
    @State private var selectedCategoryFilter: LexiconCategory? = nil
    @State private var hoveredID: UUID? = nil

    @State private var showAddSheet: Bool = false
    @State private var showImportSheet: Bool = false

    @State private var editingID: UUID? = nil
    @State private var editTerm: String = ""
    @State private var editAliases: String = ""
    @State private var editCategory: LexiconCategory = .person
    @State private var editPinnedCore: Bool = false
    @State private var editDomainSelection: SceneDomain? = nil

    @State private var isBatchMode: Bool = false
    @State private var selectedIDs: Set<UUID> = []

    private var filteredEntries: [LexiconEntry] {
        lexiconStore.entries.filter { entry in
            if let cat = selectedCategoryFilter, entry.category != cat {
                return false
            }
            let q = searchFilter.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !q.isEmpty else { return true }
            return entry.term.localizedCaseInsensitiveContains(q)
                || entry.phoneticKey.localizedCaseInsensitiveContains(q)
                || entry.aliases.contains(where: { $0.localizedCaseInsensitiveContains(q) })
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            headerBar
            filterToolbar
            if let recent = latestRecentAutoLearn {
                recentAutoLearnBanner(recent)
            }
            entriesTableCard
        }
        .onAppear {
            appState.flushAutoLearnBeforeSessionBoundary(closeSession: false)
        }
        .sheet(isPresented: $showAddSheet) {
            AddLexiconEntrySheet(
                onAdd: { term, aliases, category, isCore in
                    lexiconStore.upsert(
                        term: term,
                        aliases: aliases,
                        category: category,
                        weight: isCore ? 10 : 8
                    )
                    appState.statusBanner = L10n.f("dict.status.added", term)
                    showAddSheet = false
                },
                onCancel: { showAddSheet = false }
            )
            .preferredColorScheme(appState.llmConfig.appearance.colorScheme)
        }
        .sheet(isPresented: $showImportSheet) {
            SmartCorpusImportSheet(
                appState: appState,
                lexiconStore: lexiconStore,
                onDismiss: { showImportSheet = false }
            )
            .preferredColorScheme(appState.llmConfig.appearance.colorScheme)
        }
    }

    // MARK: Header Bar (Search + Import + Add Term)

    private var headerBar: some View {
        HStack(spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(L10n.t("sidebar.dictionary"))
                    .font(TZFont.title(24))
                    .foregroundStyle(TZTheme.inkPrimary)
                Text("\(lexiconStore.entries.count)")
                    .font(TZFont.mono(12, weight: .semibold))
                    .foregroundStyle(TZTheme.inkMuted)
            }

            Spacer()

            HStack(spacing: 7) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 12))
                    .foregroundStyle(TZTheme.inkMuted)
                TextField(L10n.t("dict.searchPlaceholder"), text: $searchFilter)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12.5))
                    .foregroundStyle(TZTheme.inkPrimary)
                if !searchFilter.isEmpty {
                    Button { searchFilter = "" } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 12))
                            .foregroundStyle(TZTheme.inkMuted)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .frame(width: 215)
            .background(TZTheme.recessedWell)
            .clipShape(RoundedRectangle(cornerRadius: 9.5, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 9.5, style: .continuous).strokeBorder(TZTheme.hairline, lineWidth: 1))

            Button {
                showImportSheet = true
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "sparkles")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(TZTheme.accent)
                    Text(L10n.t("dict.action.smartImport"))
                }
            }
            .buttonStyle(TZSecondaryButtonStyle(compact: true, capsule: true))

            Button {
                showAddSheet = true
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "plus")
                        .font(.system(size: 11, weight: .bold))
                    Text(L10n.t("dict.action.addTerm"))
                }
            }
            .buttonStyle(TZPrimaryButtonStyle(compact: true, capsule: true))
        }
    }

    // MARK: Category Filter Pills & Batch Action

    private var filterToolbar: some View {
        let categoryCounts = Dictionary(grouping: lexiconStore.entries, by: \.category).mapValues(\.count)
        return HStack(spacing: 7) {
            categoryPill(title: L10n.t("dict.filter.all"), count: lexiconStore.entries.count, active: selectedCategoryFilter == nil) {
                selectedCategoryFilter = nil
            }

            ForEach(LexiconCategory.allCases) { cat in
                let cnt = categoryCounts[cat] ?? 0
                if cnt > 0 || selectedCategoryFilter == cat {
                    categoryPill(title: shortCategoryName(cat), count: cnt, active: selectedCategoryFilter == cat) {
                        selectedCategoryFilter = (selectedCategoryFilter == cat) ? nil : cat
                    }
                }
            }

            Spacer()

            if isBatchMode && !selectedIDs.isEmpty {
                Button {
                    let count = selectedIDs.count
                    lexiconStore.removeBatch(ids: selectedIDs)
                    selectedIDs.removeAll()
                    appState.statusBanner = L10n.f("dict.status.deletedBatch", count)
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "trash.fill").font(.system(size: 10.5))
                        Text(L10n.f("dict.action.deleteCount", selectedIDs.count))
                    }
                }
                .buttonStyle(TZSecondaryButtonStyle(compact: true, destructive: true, capsule: true))
            }

            Button(isBatchMode ? L10n.t("common.done") : L10n.t("dict.action.batchManage")) {
                isBatchMode.toggle()
                if !isBatchMode { selectedIDs.removeAll() }
            }
            .buttonStyle(TZSecondaryButtonStyle(compact: true, capsule: true))
        }
    }

    private func categoryPill(title: String, count: Int, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 4.5) {
                Text(title)
                    .font(.system(size: 11.5, weight: active ? .semibold : .medium))
                Text("\(count)")
                    .font(TZFont.mono(10, weight: .semibold))
                    .opacity(active ? 0.85 : 0.65)
            }
            .foregroundStyle(active ? Color.white : TZTheme.inkSecondary)
            .padding(.horizontal, 10.5)
            .padding(.vertical, 5)
            .background(
                Capsule()
                    .fill(active ? TZTheme.accent : TZTheme.cardBg)
            )
            .overlay(
                Capsule()
                    .strokeBorder(active ? Color.clear : TZTheme.hairline, lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
    }

    private var latestRecentAutoLearn: AutoLearnFeedback? {
        guard let first = lexiconStore.recentAutoLearned.first,
              Date().timeIntervalSince(first.learnedAt) <= 300 else {
            return nil
        }
        return first
    }

    private func recentAutoLearnBanner(_ item: AutoLearnFeedback) -> some View {
        HStack(spacing: 9) {
            Image(systemName: "sparkles")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(TZTheme.emerald)

            Text(L10n.f("dict.autolearn.banner", item.wrong, item.corrected))
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(TZTheme.inkPrimary)
                .lineLimit(1)

            Spacer()

            Button(L10n.t("dict.autolearn.undo")) {
                withAnimation(.easeOut(duration: 0.16)) {
                    lexiconStore.undoAutoLearned(item)
                    appState.statusBanner = L10n.f("dict.autolearn.undone", item.corrected)
                }
            }
            .buttonStyle(TZSecondaryButtonStyle(compact: true, capsule: true))

            Button {
                withAnimation(.easeOut(duration: 0.14)) {
                    lexiconStore.dismissAutoLearnBanner(item.id)
                }
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(TZTheme.inkMuted)
                    .frame(width: 20, height: 20)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 13)
        .padding(.vertical, 8)
        .background(TZTheme.emeraldSoft.opacity(0.62))
        .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(TZTheme.emerald.opacity(0.28), lineWidth: 1)
        )
        .transition(.move(edge: .top).combined(with: .opacity))
    }

    // MARK: Entries List Card

    private var entriesTableCard: some View {
        TZGroupedSection(title: L10n.t("dict.table.title")) {
            Text(L10n.t("dict.table.localOnly"))
                .font(TZFont.mono(10.5))
                .foregroundStyle(TZTheme.inkMuted)
        } content: {
            let entries = filteredEntries
            if entries.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "book.closed")
                        .font(.system(size: 20))
                        .foregroundStyle(TZTheme.inkMuted)
                    Text(searchFilter.isEmpty ? L10n.t("dict.empty.title") : L10n.t("dict.empty.noMatch"))
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(TZTheme.inkPrimary)
                    Text(L10n.t("dict.empty.subtitle"))
                        .font(.system(size: 12))
                        .foregroundStyle(TZTheme.inkSecondary)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 38)
            } else {
                let lastIdx = entries.count - 1
                LazyVStack(spacing: 0) {
                    ForEach(Array(entries.enumerated()), id: \.element.id) { idx, item in
                        if editingID == item.id {
                            inlineEditorRow(item)
                        } else {
                            displayRow(item)
                        }
                        if idx < lastIdx {
                            TZHairline(leadingInset: 16)
                        }
                    }
                }
            }
        }
    }

    private func displayRow(_ item: LexiconEntry) -> some View {
        let isHovered = (hoveredID == item.id)
        let isJustLearned = lexiconStore.isRecentlyAutoLearned(item.id)

        return HStack(spacing: 10) {
            if isBatchMode {
                Image(systemName: selectedIDs.contains(item.id) ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 15))
                    .foregroundStyle(selectedIDs.contains(item.id) ? TZTheme.accent : TZTheme.inkMuted)
            }

            Text(item.term)
                .font(.system(size: 13.5, weight: .semibold))
                .foregroundStyle(TZTheme.inkPrimary)

            if isJustLearned {
                Text(L10n.t("dict.badge.justLearned"))
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(TZTheme.emerald)
                    .padding(.horizontal, 6.5)
                    .padding(.vertical, 2)
                    .background(TZTheme.emeraldSoft)
                    .clipShape(Capsule())
            }

            if item.weight >= 9 {
                Text(L10n.t("dict.badge.core"))
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(TZTheme.amber)
                    .padding(.horizontal, 6.5)
                    .padding(.vertical, 2)
                    .background(TZTheme.amberSoft)
                    .clipShape(Capsule())
            }

            Text(item.phoneticKey)
                .font(TZFont.mono(10.5))
                .foregroundStyle(TZTheme.inkMuted)
                .lineLimit(1)

            if !item.aliases.isEmpty {
                HStack(spacing: 4) {
                    ForEach(item.aliases.prefix(4), id: \.self) { al in
                        Text(al)
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(TZTheme.accent)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(TZTheme.accentSoft)
                            .clipShape(RoundedRectangle(cornerRadius: 5.5, style: .continuous))
                    }
                    if item.aliases.count > 4 {
                        Text("+\(item.aliases.count - 4)")
                            .font(TZFont.mono(10))
                            .foregroundStyle(TZTheme.inkMuted)
                    }
                }
            }

            Spacer()

            if item.missRescueCount > 0 {
                Text(L10n.f("dict.badge.rescued", item.missRescueCount))
                    .font(TZFont.mono(9.5, weight: .semibold))
                    .foregroundStyle(TZTheme.emerald)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(TZTheme.emeraldSoft)
                    .clipShape(Capsule())
            }

            if let primaryDomain = item.domains.first {
                Text(primaryDomain.shortLabel)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(TZTheme.accent)
                    .padding(.horizontal, 6.5)
                    .padding(.vertical, 2)
                    .background(TZTheme.accentSoft)
                    .clipShape(Capsule())
            }

            Text(shortCategoryName(item.category))
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(TZTheme.inkSecondary)
                .padding(.horizontal, 7.5)
                .padding(.vertical, 2.5)
                .background(TZTheme.recessedWell)
                .clipShape(Capsule())

            if isHovered && !isBatchMode {
                HStack(spacing: 4) {
                    Button { beginInlineEdit(item) } label: {
                        Image(systemName: "pencil")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(TZTheme.inkSecondary)
                            .frame(width: 24, height: 24)
                            .background(TZTheme.cardElevated)
                            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(TZTheme.hairline, lineWidth: 0.8))
                    }
                    .buttonStyle(.plain)

                    Button { lexiconStore.remove(id: item.id) } label: {
                        Image(systemName: "trash")
                            .font(.system(size: 11))
                            .foregroundStyle(TZTheme.crimson)
                            .frame(width: 24, height: 24)
                            .background(TZTheme.crimsonSoft.opacity(0.65))
                            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }
                .transition(.opacity)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10.5)
        .background(isHovered ? TZTheme.hoverFill : (isJustLearned ? TZTheme.emeraldSoft.opacity(0.32) : Color.clear))
        .contentShape(Rectangle())
        .onHover { inside in
            withAnimation(.easeOut(duration: 0.10)) {
                hoveredID = inside ? item.id : (hoveredID == item.id ? nil : hoveredID)
            }
        }
        .onTapGesture {
            if isBatchMode {
                if selectedIDs.contains(item.id) { selectedIDs.remove(item.id) }
                else { selectedIDs.insert(item.id) }
            } else {
                beginInlineEdit(item)
            }
        }
    }

    private func inlineEditorRow(_ item: LexiconEntry) -> some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack {
                Text(L10n.t("dict.edit.title"))
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(TZTheme.accent)
                Spacer()
                Toggle(L10n.t("dict.edit.pinCore"), isOn: $editPinnedCore)
                    .toggleStyle(.checkbox)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(TZTheme.inkPrimary)
            }

            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(L10n.t("dict.field.term")).font(.system(size: 11)).foregroundStyle(TZTheme.inkSecondary)
                    TextField(L10n.t("dict.field.term"), text: $editTerm)
                        .tzRecessedInput(compact: true)
                        .onSubmit { commitInlineEdit(item.id) }
                }
                .frame(width: 180)

                VStack(alignment: .leading, spacing: 4) {
                    Text(L10n.t("dict.field.aliases")).font(.system(size: 11)).foregroundStyle(TZTheme.inkSecondary)
                    TextField(L10n.t("dict.field.aliasesPlaceholder"), text: $editAliases)
                        .tzRecessedInput(compact: true)
                        .onSubmit { commitInlineEdit(item.id) }
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text(L10n.t("dict.field.category")).font(.system(size: 11)).foregroundStyle(TZTheme.inkSecondary)
                    Picker("", selection: $editCategory) {
                        ForEach(LexiconCategory.allCases) { cat in
                            Text(cat.localizedTitle).tag(cat)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 112)
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text(L10n.t("dict.field.scene")).font(.system(size: 11)).foregroundStyle(TZTheme.inkSecondary)
                    Picker("", selection: $editDomainSelection) {
                        Text(L10n.t("dict.scene.global")).tag(Optional<SceneDomain>.none)
                        ForEach(SceneDomain.styleOverridableDomains) { dom in
                            Text(dom.shortLabel).tag(Optional(dom))
                        }
                    }
                    .labelsHidden()
                    .frame(width: 96)
                }
            }

            HStack(spacing: 8) {
                Button {
                    editingID = nil
                    lexiconStore.remove(id: item.id)
                } label: {
                    Label(L10n.t("common.delete"), systemImage: "trash")
                }
                .buttonStyle(TZSecondaryButtonStyle(compact: true, destructive: true))

                Spacer()

                Button(L10n.t("common.cancel")) { editingID = nil }
                    .buttonStyle(TZSecondaryButtonStyle(compact: true))

                Button(L10n.t("common.save")) { commitInlineEdit(item.id) }
                    .buttonStyle(TZPrimaryButtonStyle(compact: true, capsule: false))
            }
        }
        .padding(14)
        .background(TZTheme.accentSoft.opacity(0.45))
    }

    // MARK: Actions

    private func beginInlineEdit(_ item: LexiconEntry) {
        editingID = item.id
        editTerm = item.term
        editAliases = item.aliases.joined(separator: "，")
        editCategory = item.category
        editPinnedCore = item.weight >= 9
        editDomainSelection = item.domains.first
    }

    private func commitInlineEdit(_ id: UUID) {
        let parsedAliases = editAliases
            .components(separatedBy: CharacterSet(charactersIn: ",，/、;；"))
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        lexiconStore.updateEntry(
            id: id,
            newTerm: editTerm,
            newAliases: parsedAliases,
            newCategory: editCategory,
            newWeight: editPinnedCore ? 10 : 7
        )
        let targetDomains: [SceneDomain] = editDomainSelection.map { [$0] } ?? []
        lexiconStore.updateEntryDomains(id: id, domains: targetDomains)
        appState.statusBanner = L10n.f("dict.status.updated", editTerm)
        editingID = nil
    }

    private func shortCategoryName(_ cat: LexiconCategory) -> String {
        cat.localizedTitle
    }
}

// MARK: - Add Single Lexicon Entry Modal Sheet

private struct AddLexiconEntrySheet: View {
    let onAdd: (String, [String], LexiconCategory, Bool) -> Void
    let onCancel: () -> Void

    @State private var term: String = ""
    @State private var aliases: String = ""
    @State private var category: LexiconCategory = .project
    @State private var isCore: Bool = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(L10n.t("dict.action.addTerm"))
                    .font(.system(size: 16, weight: .bold))
                    .foregroundStyle(TZTheme.inkPrimary)
                Spacer()
                Button(action: onCancel) {
                    Image(systemName: "xmark")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(TZTheme.inkMuted)
                }
                .buttonStyle(.plain)
            }

            VStack(alignment: .leading, spacing: 5) {
                Text(L10n.t("dict.add.termLabel"))
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(TZTheme.inkSecondary)
                TextField(L10n.t("dict.add.termPlaceholder"), text: $term)
                    .tzRecessedInput()
            }

            VStack(alignment: .leading, spacing: 5) {
                Text(L10n.t("dict.add.aliasLabel"))
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(TZTheme.inkSecondary)
                TextField(L10n.t("dict.add.aliasPlaceholder"), text: $aliases)
                    .tzRecessedInput()
            }

            HStack {
                Picker(L10n.t("dict.field.category"), selection: $category) {
                    ForEach(LexiconCategory.allCases) { cat in
                        Text(cat.localizedTitle).tag(cat)
                    }
                }
                .frame(width: 170)

                Spacer()

                Toggle(L10n.t("dict.add.pinCore"), isOn: $isCore)
                    .toggleStyle(.checkbox)
                    .font(.system(size: 12))
            }

            HStack {
                Spacer()
                Button(L10n.t("common.cancel"), action: onCancel)
                    .buttonStyle(TZSecondaryButtonStyle(compact: true))
                Button(L10n.t("dict.add.submit")) {
                    let cleanTerm = term.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !cleanTerm.isEmpty else { return }
                    let parsed = aliases
                        .components(separatedBy: CharacterSet(charactersIn: ",，/、;；"))
                        .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                        .filter { !$0.isEmpty }
                    onAdd(cleanTerm, parsed, category, isCore)
                }
                .buttonStyle(TZPrimaryButtonStyle(compact: true, capsule: false))
                .disabled(term.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .padding(.top, 4)
        }
        .padding(22)
        .frame(width: 410)
        .background(TZTheme.canvasBg)
    }
}

// MARK: - Smart Corpus Import Modal Sheet

private struct SmartCorpusImportSheet: View {
    @ObservedObject var appState: AppState
    @ObservedObject var lexiconStore: PersonalLexiconStore
    let onDismiss: () -> Void

    @State private var rawCorpusInput: String = ""
    @State private var targetCategory: LexiconCategory = .project
    @State private var isDistilling: Bool = false

    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(L10n.t("dict.import.title"))
                        .font(.system(size: 16, weight: .bold))
                        .foregroundStyle(TZTheme.inkPrimary)
                    Text(L10n.t("dict.import.subtitle"))
                        .font(.system(size: 12))
                        .foregroundStyle(TZTheme.inkSecondary)
                }
                Spacer()
                Button(action: onDismiss) {
                    Image(systemName: "xmark")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(TZTheme.inkMuted)
                }
                .buttonStyle(.plain)
            }

            HStack(spacing: 8) {
                Button {
                    let panel = NSOpenPanel()
                    panel.canChooseDirectories = true
                    panel.canChooseFiles = false
                    panel.allowsMultipleSelection = false
                    panel.prompt = L10n.t("dict.import.folderPrompt")
                    if panel.runModal() == .OK, let dir = panel.url {
                        let added = lexiconStore.importFromMarkdownFolder(dir, maxEntries: 120)
                        appState.statusBanner = L10n.f("dict.import.folderDone", added)
                        onDismiss()
                    }
                } label: {
                    Label(L10n.t("dict.import.scanFolder"), systemImage: "folder.badge.plus")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(TZSecondaryButtonStyle(compact: true))

                Button {
                    let added = lexiconStore.importFromLocalBrowserHistory(maxEntries: 60)
                    appState.statusBanner = L10n.f("dict.import.browserDone", added)
                    onDismiss()
                } label: {
                    Label(L10n.t("dict.import.browserHistory"), systemImage: "safari")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(TZSecondaryButtonStyle(compact: true))
            }

            TZMultilineTextEditor(
                text: $rawCorpusInput,
                placeholder: L10n.t("dict.import.placeholder"),
                fontSize: 13,
                lineSpacing: 3,
                textInset: NSSize(width: 6, height: 9)
            )
            .frame(height: 130)
            .background(TZTheme.recessedWell)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(TZTheme.hairline, lineWidth: 1))

            HStack(spacing: 8) {
                Picker("", selection: $targetCategory) {
                    ForEach(LexiconCategory.allCases) { cat in
                        Text(cat.localizedTitle).tag(cat)
                    }
                }
                .labelsHidden()
                .frame(width: 112)

                Spacer()

                Button(L10n.t("dict.import.byLine")) {
                    let lines = rawCorpusInput
                        .components(separatedBy: CharacterSet(charactersIn: "\n,，、;；"))
                        .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                        .filter { $0.count >= 2 }
                        .map { (term: $0, aliases: [String](), category: targetCategory) }
                    let count = lexiconStore.bulkUpsert(lines)
                    appState.statusBanner = L10n.f("dict.import.bulkDone", count)
                    onDismiss()
                }
                .buttonStyle(TZSecondaryButtonStyle(compact: true))
                .disabled(rawCorpusInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                Button(isDistilling ? L10n.t("dict.import.distilling") : L10n.t("dict.import.aiDistill")) {
                    guard !rawCorpusInput.isEmpty, !isDistilling else { return }
                    isDistilling = true
                    let text = rawCorpusInput
                    Task {
                        await appState.distillPastedCorpus(text)
                        isDistilling = false
                        onDismiss()
                    }
                }
                .buttonStyle(TZAccentButtonStyle(compact: true, capsule: false))
                .disabled(isDistilling || rawCorpusInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(22)
        .frame(width: 480)
        .background(TZTheme.canvasBg)
    }
}
