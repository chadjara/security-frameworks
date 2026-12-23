import Charts
import FrameworkKit
import SwiftData
import SwiftUI

/// Assessment dashboard: progress per framework and group, CSF Current vs Target, SP 800-53B
/// baseline coverage, and the top next steps.
struct OverviewView: View {
    @Bindable var assessment: Assessment
    var selection: Binding<AppRoute?>?
    @Environment(ContentLibrary.self) private var library
    @State private var showingExport = false

    private var frameworks: [Framework] {
        assessment.enabledFrameworkIDs.compactMap(library.framework)
    }

    var body: some View {
        Group {
            if frameworks.isEmpty {
                EmptyStateView(title: "No frameworks turned on",
                               message: "Turn on at least one framework in Explore Frameworks to see progress here.",
                               systemImage: "chart.bar")
            } else if let selection {
                List(selection: selection) { content }
            } else {
                List { content }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Overview")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    showingExport = true
                } label: {
                    Label("Export", systemImage: "square.and.arrow.up")
                }
                .keyboardShortcut("e", modifiers: [.command, .shift])
                .accessibilityIdentifier("exportButton")
            }
        }
        .sheet(isPresented: $showingExport) { ExportSheet(assessment: assessment) }
        .onAppear {
            #if DEBUG
            if UITestRoute.current == .export { showingExport = true }
            #endif
        }
        .accessibilityIdentifier("screen.overview")
    }

    @ViewBuilder
    private var content: some View {
        ForEach(frameworks) { fw in
            let statuses = assessment.statusMap(frameworkID: fw.id)
            let scope = assessment.scope(for: fw.id)
            let progress = ProgressSummary(ids: fw.requirementsInScope(scope).map(\.id), statuses: statuses)
            Section {
                NavigationLink(value: AppRoute.requirements(frameworkID: fw.id)) {
                    FrameworkProgressHeader(framework: fw, scopeText: ScopeDescription.short(scope, framework: fw), progress: progress)
                }
                GroupProgressChart(framework: fw, groups: fw.progressByTopGroup(scope: scope, statuses: statuses))
                if !fw.document.tiers.isEmpty {
                    ProfileChart(summaries: ProfileAnalysis.summarize(fw, facts: assessment.factsMap(frameworkID: fw.id)))
                    NavigationLink(value: AppRoute.csfProfile(frameworkID: fw.id)) {
                        Label("Profiles and Tiers", systemImage: "scope")
                    }
                }
                if fw.hasBaselines {
                    BaselineCoverageChart(framework: fw, scope: scope, rows: fw.progressByBaseline(statuses: statuses))
                }
            } header: {
                SectionHeader(fw.document.shortName)
            }
        }

        let steps = NextStepsEngine.rank(frameworks: frameworks, scopes: assessment.scopes,
                                         facts: assessment.allFacts(), graph: library.mappingGraph)
        Section {
            if steps.isEmpty {
                Label("Every requirement in scope has been addressed.", systemImage: "checkmark.seal")
                    .font(.dsCallout)
                    .foregroundStyle(Color.dsImplemented)
            }
            ForEach(steps.prefix(5)) { step in
                if let fw = library.framework(step.ref.frameworkID), let r = fw.requirement(step.ref.requirementID) {
                    NavigationLink(value: AppRoute.requirement(frameworkID: fw.id, requirementID: r.id)) {
                        NextStepRow(step: step, framework: fw, requirement: r,
                                    action: assessment.nextAction(for: r, in: fw))
                    }
                }
            }
            if steps.count > 5 {
                NavigationLink(value: AppRoute.nextSteps) {
                    Text("All \(steps.count) next steps").font(.dsBody)
                }
            }
        } header: {
            SectionHeader("What to do next")
        }
    }
}

// MARK: - Components

