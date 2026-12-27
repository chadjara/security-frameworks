import FrameworkKit
import PhotosUI
import QuickLook
import SwiftData
import SwiftUI
import UniformTypeIdentifiers

/// Evidence attached to a requirement: notes, links, photos, and files stored on this device.
struct EvidenceSection: View {
    @Bindable var assessment: Assessment
    let ref: RequirementRef
    /// Things that could show the requirement is in place.
    var ideas: [String] = []
    var ideasAreFromNIST = false

    @Environment(\.modelContext) private var context
    @State private var editor: EvidenceEditorRequest?
    /// Title for the next photo or file, when it was added from an idea.
    @State private var pendingTitle: String?
    @State private var showIdeas = false
    @State private var showAllIdeas = false
    @State private var showingPhotoPicker = false
    @State private var photoSelection: [PhotosPickerItem] = []
    @State private var showingFileImporter = false
    @State private var showingCamera = false
    @State private var previewURL: URL?
    @State private var errorMessage: String?
    @State private var pendingDeletion: EvidenceItem?

    private var service: AssessmentService { AssessmentService(context: context) }
    private var items: [EvidenceItem] { assessment.response(for: ref)?.sortedEvidence ?? [] }

    var body: some View {
        Section {
            if items.isEmpty {
                VStack(alignment: .leading, spacing: DS.Space.xxs) {
                    Text("No evidence yet")
                        .font(.dsBody)
                        .foregroundStyle(Color.dsTextSecondary)
                    Text("Add a note, a link, a photo, or a file that shows this requirement is in place. Evidence stays on this device.")
                        .font(.dsFootnote)
                        .foregroundStyle(Color.dsTextTertiary)
                }
                .padding(.vertical, DS.Space.xxs)
            }
            ForEach(items) { item in
                EvidenceRow(item: item, assessmentID: assessment.id) { open(item) }
                    .swipeActions {
                        Button(role: .destructive) { pendingDeletion = item } label: { Label("Delete", systemImage: "trash") }
                    }
                    .contextMenu { contextMenu(for: item) }
            }
            addMenu
            if !ideas.isEmpty { ideasGroup }
        } header: {
            SectionHeader("Evidence")
        } footer: {
            if let errorMessage {
                Text(errorMessage).font(.dsFootnote).foregroundStyle(Color.dsDestructive)
            }
        }
    }

    // MARK: Add

    private var addMenu: some View {
        Menu {
            addButtons(title: nil)
        } label: {
            Label("Add Evidence", systemImage: "plus.circle")
                .font(.dsBody)
        }
        .keyboardShortcut("e", modifiers: .command)
        .accessibilityIdentifier("addEvidence")
        .sheet(item: $editor) { request in
            EvidenceEditorSheet(kind: request.kind, initialTitle: request.title) { title, body in
                switch request.kind {
                case .note: service.addNote(title: title, text: body, to: ref, in: assessment)
                case .link:
                    if let url = EvidenceItem.validWebURL(body) { service.addLink(title: title, url: url, to: ref, in: assessment) }
                }
            }
        }
        .photosPicker(isPresented: $showingPhotoPicker, selection: $photoSelection, maxSelectionCount: 10,
                      matching: .images, photoLibrary: .shared())
        .onChange(of: photoSelection) { _, picked in
            guard !picked.isEmpty else { return }
            Task { await importPhotos(picked) }
        }
        .fileImporter(isPresented: $showingFileImporter, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
            switch result {
            case .success(let urls): urls.forEach(importFile(at:))
            case .failure(let error): errorMessage = error.localizedDescription
            }
        }
        .fullScreenCover(isPresented: $showingCamera) {
            CameraPicker { image in
                if let data = image.jpegData(compressionQuality: 0.85) { savePhoto(data, ext: "jpg", name: "Photo.jpg") }
            }
            .ignoresSafeArea()
        }
        .quickLookPreview($previewURL)
        .confirmationDialog("Delete this evidence?", isPresented: Binding(
            get: { pendingDeletion != nil }, set: { if !$0 { pendingDeletion = nil } }
        ), titleVisibility: .visible, presenting: pendingDeletion) { item in
            Button("Delete", role: .destructive) { service.remove(item, from: ref, in: assessment) }
        } message: { item in
            Text(item.kind == .file ? "The stored copy of \(item.title) is removed from this device." : "\(item.title) is removed.")
        }
    }

