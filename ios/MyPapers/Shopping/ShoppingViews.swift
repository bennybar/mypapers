import PhotosUI
import QuickLook
import SwiftUI

/** The Shopping tab: the open lists, and a new one from a photo or typed. */
struct ShoppingView: View {
    @Environment(AppModel.self) private var app
    @State private var showScanner = false
    @State private var showPhotos = false

    var body: some View {
        let _ = app.shopping.version
        let lists = app.shopping.all()
        Group {
            if lists.isEmpty {
                ContentUnavailableView {
                    Label("No shopping lists", systemImage: "cart")
                } description: {
                    Text("Take a photo of a handwritten list, in Hebrew or English. It becomes a checklist sorted by supermarket area.")
                } actions: {
                    Button { ifReady { showScanner = true } } label: { Label("Take a Photo", systemImage: "camera") }.buttonStyle(.glassProminent)
                    Button { ifReady { showPhotos = true } } label: { Label("Choose a Photo", systemImage: "photo.on.rectangle") }.buttonStyle(.glass)
                    Button { app.typeShopping() } label: { Label("Type a List", systemImage: "keyboard") }.buttonStyle(.glass)
                }
                .frame(maxHeight: .infinity)
                .background(Color(.systemGroupedBackground))
            } else {
                List(lists) { l in
                    NavigationLink(value: Route.shopping(l.id)) { ShoppingRow(list: l) }
                        .swipeActions { Button("Delete", systemImage: "trash", role: .destructive) { app.deleteShopping(l.id) } }
                }
            }
        }
        .navigationTitle("Shopping")
        .toolbar {
            if !lists.isEmpty {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button { ifReady { showScanner = true } } label: { Label("Take a Photo", systemImage: "camera") }
                        Button { ifReady { showPhotos = true } } label: { Label("Choose a Photo", systemImage: "photo.on.rectangle") }
                        Button { app.typeShopping() } label: { Label("Type a List", systemImage: "keyboard") }
                    } label: { Label("New list", systemImage: "plus") }
                }
            }
        }
        .refreshable { await app.syncNow() }
        .shoppingPhoto(scanner: $showScanner, photos: $showPhotos) { app.newShopping(photo: $0) }
    }

    private func ifReady(_ go: () -> Void) { app.ifShoppingReady(go) }
}

/** A photo of a list, from the scanner or the photo library, as a file in the temp folder. */
private struct ShoppingPhoto: ViewModifier {
    @Environment(AppModel.self) private var app
    @Binding var scanner: Bool
    @Binding var photos: Bool
    let onPhoto: (URL) -> Void
    @State private var photo: PhotosPickerItem?

    func body(content: Content) -> some View {
        content
            .photosPicker(isPresented: $photos, selection: $photo, matching: .images)
            .onChange(of: photo) { _, item in
                guard let item else { return }
                photo = nil
                Task {
                    let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
                    guard let data = try? await item.loadTransferable(type: Data.self), (try? data.write(to: url)) != nil else { return app.toast("Couldn't read this photo") }
                    onPhoto(url)
                }
            }
            .fullScreenCover(isPresented: $scanner) {
                DocumentScanner { pdf in
                    scanner = false
                    if let pdf { onPhoto(pdf) }
                }
                .ignoresSafeArea()
            }
    }
}

private extension View {
    func shoppingPhoto(scanner: Binding<Bool>, photos: Binding<Bool>, onPhoto: @escaping (URL) -> Void) -> some View {
        modifier(ShoppingPhoto(scanner: scanner, photos: photos, onPhoto: onPhoto))
    }
}

private struct ShoppingRow: View {
    let list: ShoppingList

    var body: some View {
        let items = list.items
        VStack(alignment: .leading, spacing: 4) {
            Text(list.displayTitle).font(.headline)
            HStack(spacing: 6) {
                Text(Format.date(list.date) ?? "")
                Text("·")
                switch list.state {
                case .reading: Text("Reading…"); ProgressView().controlSize(.mini)
                case .asking: Text("Needs your answers").foregroundStyle(.tint)
                case .failed: Text("Couldn't read it").foregroundStyle(.red)
                case .ready: Text("\(items.filter { !$0.done }.count) of \(items.count) left")
                }
            }
            .font(.subheadline).foregroundStyle(.secondary)
        }
        .padding(.vertical, 4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .environment(\.layoutDirection, list.hebrew ? .rightToLeft : .leftToRight)
    }
}

/** One list: being read, the AI's questions, or the checklist. */
struct ShoppingListView: View {
    @Environment(AppModel.self) private var app
    let id: String

