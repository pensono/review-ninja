import Foundation
import Testing

@testable import ReviewCore

struct TriageTests {
    @Test func unconfiguredListProducesNoQueries() {
        let list = TriageList(name: "Empty")
        #expect(!list.isConfigured)
        #expect(list.queries.isEmpty)
    }

    @Test func repoListBuildsSingleMultiRepoQueryWithFilters() {
        let list = TriageList(
            name: "Core repos",
            repos: ["acme/web", "acme/api"],
            labels: ["bug", "high priority"],
            drafts: .readyOnly,
            authors: .excludeMe,
            sort: .created,
            query: "-author:dependabot[bot]"
        )
        #expect(list.isConfigured)
        #expect(
            list.queries == [
                #"is:pr is:open archived:false repo:acme/web repo:acme/api draft:false -author:@me label:"bug","high priority" -author:dependabot[bot] sort:created-desc"#
            ])
    }

    @Test func respectsExplicitSortInCustomQuery() {
        let list = TriageList(repos: ["acme/web"], query: "sort:comments-desc")
        #expect(list.queries == ["is:pr is:open archived:false repo:acme/web sort:comments-desc"])
    }

    @Test func splitsMultiplePeopleIntoSeparateQueries() {
        let list = TriageList(repos: ["acme/web"], people: ["alice", "bob"], drafts: .draftsOnly)
        #expect(
            list.queries == [
                "is:pr is:open archived:false repo:acme/web author:alice draft:true sort:updated-desc",
                "is:pr is:open archived:false repo:acme/web author:bob draft:true sort:updated-desc",
            ])
    }

    @Test func excludesPeopleAndLabelsInSingleQuery() {
        let list = TriageList(
            repos: ["acme/web"],
            people: ["dependabot[bot]", "renovate[bot]"],
            peopleMode: .exclude,
            labels: ["wip", "do not merge"],
            labelsMode: .exclude,
            authors: .excludeMe
        )
        #expect(list.isConfigured)
        #expect(
            list.queries == [
                #"is:pr is:open archived:false repo:acme/web -author:@me -author:dependabot[bot] -author:renovate[bot] -label:"wip" -label:"do not merge" sort:updated-desc"#
            ])
    }

    @Test func excludesLabelsAcrossPerPersonQueries() {
        let list = TriageList(
            repos: ["acme/web"],
            people: ["alice", "bob"],
            peopleMode: .include,
            labels: ["wip"],
            labelsMode: .exclude
        )
        #expect(
            list.queries == [
                #"is:pr is:open archived:false repo:acme/web author:alice -label:"wip" sort:updated-desc"#,
                #"is:pr is:open archived:false repo:acme/web author:bob -label:"wip" sort:updated-desc"#,
            ])
    }

    @Test func excludingPeopleAloneDoesNotConfigureList() {
        let list = TriageList(people: ["dependabot[bot]"], peopleMode: .exclude)
        #expect(!list.isConfigured)
        #expect(list.queries.isEmpty)
        #expect(list.displayName == "Untitled list")
    }

    @Test func excludingReposAloneDoesNotConfigureList() {
        let list = TriageList(repos: ["acme/noisy"], reposMode: .exclude)
        #expect(!list.isConfigured)
        #expect(list.queries.isEmpty)
        #expect(list.displayName == "Untitled list")
    }

    @Test func excludesReposAcrossAllRepositories() {
        let list = TriageList(
            repos: ["acme/noisy", "acme/archive"],
            reposMode: .exclude,
            authors: .reviewRequested
        )
        #expect(list.isConfigured)
        #expect(list.displayName == "Review requested")
        #expect(
            list.queries == [
                "is:pr is:open archived:false -repo:acme/noisy -repo:acme/archive review-requested:@me sort:updated-desc"
            ])

        let perPerson = TriageList(
            repos: ["acme/noisy"],
            reposMode: .exclude,
            people: ["alice", "bob"]
        )
        #expect(perPerson.displayName == "alice, bob")
        #expect(
            perPerson.queries == [
                "is:pr is:open archived:false -repo:acme/noisy author:alice sort:updated-desc",
                "is:pr is:open archived:false -repo:acme/noisy author:bob sort:updated-desc",
            ])
    }

    @Test func supportsOrganizationScopeInRepos() {
        let included = TriageList(repos: ["acme/*", "other/web"])
        #expect(included.isConfigured)
        #expect(included.displayName == "acme, web")
        #expect(
            included.queries == [
                "is:pr is:open archived:false org:acme repo:other/web sort:updated-desc"
            ])

        let excluded = TriageList(repos: ["legacy/*"], reposMode: .exclude, authors: .reviewRequested)
        #expect(excluded.isConfigured)
        #expect(excluded.displayName == "Review requested")
        #expect(
            excluded.queries == [
                "is:pr is:open archived:false -org:legacy review-requested:@me sort:updated-desc"
            ])

        #expect(parseRepos("org:acme, foo/*, bar/baz") == ["acme/*", "foo/*", "bar/baz"])
    }

    @Test func decodesLegacyListWithoutFilterModes() throws {
        let json = """
            {"id":"legacy-1","name":"Team","repos":["acme/web"],"people":["alice"],"labels":["bug"],"drafts":"include","authors":"anyone","sort":"updated","query":""}
            """
        let decoded = try JSONDecoder().decode(TriageList.self, from: Data(json.utf8))
        #expect(decoded.id == "legacy-1")
        #expect(decoded.reposMode == .include)
        #expect(decoded.peopleMode == .include)
        #expect(decoded.labelsMode == .include)
        #expect(decoded.titleFilters.isEmpty)
        #expect(decoded.titleFiltersMode == .include)
        #expect(!decoded.useRawQuery)
        #expect(decoded.rawQuery.isEmpty)
    }

    @Test func filtersPullsByTitleSubstringsCaseInsensitively() {
        let depsFix = PullSummary(
            id: "1",
            ref: PullRef(owner: "acme", repo: "web", number: 1),
            title: "fix(deps): move svgo to css-select 7",
            url: nil,
            state: .open,
            isDraft: false,
            author: nil,
            createdAt: Date(timeIntervalSince1970: 100),
            updatedAt: Date(timeIntervalSince1970: 500),
            reviewDecision: nil,
            checkState: nil
        )
        let depsChore = PullSummary(
            id: "2",
            ref: PullRef(owner: "acme", repo: "web", number: 2),
            title: "chore(deps): override vulnerable axios",
            url: nil,
            state: .open,
            isDraft: false,
            author: nil,
            createdAt: Date(timeIntervalSince1970: 200),
            updatedAt: Date(timeIntervalSince1970: 400),
            reviewDecision: nil,
            checkState: nil
        )
        let scraper = PullSummary(
            id: "3",
            ref: PullRef(owner: "acme", repo: "web", number: 3),
            title: "Wait out governor.wyo.gov connection-reset outages",
            url: nil,
            state: .open,
            isDraft: false,
            author: nil,
            createdAt: Date(timeIntervalSince1970: 300),
            updatedAt: Date(timeIntervalSince1970: 300),
            reviewDecision: nil,
            checkState: nil
        )
        let all = [depsFix, depsChore, scraper]

        let includeDeps = TriageList(repos: ["acme/web"], titleFilters: ["(DEPS)"], titleFiltersMode: .include)
        #expect(includeDeps.filterPulls(all).map(\.id) == ["1", "2"])

        let includePartial = TriageList(
            repos: ["acme/web"], titleFilters: ["svgo", "outage"], titleFiltersMode: .include)
        #expect(includePartial.filterPulls(all).map(\.id) == ["1", "3"])

        let excludeDeps = TriageList(repos: ["acme/web"], titleFilters: ["(deps)"], titleFiltersMode: .exclude)
        #expect(excludeDeps.filterPulls(all).map(\.id) == ["3"])

        let rawMode = TriageList(
            repos: ["acme/web"],
            titleFilters: ["(deps)"],
            titleFiltersMode: .exclude,
            useRawQuery: true,
            rawQuery: "is:pr is:open repo:acme/web"
        )
        #expect(rawMode.filterPulls(all).map(\.id) == ["1", "2", "3"])
    }

    @Test func rawQueryRunsVerbatimWithEditableBaseQualifiers() {
        let list = TriageList(
            repos: ["acme/web"],
            authors: .excludeMe,
            useRawQuery: true,
            rawQuery: "is:pr is:merged repo:acme/web sort:created-desc"
        )
        #expect(list.isConfigured)
        #expect(list.queries == ["is:pr is:merged repo:acme/web sort:created-desc"])
        #expect(list.seedRawQuery == "is:pr is:open archived:false repo:acme/web -author:@me sort:updated-desc")

        let emptyRaw = TriageList(repos: ["acme/web"], useRawQuery: true, rawQuery: "   ")
        #expect(!emptyRaw.isConfigured)
        #expect(emptyRaw.queries.isEmpty)
    }

    @Test func seedsRawQueryFromAllVisualFiltersAndParsesBackBestEffort() {
        let visual = TriageList(
            name: "Deps",
            repos: ["acme/web", "acme/*"],
            people: ["dependabot[bot]"],
            peopleMode: .exclude,
            labels: ["bug", "high priority"],
            labelsMode: .include,
            titleFilters: ["(deps)", "bump"],
            titleFiltersMode: .exclude,
            drafts: .readyOnly,
            authors: .excludeMe,
            sort: .created,
            query: "base:main"
        )
        let seeded = visual.seedRawQuery
        #expect(
            seeded
                == #"is:pr is:open archived:false repo:acme/web org:acme draft:false -author:@me -author:dependabot[bot] label:"bug","high priority" -"(deps)" in:title -"bump" in:title base:main sort:created-desc"#
        )

        let parsed = TriageList(name: "Deps").applyingRawQuery(seeded)
        #expect(!parsed.useRawQuery)
        #expect(parsed.repos == ["acme/web", "acme/*"])
        #expect(parsed.reposMode == .include)
        #expect(parsed.people == ["dependabot[bot]"])
        #expect(parsed.peopleMode == .exclude)
        #expect(parsed.labels == ["bug", "high priority"])
        #expect(parsed.labelsMode == .include)
        #expect(parsed.titleFilters == ["(deps)", "bump"])
        #expect(parsed.titleFiltersMode == .exclude)
        #expect(parsed.drafts == .readyOnly)
        #expect(parsed.authors == .excludeMe)
        #expect(parsed.sort == .created)
        #expect(parsed.query == "base:main")

        // Also handles `in:title <term>` order, excluded repos, included people, and unrecognized qualifiers.
        let custom = TriageList().applyingRawQuery(
            #"is:pr is:open -repo:acme/noisy -org:legacy author:alice author:bob -label:"do not merge" in:title scraper draft:true comments:>2"#
        )
        #expect(custom.repos == ["acme/noisy", "legacy/*"])
        #expect(custom.reposMode == .exclude)
        #expect(custom.people == ["alice", "bob"])
        #expect(custom.peopleMode == .include)
        #expect(custom.labels == ["do not merge"])
        #expect(custom.labelsMode == .exclude)
        #expect(custom.titleFilters == ["scraper"])
        #expect(custom.titleFiltersMode == .include)
        #expect(custom.drafts == .draftsOnly)
        #expect(custom.query == "comments:>2")
    }

    @Test func displayNameFallsBackToReposOrScope() {
        #expect(TriageList(name: "My Board", repos: ["acme/web"]).displayName == "My Board")
        #expect(TriageList(repos: ["acme/web"]).displayName == "web")
        #expect(TriageList(repos: ["acme/web", "acme/api", "acme/docs"]).displayName == "web, api, docs")
        #expect(
            TriageList(repos: ["acme/a", "acme/b", "acme/c", "acme/d", "acme/e", "acme/f"]).displayName
                == "a, b, c, d, e + 1 more")
        #expect(TriageList(authors: .reviewRequested).displayName == "Review requested")
    }

    @Test func mergeTriageSearchesDeduplicatesAndSorts() {
        let older = PullSummary(
            id: "1",
            ref: PullRef(owner: "acme", repo: "web", number: 1),
            title: "Older",
            url: nil,
            state: .open,
            isDraft: false,
            author: nil,
            createdAt: Date(timeIntervalSince1970: 100),
            updatedAt: Date(timeIntervalSince1970: 500),
            reviewDecision: nil,
            checkState: nil
        )
        let newer = PullSummary(
            id: "2",
            ref: PullRef(owner: "acme", repo: "web", number: 2),
            title: "Newer",
            url: nil,
            state: .open,
            isDraft: false,
            author: nil,
            createdAt: Date(timeIntervalSince1970: 300),
            updatedAt: Date(timeIntervalSince1970: 200),
            reviewDecision: nil,
            checkState: nil
        )
        let byUpdated = mergeTriageSearches([(2, [older, newer]), (1, [older])], sort: .updated)
        #expect(byUpdated.pulls.map(\.id) == ["1", "2"])

        let byCreated = mergeTriageSearches([(2, [older, newer])], sort: .created)
        #expect(byCreated.pulls.map(\.id) == ["2", "1"])
    }

    @Test func botActorsExposeBracketedSearchLogin() throws {
        let bot = Actor(login: "dependabot", isBot: true)
        #expect(bot.login == "dependabot")
        #expect(bot.searchLogin == "dependabot[bot]")

        let alreadyBracketed = Actor(login: "dependabot[bot]", isBot: true)
        #expect(alreadyBracketed.searchLogin == "dependabot[bot]")

        let human = Actor(login: "alice")
        #expect(human.searchLogin == "alice")

        // Cached Actor JSON written before `isBot` existed still decodes cleanly.
        let decoded = try JSONDecoder().decode(Actor.self, from: Data(#"{"login":"alice"}"#.utf8))
        #expect(decoded == Actor(login: "alice", avatarURL: nil, isBot: false))

        let list = TriageList(people: [bot.searchLogin])
        #expect(
            list.queries == [
                "is:pr is:open archived:false author:dependabot[bot] sort:updated-desc"
            ])
    }

    @Test func formatsTabTitlesByWholeWordsAndForceCapitalizes() {
        #expect(TriageList.formatTabTitle("needs review") == "Needs Review")
        #expect(TriageList.formatTabTitle("needs your review") == "Needs Your")
        #expect(TriageList.formatTabTitle("my open PRs") == "My Open PRs")
        #expect(TriageList.formatTabTitle("frontend polish") == "Frontend Polish")
        #expect(TriageList.formatTabTitle("regbase-research") == "Regbase-resear…")
        #expect(TriageList.formatTabTitle("regbase-research, regbase-api") == "Regbase-resear…")
        #expect(TriageList.formatTabTitle("core, sdk, web-client, mobile") == "Core, Sdk")
        #expect(TriageList.formatTabTitle("   ") == "Untitled")
        #expect(TriageList(name: "team frontend prs").tabTitle == "Team Frontend")
    }

    @Test func reordersVariableWidthHorizontalTabsWithoutOscillation() {
        let widths: [String: Double] = ["wide": 150, "narrow": 50, "mid": 90]
        // Initial origins with baseX=3, spacing=2:
        // wide: [3, 153], narrow: [155, 205] (mid 180), mid: [207, 297] (mid 252)
        let origins = horizontalTabOrigins(order: ["wide", "narrow", "mid"], widths: widths, baseX: 3, spacing: 2)
        #expect(origins["wide"] == 3)
        #expect(origins["narrow"] == 155)
        #expect(origins["mid"] == 207)

        // Dragging "wide" right past "narrow"'s midpoint (180): trailing edge 31+150=181 > 180 swaps.
        let afterFirstSwap = reorderedHorizontalTabs(
            order: ["wide", "narrow", "mid"],
            dragged: "wide",
            draggedMinX: 31,
            widths: widths,
            baseX: 3,
            spacing: 2
        )
        #expect(afterFirstSwap == ["narrow", "wide", "mid"])

        // Holding at the exact same X must NOT oscillate back left ("narrow" is now [3, 53], mid 28; 31 > 28).
        let stableAtSameX = reorderedHorizontalTabs(
            order: afterFirstSwap,
            dragged: "wide",
            draggedMinX: 31,
            widths: widths,
            baseX: 3,
            spacing: 2
        )
        #expect(stableAtSameX == ["narrow", "wide", "mid"])

        // Fast flick across multiple tabs jumps all the way to the end.
        let jumpedToEnd = reorderedHorizontalTabs(
            order: ["wide", "narrow", "mid"],
            dragged: "wide",
            draggedMinX: 140,
            widths: widths,
            baseX: 3,
            spacing: 2
        )
        #expect(jumpedToEnd == ["narrow", "mid", "wide"])

        // Dragging narrow tab leftward across wide tab swaps cleanly and stays stable.
        let movedLeft = reorderedHorizontalTabs(
            order: ["wide", "narrow", "mid"],
            dragged: "narrow",
            draggedMinX: 70,
            widths: widths,
            baseX: 3,
            spacing: 2
        )
        #expect(movedLeft == ["narrow", "wide", "mid"])
        let stableLeft = reorderedHorizontalTabs(
            order: movedLeft,
            dragged: "narrow",
            draggedMinX: 70,
            widths: widths,
            baseX: 3,
            spacing: 2
        )
        #expect(stableLeft == ["narrow", "wide", "mid"])
    }
}
