import SwiftUI

/// Keep the Mac manager inside the current window, including in Split View.
struct MobileLibraryManager<AddItems: View>: View {
  @EnvironmentObject private var store: Store
  @Binding var presented: Bool
  @ViewBuilder let addItems: () -> AddItems
  @State private var editing: UUID?
  @State private var removing: Library?
  @State private var draft = ""
  @FocusState private var focused: Bool

  var body: some View {
    GeometryReader { bounds in
      let editingInShortWindow = editing != nil && bounds.size.height < 300
      VStack(spacing: 0) {
        if !editingInShortWindow {
          header
          Divider()
        }
        ScrollViewReader { proxy in
          ScrollView {
            VStack(spacing: 8) {
              ForEach(store.libraries) { library in
                row(library).id(library.id)
              }
            }.padding(16)
          }
          .onChange(of: bounds.size.height) { _, _ in
            if let editing { proxy.scrollTo(editing, anchor: .center) }
          }
        }
        .background(Color(uiColor: .secondarySystemGroupedBackground).opacity(0.5))
        if !editingInShortWindow {
          Divider()
          HStack {
            Text("\(store.libraries.count) \(store.libraries.count == 1 ? "library" : "libraries") registered")
              .font(.system(size: 11)).foregroundStyle(.secondary)
            Spacer()
            Button("Done") { presented = false }.frame(minWidth: 44, minHeight: 44)
              .disabled(editing != nil)
          }.padding(.horizontal, 20).padding(.vertical, 4)
        }
      }
      .frame(maxWidth: LibraryPanelLayout.width, maxHeight: LibraryPanelLayout.height)
      .background(Color(uiColor: .systemGroupedBackground), in: RoundedRectangle(cornerRadius: 14))
      .clipShape(RoundedRectangle(cornerRadius: 14))
      .shadow(color: .black.opacity(0.18), radius: 20, y: 8)
      .padding(8)
      .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
    .background(.black.opacity(0.3), ignoresSafeAreaEdges: .all)
    .accessibilityAddTraits(.isModal)
    .accessibilityAction(.escape) {
      if editing != nil { editing = nil } else { presented = false }
    }
    .alert("Remove library from list?", isPresented: Binding(
      get: { removing != nil }, set: { if !$0 { removing = nil } }
    ), presenting: removing) { item in
      Button("Remove from List", role: .destructive) {
        store.run { try store.removeFromList(item) }
      }
      Button("Cancel", role: .cancel) {}
    } message: { item in
      let next = store.fallbackForRemoval(of: item).map { "“\($0.displayName(in: store.libraries))” will open. " } ?? ""
      Text(next + "“\(item.displayName(in: store.libraries))” and all its files will stay on this device. Restore it from Add Library… at any time.")
    }
  }

  private var header: some View {
    HStack {
      VStack(alignment: .leading, spacing: 3) {
        HStack(spacing: 8) {
          Image(systemName: "books.vertical.fill").foregroundStyle(.tint)
          Text("Manage Libraries").bold().accessibilityAddTraits(.isHeader)
        }.font(.system(size: 16))
        Text("Give short aliases and choose your startup default library.")
          .font(.system(size: 11.5)).foregroundStyle(.secondary)
      }
      Spacer(minLength: 0)
      Menu {
        addItems()
        if !store.removedLibraries.isEmpty {
          Menu("Restore Library…", systemImage: "arrow.uturn.backward") {
            ForEach(store.removedLibraries) { item in
              Button(item.displayName(in: store.libraries + store.removedLibraries)) {
                store.restoreToList(item)
              }
            }
          }.menuOrder(.fixed)
        }
      } label: {
        Label("Add Library…", systemImage: "plus")
          .font(.system(size: 12, weight: .medium)).fixedSize().frame(minHeight: 32)
      }.buttonStyle(.borderedProminent).menuOrder(.fixed).disabled(editing != nil)
    }.padding(.horizontal, 20).padding(.vertical, 12)
  }

  private func row(_ item: Library) -> some View {
    let active = item.id == store.library.id
    let isDefault = item.id == store.defaultLibraryID
    return HStack(alignment: .top, spacing: 12) {
      Image(systemName: "house.fill")
        .font(.system(size: 16)).frame(width: 38, height: 38)
        .foregroundStyle(active ? Color.accentColor : .secondary)
        .background(active ? Color.accentColor.opacity(0.15) : Color.secondary.opacity(0.1),
                    in: RoundedRectangle(cornerRadius: 8))
        .padding(.top, 2)
      VStack(alignment: .leading, spacing: 4) {
        let badges = LibraryStatusBadges(active: active, isDefault: isDefault)
        if editing == item.id {
          LibraryAliasLayout {
            TextField("Library alias name", text: $draft)
              .font(.system(size: 14))
              .textFieldStyle(.roundedBorder).focused($focused)
              .onAppear { focused = true }
              .onSubmit { save(item) }
            HStack(spacing: LibraryPanelLayout.editorSpacing) {
              Button { save(item) } label: {
                Text("Save").frame(minWidth: 28, minHeight: 32)
              }.buttonStyle(.borderedProminent)
              Button { editing = nil } label: {
                Text("Cancel").frame(minWidth: 28, minHeight: 32)
              }.buttonStyle(.bordered)
            }.font(.system(size: 13)).fixedSize()
            badges
          }
        } else {
          let name = Text(item.displayName(in: store.libraries)).font(.system(size: 13, weight: .semibold))
          HStack(spacing: 8) {
            if item.alias != nil {
              let original = Text("(\(item.originalName))").font(.system(size: 11.5)).foregroundStyle(.secondary)
              ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) { name; original }.fixedSize()
                VStack(alignment: .leading, spacing: 4) { name; original }
                  .fixedSize(horizontal: false, vertical: true)
              }
            } else {
              name
            }
            Spacer(minLength: 0)
            badges
          }
        }
        Text("On this device").font(.system(size: 11)).foregroundStyle(.secondary)
        if editing != item.id {
          actions(item, active: active, isDefault: isDefault).disabled(editing != nil)
        }
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading).padding(12)
    .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 10))
    .overlay {
      RoundedRectangle(cornerRadius: 10).stroke(active ? Color.accentColor.opacity(0.4) : .clear, lineWidth: 1.5)
        .allowsHitTesting(false)
    }
  }

  private func actions(_ item: Library, active: Bool, isDefault: Bool) -> some View {
    // Keep the Mac action order and allow a second line before losing labels.
    let preferences = HStack(spacing: 8) {
      Button {
        draft = item.name
        editing = item.id
      } label: {
        Label("Rename Library", systemImage: "pencil").frame(minWidth: 28, minHeight: 32)
      }
      Button {
        store.setDefaultLibrary(isDefault ? nil : item.id)
      } label: {
        Label(isDefault ? "Use Last Opened" : "Set as Default", systemImage: isDefault ? "star.slash" : "star")
          .frame(minWidth: 28, minHeight: 32)
      }
    }.buttonStyle(.bordered).tint(.primary)
    let controls = HStack(spacing: 8) {
      if !active {
        Button {
          presented = false
          store.open(item)
        } label: {
          Label("Open Library", systemImage: "arrow.right.circle").frame(minHeight: 32)
        }.buttonStyle(.borderedProminent)
      }
      if store.canRemove(item) {
        Button(role: .destructive) { removing = item } label: {
          Label("Remove library from list", systemImage: "trash")
            .labelStyle(.iconOnly).frame(minWidth: 28, minHeight: 32)
        }.buttonStyle(.bordered).tint(.primary)
          .accessibilityValue(item.displayName(in: store.libraries))
      }
    }
    return ViewThatFits(in: .horizontal) {
      HStack(spacing: 8) {
        preferences
        controls
      }.fixedSize()
      HStack(spacing: 8) {
        preferences.labelStyle(.titleOnly)
        controls
      }.fixedSize()
      VStack(alignment: .leading, spacing: 6) {
        ViewThatFits(in: .horizontal) {
          preferences.fixedSize()
          preferences.labelStyle(.titleOnly)
        }
        controls
      }
    }.font(.system(size: 11))
  }

  private func save(_ item: Library) {
    store.renameLibrary(item, alias: draft)
    editing = nil
  }
}

