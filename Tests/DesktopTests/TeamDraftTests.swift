import Foundation
import Testing
@testable import Desktop

private func navigationPlan(title: String = "Release", step: String = "Check") -> TeamPlan {
    TeamPlan(revision: 1, title: title, steps: [
        .init(id: "check", title: step, status: .running, job: nil, checkpoints: 1)
    ], ready: [], blocked: [], running: ["check"], interrupted: [], done: [])
}

@MainActor
@Test func planDraftKeepsTeamSheetAcrossNavigation() {
    let plan = navigationPlan()
    var drafts = TeamPlanDrafts()
    #expect(!drafts.hasDraft)
    #expect(!TeamPanel.hasPendingDraft(roster: false, plan: drafts.hasDraft))

    drafts.set("Review before publishing", for: "check")
    #expect(drafts.hasDraft && drafts.text(for: "check") == "Review before publishing")
    #expect(TeamPanel.hasPendingDraft(roster: false, plan: drafts.hasDraft))

    drafts.retain(previous: plan, next: plan)
    #expect(drafts.hasDraft && drafts.text(for: "check") == "Review before publishing")

    drafts.retain(previous: plan, next: navigationPlan(step: "Verify"))
    #expect(drafts.text(for: "check").isEmpty)
    #expect(drafts.detached == ["Release / Check\nReview before publishing"])
    #expect(TeamPanel.hasPendingDraft(roster: false, plan: drafts.hasDraft))
    #expect(TeamPanel.hasPendingDraft(roster: true, plan: false))
}

@Test func unsentPlanNotesNeverFollowAReusedIDAndOnlyReviewedNotesAreDiscarded() {
    let old = navigationPlan()
    let new = navigationPlan(title: "New project")
    var drafts = TeamPlanDrafts()
    drafts.set("Old note", for: "check")
    drafts.retain(previous: old, next: new)
    let shown = drafts.detached
    #expect(shown == ["Release / Check\nOld note"])
    #expect(drafts.text(for: "check").isEmpty)
    drafts.set("New note", for: "check")
    drafts.retain(previous: new, next: old)
    drafts.discardShown(shown)
    #expect(drafts.detached == ["New project / Check\nNew note"])
    drafts.discardShown(shown)
    #expect(drafts.hasDraft && drafts.text(for: "check").isEmpty)
    drafts.discardShown(drafts.detached)
    #expect(!drafts.hasDraft)
}

@Test func clearingAPlanDraftRemovesThePendingEdit() {
    var drafts = TeamPlanDrafts()
    drafts.set("Keep this", for: "check")
    drafts.set("", for: "check")
    #expect(!drafts.hasDraft && drafts.text(for: "check").isEmpty)
}

@Test func teamReadinessExplainsTheNextStepWithoutExposingReportData() {
    #expect(TeamReadiness.issue("ready",github:true) == nil)
    let codes = ["folder", "repository", "commit", "origin", "gh", "git"]
    let messages = codes.compactMap { TeamReadiness.issue($0,github:true)?.errorDescription }
    #expect(Set(messages).count == codes.count)
    #expect(TeamReadiness.issue("repository",github:false)?.errorDescription != TeamReadiness.issue("repository",github:true)?.errorDescription)
    #expect(TeamReadiness.issue("https://private-token@github.com",github:true)?.errorDescription?.contains("private-token") == false)
    #expect(TeamReadiness.issue(nil,github:false) != nil)
}
