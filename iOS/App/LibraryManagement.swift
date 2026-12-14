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
      .frame(maxWidth: 620, maxHeight: 460)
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
        if editing == item.id {
          TextField("Library alias name", text: $draft)
            .textFieldStyle(.roundedBorder).focused($focused)
            .onAppear { focused = true }
            .onSubmit { save(item) }
          HStack {
            Button("Save") { save(item) }.buttonStyle(.borderedProminent)
            Button("Cancel") { editing = nil }.buttonStyle(.bordered)
          }
        } else {
          HStack(spacing: 8) {
            Text(item.displayName(in: store.libraries)).font(.system(size: 13, weight: .semibold))
            Spacer(minLength: 0)
            if active { badge("ACTIVE", color: .green) }
            if isDefault { badge("DEFAULT", color: .blue) }
          }
          Text(item.alias == nil ? "On this device" : item.originalName)
            .font(.system(size: 11)).foregroundStyle(.secondary)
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

  private func badge(_ title: String, color: Color) -> some View {
    Text(title).font(.system(size: 9.5, weight: .bold)).foregroundStyle(.white)
      .padding(.horizontal, 6).padding(.vertical, 2).background(color, in: Capsule()).fixedSize()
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