/// Move the same focused field across widths. A second TextField in a
/// ViewThatFits fallback would get its own first responder and selection.
struct LibraryAliasLayout: Layout {
  struct Frames {
    let field, buttons, badges: CGRect
    var height: CGFloat { max(field.maxY, buttons.maxY, badges.maxY) }

    init(width: CGFloat, controls: CGSize, status: CGSize) {
      let gap = LibraryPanelLayout.editorSpacing
      let trailing = status.width > 0 ? status.width + 8 : 0
      let inline = LibraryPanelLayout.aliasWidth + gap + controls.width + trailing <= width
      let row = max(44, controls.height)
      field = CGRect(x: 0, y: 0, width: inline ? LibraryPanelLayout.aliasWidth : width, height: row)
      buttons = CGRect(x: inline ? field.maxX + gap : 0, y: inline ? 0 : row + gap,
                       width: controls.width, height: row)
      let wrap = !inline && controls.width + trailing > width
      badges = CGRect(x: width - status.width,
                      y: wrap ? buttons.maxY + gap : buttons.midY - status.height / 2,
                      width: status.width, height: status.height)
    }
  }

  private func frames(width: CGFloat, subviews: Subviews) -> Frames {
    Frames(width: width, controls: subviews[1].sizeThatFits(.unspecified),
           status: subviews[2].sizeThatFits(.unspecified))
  }

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    let width = proposal.width ?? LibraryPanelLayout.width
    return CGSize(width: width, height: frames(width: width, subviews: subviews).height)
  }

  func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
    let layout = frames(width: bounds.width, subviews: subviews)
    for (view, rect) in zip(subviews, [layout.field, layout.buttons, layout.badges]) {
      view.place(at: CGPoint(x: bounds.minX + rect.minX, y: bounds.minY + rect.midY),
                 anchor: .leading, proposal: ProposedViewSize(rect.size))
    }
  }
}