/// Percentage, status breakdown bar, and counts for one framework.
struct FrameworkProgressHeader: View {
    let framework: Framework
    let scopeText: String
    let progress: ProgressSummary

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.s) {
            HStack(alignment: .firstTextBaseline) {
                Text("\(Int((progress.fractionImplemented * 100).rounded()))%")
                    .font(.dsTitle)
                    .foregroundStyle(Color.dsTextPrimary)
                    .dsDisplayTypeCap()
                Text("implemented").font(.dsCallout).foregroundStyle(Color.dsTextSecondary)
                Spacer()
                if framework.hasBaselines {
                    Text(scopeText).font(.dsFootnote).foregroundStyle(Color.dsTextSecondary)
                }
            }
            StatusBreakdownBar(progress: progress)
            StatusLegend(progress: progress)
        }
        .padding(.vertical, DS.Space.xxs)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(framework.document.shortName): \(Int((progress.fractionImplemented * 100).rounded())) percent implemented. \(progress.implemented) implemented, \(progress.inProgress) in progress, \(progress.notStarted) not started, \(progress.notApplicable) not applicable.")
    }
}

/// A single horizontal bar split by status.
struct StatusBreakdownBar: View {
    let progress: ProgressSummary

    private var segments: [(status: RequirementStatus, count: Int)] {
        [RequirementStatus.implemented, .inProgress, .notStarted, .notApplicable].map { ($0, progress.count($0)) }
    }

    var body: some View {
        Chart(segments, id: \.status) { segment in
            BarMark(x: .value("Requirements", segment.count))
                .foregroundStyle(by: .value("Status", segment.status.title))
        }
        .chartForegroundStyleScale(domain: RequirementStatus.chartOrder.map(\.title),
                                   range: RequirementStatus.chartOrder.map(\.chartColor))
        .chartXAxis(.hidden)
        .chartYAxis(.hidden)
        .chartLegend(.hidden)
        .chartXScale(domain: 0...max(progress.total, 1))
        .frame(height: 14)
        .clipShape(RoundedRectangle(cornerRadius: DS.Corner.small / 2, style: .continuous))
        .accessibilityHidden(true)
    }
}

struct StatusLegend: View {
    let progress: ProgressSummary

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: DS.Space.m) { items }
            Grid(alignment: .leading, horizontalSpacing: DS.Space.l, verticalSpacing: DS.Space.xxs) {
                GridRow { item(.implemented); item(.inProgress) }
                GridRow { item(.notStarted); item(.notApplicable) }
            }
            VStack(alignment: .leading, spacing: DS.Space.xxs) { items }
        }
        .font(.dsFootnote.monospacedDigit())
    }

    @ViewBuilder
    private var items: some View {
        ForEach(RequirementStatus.chartOrder) { s in item(s) }
    }

    private func item(_ s: RequirementStatus) -> some View {
        HStack(spacing: DS.Space.xxs) {
            Image(systemName: s.symbolName).foregroundStyle(s == .notStarted ? Color.dsNotStarted : s.color)
            Text("\(progress.count(s)) \(s.title.lowercased())").foregroundStyle(Color.dsTextSecondary)
        }
    }
}

extension RequirementStatus {
    static let chartOrder: [RequirementStatus] = [.implemented, .inProgress, .notStarted, .notApplicable]

    /// Chart fills: status colors, with not started drawn as a light neutral track.
    var chartColor: Color {
        switch self {
        case .notStarted: return Color.dsNotStarted.opacity(0.25)
        default: return color
        }
    }
}

