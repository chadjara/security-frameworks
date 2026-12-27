import Foundation
import FrameworkKit
import PDFKit
import SwiftData
import Testing
@testable import FrameworkApp

@Suite("Exports and backups", .serialized)
@MainActor
struct ExportTests {
    let container: ModelContainer
    let context: ModelContext
    let service: AssessmentService

    init() throws {
        container = try Persistence.makeContainer(inMemory: true)
        context = container.mainContext
        service = AssessmentService(context: context)
        EvidenceFileStore.rootOverride = FileManager.default.temporaryDirectory
            .appendingPathComponent("export-tests-\(UUID().uuidString)")
    }

    private func sampleAssessment() throws -> Assessment {
        let a = service.createAssessment(name: "Backup Test", organization: "Org", frameworkIDs: ["csf-2.0", "sp800-171r3"],
                                         scopes: [:])
        let ref = RequirementRef(frameworkID: "csf-2.0", requirementID: "GV.OC-01")
        service.setStatus(.implemented, for: ref, in: a)
        service.update(ref, in: a) { $0.owner = "IT"; $0.notes = "Mission statement, reviewed \"yearly\"" }
        service.setStatus(.notApplicable, for: RequirementRef(frameworkID: "csf-2.0", requirementID: "PR.PS-06"), in: a,
                          reason: "No software development")
        service.setParameter("A.03.01.01.ODP.01", frameworkID: "sp800-171r3", value: "90 days", in: a)
        service.setChecklistItems(["step:1", "example:Ex1"], done: true, for: ref, in: a)
        service.addStep("Print the mission poster", for: ref, in: a)
        service.addNote(title: "Note", text: "Checked", to: ref, in: a)
        let stored = try EvidenceFileStore.save(Data("evidence-bytes".utf8), fileExtension: "txt",
                                                originalFileName: "scan.txt", assessmentID: a.id)
        service.addFile(stored, to: ref, in: a)
        try context.save()
        return a
    }

