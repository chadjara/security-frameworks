import FrameworkKit
import SwiftData
import SwiftUI

/// The working part of a requirement: steps to take, then what to verify (NIST's assessment
/// objectives) or, for CSF, NIST's implementation examples.
struct ChecklistSections: View {
    @Bindable var assessment: Assessment
    let framework: Framework
    let requirement: Requirement
    let status: RequirementStatus
    let onImplemented: () -> Void

    @Environment(\.modelContext) private var context
    @State private var showAllChecks = false

    /// Longer lists start collapsed so evidence and ownership stay within reach.
    private static let collapsedCount = 6

    private var ref: RequirementRef { RequirementRef(frameworkID: framework.id, requirementID: requirement.id) }
    private var service: AssessmentService { AssessmentService(context: context) }

    var body: some View {
        let list = requirement.checklist(assessment.checklistMarks(for: ref))
        let isOpen = status == .notStarted || status == .inProgress

        // Suggested steps are for work still to do. Once a requirement is implemented they stay only
        // if someone used them.
        let showsSteps = isOpen || list.steps.contains { $0.isDone || $0.kind == .custom }
        // Without suggested steps, NIST's checks are the place to start.
        let checksFirst = !list.checks.isEmpty && !list.steps.contains { $0.kind == .step }

        if showsSteps && !checksFirst {
            stepsSection(list, isOpen: isOpen)
        }
        if !list.checks.isEmpty {
            checksSection(list, isOpen: isOpen)
        }
        if showsSteps && checksFirst {
            stepsSection(list, isOpen: isOpen)
        }

        if !list.examples.isEmpty {
            Section {
                ForEach(list.examples) { row($0) }
            } header: {
                SectionHeader("Ways to do it")
            } footer: {
                Text("Check any your organization already does. NIST offers these as examples, not requirements, so they do not count toward progress.")
                    .font(.dsFootnote)
            }
        }
    }

    // MARK: Steps

    private func stepsSection(_ list: Checklist, isOpen: Bool) -> some View {
        Section {
            ForEach(list.steps) { item in
                row(item)
                    .swipeActions {
                        if item.kind == .custom { deleteButton(item) }
                    }
                    .contextMenu {
                        if item.kind == .custom { deleteButton(item) }
                    }
            }
            AddStepField { service.addStep($0, for: ref, in: assessment) }
            if isOpen && list.checks.isEmpty && list.supportsImplemented {
                ReadyPrompt(message: "Every step is done. If this matches what done looks like, mark it as implemented.",
                            action: onImplemented)
            }
        } header: {
            ChecklistHeader(title: "Steps to take", progress: list.stepProgress)
        }
    }

    // MARK: Checks

    private func checksSection(_ list: Checklist, isOpen: Bool) -> some View {
        let collapses = list.checks.count > Self.collapsedCount + 2
        let visible = collapses && !showAllChecks ? Array(list.checks.prefix(Self.collapsedCount)) : list.checks
        return Section {
            ForEach(visible) { row($0) }
            if collapses {
                Button(showAllChecks ? "Show Fewer" : "Show All \(list.checks.count) Checks") { showAllChecks.toggle() }
                    .font(.dsBody)
                    .accessibilityIdentifier("showAllChecks")
            }
            if isOpen && list.supportsImplemented {
                ReadyPrompt(message: "Every check is met.", action: onImplemented)
            }
            if !requirement.peopleToAsk.isEmpty {
                DisclosureGroup("People to ask (\(requirement.peopleToAsk.count))") {
                    ForEach(requirement.peopleToAsk, id: \.self) { person in
                        Text(person).font(.dsCallout).foregroundStyle(Color.dsTextSecondary)
                    }
                }
                .font(.dsBody)
            }
        } header: {
            HStack(alignment: .firstTextBaseline) {
                ChecklistHeader(title: "What to verify", progress: list.checkProgress)
                Menu {
                    Button("Check All") { set(list.checks, done: true) }
                    Button("Clear All") { set(list.checks, done: false) }
                } label: {
                    Image(systemName: "ellipsis.circle").font(.dsBody)
                }
                .textCase(nil)
                .accessibilityLabel("Check or clear all")
            }
        } footer: {
            Text("From NIST's assessment procedures. Check each statement that is true for your organization today.")
                .font(.dsFootnote)
        }
    }

    // MARK: Rows

    private func row(_ item: ChecklistItem) -> some View {
        ChecklistRow(text: ParameterText.attributed(item.text, scope: scope(for: item), values: values(for: item)),
                     isDone: item.isDone) {
            set([item], done: !item.isDone)
        }
        .accessibilityIdentifier("item.\(item.kind == .custom ? "custom" : item.id)")
    }

