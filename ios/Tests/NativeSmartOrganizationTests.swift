import Foundation

@MainActor func testSmartOrganization(_ session: NativeSession) async throws {
    typealias JSON = [String: Any]
    func object<T: Decodable>(_ value: JSON) throws -> T {
        try JSONDecoder().decode(T.self, from: JSONSerialization.data(withJSONObject: value))
    }
    func mock(_ id: Int, day: String = "2026-12-24", time: String? = nil) -> JSON {
        let file: JSON = ["id": id, "file_role": "original", "file_size": 512,
                          "original_filename": "test.jpg", "mime_type": "image/jpeg", "sha256": "synthetic-\(id)"]
        let clock = time ?? String(format: "08:%02d:%02d", id / 2, id % 2 * 30)
        var row: JSON = ["id": id, "kind": "media", "timeline_day": day, "media_type": "photo",
                         "files": [file], "tags": ["海滩"], "taken_at_local": day + "T" + clock,
                         "is_favorite": id == 3, "owner_id": 1, "link_share_allowed": id != 3]
        if id <= 6 { row["capture_stack"] = "burst" }
        return row
    }
    let source = (1...86).map { mock($0) }
    let decoded: [NativeTimelineItem] = try source.map { try object($0) }
    let plans = NativeHighlight.stories(decoded.reversed(), clarity: [4: 5, 3: 4])
    precondition(plans.count == 1 && plans[0].title == "海边的一天")
    let plan = plans[0]
    precondition(plan.recommended.count == 12 && plan.suggested[0].id == 3 && plan.shots.count == 86)
    precondition(plan.siblings(of: plan.shots[0]).count == 6 && plan.suggested[0].reason.contains("收藏"))
    precondition(plan.recommended.intersection(Set(1...6)) == [3])
    precondition(plan.replacing(plan.shots[2], with: plan.shots[6], in: plan.recommended) == plan.recommended)
    let changed = plan.replacing(plan.shots[2], with: plan.shots[0], in: plan.recommended)
    precondition(changed.count == 12 && changed.contains(1) && !changed.contains(3) && plan.shots.count == 86)
    precondition(plan.replacing(plan.shots[5], with: plan.shots[0], in: plan.recommended) == changed)
    let scenes: [NativeTimelineItem] = try (7...12).map { i in
        try object(mock(i, time: i < 10 ? "06:00:00" : "16:00:00"))
    }
    precondition(NativeHighlight.stories(scenes, clarity: [:]).count == 2)
    var separate = Array(decoded[6...11])
    for i in separate.indices {
        separate[i].latitude = i < 3 ? 31.00 : 31.50
        separate[i].longitude = 121.5
        separate[i].taken_at_local = "2026-12-24T" + (i < 3 ? "08:00:00" : "08:25:00")
    }
    precondition(NativeHighlight.stories(separate, clarity: [:]).count == 2)
    var mixed = Array(decoded[6...23])
    mixed[0].tags = ["海滩", "风景"]
    mixed[1].tags = ["宝宝特写", "海滩"]
    mixed[2].tags = ["全家福", "海滩"]
    let varied = NativeHighlight.stories(mixed, clarity: [:])[0]
    precondition(Set(varied.suggested.compactMap(\.composition)) == ["合照", "宝宝特写", "风景"])
    var live = Array(decoded[6...8])
    live[0].media_type = "live_photo"
    live[1].media_type = "live_photo"
    live[1].files = live[0].files
    precondition(NativeHighlight.stories(live, clarity: [:])[0].recommended.count == 3, "missing motion must not collapse live photos")
    live[0].media_type = "photo"; live[1].media_type = "photo"
    let duplicates = NativeHighlight.stories(live, clarity: [7: 1, 8: 5])[0]
    precondition(duplicates.recommended == [8, 9] && duplicates.shots[1].reason == "画面清晰")
    precondition(NativeHighlight.stories(Array(decoded.prefix(2)), clarity: [:]).isEmpty)

    func subject(_ id: Int, _ media: Int, ambiguous: Bool = false, ignored: Bool = false) throws -> MemoryReviewSubject {
        var row = MemoryReviewHTTP.face
        row["id"] = id; row["review_group_id"] = 24; row["ignored"] = ignored
        if ambiguous {
            var second = MemoryReviewHTTP.candidate
            second["child_id"] = 10; second["similarity"] = 0.90
            row["candidates"] = [MemoryReviewHTTP.candidate, second]
        }
        return .face(try object(row), decoded[media])
    }
    let dog: MemoryDog = try object(MemoryReviewHTTP.dog)
    let groups = SmartReviewGroup.organize([
        try subject(1, 0), try subject(2, 1), try subject(3, 1), try subject(4, 2, ambiguous: true),
        try subject(5, 3, ignored: true), .pet(dog, decoded[0]), .pet(dog, decoded[1])
    ])
    precondition(groups.groups.count == 2 && groups.groups[0].members.map(\.id) == ["face-1", "face-2"])
    precondition(groups.groups[1].suggestion?.child_id == 8 && groups.singles.map(\.id) == ["face-3", "face-4"])
    let begin = MemoryReviewHTTP.requests.count
    MemoryReviewHTTP.empty = false
    MemoryReviewHTTP.groupedFaces = true
    let review = NativeMemoryReviewStore(session: session)
    await review.load()
    let stalePet = try object(MemoryReviewHTTP.dog.merging(["selection_key": "old"]) { _, v in v }) as MemoryDog
    let staleResult = await review.confirmPending([.pet(stalePet, review.pets!.items[0].media)], as: 8)
    precondition(!staleResult && review.batchSelection.isEmpty)
    precondition(MemoryReviewHTTP.requests.dropFirst(begin).allSatisfy { $0.httpMethod == "GET" })
    let checked = await review.confirmPending([review.subjects.first { $0.id == "face-22" }!], as: 7)
    precondition(checked && review.batchSelection.isEmpty)
    MemoryReviewHTTP.groupedFaces = false

    let suggestions = NativeHighlightStore(session: session)
    MemoryReviewHTTP.smartPages = [
        ["items": Array(source.prefix(40)), "total": 86, "next_cursor": "smart-next"],
        ["items": Array(source.dropFirst(39)), "total": 86]
    ]
    MemoryReviewHTTP.failCurationReads = true
    await suggestions.load()
    MemoryReviewHTTP.failCurationReads = false
    precondition(suggestions.error.isEmpty && suggestions.plans.first?.shots.count == 86)
    precondition(MemoryReviewHTTP.smartPages.isEmpty && suggestions.plans.first?.recommended.count == 12)
    do {
        try await suggestions.save(plan, selection: [], name: "空", allowSharing: true)
        preconditionFailure("an empty selection cannot be saved")
    } catch {}
    MemoryReviewHTTP.failWrites = true
    do {
        try await suggestions.save(plan, selection: plan.recommended, name: plan.title, allowSharing: true)
        preconditionFailure("failed event creation must keep the suggestion")
    } catch {}
    precondition(!suggestions.saving && suggestions.plans.count == 1)
    MemoryReviewHTTP.failWrites = false
    try await suggestions.save(plan, selection: plan.recommended, name: plan.title, allowSharing: true)
    let saved = suggestions.saved[0]
    precondition(saved.share_allowed == false && saved.media_ids == plan.suggested.map(\.id) && saved.cover_media_id == 3)
    precondition(saved.title == "精选 · 海边的一天" && suggestions.plans.isEmpty)
    try await suggestions.save(plan, selection: plan.recommended, name: "same", allowSharing: true)
    precondition(MemoryReviewHTTP.smartEvents.count == 1, "retrying the same selection must not duplicate it")
    await suggestions.loadHistory()
    precondition(suggestions.saved.count == 1 && suggestions.saved.first?.id == 901)
    precondition(MemoryReviewHTTP.requests.dropFirst(begin).allSatisfy {
        $0.httpMethod == "GET" || $0.url!.path.hasSuffix("/confirm-group") || $0.url!.path.hasSuffix("/events")
    }, "no analysis, deletion or original edits")
    print("Smart organization passed: mixed people and dogs, stale references, day pagination, burst, picks, privacy, retry and history")
}