/// Implemented share per CSF Function or control family.
struct GroupProgressChart: View {
    let framework: Framework
    let groups: [GroupProgress]

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.xs) {
            Text("By \(framework.document.groupLevels.first?.singular.lowercased() ?? "group")")
                .font(.dsSubheadline.weight(.semibold))
                .foregroundStyle(Color.dsTextPrimary)
            Chart(groups) { item in
                let label = framework.document.groupLevels.first?.singular ?? "Group"
                // Full-width track, so every row (including 0%) shows its count in one column.
                BarMark(xStart: .value("Start", 0), xEnd: .value("Track", 100),
                        y: .value(label, item.group.displayId), height: .fixed(12))
                    .foregroundStyle(Color.dsNotStarted.opacity(0.18))
                    .cornerRadius(5)
                    .annotation(position: .trailing, spacing: DS.Space.xs) {
                        Text("\(item.progress.implemented)/\(item.progress.applicable)")
                            .font(.dsCaption.monospacedDigit())
                            .foregroundStyle(Color.dsTextSecondary)
                    }
                    .accessibilityHidden(true)
                BarMark(xStart: .value("Start", 0), xEnd: .value("Implemented", item.progress.fractionImplemented * 100),
                        y: .value(label, item.group.displayId), height: .fixed(12))
                    .foregroundStyle(item.progress.isComplete ? Color.dsImplemented : Color.dsAccent)
                    .cornerRadius(5)
                    .accessibilityLabel("\(item.group.displayId) \(item.group.title)")
                    .accessibilityValue("\(item.progress.implemented) of \(item.progress.applicable) implemented")
            }
            .chartXScale(domain: 0...100)
            .chartXAxis(.hidden)
            .chartYAxis {
                AxisMarks(position: .leading) { _ in
                    AxisValueLabel(horizontalSpacing: DS.Space.xs).font(.dsRequirementIDSmall)
                }
            }
            .chartPlotStyle { $0.padding(.trailing, 48) }
            .frame(height: CGFloat(max(groups.count, 1)) * 30 + 8)
        }
        .padding(.vertical, DS.Space.xs)
    }
}

/// CSF Current vs Target per Function.
struct ProfileChart: View {
    let summaries: [ProfileGroupSummary]

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.xs) {
            Text("Current vs Target").font(.dsSubheadline.weight(.semibold)).foregroundStyle(Color.dsTextPrimary)
            Chart {
                ForEach(summaries) { s in
                    BarMark(x: .value("Outcomes", s.targeted), y: .value("Function", s.groupID), height: .fixed(10))
                        .foregroundStyle(by: .value("Profile", "Target"))
                        .position(by: .value("Profile", "Target"))
                        .cornerRadius(5)
                        .accessibilityLabel("\(s.title) target")
                        .accessibilityValue("\(s.targeted) outcomes")
                    BarMark(x: .value("Outcomes", s.achieved), y: .value("Function", s.groupID), height: .fixed(10))
                        .foregroundStyle(by: .value("Profile", "Current"))
                        .position(by: .value("Profile", "Current"))
                        .cornerRadius(5)
                        .accessibilityLabel("\(s.title) current")
                        .accessibilityValue("\(s.achieved) outcomes")
                }
            }
            .chartForegroundStyleScale(["Target": Color.dsAccent.opacity(0.3), "Current": Color.dsAccent])
            .chartLegend(position: .top, alignment: .leading)
            .chartYAxis {
                AxisMarks(position: .leading) { _ in
                    AxisValueLabel(horizontalSpacing: DS.Space.xs).font(.dsRequirementIDSmall)
                }
            }
            .chartXAxis {
                AxisMarks { value in
                    AxisGridLine()
                    AxisValueLabel().font(.dsCaption)
                }
            }
            .frame(height: CGFloat(summaries.count) * 36 + 56)
            .accessibilityElement(children: .contain)
            Text("Current counts targeted outcomes that are implemented. Set the Target Profile in Profiles and Tiers.")
                .font(.dsFootnote)
                .foregroundStyle(Color.dsTextSecondary)
        }
        .padding(.vertical, DS.Space.xs)
    }
}

