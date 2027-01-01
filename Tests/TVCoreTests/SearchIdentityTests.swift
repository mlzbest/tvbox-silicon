import Foundation
import Testing
@testable import TVCore

@MainActor @Test func eligibleSearchUsesFirstEligibleSourceForEachIdentity() {
    let first = Site(key: "same", name: "first", type: 1, api: "https://one.invalid", raw: [:])
    let duplicate = Site(key: "same", name: "second", type: 1, api: "https://two.invalid", raw: [:])
    let namespaced = Site(key: "other:same", name: "other subscription", type: 1, api: "https://three.invalid", raw: [:])
    let result = SearchModel.eligible([first, duplicate, namespaced], jarURL: nil, excluding: { _ in false })
    #expect(result.map(\.name) == ["first", "other subscription"])
    let filtered = SearchModel.eligible([first, duplicate], jarURL: nil, excluding: { $0.name == "first" })
    #expect(filtered.map(\.name) == ["second"])
}

@MainActor @Test func duplicateVideosKeepFirstCardInSourceOrder() {
    let site = Site(key: "one", name: "one", type: 1, api: "https://one.invalid", raw: [:])
    let model = SearchModel()
    let page = CatalogPage(json: ["list": .array([
        .object(["vod_id": .string("a"), "vod_name": .string("first")]),
        .object(["vod_id": .string("a"), "vod_name": .string("duplicate")]),
        .object(["vod_id": .string("b"), "vod_name": .string("last")])
    ])], origin: URL(string: "https://one.invalid")!)
    model.results = [SearchSourceResult(site: site, page: page, error: nil)]
    #expect(model.videos(for: site.id).map(\.name) == ["first", "last"])
}

/// With "search only the chosen source" on and that source paused for failing, the choice was
/// dropped because it was not among the unpaused sources, and the search asked every source
/// instead. The choice now survives while the source is in the subscription at all.
@MainActor @Test func aPausedChosenSourceStaysChosenAndAsksNothingElse() throws {
    let chosen = Site(key: "chosen", name: "Chosen", type: 1, api: "https://chosen.invalid", raw: [:])
    let other = Site(key: "other", name: "Other", type: 1, api: "https://other.invalid", raw: [:])
    let suite = "search.restricted." + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    defaults.set(true, forKey: SearchModel.restrictsKey)
    // `eligible` holds both; only `other` is unpaused, as `search` splits them. With the
    // restriction on the paused choice stays; with it off it is dropped, as before, so results
    // are not filtered to a chipless source that was never asked.
    #expect(SearchModel.selection(chosen.id, eligible: [chosen, other], paused: [chosen.id], defaults: defaults) == chosen.id)
    #expect(SearchModel.selection("gone", eligible: [chosen, other], paused: [chosen.id], defaults: defaults) == nil)
    #expect(SearchModel.selection(nil, eligible: [chosen, other], paused: [chosen.id], defaults: defaults) == nil)
    defaults.set(false, forKey: SearchModel.restrictsKey)
    #expect(SearchModel.selection(chosen.id, eligible: [chosen, other], paused: [chosen.id], defaults: defaults) == nil)
    #expect(SearchModel.selection(other.id, eligible: [chosen, other], paused: [chosen.id], defaults: defaults) == other.id)
    defaults.set(true, forKey: SearchModel.restrictsKey)
    // The paused chosen source is not among the sites to ask, and nothing else is asked either.
    #expect(SearchModel.restricted([other], to: chosen.id, defaults: defaults).isEmpty)
    #expect(SearchModel.restricted([chosen, other], to: chosen.id, defaults: defaults).map(\.id) == [chosen.id])
    // No choice (the source left the subscription) still leaves every source in, as before.
    #expect(SearchModel.restricted([other], to: nil, defaults: defaults).map(\.id) == [other.id])
    defaults.set(false, forKey: SearchModel.restrictsKey)
    #expect(SearchModel.restricted([chosen, other], to: chosen.id, defaults: defaults).count == 2)
}

/// The call site itself: `search` with the restriction on and the chosen source paused asks
/// nothing and keeps the choice (reverting the call to pass the unpaused sites would ask the
/// healthy source instead). The chosen key and origin are unique to this run, so the standard
/// defaults and `SourceHealth.shared` records it touches cannot steer another test's search:
/// no other subscription holds that key, and a choice not in a subscription is dropped.
@MainActor @Test func searchWithAPausedChosenSourceAsksNothing() throws {
    let stamp = UUID().uuidString
    let chosenKey = "chosen-\(stamp)"
    let base = URL(string: "https://paused-\(stamp).example/config.json")!
    let sub = try Subscription.parse(Data("""
    {"sites":[{"key":"\(chosenKey)","type":1,"api":"https://chosen.invalid"},\
    {"key":"healthy-\(stamp)","type":1,"api":"https://healthy.invalid"}]}
    """.utf8), origin: base)
    let healthKey = SourceHealth.key(origin: base, sourceKey: chosenKey)
    SourceHealth.shared.recordFailure(key: healthKey)
    SourceHealth.shared.recordFailure(key: healthKey)
    #expect(SourceHealth.shared.paused(sub.sites[0], origin: base))

    let defaults = UserDefaults.standard
    let oldRestricts = defaults.object(forKey: SearchModel.restrictsKey)
    let oldSource = defaults.object(forKey: "searchSource")
    defer {
        if let oldRestricts { defaults.set(oldRestricts, forKey: SearchModel.restrictsKey) }
        else { defaults.removeObject(forKey: SearchModel.restrictsKey) }
        if let oldSource { defaults.set(oldSource, forKey: "searchSource") }
        else { defaults.removeObject(forKey: "searchSource") }
    }
    defaults.set(true, forKey: SearchModel.restrictsKey)
    defaults.set(chosenKey, forKey: "searchSource")

    let model = SearchModel(store: nil)
    model.search("movie", config: sub)
    #expect(model.selectedSource == chosenKey)
    #expect(model.total == 0)
    #expect(model.paused.map(\.id) == [chosenKey])
    #expect(!model.everyEligiblePaused)
    model.reset()
}
