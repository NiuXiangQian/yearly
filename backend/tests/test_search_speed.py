import json
from datetime import date
from threading import Event

from sqlalchemy import select

from app import ai_search as ai
from app.models import Media, MediaChild, MediaSearchIndex, User
from conftest import child, upload
from test_accounts import act
from test_ai_search import add_index, complete_search, provider, sync_vectors, vector_index


def find(context, query, **scope):
    return complete_search(context.client.post("/api/ai-search", json={"query": query, **scope}))


def test_structured_lookup_before_index_and_current_permissions(context, provider, monkeypatch):
    monkeypatch.setattr(ai, "PAGE_SIZE", 1)
    person = child(context, "小禾")["id"]
    newer = upload(context, [person], taken="2024-03-31T12:00:00")["media_id"]
    older = upload(context, [person], taken="2024-02-29T10:00:00")["media_id"]
    outside = upload(context, taken="2022-03-31T12:00:00")["media_id"]
    act(context, "viewer")
    result = find(context, "小禾的照片")
    assert result["total"] == 2 and result["items"][0]["id"] == newer
    assert result["filters"]["profile_ids"] == [person] and result["indexed"] == 0
    assert find(context, "2024年2月29日")["items"][0]["id"] == older
    assert find(context, "2024年3月的照片")["total"] == 1
    assert find(context, "2022", child_ids=[person])["total"] == 0
    assert find(context, "2022年")["items"][0]["id"] == outside
    assert find(context, "照片")["total"] == 3
    assert find(context, "视频")["total"] == 0
    assert find(context, "2024年", start="2024-03-31T00:00:00")["total"] == 1
    with context.db() as db:
        db.get(Media, older).share_allowed = False
        db.delete(db.scalar(select(MediaChild).where(MediaChild.media_id == newer)))
        db.commit()
    page = context.client.get(f"/api/ai-search/results/{result['search_id']}?page=2").json()
    assert page["total"] == 0 and not page["items"]
    assert provider == []


def test_direct_only_when_unambiguous_and_complete():
    today = date(2026, 1, 15)
    winter = ai.direct_plan("去年冬天的视频", [], today)
    assert (winter.start, winter.end, winter.media_type) == (date(2025, 12, 1), date(2026, 2, 28), "video")
    assert ai.direct_plan("2025年2月29日", [], today) is None
    assert ai.direct_plan("今年夏天在海边", [], today) is None
    assert ai.direct_plan("实况照片", [], today).media_type == "live_photo"
    people = [ai.Child(id=n, name=f"姓名{n}", nickname="小禾", relationship="孩子") for n in (1, 2)]
    assert ai.direct_plan("小禾", people, today) is None
    assert ai.direct_plan("小禾在游泳", people[:1], today) is None


def test_literal_evidence_is_supplementary_scoped_and_does_not_require_vectors(context, provider, monkeypatch):
    person = child(context, "小禾")["id"]
    wanted = upload(context, [person])["media_id"]
    unrelated = upload(context)["media_id"]
    private = upload(context, [person])["media_id"]
    for mid in [wanted, private]:
        add_index(context, mid, "小孩子沿着海边玩沙。")
    add_index(context, unrelated, "开头没有海边场景。下一段出现在海边。")
    for caption in ("室内睡觉，没有海边场景。", "印着海边图案的衣服。", "镜头里未见海边。"):
        add_index(context, upload(context)["media_id"], caption)
    with context.db() as db:
        db.get(Media, private).share_allowed = False
        db.get(Media, wanted).tags = ["夏日旅行"]
        db.commit()
    act(context, "viewer")

    def words(q, **scope):
        response = context.client.get("/api/timeline", params={"q": q, "include_search_text": True, **scope})
        assert response.status_code == 200
        return {row["id"] for row in response.json()["items"]}

    assert words("海边") == {wanted, unrelated}
    assert words("海边", child_id=person) == {wanted}
    assert words("海边", media_type="video") == set()
    assert words("小禾在海边玩沙") == {wanted}
    assert words("夏日旅行") == {wanted}
    assert not words("海边", include_search_text=False) and not words("%")
    monkeypatch.setattr(ai.settings(), "ai_search_enabled", False)
    assert not words("海边") and not words("夏日旅行")
    assert not provider


def test_repeat_reuses_model_work_but_queries_current_vectors_and_permissions(context, provider, vector_index):
    old = upload(context)["media_id"]
    add_index(context, old)
    sync_vectors(context)
    act(context, "viewer")
    assert find(context, "海边")["total"] == 1
    count = len(provider)
    assert count == 2
    new = upload_as_admin(context)
    add_index(context, new, "海浪打在礁石上")
    sync_vectors(context)
    with context.db() as db:
        db.get(Media, old).share_allowed = False
        db.commit()
    assert [m["id"] for m in find(context, "海边")["items"]] == [new]
    assert len(provider) == count and len(vector_index.searches) == 2
    act(context, "admin")
    assert find(context, "海边")["total"] == 2 and len(provider) == count + 2


def upload_as_admin(context):
    act(context, "admin")
    mid = upload(context)["media_id"]
    act(context, "viewer")
    return mid