    /// The ways to add evidence, optionally titled after an idea.
    @ViewBuilder
    private func addButtons(title: String?) -> some View {
        Button { editor = EvidenceEditorRequest(kind: .note, title: title ?? "") } label: { Label("Note", systemImage: "text.alignleft") }
        Button { editor = EvidenceEditorRequest(kind: .link, title: title ?? "") } label: { Label("Link", systemImage: "link") }
        Button { pendingTitle = title; showingPhotoPicker = true } label: { Label("Photo Library", systemImage: "photo.on.rectangle") }
        if CameraPicker.isAvailable {
            Button { pendingTitle = title; showingCamera = true } label: { Label("Take Photo", systemImage: "camera") }
        }
        Button { pendingTitle = title; showingFileImporter = true } label: { Label("File", systemImage: "folder") }
    }

    // MARK: Ideas

    private var ideasGroup: some View {
        let collapses = ideas.count > 6
        let visible = collapses && !showAllIdeas ? Array(ideas.prefix(5)) : ideas
        return DisclosureGroup(isExpanded: $showIdeas) {
            Text(ideasAreFromNIST
                 ? "What NIST suggests an assessor look at. You do not need all of it."
                 : "Things that could show this is in place. You do not need all of them.")
                .font(.dsFootnote)
                .foregroundStyle(Color.dsTextSecondary)
            ForEach(visible, id: \.self) { idea in ideaRow(idea) }
            if collapses {
                Button(showAllIdeas ? "Show Fewer" : "Show All \(ideas.count) Ideas") { showAllIdeas.toggle() }
                    .font(.dsBody)
            }
        } label: {
            Text("Evidence ideas (\(ideas.count))").font(.dsBody)
        }
        .accessibilityIdentifier("evidenceIdeas")
    }