    var body: some View {
        let _ = app.shopping.version
        Group {
            if let l = app.shopping.live(id) {
                switch l.state {
                case .reading:
                    ContentUnavailableView {
                        ProgressView().controlSize(.large)
                    } description: {
                        Text("Reading your list…\nYou can leave this page. If something isn't clear, you'll be asked.")
                    } actions: {
                        Button("Stop") { app.jobs.cancel(AIJobs.shoppingKey(id)) }
                    }
                case .failed:
                    ContentUnavailableView {
                        Label("Couldn't make the list", systemImage: "exclamationmark.triangle")
                    } description: { Text(l.error ?? "") } actions: {
                        Button("Try Again") { app.jobs.readShopping(id, in: app.shopping) }.buttonStyle(.glassProminent)
                        Button("Delete", role: .destructive) { app.deleteShopping(id) }
                    }
                case .asking: ShoppingQuestions(list: l)
                case .ready: ShoppingChecklist(list: l)
                }
            } else {
                ContentUnavailableView("This list is done", systemImage: "checkmark.circle")
            }
        }
        .navigationTitle(app.shopping.live(id).map { $0.state == .ready ? $0.displayTitle : app.shopping.target($0) == nil ? "New list" : "Add to list" } ?? "")
        .navigationSubtitle(app.shopping.live(id).flatMap { Format.date($0.date) } ?? "")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/** The original photos, side by side; a tap opens one full screen. */
private struct ShoppingPhotos: View {
    let ids: [String]
    let height: CGFloat
    let onOpen: (String) -> Void
    @State private var images: [String: UIImage] = [:]

    var body: some View {
        Group {
            if ids.count == 1 {
                // Whole, however wide it is.
                photo(ids[0]).frame(maxWidth: .infinity, maxHeight: height, alignment: height > 100 ? .center : .leading)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) { ForEach(ids, id: \.self, content: photo) }.frame(height: height)
                }
            }
        }
        .task(id: ids) {
            let side = height * 4
            for id in ids where images[id] == nil {
                let url = PaperFiles.url(id)
                images[id] = await Task.detached {
                    (PaperFiles.sniffMimeType(url) == "application/pdf" ? AIInput.pdfPages(url, side: side, limit: 1).first : AIInput.decode(url, maxSide: side))
                        .map { UIImage(cgImage: $0) }
                }.value
            }
        }
    }