    private func deleteButton(_ item: ChecklistItem) -> some View {
        Button(role: .destructive) {
            service.removeStep(item.id, for: ref, in: assessment)
        } label: {
            Label("Delete Step", systemImage: "trash")
        }
    }

    private func set(_ items: [ChecklistItem], done: Bool) {
        service.setChecklistItems(items.map(\.id), done: done, for: ref, in: assessment)
    }

    // Only NIST text has parameters; skip the lookups for everything else.
    private func scope(for item: ChecklistItem) -> [String: Parameter] {
        item.kind == .check ? framework.parameterScope(for: requirement) : [:]
    }

    private func values(for item: ChecklistItem) -> [String: String] {
        item.kind == .check ? assessment.parameterValueMap(frameworkID: framework.id) : [:]
    }
}

/// A line that can be checked off.
struct ChecklistRow: View {
    let text: AttributedString
    let isDone: Bool
    let toggle: () -> Void

    var body: some View {
        Button(action: toggle) {
            HStack(alignment: .firstTextBaseline, spacing: DS.Space.s) {
                Image(systemName: isDone ? "checkmark.circle.fill" : "circle")
                    .font(.dsBody.weight(.semibold))
                    .foregroundStyle(isDone ? Color.dsImplemented : Color.dsTextTertiary)
                Text(text)
                    .font(.dsBody)
                    .foregroundStyle(isDone ? Color.dsTextSecondary : Color.dsTextPrimary)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            .padding(.vertical, DS.Space.xxs)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isDone ? .isSelected : [])
        .accessibilityHint(isDone ? "Clears this item" : "Checks this item off")
        .sensoryFeedback(.selection, trigger: isDone)
    }
}

/// A section title with "2 of 5" at the trailing edge.
struct ChecklistHeader: View {
    let title: String
    let progress: ChecklistProgress

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            SectionHeader(title)
            Spacer(minLength: DS.Space.xs)
            if progress.total > 0 {
                Text("\(progress.done) of \(progress.total)")
                    .font(.dsFootnote.monospacedDigit())
                    .foregroundStyle(progress.isComplete ? Color.dsImplemented : Color.dsTextSecondary)
                    .textCase(nil)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// Inline field for the user's own steps.
private struct AddStepField: View {
    let onAdd: (String) -> Void
    @State private var text = ""
    @FocusState private var focused: Bool

    private var isBlank: Bool { text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var body: some View {
        HStack(spacing: DS.Space.s) {
            Image(systemName: "plus.circle")
                .font(.dsBody.weight(.semibold))
                .foregroundStyle(Color.dsAccent)
                .accessibilityHidden(true)
            TextField("Add your own step", text: $text)
                .font(.dsBody)
                .focused($focused)
                .submitLabel(.done)
                .onSubmit(add)
                .accessibilityIdentifier("addStep")
            if !isBlank {
                Button("Add", action: add)
                    .font(.dsButtonSmall)
                    .buttonStyle(.borderless)
                    .accessibilityIdentifier("addStepButton")
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { focused = true }
    }

    private func add() {
        guard !isBlank else { return }
        onAdd(text)
        text = ""
    }
}

/// Offered when the checklist supports it. The user still makes the call.
private struct ReadyPrompt: View {
    let message: String
    let action: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.s) {
            Label(message, systemImage: "checkmark.seal")
                .font(.dsCallout)
                .foregroundStyle(Color.dsImplemented)
                .fixedSize(horizontal: false, vertical: true)
            Button(action: action) {
                Text("Mark as Implemented").frame(maxWidth: .infinity)
            }
            .buttonStyle(.dsPrimary)
            .accessibilityIdentifier("markImplemented")
        }
        .padding(.vertical, DS.Space.xs)
    }
}

extension Assessment {
    /// What to do next for an open requirement, as plain text: the first open step or check, or a
    /// reminder to update the status once the checklist supports it.
    func nextAction(for requirement: Requirement, in framework: Framework) -> String? {
        let marks = checklistMarks(for: RequirementRef(frameworkID: framework.id, requirementID: requirement.id))
        let list = requirement.checklist(marks)
        if list.supportsImplemented { return "Confirm this is in place, then mark it as implemented." }
        guard let item = list.nextOpen else { return nil }
        guard item.kind == .check else { return item.text }
        let text = ParameterText.plain(item.text, parameters: framework.parameterScope(for: requirement),
                                       values: parameterValueMap(frameworkID: framework.id))
        return "Verify: \(text)"
    }
}
