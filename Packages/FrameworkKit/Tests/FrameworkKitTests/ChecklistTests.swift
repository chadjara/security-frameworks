import Foundation
import Testing
@testable import FrameworkKit

@Suite("Checklist")
struct ChecklistTests {
    private func requirement(_ extra: String) throws -> Requirement {
        let json = """
        {"id": "x-1", "displayId": "X-1", "kind": "control", "title": "Example", "groupId": "x", "sortKey": "1",
         "statement": [{"text": "Do it."}], "sourceUrl": "https://csrc.nist.gov/x"\(extra)}
        """
        return try JSONDecoder().decode(Requirement.self, from: Data(json.utf8))
    }

    private func withChecks() throws -> Requirement {
        try requirement("""
        , "objectives": [{"label": "a", "items": [{"label": "a[01]", "text": "accounts are created;"},
                                                   {"label": "a[02]", "text": "{{param:p1}} are notified; and"}]},
                         {"text": "use is monitored."}],
          "evidenceExamples": ["access control policy", "IT procedures"], "interviewExamples": ["system administrators"],
          "editorial": {"question": "Q?", "whyItMatters": "W", "doneLooksLike": "D", "nextSteps": ["One", "Two"],
                        "evidence": ["Unused"], "reviewed": false}
        """)
    }

    private func csfLike() throws -> Requirement {
        try requirement("""
        , "examples": [{"label": "Ex1", "text": "Share the mission"}],
          "editorial": {"question": "Q?", "whyItMatters": "W", "doneLooksLike": "D", "nextSteps": ["One", "Two"],
                        "evidence": ["Mission statement"], "reviewed": false}
        """)
    }

    private let t0 = Date(timeIntervalSinceReferenceDate: 1_000)

    @Test("Steps and NIST checks become items with stable IDs and readable text")
    func items() throws {
        let list = try withChecks().checklist()
        #expect(list.steps.map(\.id) == ["step:1", "step:2"])
        #expect(list.checks.map(\.id) == ["check:a[01]", "check:a[02]", "check:#3"])
        #expect(list.checks.map(\.text) == ["Accounts are created.", "{{param:p1}} are notified.", "Use is monitored."])
        #expect(list.progress == ChecklistProgress(done: 0, total: 5))
        #expect(list.nextOpen?.text == "One")
    }

    @Test("NIST's evidence list wins over the app's own, and CSF uses the app's")
    func evidenceIdeas() throws {
        let nist = try withChecks()
        #expect(nist.evidenceIdeas == ["Access control policy", "IT procedures"])
        #expect(nist.evidenceIdeasAreFromNIST)
        #expect(nist.peopleToAsk == ["System administrators"])
        let csf = try csfLike()
        #expect(csf.evidenceIdeas == ["Mission statement"])
        #expect(!csf.evidenceIdeasAreFromNIST)
    }

    @Test("Meeting every check supports Implemented, whatever the steps say")
    func checksDecide() throws {
        let r = try withChecks()
        var marks = ChecklistMarks()
        for id in ["check:a[01]", "check:a[02]"] { marks.setDone(id, true, now: t0) }
        #expect(!r.checklist(marks).supportsImplemented)
        marks.setDone("check:#3", true, now: t0)
        #expect(r.checklist(marks).supportsImplemented)
        #expect(r.checklist(marks).progress == ChecklistProgress(done: 3, total: 5))
    }

    @Test("Examples are optional: they do not count toward progress or completion")
    func examplesAreOptional() throws {
        let r = try csfLike()
        var marks = ChecklistMarks()
        marks.setDone("example:Ex1", true, now: t0)
        #expect(r.checklist(marks).examples.first?.isDone == true)
        #expect(r.checklist(marks).progress == ChecklistProgress(done: 0, total: 2))
        marks.setDone("example:Ex1", false, now: t0)
        marks.setDone("step:1", true, now: t0)
        marks.setDone("step:2", true, now: t0)
        #expect(r.checklist(marks).supportsImplemented)
    }