/// Implemented share of each SP 800-53B baseline, with the selected baseline marked.
struct BaselineCoverageChart: View {
    let framework: Framework
    let scope: ScopeSelection
    let rows: [(baseline: Baseline, progress: ProgressSummary)]

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.xs) {
            Text("Baseline coverage").font(.dsSubheadline.weight(.semibold)).foregroundStyle(Color.dsTextPrimary)
            Chart(rows, id: \.baseline.id) { row in
                BarMark(xStart: .value("Start", 0), xEnd: .value("Track", 100),
                        y: .value("Baseline", row.baseline.title), height: .fixed(12))
                    .foregroundStyle(Color.dsNotStarted.opacity(0.18))
                    .cornerRadius(5)
                    .annotation(position: .trailing, spacing: DS.Space.xs) {
                        Text("\(row.progress.implemented)/\(row.progress.applicable)")
                            .font(.dsCaption.monospacedDigit())
                            .foregroundStyle(Color.dsTextSecondary)
                    }
                    .accessibilityHidden(true)
                BarMark(xStart: .value("Start", 0), xEnd: .value("Implemented", row.progress.fractionImplemented * 100),
                        y: .value("Baseline", row.baseline.title), height: .fixed(12))
                    .foregroundStyle(isSelected(row.baseline) ? Color.dsAccent : Color.dsAccent.opacity(0.4))
                    .cornerRadius(5)
                    .accessibilityLabel("\(row.baseline.title) baseline")
                    .accessibilityValue("\(row.progress.implemented) of \(row.progress.applicable) implemented")
            }
            .chartXScale(domain: 0...100)
            .chartXAxis(.hidden)
            .chartYAxis {
                AxisMarks(position: .leading) { _ in
                    AxisValueLabel(horizontalSpacing: DS.Space.xs).font(.dsCaption)
                }
            }
            .chartPlotStyle { $0.padding(.trailing, 56) }
            .frame(height: CGFloat(rows.count) * 30 + 8)
            Text("Shows progress against every SP 800-53B baseline, whichever one this assessment uses. Darker bars are in scope.")
                .font(.dsFootnote)
                .foregroundStyle(Color.dsTextSecondary)
        }
        .padding(.vertical, DS.Space.xs)
    }

    private func isSelected(_ b: Baseline) -> Bool {
        scope.baselineID == b.id || scope.additiveBaselineIDs.contains(b.id)
    }
}

/// One ranked next step: the requirement, what to do about it, and why it ranks here.
struct NextStepRow: View {
    let step: NextStep
    let framework: Framework
    let requirement: Requirement
    var action: String?

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.xxs) {
            HStack(alignment: .firstTextBaseline, spacing: DS.Space.xs) {
                Text(framework.document.shortName).font(.dsFootnote.weight(.medium)).foregroundStyle(Color.dsTextSecondary)
                RequirementIDLabel(id: requirement.displayId, size: .small)
                Spacer(minLength: DS.Space.xs)
                Image(systemName: step.status.symbolName).foregroundStyle(step.status.color)
                    .accessibilityLabel(step.status.title)
            }
            Text(requirement.title)
                .font(action == nil ? .dsBody : .dsFootnote)
                .foregroundStyle(action == nil ? Color.dsTextPrimary : Color.dsTextSecondary)
                .lineLimit(2)
            if let action {
                Text(action).font(.dsBody).foregroundStyle(Color.dsTextPrimary).lineLimit(3)
            }
            if !step.reasons.isEmpty {
                Text(step.reasons.map(Self.text).joined(separator: " · "))
                    .font(.dsFootnote)
                    .foregroundStyle(step.reasons.contains(where: Self.isOverdue) ? Color.dsDestructive : Color.dsTextSecondary)
            }
        }
        .padding(.vertical, DS.Space.xxs)
        .accessibilityElement(children: .combine)
    }

    static func isOverdue(_ r: NextStep.Reason) -> Bool {
        if case .overdue = r { return true }
        return false
    }

    static func text(_ reason: NextStep.Reason) -> String {
        switch reason {
        case .overdue(let d): return "Overdue since \(d.formatted(date: .abbreviated, time: .omitted))"
        case .dueSoon(let d): return "Due \(d.formatted(date: .abbreviated, time: .omitted))"
        case .inProgress: return "In progress"
        case .priority(let p): return "\(p.title) priority"
        case .foundational: return "Foundation for other work"
        case .coversMapped(let n): return "Related to \(n) open requirement\(n == 1 ? "" : "s") in other frameworks"
        }
    }
}