/// The shelf owns one card. Submenus replace its contents, even when the
/// sidebar moves to the navigation bar during rotation or window resizing.
struct ShelfLibraryMenu: View {
  enum Action {
    case backup, manage, importDocument, help, create, importFolder, snapshot, shareDatabase
    case exportFolder(includeOriginals: Bool)
    case open(Library), shareOriginal(URL)
  }

  private enum Page {
    case main, libraries, transfers, originals, export
  }

  @EnvironmentObject private var store: Store
  @Environment(\.colorScheme) private var scheme
  @Binding var presented: Bool
  let perform: (Action) -> Void
  @State private var page = Page.main
  @State private var originals: [URL] = []

  var body: some View {
    GeometryReader { bounds in
      let wide = bounds.size.width >= Shelf.sidebarThreshold
      let leading = wide ? ShelfMenuLayout.sidebarInset : 8
      let top: CGFloat = wide ? 8 : 44
      let bottom = wide ? ShelfMenuLayout.bottomInset : 8
      let available = max(0, bounds.size.height - top - bottom)
      ZStack(alignment: wide ? .bottomLeading : .topLeading) {
        // A full-window SwiftUI button can swallow the next quick tap on
        // a notebook cover after dismissal. Match the Mac tap surface.
        Color.black.opacity(0.001)
          .ignoresSafeArea()
          .onTapGesture { presented = false }
          .accessibilityLabel("Close library menu")
          .accessibilityAddTraits(.isButton)
          .accessibilityAction { presented = false }
        VStack(spacing: 2) {
          // Keep Back visible when scrolling a long history. In a very short
          // window scroll the header with the rows so it cannot hide them.
          let pinBack = page == .libraries && available >= 120
          if pinBack {
            back("Libraries")
            divider
          }
          let room = max(0, available - (pinBack ? 65 : 12))
          MenuScroll(availableHeight: pinBack ? min(room, ShelfMenuLayout.listHeight) : room,
                     identifier: "shelf.libraryMenu") {
            VStack(alignment: .leading, spacing: 2) {
              switch page {
              case .main: main
              case .libraries:
                if !pinBack {
                  back("Libraries")
                  divider
                }
                libraries
              case .transfers: transfers
              case .originals: packages
              case .export: exportOptions
              }
            }
          }
        }
        .padding(6)
        .id(page)
        .frame(width: min(ShelfMenuLayout.width, max(0, bounds.size.width - leading - 8)))
        .shelfMenuBackground(scheme == .dark ? Color(uiColor: .secondarySystemBackground) : Color(white: 0.92))
        .accessibilityAction(.escape) { presented = false }
        .padding(.leading, leading)
        .padding(.top, top)
        .padding(.bottom, bottom)
      }
      .buttonStyle(.plain)
    }
  }

  private func choose(_ action: Action) {
    presented = false
    perform(action)
  }

  private func row(_ title: String, _ icon: String, tint: Color = .primary, submenu: Bool = false,
                   action: @escaping () -> Void) -> some View {
    Button(action: action) {
      ShelfMenuLabel(title: title, icon: icon, tint: tint, submenu: submenu)
    }
  }

  private var divider: some View { Divider().padding(.vertical, 2) }