    private func photo(_ id: String) -> some View {
        Button { onOpen(id) } label: {
            if let image = images[id] {
                Image(uiImage: image).resizable().scaledToFit().clipShape(RoundedRectangle(cornerRadius: 10))
            } else {
                RoundedRectangle(cornerRadius: 10).fill(.quaternary).aspectRatio(0.75, contentMode: .fit)
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Original photo")
    }
}

/** What the AI wasn't sure about, one item at a time: a tap answers and brings the next; the last answer makes the list. */
private struct ShoppingQuestions: View {
    @Environment(AppModel.self) private var app
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let list: ShoppingList
    @State private var at = 0
    @State private var forward = true
    /** Answered, and shown so for a moment before the next one comes. */
    @State private var leaving = false
    @State private var typed = ""
    /** The piece of the photo each question is about; nil while they're being cut. */
    @State private var spots: [String: UIImage]?
    @State private var preview: URL?

    var body: some View {
        let unclear = list.items.filter { $0.question != nil }
        VStack(spacing: 0) {
            if unclear.indices.contains(at) {
                HStack(spacing: 12) {
                    Button(list.hebrew ? "הקודם" : "Previous", systemImage: "chevron.backward") { go(to: at - 1, unclear) }
                        .labelStyle(.iconOnly).disabled(at == 0 || leaving)
                    ProgressView(value: Double(at + 1), total: Double(unclear.count)).accessibilityHidden(true)
                    Text(list.hebrew ? "\(at + 1) מתוך \(unclear.count)" : "\(at + 1) of \(unclear.count)")
                        .font(.subheadline).monospacedDigit().foregroundStyle(.secondary)
                }
                .padding(.horizontal, 20).padding(.vertical, 12)
                card(unclear[at], unclear)
                    .id(unclear[at].id)
                    .transition(reduceMotion ? .opacity : .push(from: forward ? .trailing : .leading))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .clipped()
        .background(Color(.systemGroupedBackground))
        .environment(\.layoutDirection, list.hebrew ? .rightToLeft : .leftToRight)
        .sensoryFeedback(.selection, trigger: leaving) { _, now in now }
        .quickLookPreview($preview)
        .onAppear {
            // Back where it was left.
            let answers = app.shoppingAnswers[list.id] ?? [:]
            at = unclear.firstIndex { answers[$0.id] == nil } ?? max(0, unclear.count - 1)
        }
        .task {
            let url = PaperFiles.url(list.id)
            let wanted = unclear.compactMap { i in i.spot.map { (i.id, $0) } }
            spots = await Task.detached {
                let pages = wanted.isEmpty ? [] : AIInput.pages(url)
                return Dictionary(uniqueKeysWithValues: wanted.compactMap { id, cells in AIInput.crop(pages, cells: cells).map { (id, UIImage(cgImage: $0)) } })
            }.value
        }
    }

    private func card(_ item: ShopItem, _ unclear: [ShopItem]) -> some View {
        let answer = app.shoppingAnswers[list.id]?[item.id]
        let name = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        return ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Group {
                    if let spot = spots?[item.id] {
                        Button { preview = app.viewablePhoto(list.id) } label: {
                            Image(uiImage: spot).resizable().scaledToFit().clipShape(RoundedRectangle(cornerRadius: 16))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("This item on the photo")
                    } else if spots == nil {
                        ProgressView()
                    } else {
                        ShoppingPhotos(ids: [list.id], height: 220) { preview = app.viewablePhoto($0) }
                    }
                }
                .frame(maxWidth: .infinity).frame(height: 220)
                Text(item.question ?? "").font(.title2.bold()).padding(.vertical, 4)
                ForEach(item.choices, id: \.self) { c in
                    option([c.name, c.quantity ?? ""].filter { !$0.isEmpty }.joined(separator: " · "), sure: c.sure, chosen: answer == .choice(c)) { reply(.choice(c), item, unclear) }
                }
                HStack {
                    TextField(list.hebrew ? "משהו אחר…" : "Something else…", text: $typed)
                        // A text field ignores the list's direction: to the right by hand.
                        .multilineTextAlignment(list.hebrew ? .trailing : .leading)
                        .environment(\.layoutDirection, .leftToRight)
                        .submitLabel(.done)
                        .onSubmit { if !name.isEmpty { reply(.typed(name), item, unclear) } }
                    if !name.isEmpty {
                        Button(list.hebrew ? "אישור" : "Use this", systemImage: "checkmark.circle.fill") { reply(.typed(name), item, unclear) }
                            .labelStyle(.iconOnly).font(.title2)
                    }
                }
                .padding(.horizontal, 16).frame(minHeight: 56)
                .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
                option(list.hebrew ? "לא ברשימה" : "Leave it out", chosen: answer == .leaveOut) { reply(.leaveOut, item, unclear) }
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 20).padding(.bottom, 20)
        }
        .scrollDismissesKeyboard(.interactively)
        .disabled(leaving)
        .onAppear { if case .typed(let s)? = answer { typed = s } else { typed = "" } }
    }

    private func option(_ name: String, sure: Int? = nil, chosen: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                Text(name).font(.body.weight(.medium)).multilineTextAlignment(.leading)
                Spacer()
                if let sure { Text("\(sure)%").font(.subheadline).monospacedDigit().foregroundStyle(.secondary) }
                if chosen { Image(systemName: "checkmark").foregroundStyle(.tint) }
            }
            .padding(.horizontal, 16).padding(.vertical, 12).frame(minHeight: 56)
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
            .overlay { if chosen { RoundedRectangle(cornerRadius: 16).strokeBorder(.tint, lineWidth: 2) } }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(chosen ? .isSelected : [])
    }

    private func reply(_ answer: ShopAnswer, _ item: ShopItem, _ unclear: [ShopItem]) {
        app.shoppingAnswers[list.id, default: [:]][item.id] = answer
        leaving = true
        Task {
            try? await Task.sleep(for: .milliseconds(350))
            leaving = false
            if at + 1 < unclear.count { go(to: at + 1, unclear) } else { withAnimation { app.answerShopping(list.id) } }
        }
    }

    private func go(to index: Int, _ unclear: [ShopItem]) {
        guard unclear.indices.contains(index) else { return }
        forward = index > at
        // The card going away takes the new direction first.
        Task { withAnimation(.snappy) { at = index } }
    }
}

/** What's left, by supermarket area; ticked items go to Done at the bottom. With everything ticked the list goes. */
private struct ShoppingChecklist: View {
    @Environment(AppModel.self) private var app
    let list: ShoppingList
    @State private var showDone = false
    @State private var preview: URL?
    @State private var lastTicked: String?
    @State private var editing: ShopItem?
    @State private var showScanner = false
    @State private var showPhotos = false
    @AppStorage("shopping.skipDuplicates") private var skipDuplicates = true
    @State private var typed = ""
    @FocusState private var typing: Bool
    /** Typed just now: kept together under the field until they're sorted. */
    @State private var fresh: [String] = []
    @State private var sorting = false

    var body: some View {
        let items = list.items
        let done = items.filter(\.done)
        List {
            let photos = list.photos
            if !photos.isEmpty {
                Section {
                    ShoppingPhotos(ids: photos, height: 72) { preview = app.viewablePhoto($0) }
                        .listRowBackground(Color.clear)
                        .listRowInsets(EdgeInsets())
                }
            }
            Section {
                HStack {
                    TextField(list.hebrew ? "הוספת פריט…" : "Add item…", text: $typed)
                        // A text field ignores the list's direction: to the right by hand.
                        .multilineTextAlignment(list.hebrew ? .trailing : .leading)
                        .environment(\.layoutDirection, .leftToRight)
                        .focused($typing)
                        .submitLabel(.next)
                        .onSubmit(add)
                    if !typed.trimmingCharacters(in: .whitespaces).isEmpty {
                        Button(list.hebrew ? "הוספה" : "Add", systemImage: "plus.circle.fill", action: add).labelStyle(.iconOnly).font(.title2)
                    } else if typing {
                        Button(list.hebrew ? "סיום" : "Done") { typing = false }
                    }
                }
                .buttonStyle(.borderless)
                ForEach(items.filter { fresh.contains($0.id) && !$0.done }) { row($0) }
            } footer: {
                if sorting { Text(list.hebrew ? "ממיין לפי אזורים…" : "Sorting by area…") }
            }
            if list.allDone {
                Section {
                    HStack {
                        Label(list.hebrew ? "הכול נקנה" : "All done", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                        Spacer()
                        if let lastTicked {
                            Button(list.hebrew ? "ביטול" : "Undo") { tick(lastTicked, false) }.buttonStyle(.borderless)
                        }
                    }
                }
            }
            ForEach(app.shopping.additions(list.id)) { a in
                NavigationLink(value: Route.shopping(a.id)) {
                    switch a.state {
                    case .asking: Label("The new photo needs your answers", systemImage: "questionmark.circle")
                    case .failed: Label("Couldn't read the new photo", systemImage: "exclamationmark.triangle")
                    default: Label("Reading the new photo…", systemImage: "sparkles")
                    }
                }
                .swipeActions { Button("Delete", systemImage: "trash", role: .destructive) { app.deleteShopping(a.id) } }
                .environment(\.layoutDirection, .leftToRight)
            }
            ForEach(ShoppingList.areas(items.filter { !fresh.contains($0.id) }), id: \.area) { a in
                Section { ForEach(a.items) { row($0) } } header: {
                    HStack {
                        Text(a.area.name(hebrew: list.hebrew))
                        if a.area == .other, app.ai.config.isSet, !sorting {
                            Spacer()
                            Button(list.hebrew ? "מיון עם AI" : "Sort with AI", systemImage: "sparkles") { sort(a.items.map(\.id)) }.font(.subheadline)
                        }
                    }
                }
            }
            if !done.isEmpty {
                Section {
                    DisclosureGroup(isExpanded: $showDone) { ForEach(done) { row($0) } } label: {
                        Text(list.hebrew ? "נקנו (\(done.count))" : "Done (\(done.count))").foregroundStyle(.secondary)
                    }
                }
            }
        }
        .environment(\.layoutDirection, list.hebrew ? .rightToLeft : .leftToRight)
        .sensoryFeedback(.selection, trigger: done.count)
        .sheet(item: $editing) { item in ShopItemEditor(list: list, item: item).presentationDetents([.medium, .large]) }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Section("Add to this list") {
                        Button { app.ifShoppingReady { showScanner = true } } label: { Label("Take a Photo", systemImage: "camera") }
                        Button { app.ifShoppingReady { showPhotos = true } } label: { Label("Choose a Photo", systemImage: "photo.on.rectangle") }
                    }
                    Toggle("Skip Duplicates", isOn: $skipDuplicates)
                } label: { Label("Add to list", systemImage: "plus") }
            }
        }
        .quickLookPreview($preview)
        .shoppingPhoto(scanner: $showScanner, photos: $showPhotos) { app.newShopping(photo: $0, appendTo: list.id, skipDuplicates: skipDuplicates) }
        // Opened already finished, or the last item was just ticked: a moment to undo, then it's removed.
        .task(id: list.allDone && !typing) { if list.allDone, !typing { await app.finishShopping(list.id) } }
        .scrollDismissesKeyboard(.interactively)
        // Done typing (return only leaves the field for a moment): all of them sorted at once.
        .task(id: typing) {
            guard !typing, (try? await Task.sleep(for: .milliseconds(600))) != nil else { return }
            sort(fresh)
        }
        .onAppear { if list.items.isEmpty { typing = true } }
        .onDisappear { sort(fresh) }
    }