/// Every open requirement across enabled frameworks, in priority order.
struct NextStepsView: View {
    @Bindable var assessment: Assessment
    var selection: Binding<AppRoute?>?
    @Environment(ContentLibrary.self) private var library
    @State private var frameworkFilter: String?
    @State private var ownerFilter: OwnerFilter = .anyone

    enum OwnerFilter: Hashable {
        case anyone, unassigned
        case owner(String)
    }

    private var owners: [String] {
        Set(assessment.responses.map { Self.normalized($0.owner) }.filter { !$0.isEmpty })
            .sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }

    private static func normalized(_ owner: String) -> String { owner.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func matchesOwner(_ step: NextStep) -> Bool {
        guard ownerFilter != .anyone else { return true }
        let owner = Self.normalized(assessment.response(for: step.ref)?.owner ?? "")
        if case .owner(let name) = ownerFilter { return owner == name }
        return owner.isEmpty
    }

    private var isFiltered: Bool { frameworkFilter != nil || ownerFilter != .anyone }

    var body: some View {
        let frameworks = assessment.enabledFrameworkIDs.compactMap(library.framework)
        let steps = NextStepsEngine.rank(frameworks: frameworks, scopes: assessment.scopes,
                                         facts: assessment.allFacts(), graph: library.mappingGraph)
            .filter { (frameworkFilter == nil || $0.ref.frameworkID == frameworkFilter) && matchesOwner($0) }
        Group {
            if steps.isEmpty {
                if isFiltered {
                    EmptyStateView(title: "No matching next steps",
                                   message: "Nothing open matches the current filter.",
                                   systemImage: "line.3.horizontal.decrease.circle") {
                        Button("Show All") { frameworkFilter = nil; ownerFilter = .anyone }.buttonStyle(.dsSecondary)
                    }
                } else {
                    EmptyStateView(title: frameworks.isEmpty ? "No frameworks turned on" : "Nothing open",
                                   message: frameworks.isEmpty
                                       ? "Turn on a framework to get a prioritized list of what to do next."
                                       : "Every requirement in scope is implemented or not applicable.",
                                   systemImage: "checkmark.seal")
                }
            } else if let selection {
                List(selection: selection) { rows(steps) }
            } else {
                List { rows(steps) }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Next Steps")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    Picker("Framework", selection: $frameworkFilter) {
                        Text("All Frameworks").tag(String?.none)
                        ForEach(frameworks) { fw in Text(fw.document.shortName).tag(Optional(fw.id)) }
                    }
                    if !owners.isEmpty {
                        Picker("Owner", selection: $ownerFilter) {
                            Text("Anyone").tag(OwnerFilter.anyone)
                            Text("No Owner").tag(OwnerFilter.unassigned)
                            ForEach(owners, id: \.self) { Text($0).tag(OwnerFilter.owner($0)) }
                        }
                    }
                } label: {
                    Label("Filter", systemImage: !isFiltered ? "line.3.horizontal.decrease.circle" : "line.3.horizontal.decrease.circle.fill")
                }
            }
        }
        .accessibilityIdentifier("screen.nextSteps")
    }

    @ViewBuilder
    private func rows(_ steps: [NextStep]) -> some View {
        Section {
            ForEach(steps) { step in
                if let fw = library.framework(step.ref.frameworkID), let r = fw.requirement(step.ref.requirementID) {
                    NavigationLink(value: AppRoute.requirement(frameworkID: fw.id, requirementID: r.id)) {
                        NextStepRow(step: step, framework: fw, requirement: r,
                                    action: assessment.nextAction(for: r, in: fw))
                    }
                }
            }
        } header: {
            SectionHeader("\(steps.count) open")
        } footer: {
            Text("Ordered by overdue target dates, work in progress, your CSF priorities, foundational policies, and how many related requirements in other frameworks the same work supports.")
                .font(.dsFootnote)
        }
    }
}