    @Test("A requirement with nothing to work through never looks complete")
    func emptyChecklist() throws {
        let list = try requirement("").checklist()
        #expect(list.all.isEmpty)
        #expect(!list.supportsImplemented)
        #expect(list.nextOpen == nil)
    }

    @Test("Custom steps are trimmed, kept in order, counted, and removable")
    func customSteps() throws {
        let r = try csfLike()
        var marks = ChecklistMarks()
        let blank = marks.addStep("   ")
        #expect(blank == nil)
        let added = marks.addStep(" Call the landlord ", now: t0)
        let first = try #require(added)
        marks.addStep("Order locks", now: t0.addingTimeInterval(1))
        #expect(r.checklist(marks).steps.map(\.text) == ["One", "Two", "Call the landlord", "Order locks"])
        #expect(r.checklist(marks).progress.total == 4)
        marks.removeStep(first, now: t0.addingTimeInterval(2))
        #expect(r.checklist(marks).steps.map(\.text) == ["One", "Two", "Order locks"])
        #expect(marks.all.first { $0.id == first }?.text == nil, "Deleted text is not kept")
    }

    @Test("Progress survives encoding, and unreadable data means no progress")
    func encoding() {
        var marks = ChecklistMarks()
        #expect(marks.encoded == nil)
        marks.setDone("step:1", true, now: Date())
        marks.addStep("Mine", now: Date())
        #expect(ChecklistMarks(data: marks.encoded) == marks)
        #expect(ChecklistMarks(data: Data("junk".utf8)).isEmpty)
        #expect(ChecklistMarks(data: nil).isEmpty)
    }

    @Test("Merging combines two people's progress, and the newest change to an item wins")
    func merge() throws {
        var mine = ChecklistMarks()
        mine.setDone("step:1", true, now: t0)
        mine.setDone("step:2", true, now: t0)
        let added = mine.addStep("Shared step", now: t0)
        let shared = try #require(added)
        var theirs = mine

        mine.removeStep(shared, now: t0.addingTimeInterval(30))
        theirs.setDone("step:3", true, now: t0.addingTimeInterval(10))
        theirs.setDone("step:2", false, now: t0.addingTimeInterval(20))

        let changed = mine.merge(theirs.all)
        #expect(changed == 2)
        #expect(mine.isDone("step:1"))
        #expect(!mine.isDone("step:2"), "Clearing an item carries over too")
        #expect(mine.isDone("step:3"))
        #expect(mine.customSteps.isEmpty, "An older copy does not bring back a deleted step")
        let again = mine.merge(theirs.all)
        #expect(again == 0, "Merging again changes nothing")
    }

    @Test("Backups written before checklists still open")
    func olderBackupRecord() throws {
        let record = ResponseRecord(frameworkID: "f", requirementID: "r", status: .implemented, notApplicableReason: "",
                                    owner: "", targetDate: nil, notes: "", targetStatusRaw: nil, priorityRaw: nil,
                                    appliedFromFrameworkID: nil, appliedFromRequirementID: nil, createdAt: t0,
                                    updatedAt: t0, evidenceIDs: [])
        let data = try JSONEncoder().encode(record)
        #expect(!String(decoding: data, as: UTF8.self).contains("checklist"))
        #expect(try JSONDecoder().decode(ResponseRecord.self, from: data).checklist == nil)
    }

    @Test("Every bundled requirement has something to work through and evidence to look for")
    func bundledContent() async throws {
        let store = TestContent.store
        // NIST publishes no Examine list for these three.
        let withoutIdeas: Set<String> = ["pm-12", "03.01.22", "03.14.03"]
        for id in ["csf-2.0", "sp800-53r5", "sp800-171r3"] {
            for r in try await store.framework(id).requirements {
                #expect(!r.checklist().counted.isEmpty, "\(id) \(r.id) has an empty checklist")
                #expect(r.evidenceIdeas.isEmpty == withoutIdeas.contains(r.id), "\(id) \(r.id) evidence ideas")
            }
        }
    }
}
