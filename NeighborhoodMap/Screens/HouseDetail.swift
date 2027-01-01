import PhotosUI
import SwiftUI
import UIKit

/// Everything about one house. Stays live: the other phone's edits appear while it is open.
struct HouseDetail: View {
    @Environment(MapStore.self) private var store
    let id: String
    let move: () -> Void

    var body: some View {
        if let house = store.house(id) {
            HousePage(house: house, move: move)
        } else {
            ContentUnavailableView("This house was removed", systemImage: "house")
        }
    }
}

struct HousePage: View {
    @Environment(MapStore.self) private var store
    @Environment(Companion.self) private var companion
    @Environment(\.dismiss) private var dismiss
    let house: House
    let move: () -> Void

    @State private var newName = ""
    @State private var newKind = Kind.adult
    @State private var newStory = ""
    @State private var storySaved = false
    @State private var addressSaved = false
    @State private var picks: [PhotosPickerItem] = []
    @State private var loadingPhotos = false
    @State private var viewing: Photo?
    @State private var askDelete = false
    @State private var today = Date()
    @FocusState private var namingSomeone: Bool

    private var storyReady: Bool { !newStory.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var body: some View {
        NavigationStack {
            List {
                people
                stories
                photos
                about
            }
            .navigationTitle(house.displayName)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .fullScreenCover(item: $viewing) { photo in
                PhotoViewer(photo: photo) { store.remove(photo.id) }
            }
        }
        .onDisappear(perform: saveStory)
        .followsToday($today)
        .alert(Town.name, isPresented: Binding(
            get: { companion.notice != nil },
            set: { if !$0 { companion.notice = nil } }
        )) {
            Button("OK") {}
        } message: {
            Text(companion.notice ?? "")
        }
    }

    private var people: some View {
        Section("Who lives here") {
            ForEach(house.people) { person in
                NavigationLink {
                    PersonEditor(id: person.id)
                } label: {
                    PersonRow(person: person, today: today)
                }
            }
            .onDelete { offsets in
                for id in offsets.map({ house.people[$0].id }) { store.remove(id) }
            }
            HStack {
                TextField("Add a name", text: $newName)
                    .textInputAutocapitalization(.words)
                    .autocorrectionDisabled()
                    .submitLabel(.done)
                    .focused($namingSomeone)
                    .onSubmit(addPeople)
                Picker("Kind", selection: $newKind) {
                    ForEach(Kind.allCases) { Text($0.title).tag($0) }
                }
                .labelsHidden()
                Button(action: addPeople) { Image(systemName: "plus.circle.fill").font(.title2) }
                    .buttonStyle(.borderless)
                    .disabled(Names.split(newName).isEmpty)
                    .accessibilityLabel("Add")
            }
            Button {
                ContactChooser.shared.show { id, entry in companion.add(id, entry, to: house.id) }
            } label: {
                Label("Add from Contacts", systemImage: "person.crop.circle.badge.plus")
            }
        }
    }

    private var stories: some View {
        Section("Stories") {
            VStack(alignment: .leading, spacing: 8) {
                TextField("What did they tell you? What happened?", text: $newStory, axis: .vertical)
                    .lineLimit(2...10)
                SaveButton(saved: storySaved, title: "Save story", enabled: storyReady) {
                    saveStory()
                    guard store.saveNow() else { return }
                    storySaved = true
                    Task {
                        try? await Task.sleep(nanoseconds: SaveButton.pause)
                        storySaved = false
                    }
                }
            }
            .padding(.vertical, 4)
            ForEach(house.stories) { story in
                NavigationLink {
                    StoryEditor(id: story.id)
                } label: {
                    StoryRow(story: story)
                }
            }
            .onDelete { offsets in
                for id in offsets.map({ house.stories[$0].id }) { store.remove(id) }
            }
        }
    }

    private var photos: some View {
        Section("Photos") {
            if !house.photos.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 10) {
                        ForEach(house.photos) { photo in
                            Button { viewing = photo } label: { Thumbnail(photo: photo) }
                                .buttonStyle(.plain)
                        }
                    }
                }
            }
            PhotosPicker(selection: $picks, maxSelectionCount: 10, matching: .images) {
                Label(loadingPhotos ? "Adding photos…" : "Add photos", systemImage: "photo.badge.plus")
            }
            .disabled(loadingPhotos)
            .onChange(of: picks) { _, items in
                guard !items.isEmpty else { return }
                Task { await add(items) }
            }
        }
    }

    private var about: some View {
        Section("House") {
            HStack {
                TextField("Address", text: store.box(house.id, .address))
                    .submitLabel(.done)
                    .onSubmit { addressSaved = store.saveNow() }
                    .onChange(of: house.address) { _, _ in addressSaved = false }
                if addressSaved {
                    Label("Saved", systemImage: "checkmark.circle.fill").foregroundStyle(Paint.link)
                }
            }
            HStack {
                ForEach(Paint.choices.indices, id: \.self) { index in
                    colorButton(index)
                }
            }
            Button("Move on the map", action: move)
            Button("Delete house", role: .destructive) { askDelete = true }
                .confirmationDialog("Delete \(house.displayName)?", isPresented: $askDelete, titleVisibility: .visible) {
                    Button("Delete house", role: .destructive) {
                        newStory = ""
                        dismiss()
                        store.remove(house.id)
                    }
                } message: {
                    Text("Its people, stories and photos go too, on both phones.")
                }
        }
    }

    private func colorButton(_ index: Int) -> some View {
        let chosen = house.color == index
        return Button {
            store.set(house.id, .color, .number(Double(index)))
        } label: {
            Circle()
                .fill(Paint.choices[index].color)
                .frame(width: 30, height: 30)
                .overlay {
                    if chosen { Image(systemName: "checkmark").bold().foregroundStyle(.white) }
                }
                .frame(maxWidth: .infinity, minHeight: 44)
        }
        .buttonStyle(.borderless)
        .accessibilityLabel(Paint.choices[index].name)
        .accessibilityAddTraits(chosen ? .isSelected : [])
    }

    private func saveStory() {
        store.addStory(newStory, to: house.id)
        newStory = ""
    }

    private func addPeople() {
        guard !Names.split(newName).isEmpty else { return }
        store.addPeople(newName, kind: newKind, to: house.id)
        newName = ""
        namingSomeone = true
    }

    private func add(_ items: [PhotosPickerItem]) async {
        loadingPhotos = true
        var failed = 0
        for item in items {
            if let data = try? await item.loadTransferable(type: Data.self),
               let image = Pictures.shrink(data, to: 1800, quality: 0.8),
               let thumbnail = Pictures.shrink(data, to: 300, quality: 0.7) {
                store.addPhoto(image, thumbnail: thumbnail, to: house.id)
            } else {
                failed += 1
            }
        }
        if failed > 0 { store.notice = "\(failed) of \(items.count) photos could not be added." }
        picks = []
        loadingPhotos = false
    }
}

