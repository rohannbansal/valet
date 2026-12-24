import Testing
@testable import ValetCore

@Test func sectionsAreInSidebarOrder() {
    #expect(AppSection.allCases.map(\.title) == ["Today", "Tasks", "Ideas", "Overnight", "Work", "Tidy", "Memory", "Activity", "Usage", "Settings"])
}

@Test func theSidebarListHoldsEverySectionButSettings() {
    #expect(AppSection.listed == [.today, .tasks, .ideas, .overnight, .work, .tidy, .memory, .activity, .usage])
}