    @Test("Backup then restore recreates answers, parameters, evidence, and files")
    func backupRoundTrip() throws {
        let original = try sampleAssessment()
        let payload = BackupService(context: context).payload(for: [original])
        #expect(payload.files.count == 1)
        let data = try BackupCodec.encode(payload, password: "a long passphrase", iterations: 1_000)
        let decoded = try BackupCodec.decode(data, password: "a long passphrase")

        // Restore into a fresh store, as on a new device.
        let other = try Persistence.makeContainer(inMemory: true)
        let summary = try BackupService(context: other.mainContext).restore(decoded)
        #expect(summary.assessmentNames == ["Backup Test"])
        let restored = try #require(try other.mainContext.fetch(FetchDescriptor<Assessment>()).first)
        #expect(restored.id == original.id)
        let ref = RequirementRef(frameworkID: "csf-2.0", requirementID: "GV.OC-01")
        #expect(restored.status(for: ref) == .implemented)
        #expect(restored.response(for: ref)?.owner == "IT")
        #expect(restored.response(for: RequirementRef(frameworkID: "csf-2.0", requirementID: "PR.PS-06"))?.notApplicableReason
                == "No software development")
        #expect(restored.parameterValueMap(frameworkID: "sp800-171r3") == ["A.03.01.01.ODP.01": "90 days"])
        #expect(restored.checklistMarks(for: ref) == original.checklistMarks(for: ref))
        #expect(restored.checklistMarks(for: ref).isDone("step:1"))
        let evidence = try #require(restored.response(for: ref)?.evidence)
        #expect(evidence.count == 2)
        let file = try #require(evidence.first { $0.kind == .file })
        let storedName = try #require(file.storedFileName)
        let url = try #require(EvidenceFileStore.url(forStoredFile: storedName, assessmentID: restored.id))
        #expect(try Data(contentsOf: url) == Data("evidence-bytes".utf8))
    }

    @Test("Only ordinary web addresses can be opened from evidence", arguments: [
        ("https://example.com/policy", true), ("HTTP://example.com", true), ("shortcuts://run-shortcut?name=x", false),
        ("tel:5550100", false), ("javascript:alert(1)", false), ("file:///etc/hosts", false), ("https://", false), ("https://user:secret@example.com", false), ("", false)
    ])
    func evidenceLinks(address: String, opens: Bool) {
        let item = EvidenceItem(kind: .link, title: "Policy")
        item.urlString = address
        #expect((item.webURL != nil) == opens)
    }

    @Test("Restoring into a store that already has the assessment adds a copy instead of overwriting")
    func restoreDoesNotOverwrite() throws {
        let original = try sampleAssessment()
        let payload = BackupService(context: context).payload(for: [original])
        let summary = try BackupService(context: context).restore(payload)
        #expect(summary.assessmentNames == ["Backup Test (Imported)"])
        let all = try context.fetch(FetchDescriptor<Assessment>())
        #expect(all.count == 2)
        #expect(Set(all.map(\.id)).count == 2)
    }

    @Test("Importing a teammate's copy merges: newer answers win, evidence is combined, newer local edits are kept")
    func mergeTeammateCopy() throws {
        let mine = try sampleAssessment()
        let base = BackupService(context: context).payload(for: [mine])

        // The teammate imports the shared file on their device and works on it.
        let teammate = try Persistence.makeContainer(inMemory: true)
        let theirContext = teammate.mainContext
        try BackupService(context: theirContext).importAssessments(base)
        let theirs = try #require(try theirContext.fetch(FetchDescriptor<Assessment>()).first)
        let theirService = AssessmentService(context: theirContext)
        let later = Date.now.addingTimeInterval(60)
        let gv01 = RequirementRef(frameworkID: "csf-2.0", requirementID: "GV.OC-01")
        let gv02 = RequirementRef(frameworkID: "csf-2.0", requirementID: "GV.OC-02")
        let gv03 = RequirementRef(frameworkID: "csf-2.0", requirementID: "GV.OC-03")
        theirService.setStatus(.inProgress, for: gv02, in: theirs)
        theirService.update(gv02, in: theirs) { $0.owner = "Facilities" }
        theirs.response(for: gv02)?.updatedAt = later
        theirService.setStatus(.implemented, for: gv03, in: theirs)
        theirs.response(for: gv03)?.updatedAt = later
        theirService.update(gv01, in: theirs) { $0.notes = "Teammate's older edit" }
        theirs.response(for: gv01)?.updatedAt = later
        theirService.addNote(title: "Site visit", text: "Badge readers checked", to: gv02, in: theirs)
        try theirContext.save()

        // Meanwhile I edit GV.OC-01 even more recently.
        service.update(gv01, in: mine) { $0.notes = "My newest edit" }
        mine.response(for: gv01)?.updatedAt = later.addingTimeInterval(60)
        try context.save()

        let back = BackupService(context: theirContext).payload(for: [theirs])
        let results = try BackupService(context: context).importAssessments(back)
        guard case .merged(let stats) = try #require(results.first).outcome else {
            Issue.record("Expected a merge"); return
        }
        #expect(stats.answersAdded == 2)
        #expect(stats.answersKeptNewer == 1)
        #expect(stats.evidenceAdded == 1)

        let all = try context.fetch(FetchDescriptor<Assessment>())
        #expect(all.count == 1, "Merging must not add a second assessment")
        #expect(mine.status(for: gv02) == .inProgress)
        #expect(mine.response(for: gv02)?.owner == "Facilities")
        #expect(mine.status(for: gv03) == .implemented)
        #expect(mine.response(for: gv01)?.notes == "My newest edit")
        #expect(mine.response(for: gv02)?.evidence.map(\.title) == ["Site visit"])
        #expect(mine.response(for: gv01)?.evidence.count == 2, "Existing evidence is untouched")

        // Importing the same file again changes nothing.
        let again = try BackupService(context: context).importAssessments(back)
        guard case .merged(let secondStats) = try #require(again.first).outcome else {
            Issue.record("Expected a merge"); return
        }
        #expect(!secondStats.changed)
    }

    @Test("Two people's checklist progress on the same requirement is combined, whoever's answer is newer")
    func mergeChecklists() throws {
        let mine = try sampleAssessment()
        let ref = RequirementRef(frameworkID: "csf-2.0", requirementID: "GV.OC-01")
        let teammate = try Persistence.makeContainer(inMemory: true)
        let theirContext = teammate.mainContext
        try BackupService(context: theirContext).importAssessments(BackupService(context: context).payload(for: [mine]))
        let theirs = try #require(try theirContext.fetch(FetchDescriptor<Assessment>()).first)

        AssessmentService(context: theirContext).setChecklistItems(["step:2"], done: true, for: ref, in: theirs)
        service.setChecklistItems(["step:3"], done: true, for: ref, in: mine)
        service.update(ref, in: mine) { $0.notes = "Newer note" }

        let back = BackupService(context: theirContext).payload(for: [theirs])
        let first = try BackupService(context: context).importAssessments(back)
        guard case .merged(let stats) = try #require(first.first).outcome else { Issue.record("Expected a merge"); return }
        #expect(stats.checklistItemsUpdated == 1)
        let marks = mine.checklistMarks(for: ref)
        #expect(["step:1", "step:2", "step:3"].allSatisfy(marks.isDone))
        #expect(mine.response(for: ref)?.notes == "Newer note")

        let second = try BackupService(context: context).importAssessments(back)
        guard case .merged(let again) = try #require(second.first).outcome else { Issue.record("Expected a merge"); return }
        #expect(!again.changed)
    }

    @Test("Replace swaps the local copy for the file's version")
    func replaceWithFileVersion() throws {
        let mine = try sampleAssessment()
        let id = mine.id
        let payload = BackupService(context: context).payload(for: [mine])
        service.setStatus(.inProgress, for: RequirementRef(frameworkID: "csf-2.0", requirementID: "GV.OC-04"), in: mine)
        try context.save()

        let results = try BackupService(context: context).importAssessments(payload, modes: [id: .replace])
        #expect(results.first?.outcome == .replaced)
        let all = try context.fetch(FetchDescriptor<Assessment>())
        #expect(all.count == 1)
        let replaced = try #require(all.first)
        #expect(replaced.id == id)
        #expect(replaced.response(for: RequirementRef(frameworkID: "csf-2.0", requirementID: "GV.OC-04")) == nil)
        #expect(replaced.status(for: RequirementRef(frameworkID: "csf-2.0", requirementID: "GV.OC-01")) == .implemented)
        let file = try #require(replaced.evidence.first { $0.kind == .file })
        let storedName = try #require(file.storedFileName)
        let url = try #require(EvidenceFileStore.url(forStoredFile: storedName, assessmentID: id))
        #expect(FileManager.default.fileExists(atPath: url.path), "Evidence files are restored after replacing")
    }

    @Test("Invalid replacement leaves the previous assessment and its evidence untouched")
    func replacementMissingAttachment() throws {
        let original = try sampleAssessment()
        let backupService = BackupService(context: context)
        let intact = backupService.payload(for: [original])
        var damaged = intact
        damaged.files.removeAll()
        #expect(throws: BackupService.RestoreError.self) {
            _ = try backupService.importAssessments(damaged, modes: [original.id: .replace])
        }
        let current = try #require(try context.fetch(FetchDescriptor<Assessment>()).first)
        #expect(backupService.payload(for: [current]).files == intact.files)
        #expect(current.name == original.name)
        #expect(try context.fetch(FetchDescriptor<Assessment>()).count == 1)
    }

    @Test("A failed later file write rolls back the entire import and preserves replaced files")
    func replacementWriteFailure() throws {
        let original = try sampleAssessment()
        let backupService = BackupService(context: context)
        let intact = backupService.payload(for: [original])
        let originalName = original.name
        let originalID = original.id
        var incoming = intact
        var second = incoming.archive.assessments[0]
        second.id = UUID()
        second.name = "Second assessment"
        for item in second.evidence {
            if let name = item.storedFileName {
                incoming.files[BackupPayload.fileKey(assessmentID: second.id, storedFileName: name)] =
                    intact.files[BackupPayload.fileKey(assessmentID: originalID, storedFileName: name)]
            }
        }
        incoming.archive.assessments[0].name = "Replacement"
        incoming.archive.assessments.append(second)
        // Make the second assessment's intended directory a regular file.
        let root = try #require(EvidenceFileStore.rootOverride)
        try Data([0x61]).write(to: root.appendingPathComponent(second.id.uuidString))
        let oldDirectory = try EvidenceFileStore.directory(for: originalID)
        let filesBefore = try FileManager.default.contentsOfDirectory(atPath: oldDirectory.path).sorted()
        do {
            _ = try backupService.importAssessments(incoming, modes: [originalID: .replace])
            Issue.record("Expected the second file write to fail")
        } catch {
            // The prior replacement was staged, but it has not been committed.
        }
        let current = try #require(try context.fetch(FetchDescriptor<Assessment>()).first)
        #expect(current.name == originalName)
        #expect(backupService.payload(for: [current]).files == intact.files)
        #expect(try context.fetch(FetchDescriptor<Assessment>()).count == 1)
        #expect(try FileManager.default.contentsOfDirectory(atPath: oldDirectory.path).sorted() == filesBefore)
    }

    @Test("Duplicate assessment IDs and unsafe imported addresses are rejected before insertion")
    func malformedRecords() throws {
        let original = try sampleAssessment()
        let backupService = BackupService(context: context)
        var incoming = backupService.payload(for: [original])
        incoming.archive.assessments.append(incoming.archive.assessments[0])
        #expect(throws: BackupService.RestoreError.self) {
            _ = try backupService.restore(incoming)
        }
        incoming.archive.assessments.removeLast()
        incoming.archive.assessments[0].evidence[0].kind = "link"
        incoming.archive.assessments[0].evidence[0].urlString = "shortcuts://run-shortcut?name=x"
        #expect(throws: BackupService.RestoreError.self) {
            _ = try backupService.restore(incoming)
        }
        #expect(try context.fetch(FetchDescriptor<Assessment>()).count == 1)
    }

    @Test("Import results describe what a merge changed in plain words")
    func importResultWording() {
        var stats = BackupService.MergeStats()
        #expect(ImportAssessmentView.describe(.merged(stats)) == "Already up to date. Nothing new to import.")
        stats.answersAdded = 2
        stats.evidenceAdded = 1
        #expect(ImportAssessmentView.describe(.merged(stats)) == "Merged: 2 answers added, 1 evidence item added.")
        stats.answersKeptNewer = 1
        #expect(ImportAssessmentView.describe(.merged(stats))
                == "Merged: 2 answers added, 1 evidence item added. Kept 1 newer answer from this device.")
        let onlyKept = BackupService.MergeStats(answersKeptNewer: 3)
        #expect(ImportAssessmentView.describe(.merged(onlyKept))
                == "Already up to date. Nothing new to import. Kept 3 newer answers from this device.")
    }

    @Test("The CSV has one row per requirement and escapes notes")
    func csv() async throws {
        let a = try sampleAssessment()
        let store = try #require(FrameworkStore.bundled())
        let csf = try await store.framework("csf-2.0")
        var all = ExportOptions()
        all.requirements = .all
        let builder = ReportBuilder(assessment: a, frameworks: [csf], options: all)
        let rows = builder.csvRows()
        #expect(rows.count == csf.requirements.count)
        #expect(rows.allSatisfy { $0.count == builder.csvHeader.count })
        let gv = try #require(rows.first { $0[1] == "GV.OC-01" })
        #expect(gv[7] == "Implemented")
        #expect(gv[9] == "IT")
        let text = String(decoding: CSV.data(header: builder.csvHeader, rows: rows).dropFirst(3), as: UTF8.self)
        #expect(text.contains("\"Mission statement, reviewed \"\"yearly\"\"\""))
    }

    @Test("Leaving out notes and owners removes them from the spreadsheet, data file, and report")
    func exportOptionsLeaveOutFields() async throws {
        let a = try sampleAssessment()
        let store = try #require(FrameworkStore.bundled())
        let csf = try await store.framework("csf-2.0")
        var options = ExportOptions()
        options.notes = false
        options.ownership = false
        options.checklist = false
        let builder = ReportBuilder(assessment: a, frameworks: [csf], options: options)
        #expect(!builder.csvHeader.contains("Notes"))
        #expect(!builder.csvHeader.contains("Owner"))
        #expect(!builder.csvHeader.contains("Checklist progress"))
        let csvText = String(decoding: builder.csvData(), as: UTF8.self)
        #expect(!csvText.contains("Mission statement"))
        #expect(!csvText.contains("Print the mission poster"))
        #expect(!csvText.contains("Checked"), "Note evidence text follows the Notes choice")
        #expect(csvText.contains("Note: Note"), "The evidence list still names the note")

        let json = String(decoding: try builder.jsonData(), as: UTF8.self)
        #expect(json.contains("\"GV.OC-01\""))
        #expect(!json.contains("Mission statement"))
        #expect(!json.contains("\"owner\""))
        #expect(!json.contains("Print the mission poster"))

        var pdfOptions = options
        pdfOptions.format = .pdf
        let pdf = try #require(PDFDocument(data: PDFReport(assessment: a, frameworks: [csf], graph: nil, options: pdfOptions).makeData()))
        #expect(pdf.string?.contains("Mission statement") == false)
        #expect(pdf.string?.contains("Owner: IT") == false)

        let full = try #require(PDFDocument(data: PDFReport(assessment: a, frameworks: [csf], graph: nil).makeData()))
        #expect(full.string?.contains("Mission statement") == true)
        #expect(full.string?.contains("Open · Print the mission poster") == true)
    }

    @Test("Exports list what is done and what is open")
    func checklistExport() async throws {
        let a = try sampleAssessment()
        let store = try #require(FrameworkStore.bundled())
        let csf = try await store.framework("csf-2.0")
        let builder = ReportBuilder(assessment: a, frameworks: [csf])
        let header = builder.csvHeader
        let rows = builder.csvRows()
        func cell(_ id: String, _ column: String) throws -> String {
            let index = try #require(header.firstIndex(of: column))
            return try #require(rows.first { $0[1] == id })[index]
        }
        // Three suggested steps plus one custom; the checked example is listed but not counted.
        #expect(try cell("GV.OC-01", "Checklist progress") == "1 of 4 done")
        #expect(try cell("GV.OC-01", "Open steps and checks").hasSuffix("Print the mission poster"))
        #expect(try cell("GV.OC-01", "Completed steps and checks").contains("Ex1 "))
        #expect(try cell("PR.PS-06", "Checklist progress").isEmpty, "Not applicable requirements have no checklist")
        let json = String(decoding: try builder.jsonData(), as: UTF8.self)
        #expect(json.contains("\"checklist\""))
        #expect(json.contains("Print the mission poster"))
    }

    @Test("Open items only leaves out implemented and not applicable requirements")
    func openItemsFilter() async throws {
        let a = try sampleAssessment()
        let store = try #require(FrameworkStore.bundled())
        let csf = try await store.framework("csf-2.0")
        var options = ExportOptions()
        options.requirements = .open
        let ids = ReportBuilder(assessment: a, frameworks: [csf], options: options).rows().map(\.requirement.displayId)
        #expect(!ids.contains("GV.OC-01"))
        #expect(!ids.contains("PR.PS-06"))
        #expect(ids.contains("GV.OC-02"))
    }

    @Test("Saved export choices survive a round trip, and unreadable data falls back to defaults")
    func optionsPersistence() {
        var o = ExportOptions()
        o.format = .json
        o.notes = false
        #expect(ExportOptions.decode(o.encoded) == o)
        // Choices saved by a version without the checklist option keep what the user left out.
        let older = ExportOptions.decode(Data(#"{"format":"csv","notes":false}"#.utf8))
        #expect(older.format == .csv)
        #expect(!older.notes)
        #expect(older.checklist)
        #expect(ExportOptions.decode(Data("junk".utf8)) == ExportOptions())
    }

    @Test("The PDF report renders several pages with the assessment name")
    func pdf() async throws {
        let a = try sampleAssessment()
        let store = try #require(FrameworkStore.bundled())
        let frameworks = [try await store.framework("csf-2.0"), try await store.framework("sp800-171r3")]
        let data = PDFReport(assessment: a, frameworks: frameworks, graph: try await store.mappingGraph()).makeData()
        #expect(data.prefix(4) == Data("%PDF".utf8))
        let doc = try #require(PDFDocument(data: data))
        #expect(doc.pageCount >= 4)
        #expect(doc.string?.contains("Backup Test") == true)
        #expect(doc.string?.contains("not a certification") == true)
    }

    @Test("Everything is free today, and every premium feature is unlocked")
    func entitlements() {
        let manager = EntitlementManager()
        #expect(EntitlementManager.freeTierUnlocksEverything)
        #expect(PremiumFeature.allCases.allSatisfy(manager.isUnlocked))
    }
}