struct PersonRow: View {
    let person: Person
    let today: Date

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: person.kind.symbol).foregroundStyle(.secondary).frame(width: 26)
            VStack(alignment: .leading, spacing: 2) {
                Text(person.name)
                if !details.isEmpty {
                    Text(details).font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
                }
            }
            Spacer()
            if let number = Phone.dialable(person.phone), let url = URL(string: "sms:\(number)") {
                Link(destination: url) { Image(systemName: "message.fill").frame(width: 44, height: 36) }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("Text \(person.name)")
            }
        }
    }

    private var details: String {
        var parts: [String] = []
        if let age = person.birthday?.age(on: today) {
            parts.append(age)
        } else if let birthday = person.birthday, birthday.date != nil {
            parts.append("Birthday " + birthday.pickerDate().formatted(.dateTime.month(.abbreviated).day()))
        }
        if !person.note.isEmpty { parts.append(person.note) }
        return parts.joined(separator: " · ")
    }
}

struct PersonEditor: View {
    @Environment(MapStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let id: String
    @State private var saved = false
    @State private var today = Date()

    var body: some View {
        if let person = store.person(id) {
            form(person)
        } else {
            ContentUnavailableView("This person was removed", systemImage: "person")
        }
    }

    private func form(_ person: Person) -> some View {
        Form {
            Section {
                TextField("Name", text: store.box(id, .name)).textInputAutocapitalization(.words)
                Picker("Kind", selection: kind(person)) {
                    ForEach(Kind.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
            }
            if person.kind != .pet {
                Section("Phone") {
                    TextField("Phone number", text: store.box(id, .phone))
                        .keyboardType(.phonePad)
                        .textContentType(.telephoneNumber)
                    if let number = Phone.dialable(person.phone), let url = URL(string: "tel:\(number)") {
                        Link("Call", destination: url)
                    }
                }
            }
            BirthdaySection(birthday: person.birthday, today: today, save: save)
            Section("Notes") {
                TextField("Job, hobbies, how you met", text: store.box(id, .note), axis: .vertical)
                    .lineLimit(3...12)
            }
            PersonSync(person: person)
            Section {
                SaveButton(saved: saved) {
                    saved = store.saveNow()
                    if saved { leaveSoon() }
                }
            } footer: {
                Text("Changes are also kept as you type.")
            }
        }
        .navigationTitle(person.name)
        .navigationBarTitleDisplayMode(.inline)
        .followsToday($today)
    }

    private func leaveSoon() {
        Task {
            try? await Task.sleep(nanoseconds: SaveButton.pause)
            dismiss()
        }
    }

    private func kind(_ person: Person) -> Binding<Kind> {
        Binding(get: { person.kind }, set: { store.set(id, .kind, .text($0.rawValue)) })
    }

    private func save(_ birthday: Birthday?) {
        store.set(id, .birthday, .text(birthday?.text ?? ""))
    }
}

/// The year alone is enough to show an age. The month and day are optional.
struct BirthdaySection: View {
    let birthday: Birthday?
    let today: Date
    let save: (Birthday?) -> Void

    /// A month chosen here that has no day yet, so it isn't saved.
    @State private var waiting: Int?

    private var draft: BirthdayDraft { BirthdayDraft(birthday, waiting: waiting) }

    var body: some View {
        Section {
            Picker("Year", selection: Binding(get: { draft.year }, set: { year in change { $0.choose(year: year, today: today) } })) {
                Text("Not set").tag(Int?.none)
                ForEach(draft.years(today: today), id: \.self) { Text(String($0)).tag(Int?.some($0)) }
            }
            Picker("Month", selection: Binding(get: { draft.month }, set: { month in change { $0.choose(month: month, today: today) } })) {
                Text("Not set").tag(Int?.none)
                ForEach(draft.months(today: today), id: \.self) { Text(monthName($0)).tag(Int?.some($0)) }
            }
            if draft.month != nil {
                Picker("Day", selection: Binding(get: { draft.day }, set: { day in change { $0.choose(day: day) } })) {
                    Text("Not set").tag(Int?.none)
                    ForEach(draft.days(today: today), id: \.self) { Text(String($0)).tag(Int?.some($0)) }
                }
            }
            if let age = birthday?.age(on: today) { Text(age).foregroundStyle(.secondary) }
        } header: {
            Text("Birthday")
        } footer: {
            Text(note)
        }
    }

    private var note: String {
        if draft.waiting != nil { return "Choose the day too, or the month isn't saved." }
        if birthday?.year != nil, birthday?.date == nil {
            return "With only a year, this is the age they turn this year. Add the month and day to make it exact."
        }
        return "The year is enough to show their age. The month and day are optional."
    }

    private func change(_ edit: (inout BirthdayDraft) -> Void) {
        var next = draft
        edit(&next)
        waiting = next.waiting
        if next.birthday != birthday { save(next.birthday) }
    }

    private func monthName(_ month: Int) -> String {
        var calendar = Birthday.western()
        calendar.locale = .current
        return calendar.standaloneMonthSymbols[month - 1]
    }
}

struct StoryRow: View {
    let story: Story

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(story.text).lineLimit(6)
            Text(story.date.formatted(date: .abbreviated, time: .omitted))
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }
}

struct StoryEditor: View {
    @Environment(MapStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let id: String
    @State private var saved = false

    var body: some View {
        VStack(spacing: 12) {
            TextEditor(text: store.box(id, .text)).font(.body)
            SaveButton(saved: saved) {
                saved = store.saveNow()
                guard saved else { return }
                Task {
                    try? await Task.sleep(nanoseconds: SaveButton.pause)
                    dismiss()
                }
            }
        }
        .padding(12)
        .navigationTitle("Story")
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct Thumbnail: View {
    @Environment(MapStore.self) private var store
    let photo: Photo

    var body: some View {
        Group {
            if let url = store.picture(photo.thumbnail), let image = UIImage(contentsOfFile: url.path) {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                Color.secondary.opacity(0.2)
            }
        }
        .frame(width: 96, height: 96)
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .accessibilityLabel("Photo")
    }
}

struct PhotoViewer: View {
    @Environment(MapStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let photo: Photo
    let delete: () -> Void
    @State private var askDelete = false

    var body: some View {
        NavigationStack {
            Group {
                if let url = store.picture(photo.image), let image = UIImage(contentsOfFile: url.path) {
                    Image(uiImage: image).resizable().scaledToFit()
                } else {
                    ContentUnavailableView("This photo isn't available", systemImage: "photo")
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Delete", role: .destructive) { askDelete = true }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .confirmationDialog("Delete this photo?", isPresented: $askDelete, titleVisibility: .visible) {
                Button("Delete photo", role: .destructive) {
                    dismiss()
                    delete()
                }
            }
        }
    }
}