    @ViewBuilder
    private func ideaRow(_ idea: String) -> some View {
        if items.contains(where: { $0.title.caseInsensitiveCompare(idea) == .orderedSame }) {
            Label {
                Text(idea).foregroundStyle(Color.dsTextSecondary)
            } icon: {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.dsImplemented)
            }
            .font(.dsBody)
            .accessibilityElement(children: .combine)
            .accessibilityValue("Added")
        } else {
            Menu {
                addButtons(title: idea)
            } label: {
                HStack(alignment: .firstTextBaseline, spacing: DS.Space.s) {
                    Text(idea)
                        .font(.dsBody)
                        .foregroundStyle(Color.dsTextPrimary)
                        .multilineTextAlignment(.leading)
                    Spacer(minLength: DS.Space.xs)
                    Image(systemName: "plus.circle").font(.dsBody).foregroundStyle(Color.dsAccent)
                }
                .contentShape(Rectangle())
            }
            .accessibilityHint("Adds evidence with this title")
        }
    }

    @ViewBuilder
    private func contextMenu(for item: EvidenceItem) -> some View {
        if item.kind == .file, let name = item.storedFileName,
           let url = EvidenceFileStore.url(forStoredFile: name, assessmentID: assessment.id) {
            Button { previewURL = url } label: { Label("Preview", systemImage: "eye") }
            ShareLink(item: url) { Label("Share", systemImage: "square.and.arrow.up") }
        }
        if item.kind == .link, let url = item.webURL {
            ShareLink(item: url) { Label("Share", systemImage: "square.and.arrow.up") }
        }
        Button(role: .destructive) { pendingDeletion = item } label: { Label("Delete", systemImage: "trash") }
    }

    // MARK: Actions

    private func open(_ item: EvidenceItem) {
        switch item.kind {
        case .file:
            if let name = item.storedFileName { previewURL = EvidenceFileStore.url(forStoredFile: name, assessmentID: assessment.id) }
        case .link:
            if let url = item.webURL {
                UIApplication.shared.open(url)
            } else {
                errorMessage = "This evidence is not a supported web address."
            }
        case .note:
            break
        }
    }

    func importFile(at url: URL) {
        do {
            let stored = try EvidenceFileStore.importFile(at: url, assessmentID: assessment.id)
            service.addFile(stored, title: pendingTitle, to: ref, in: assessment)
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func savePhoto(_ data: Data, ext: String, name: String) {
        do {
            let stored = try EvidenceFileStore.save(data, fileExtension: ext, originalFileName: name, assessmentID: assessment.id)
            service.addFile(stored, title: pendingTitle ?? "Photo, \(Date.now.formatted(date: .abbreviated, time: .shortened))", to: ref, in: assessment)
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func importPhotos(_ picked: [PhotosPickerItem]) async {
        for item in picked {
            if let data = try? await item.loadTransferable(type: Data.self) {
                let type = item.supportedContentTypes.first
                let ext = type?.preferredFilenameExtension ?? "jpg"
                savePhoto(data, ext: ext, name: "Photo.\(ext)")
            } else {
                errorMessage = "A photo could not be loaded. It may still be downloading from iCloud."
            }
        }
        photoSelection = []
    }
}

private struct EvidenceRow: View {
    let item: EvidenceItem
    let assessmentID: UUID
    let open: () -> Void

    var body: some View {
        Button(action: open) {
            HStack(alignment: .top, spacing: DS.Space.s) {
                Image(systemName: symbol)
                    .font(.dsBody)
                    .foregroundStyle(Color.dsAccent)
                    .frame(width: 24)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.title).font(.dsBody).foregroundStyle(Color.dsTextPrimary).lineLimit(2)
                    Text(subtitle).font(.dsFootnote).foregroundStyle(Color.dsTextSecondary).lineLimit(3)
                }
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityHint(item.kind == .file ? "Opens a preview" : item.kind == .link ? "Opens the link" : "")
    }

    private var symbol: String {
        if item.kind == .file, let id = item.contentTypeIdentifier, let type = UTType(id) {
            if type.conforms(to: .image) { return "photo" }
            if type.conforms(to: .pdf) { return "doc.richtext" }
        }
        return item.kind.systemImage
    }

    private var subtitle: String {
        let date = item.createdAt.formatted(date: .abbreviated, time: .omitted)
        switch item.kind {
        case .note: return item.text.isEmpty ? date : item.text
        case .link: return item.webURL?.host() ?? "Unsupported web address"
        case .file:
            let size = ByteCountFormatter.string(fromByteCount: Int64(item.byteCount), countStyle: .file)
            return "\(size) · Added \(date)"
        }
    }
}

enum EvidenceEditorKind { case note, link }

/// A note or link to add, with a title filled in when it comes from an evidence idea.
struct EvidenceEditorRequest: Identifiable {
    let id = UUID()
    let kind: EvidenceEditorKind
    let title: String
}

/// Adds a text note or a link.
struct EvidenceEditorSheet: View {
    let kind: EvidenceEditorKind
    var initialTitle = ""
    let onSave: (_ title: String, _ body: String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var title = ""
    @State private var text = ""

    private var normalizedURL: URL? {
        var s = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return nil }
        if !s.lowercased().hasPrefix("http://") && !s.lowercased().hasPrefix("https://") { s = "https://" + s }
        return EvidenceItem.validWebURL(s)
    }

    private var canSave: Bool {
        kind == .note ? !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty : normalizedURL != nil
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Title", text: $title, prompt: Text(kind == .note ? "For example: Access review, March" : "For example: Password policy"))
                    if kind == .note {
                        TextField("Note", text: $text, axis: .vertical).lineLimit(5...15)
                    } else {
                        TextField("Address", text: $text, prompt: Text("https://"))
                            .keyboardType(.URL)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                    }
                } footer: {
                    Text(kind == .note
                         ? "Describe what you checked, when, and what you found."
                         : "Link to a document or page your organization controls, such as a policy on your intranet. The app does not open or store the page.")
                        .font(.dsFootnote)
                }
            }
            .navigationTitle(kind == .note ? "Add Note" : "Add Link")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Add") {
                        onSave(title.trimmingCharacters(in: .whitespacesAndNewlines),
                               kind == .note ? text.trimmingCharacters(in: .whitespacesAndNewlines) : normalizedURL?.absoluteString ?? text)
                        dismiss()
                    }
                    .disabled(!canSave)
                }
            }
        }
        .presentationDetents([.medium, .large])
        .onAppear { if title.isEmpty { title = initialTitle } }
    }
}

/// A file dropped onto the requirement (iPad drag and drop), copied to a temporary location.
struct EvidenceDropFile: Transferable {
    let url: URL

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .item) { received in
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let dest = dir.appendingPathComponent(received.file.lastPathComponent)
            try FileManager.default.copyItem(at: received.file, to: dest)
            return EvidenceDropFile(url: dest)
        }
    }
}

/// Camera capture for photo evidence.
struct CameraPicker: UIViewControllerRepresentable {
    let onCapture: (UIImage) -> Void
    @Environment(\.dismiss) private var dismiss

    static var isAvailable: Bool { UIImagePickerController.isSourceTypeAvailable(.camera) }

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = .camera
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ controller: UIImagePickerController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        let parent: CameraPicker
        init(_ parent: CameraPicker) { self.parent = parent }

        func imagePickerController(_ picker: UIImagePickerController,
                                   didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            if let image = info[.originalImage] as? UIImage { parent.onCapture(image) }
            parent.dismiss()
        }

        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) { parent.dismiss() }
    }
}