  @ViewBuilder private var main: some View {
    row(LibraryCommand.backup.rawValue, "folder.badge.gearshape", tint: .accentColor) { choose(.backup) }
    row("Libraries…", "books.vertical", submenu: true) { page = .libraries }
      .accessibilityHint(RecentLibraries.title)
    row(LibraryCommand.manage.rawValue, "gearshape") { choose(.manage) }
    if let target = store.defaultLibrary, target.id != store.library.id {
      row("Switch to Default Library", "house.fill", tint: .accentColor) { choose(.open(target)) }
    }
    divider
    row("Import Document…", "square.and.arrow.down") { choose(.importDocument) }
    row("Library Tools…", "wrench.and.screwdriver", submenu: true) {
      originals = store.library.originalPackages
      page = .transfers
    }
    divider
    row("Help & Feedback", "questionmark.circle", tint: .secondary) { choose(.help) }
  }

  private func back(_ title: String, to target: Page = .main) -> some View {
    Button { page = target } label: {
      HStack(spacing: 6) {
        Image(systemName: "chevron.left").font(.system(size: 11, weight: .semibold)).frame(width: 16)
        Text(verbatim: title).font(.system(size: 12.5, weight: .semibold))
        Spacer()
      }
      .padding(.horizontal, 10).frame(minHeight: 44).contentShape(Rectangle())
    }.accessibilityLabel("Back from " + title)
  }

  @ViewBuilder private var libraries: some View {
    let all = store.libraries
    let recent = store.recentLibraries
    let others = all.filter { item in !recent.contains { $0.id == item.id } }
    ForEach(recent) { library($0, in: all) }
    if !others.isEmpty {
      Text("Other Libraries").font(.caption).foregroundStyle(.secondary).padding(.horizontal, 10)
      ForEach(others) { library($0, in: all) }
    }
  }

  private func library(_ item: Library, in all: [Library]) -> some View {
    let current = item.id == store.library.id
    let name = item.displayName(in: all)
    return Button { choose(.open(item)) } label: {
      HStack(spacing: 8) {
        Image(systemName: item.id == all.first?.id ? "house.fill" : "externaldrive")
          .foregroundStyle(current ? .secondary : Color.accentColor).frame(width: 16)
        Text(verbatim: name).lineLimit(1).truncationMode(.middle)
        Spacer(minLength: 0)
        if item.id == store.defaultLibraryID {
          Image(systemName: "star.fill").font(.system(size: 8)).foregroundStyle(.blue)
        }
        if current { Image(systemName: "checkmark").font(.system(size: 10, weight: .semibold)) }
      }
      .foregroundStyle(current ? .secondary : .primary)
      .font(.system(size: 12, weight: current ? .regular : .medium))
      .padding(.horizontal, 10).frame(minHeight: 44).contentShape(Rectangle())
    }
    .accessibilityLabel(Text(verbatim: name))
    .accessibilityValue(item.id == store.defaultLibraryID ? "Default" : "")
    .disabled(current)
  }

  @ViewBuilder private var transfers: some View {
    back("Library Tools")
    divider
    row("New library", "plus") { choose(.create) }
    if let first = originals.first {
      row("Share original MarginNote file", "square.and.arrow.up", submenu: originals.count > 1) {
        if originals.count == 1 { choose(.shareOriginal(first)) } else { page = .originals }
      }
    }
    row("Import library folder", "folder") { choose(.importFolder) }
    row("Export library with files", "folder.badge.plus", submenu: !originals.isEmpty) {
      if originals.isEmpty { choose(.exportFolder(includeOriginals: false)) } else { page = .export }
    }
    row("Import SQLite snapshot", "square.and.arrow.down") { choose(.snapshot) }
    row("Share database snapshot", "square.and.arrow.up") { choose(.shareDatabase) }
  }

  @ViewBuilder private var exportOptions: some View {
    back("Export library with files", to: .transfers)
    divider
    row("Without original imports", "folder") { choose(.exportFolder(includeOriginals: false)) }
    row("Include original imports", "archivebox") { choose(.exportFolder(includeOriginals: true)) }
    Text("Both include your edits. Original MarginNote files can also contain deleted notes and private attachments.")
      .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
      .padding(.horizontal, 10).padding(.vertical, 6)
  }

  @ViewBuilder private var packages: some View {
    back("Share original MarginNote file", to: .transfers)
    divider
    ForEach(originals, id: \.self) { original in
      let parent = original.deletingLastPathComponent().lastPathComponent
      let date = parent == "Original" ? "First import" : String(parent.prefix(19)).replacingOccurrences(of: "T", with: " ") + " UTC"
      row(original.lastPathComponent + "\n" + date, "doc") { choose(.shareOriginal(original)) }
    }
  }
}