def test_first_confirmed_photo_arrives_before_tail_without_losing_semantic_hits(context, provider, monkeypatch):
    # The final batch is deliberately blocked. Its true matches don't contain the query.
    ids = [upload(context)["media_id"] for _ in range(26)]
    for i, mid in enumerate(ids):
        add_index(context, mid, f"涂着奶油的小点心 {i}")
    sync_vectors(context)
    release_tail = Event()
    waiting = Event()
    calls = []
    original = ai.chat

    def review(db, prompt, content, schema=None, **kwargs):
        if schema == ai.QueryPlan:
            return schema(scene="做蛋糕", recall_terms=[], start=None, end=None, profile_ids=[],
                          profile_mentions=[], media_type=None, location=None, camera_location=None,
                          conditions=[], verify_scene="event")
        if schema == ai.SceneMatches:
            rows = json.loads(content)["records"]
            calls.append(len(rows))
            if len(rows) < 12:
                waiting.set()
                assert release_tail.wait(timeout=8)
            return schema(matches=[{"n": item["n"], "evidence": ["奶油"]} for item in rows])
        return original(db, prompt, content, schema, **kwargs)

    monkeypatch.setattr(ai, "chat", review)
    with context.db() as db:
        user = db.get(User, 1)
        response = ai.search(ai.SearchIn(query="做蛋糕"), db=db, user=user)
        try:
            first = next(e for e in response if e.event == "result")
            assert waiting.wait(timeout=2) and first.data["id"] == ids[-1]
        finally:
            release_tail.set()
        rest = list(response)
        sent = [first.data["id"]] + [e.data["id"] for e in rest if e.event == "result"]
        complete = rest[-1].data
        assert sent == complete["item_ids"] == ids[::-1][:20]
        assert complete["total"] == 26
    page = context.client.get(f"/api/ai-search/results/{complete['search_id']}?page=2").json()
    assert [row["id"] for row in page["items"]] == ids[::-1][20:]
    assert sorted(calls) == [2, 12, 12]
    assert find(context, "做蛋糕")["total"] == 26
    assert len(calls) == 3
    with context.db() as db:
        db.get(MediaSearchIndex, ids[0]).description = "涂着奶油的草莓点心"
        db.commit()
    assert find(context, "做蛋糕")["total"] == 26
    assert len(calls) == 4

    # Withdraw an already streamed item before the final check. The next
    # eligible item must fill its slot without sending any duplicate ID.
    with context.db() as db:
        response = ai.search(ai.SearchIn(query="做蛋糕"), db=db, user=db.get(User, 3))
        first = next(e for e in response if e.event == "result")
        db.get(Media, first.data["id"]).share_allowed = False
        db.commit()
        rest = list(response)
        seen = [first.data["id"]] + [e.data["id"] for e in rest if e.event == "result"]
        assert seen == ids[::-1][:21]
        assert rest[-1].data["item_ids"] == ids[::-1][1:21]
        assert rest[-1].data["total"] == 25


def test_sparse_action_releases_first_hit_and_keeps_late_related_photos(context, provider, monkeypatch):
    ids = [upload(context)["media_id"] for _ in range(26)]
    running = "一只犬四脚腾空跃过青草坡。"
    walking = "一只犬在青草坡迈步。"
    for mid in ids:
        caption = running if mid in [ids[-1], ids[0]] else walking if mid == ids[1] else "客厅里只有一张空椅子。"
        add_index(context, mid, caption)
    sync_vectors(context)
    waiting, release = Event(), Event()
    corrected = []

    def review(db, prompt, content, schema=None, **kwargs):
        if schema is ai.QueryPlan:
            return schema(scene="小狗在草地奔跑", recall_terms=[], start=None, end=None, profile_ids=[],
                          profile_mentions=[], media_type=None, location=None, camera_location=None,
                          conditions=[], verify_scene="action")
        rows = json.loads(content)["records"]
        if schema is ai.ActionMatches:
            if len(rows) == 2:
                waiting.set()
                assert release.wait(timeout=8)
            return schema(matches=[{
                "n": row["n"], "subject": "犬", "action": "迈步" if walking in row["description"] else "跃过",
                "environment": "青草坡", "relevance": "direct",
            } for row in rows if "犬" in row["description"]])
        assert schema is ai.ActionCorrections
        corrected.append(len(rows))
        return schema(corrections=[{"n": row["n"], "relevance": "related" if walking in row["description"] else "direct"}
                                   for row in rows])

    monkeypatch.setattr(ai, "chat", review)
    with context.db() as db:
        response = ai.search(ai.SearchIn(query="小狗在草地奔跑"), db=db, user=db.get(User, 1))
        try:
            first = next(e for e in response if e.event == "result")
            assert first.data["id"] == ids[-1] and waiting.wait(timeout=2)
            assert corrected == [1]
        finally:
            release.set()
        rest = list(response)
    assert corrected == [1, 2]
    assert [e.data["id"] for e in rest if e.event == "result"] == [ids[0], ids[1]]
    assert rest[-1].data["item_ids"] == [ids[-1], ids[0], ids[1]]