    private func add() {
        let name = typed.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return typing = false }
        withAnimation {
            if let id = app.shopping.addItem(list.id, name, skipDuplicates: skipDuplicates) { fresh.insert(id, at: 0) } else { app.toast("\(name) is already there") }
        }
        typed = ""
        typing = true
    }

    private func sort(_ ids: [String]) {
        guard !ids.isEmpty, !sorting else { return }
        sorting = true
        Task {
            if await app.jobs.sortShopping(list.id, items: ids, in: app.shopping)?.value == false { app.toast("Couldn't sort the items now") }
            withAnimation {
                fresh.removeAll(where: ids.contains)
                sorting = false
            }
            // Added while those were being sorted.
            if !typing { sort(fresh) }
        }
    }

    private func tick(_ item: String, _ done: Bool) {
        withAnimation {
            app.shopping.change(list.id, item) { $0.done = done }
            lastTicked = done ? item : nil
        }
    }

    private func row(_ i: ShopItem) -> some View {
        Button { tick(i.id, !i.done) } label: {
            HStack(spacing: 12) {
                Image(systemName: i.done ? "checkmark.circle.fill" : "circle").font(.title2).foregroundStyle(i.done ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                Text(i.name).strikethrough(i.done).foregroundStyle(i.done ? .secondary : .primary)
                // How sure the AI is of what it read, until it's confirmed or edited.
                if let sure = i.sure, !i.done {
                    Text("\(sure)%").font(.caption).monospacedDigit()
                        .foregroundStyle(sure < ShoppingReading.sureEnough ? AnyShapeStyle(.orange) : AnyShapeStyle(.tertiary))
                        .accessibilityLabel("\(sure) percent sure")
                }
                Spacer(minLength: 8)
                Text(i.quantity).foregroundStyle(.secondary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityValue(i.done ? "Done" : "Not done")
        .contextMenu {
            Button("Edit", systemImage: "pencil") { editing = i }
            Button("Delete", systemImage: "trash", role: .destructive) { app.shopping.removeItem(list.id, i.id) }
        }
        .swipeActions {
            Button("Delete", systemImage: "trash", role: .destructive) { app.shopping.removeItem(list.id, i.id) }
            Button("Edit", systemImage: "pencil") { editing = i }
        }
    }
}

/** An item's name, quantity and area. A new name is put in its area by the AI, unless the area was picked here. */
private struct ShopItemEditor: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    let list: ShoppingList
    let item: ShopItem
    @State private var name: String
    @State private var quantity: String
    @State private var area: ShopArea

    init(list: ShoppingList, item: ShopItem) {
        self.list = list
        self.item = item
        _name = State(initialValue: item.name)
        _quantity = State(initialValue: item.quantity)
        _area = State(initialValue: item.area)
    }

    var body: some View {
        NavigationStack {
            Form {
                LabeledContent("Item") { TextField("Item", text: $name).multilineTextAlignment(.trailing) }
                LabeledContent("Quantity") {
                    HStack(spacing: 12) {
                        TextField("None", text: $quantity).multilineTextAlignment(.trailing)
                        if let c = ShopCount(quantity) {
                            Stepper("Quantity", value: Binding(get: { c.count }, set: { n in
                                var new = c
                                new.count = n
                                quantity = new.text
                            }), in: 1...999)
                            .labelsHidden()
                        }
                    }
                }
                Picker("Area", selection: $area) {
                    ForEach(ShopArea.allCases, id: \.self) { Text($0.name(hebrew: list.hebrew)).tag($0) }
                }
            }
            .navigationTitle("Edit item")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { app.editShopping(list.id, item, name: name, quantity: quantity, area: area); dismiss() }
                        .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
    }
}

extension AppModel {
    /** A list's photo with the right extension, for the full-screen viewer (which goes by it). */
    func viewablePhoto(_ id: String) -> URL? {
        let file = PaperFiles.url(id)
        let ext = switch PaperFiles.sniffMimeType(file) {
        case "application/pdf": "pdf"
        case "image/png": "png"
        case "image/heic": "heic"
        case "image/webp": "webp"
        default: "jpg"
        }
        let url = Self.shareDir().appending(path: "Shopping list.\(ext)")
        return (try? FileManager.default.copyItem(at: file, to: url)) != nil ? url : nil
    }

    /** The AI makes the lists: without a key, to Settings first. */
    func ifShoppingReady(_ go: () -> Void) {
        if ai.config.isSet { go() } else { tab = .settings; toast("Add your AI key first") }
    }

    /** A list from [photo]; with [appendTo], its items go to that list. */
    func newShopping(photo: URL, appendTo: String? = nil, skipDuplicates: Bool = true) {
        defer { try? FileManager.default.removeItem(at: photo) }
        guard let l = try? shopping.add(photo: photo, appendTo: appendTo, skipDuplicates: skipDuplicates) else { return toast("Couldn't read this photo") }
        AIJobs.requestNotificationPermission()
        jobs.readShopping(l.id, in: shopping)
        shoppingPath = (appendTo.map { [.shopping($0)] } ?? []) + [.shopping(l.id)]
    }

    /** An empty list, ready to type into. */
    func typeShopping() { shoppingPath = [.shopping(shopping.addEmpty().id)] }

    /** A photo's items are in the list: its page gives way to the list's. */
    func shoppingAppended(_ from: String, _ to: String, _ added: Int, _ duplicates: Int) {
        if shoppingPath.contains(.shopping(from)) { shoppingPath = [.shopping(to)] }
        toast((added == 1 ? "Added 1 item" : "Added \(added) items") + (duplicates > 0 ? ", \(duplicates) already there" : ""))
    }

    func answerShopping(_ id: String) {
        let answers = shoppingAnswers.removeValue(forKey: id) ?? [:]
        let to = shopping.live(id).flatMap(shopping.target)?.id ?? id
        let typed = shopping.answer(id, answers)
        jobs.sortShopping(to, items: typed, in: shopping)
    }

    /** Saves what was changed in the editor. */
    func editShopping(_ id: String, _ item: ShopItem, name: String, quantity: String, area: ShopArea) {
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
        shopping.change(id, item.id) {
            $0.name = n
            $0.quantity = quantity.trimmingCharacters(in: .whitespacesAndNewlines)
            $0.area = area
            $0.sure = nil
        }
        if n != item.name, area == item.area { jobs.sortShopping(id, items: [item.id], in: shopping) }
    }

    func deleteShopping(_ id: String) {
        for a in shopping.additions(id) { deleteShopping(a.id) }
        jobs.cancel(AIJobs.shoppingKey(id))
        shopping.delete(id)
        if shoppingPath.last == .shopping(id) { shoppingPath.removeLast() }
    }

    /** Everything is ticked: removed after a few seconds, unless something was unticked (the caller's task is then cancelled). */
    func finishShopping(_ id: String) async {
        try? await Task.sleep(for: .seconds(4))
        guard !Task.isCancelled, shopping.live(id)?.allDone == true, shopping.additions(id).isEmpty else { return }
        deleteShopping(id)
        toast("Shopping list done")
    }

    /** Coming back to the app: finished and empty lists left open go; a reading that was cut off can be tried again. */
    func tidyShopping() {
        for l in shopping.rows() where !l.deleted {
            if l.allDone || (l.state == .ready && l.items.isEmpty), shopping.additions(l.id).isEmpty, shoppingPath.last != .shopping(l.id) { deleteShopping(l.id) }
            if l.state == .reading, !jobs.isRunning(AIJobs.shoppingKey(l.id)) { shopping.fail(l.id, "Reading was interrupted") }
        }
    }
}
