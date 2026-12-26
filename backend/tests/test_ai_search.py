import io
import json
from decimal import Decimal
from types import SimpleNamespace

import httpx
import pytest
from PIL import Image
from fastapi import HTTPException
from sqlalchemy import select
from app import ai_search as ai
from app.config import settings
from app.models import AISpend, MediaSearchIndex, Media, MediaFile, DisplayPreview, VideoPreview, User
from app.search_vectors import SearchVectorIndex
from conftest import upload, child, file_payload
from test_accounts import act


def vector(value=1):
    return [value] + [0] * (ai.DIMENSIONS - 1)


def search_events(response):
    assert response.status_code == 200, response.text
    assert response.headers["content-type"].startswith("text/event-stream")
    events = []
    for frame in response.text.split("\n\n"):
        lines = frame.splitlines()
        if lines and lines[0].startswith("event: "):
            events.append((lines[0][7:], json.loads(lines[1][6:])))
    return events


def complete_search(response):
    events = search_events(response)
    items = {data["id"]: data for event, data in events if event == "result"}
    event, page = events[-1]
    assert event == "done", events
    ordered_ids = page.pop("item_ids")
    return {**page, "items": [items[mid] for mid in ordered_ids]}


@pytest.fixture
def vector_index(monkeypatch):
    points, searches = {}, []

    def request(request):
        path = request.url.path.removeprefix("/collections/test")
        body = json.loads(request.content or "{}")
        if path == "/points/query":
            searches.append(body)
            query, = body["query"]
            allowed = body["filter"]["must"][0]["has_id"]
            matches = []
            for mid in allowed:
                if mid not in points:
                    continue
                score = max(sum(a * b for a, b in zip(query, v, strict=True)) for v in points[mid]["vector"])
                if score >= body["score_threshold"]:
                    matches.append({"id": mid, "score": score})
            result = {"points": matches}
        elif path == "/points/scroll":
            result = {"points": list(points.values()), "next_page_offset": None}
        elif path == "/points/delete":
            for mid in body["points"]:
                points.pop(mid)
            result = True
        elif path == "/points":
            points.update({point["id"]: point for point in body["points"]})
            result = True
        else:
            assert not path and request.method == "GET"
            result = True
        return httpx.Response(200, json={"result": result})

    with httpx.Client(base_url="http://vector.invalid", transport=httpx.MockTransport(request)) as client:
        index = SearchVectorIndex(client, "test")
        monkeypatch.setattr(ai, "search_vector_index", lambda: index)
        yield SimpleNamespace(index=index, points=points, searches=searches)


@pytest.fixture
def provider(monkeypatch, vector_index):
    monkeypatch.setattr(settings(), "ai_search_enabled", True)
    monkeypatch.setattr(settings(), "openai_api_key", "test-key")
    monkeypatch.setattr(settings(), "ai_monthly_budget_usd", 80)
    calls = []
    def request(db, endpoint, payload):
        calls.append((endpoint, payload))
        if endpoint == "embeddings":
            values = payload["input"]
            return {"data": [{"index": index, "embedding": vector()}
                             for index in range(len(values) if isinstance(values, list) else 1)]}
        schema = payload.get("response_format", {}).get("json_schema", {}).get("name")
        if schema == "QueryPlan":
            content = json.dumps(dict(scene="海边玩沙", recall_terms=[], start=None, end=None,
                                      profile_ids=[], profile_mentions=[], media_type=None, location=None,
                                      camera_location=None, conditions=[], verify_scene=None))
        else:
            content = "海边玩沙的孩子，旁边有蓝色小桶。"
        return {"choices": [{"finish_reason": "stop", "message": {"content": content}}]}
    monkeypatch.setattr(ai, "openai_call", request)
    return calls


def stub_plan(monkeypatch, planner):
    original = ai.chat
    def chat(db, system, content, schema=None):
        if schema is ai.QueryPlan:
            return planner(db, system, content, schema)
        return original(db, system, content, schema)
    monkeypatch.setattr(ai, "chat", chat)


def add_index(context, mid, description="海边玩沙", embedding=None):
    with context.db() as db:
        db.add(MediaSearchIndex(media_id=mid, status="ready", description=description, embedding=embedding or vector()))
        db.commit()


def sync_vectors(context):
    with context.db() as db:
        return ai.sync_search_vectors(db, ai.search_vector_index())


def test_search_semantics_filters_and_old_contract(context, provider):
    person = child(context)
    first = upload(context, [person["id"]], files=[file_payload(name="clip.mov")], media_type="video")["media_id"]
    other = upload(context)["media_id"]
    add_index(context, first)
    add_index(context, other, "室内睡觉", vector(-1))
    sync_vectors(context)
    legacy = context.client.get("/api/media").json()
    assert legacy["total"] == 2
    assert "embedding" not in legacy["items"][0]
    response = context.client.post("/api/ai-search", json={"query": "海边玩沙的视频", "child_ids": [person["id"]], "media_type": "video"})
    assert response.status_code == 200, response.text
    assert [x["id"] for x in complete_search(response)["items"]] == [first]
    assert complete_search(response)["items"][0]["files"]
    assert "oss_object_key" not in response.text and "embedding" not in response.text
    assert context.client.get("/api/media").json() == legacy
    assert complete_search(context.client.post("/api/ai-search", json={"query": "海边", "start": "2030-01-01T00:00:00"}))["items"] == []


@pytest.mark.parametrize("role", ["member", "viewer"])
def test_permissions_before_provider(context, provider, vector_index, role):
    visible = upload(context)["media_id"]
    hidden = upload(context)["media_id"]
    deleted = upload(context)["media_id"]
    for mid in (visible, hidden, deleted):
        add_index(context, mid, "海边" if mid == visible else "private-caption")
    sync_vectors(context)
    with context.db() as db:
        db.get(Media, hidden).share_allowed = False
        db.get(Media, deleted).status = "deleted"
        db.commit()
    act(context, role)
    status = context.client.get("/api/ai-search/status").json()
    assert status["indexed"] == 1 and status["total"] == 1
    response = context.client.post("/api/ai-search", json={"query": "海边"})
    assert response.status_code == 200
    assert [item["id"] for item in complete_search(response)["items"]] == [visible]
    assert "private-caption" not in json.dumps(provider)
    assert len(vector_index.searches) == 1
    assert vector_index.searches[0]["filter"] == {"must": [{"has_id": [visible]}]}


def test_hidden_folder_and_day_not_searchable(context, provider):
    from app.models import TimelineDay
    hidden = upload(context, timeline_date="2024-03-31")["media_id"]
    add_index(context, hidden, "private-caption")
    with context.db() as db:
        db.add(TimelineDay(timeline_date=__import__('datetime').date(2024,3,31), share_allowed=False))
        db.commit()
    act(context, "viewer")
    assert complete_search(context.client.post("/api/ai-search", json={"query":"海边"}))["items"] == []
    assert provider == []


def test_empty_disabled_and_failed_provider(context, provider, monkeypatch):
    assert context.client.post("/api/ai-search", json={"query":"  "}).status_code == 422
    assert complete_search(context.client.post("/api/ai-search", json={"query":"海边"}))["items"] == []
    mid = upload(context)["media_id"]
    add_index(context, mid, "室内睡觉", vector(-1))
    sync_vectors(context)
    assert complete_search(context.client.post("/api/ai-search", json={"query":"海边"}))["total"] == 0
    monkeypatch.setattr(settings(), "ai_search_enabled", False)
    assert context.client.post("/api/ai-search", json={"query":"海边"}).status_code == 503
    assert context.client.get("/api/timeline").status_code == 200


def test_monthly_budget_and_accounting(context, monkeypatch):
    monkeypatch.setattr(settings(), "ai_search_enabled", True)
    monkeypatch.setattr(settings(), "openai_api_key", "test-key")
    monkeypatch.setattr(settings(), "ai_monthly_budget_usd", 0.05)
    payloads = []
    def post(self, url, **kwargs):
        payloads.append(kwargs["json"])
        return httpx.Response(200, request=httpx.Request("POST", url), json={"usage":{"prompt_tokens":1000,"completion_tokens":100},"choices":[]})
    monkeypatch.setattr(httpx.Client, "post", post)
    with context.db() as db:
        ai.openai_call(db, "chat/completions", {})
        amount = db.scalar(select(AISpend.amount))
        assert amount == Decimal("0.000560")
        with pytest.raises(HTTPException) as failure:
            ai.openai_call(db, "chat/completions", {})
        assert failure.value.status_code == 429
        assert len(payloads) == 1


def test_index_uses_previews_and_does_not_repeat(context, provider):
    mid = upload(context)["media_id"]
    image = Image.new("RGB", (256, 256), "blue")
    raw = io.BytesIO(); image.save(raw, "PNG")
    reads = []
    def read(key):
        reads.append(key)
        assert key == "previews/test.webp"
        return raw.getvalue()
    context.storage.read_object = read
    with context.db() as db:
        assert ai.index_one(db, context.storage) is False
        file = db.scalar(select(MediaFile).where(MediaFile.media_id == mid))
        db.add(DisplayPreview(sha256=file.sha256,status="ready",image_key="previews/test.webp"))
        db.commit()
        assert ai.index_one(db, context.storage) is True
        assert db.get(MediaSearchIndex, mid).status == "ready"
        assert db.get(MediaSearchIndex, mid).analysis_model == settings().ai_analysis_model
        assert ai.index_one(db, context.storage) is True
        assert ai.index_one(db, context.storage) is False
    assert reads == ["previews/test.webp"]


def test_rejects_incomplete_or_invalid_provider_output(monkeypatch):
    monkeypatch.setattr(ai,"openai_call",lambda *args: {"choices":[{"finish_reason":"length","message":{"content":"{}"}}]})
    with pytest.raises(HTTPException): ai.chat(None,"system","user",ai.QueryPlan)
    monkeypatch.setattr(ai,"openai_call",lambda *args: {"data":[{"embedding":[float('nan')]*ai.DIMENSIONS}]})
    with pytest.raises(HTTPException): ai.embed(None,"text")


def test_image_input_is_resized_and_contains_no_metadata():
    source = io.BytesIO()
    Image.new("RGB",(2000,1000),"blue").save(source,"PNG")
    payload = ai.image_input(source.getvalue())
    import base64
    image = Image.open(io.BytesIO(base64.b64decode(payload['image_url']['url'].split(',')[1])))
    assert image.size == (768,384)
    assert not image.getexif()


def test_inferred_date_person_and_type_are_intersected(context, provider, monkeypatch):
    person = child(context)
    wanted = upload(context, [person['id']], taken='2025-07-12T10:00:00')['media_id']
    old = upload(context, [person['id']], taken='2024-07-12T10:00:00')['media_id']
    other = upload(context, taken='2025-07-12T10:00:00')['media_id']
    for mid in (wanted, old, other): add_index(context, mid)
    real_chat = ai.chat
    def planned(db, system, content, schema=None):
        if schema is ai.QueryPlan:
            return schema(scene='', recall_terms=[], start='2025-06-01', end='2025-08-31',
                          profile_ids=[person['id']], profile_mentions=['哥哥'], media_type='photo', location=None,
                          camera_location=None, conditions=[], verify_scene=None)
        return real_chat(db,system,content,schema)
    monkeypatch.setattr(ai,'chat',planned)
    response=context.client.post('/api/ai-search',json={'query':'去年夏天哥哥的照片'})
    assert response.status_code == 200, response.text
    assert [item['id'] for item in complete_search(response)['items']] == [wanted]
    response=context.client.post('/api/ai-search',json={'query':'去年夏天哥哥的照片','end':'2025-01-01T00:00:00'})
    assert complete_search(response)['items'] == []


@pytest.mark.parametrize("large", [False, True])
@pytest.mark.parametrize("query,mention,person_filter", [
    ("一家人过生日吃蛋糕", "妈妈", False),
    ("一家人过生日吃蛋糕", "一家人", False),
    ("母亲过生日吃蛋糕", "母亲", True),
])
def test_person_filters_require_specific_mentions_in_query(context, provider, monkeypatch, large, query, mention, person_filter):
    mother = child(context, "妈妈")["id"]
    daughter = child(context, "女儿")["id"]
    birthday = upload(context, [daughter])["media_id"]
    together = upload(context, [mother, daughter])["media_id"]
    for mid in (birthday, together):
        add_index(context, mid, "生日蛋糕和燃烧的蜡烛")
    if large:
        for _ in range(39):
            add_index(context, upload(context)["media_id"], "室内睡觉", vector(-1))

    def planned(db, system, content, schema=None):
        if schema is ai.QueryPlan:
            return schema(scene="过生日吃蛋糕", recall_terms=[], start=None, end=None,
                          profile_ids=[mother], profile_mentions=[mention], media_type=None, location=None,
                          camera_location=None, conditions=[], verify_scene=None)


    stub_plan(monkeypatch, planned)
    sync_vectors(context)
    response = context.client.post("/api/ai-search", json={"query": query})
    assert response.status_code == 200, response.text
    data = complete_search(response)
    hits = {x["id"] for x in data["items"]}
    if person_filter:
        assert hits == {together}
    else:
        assert {birthday, together} <= hits
        assert len(hits) == data["total"] == 2
    assert data["filters"]["profile_ids"] == ([mother] if person_filter else [])
    assert set(data["filters"]) == {"scene", "start", "end", "profile_ids", "media_type"}
    if not person_filter:
        response = context.client.post("/api/ai-search", json={"query": query, "child_ids": [mother]})
        assert [x["id"] for x in complete_search(response)["items"]] == [together]


def test_small_scope_uses_vector_recall_and_streams_progress(context, provider):
    mid = upload(context)["media_id"]
    add_index(context, mid)
    sync_vectors(context)
    response = context.client.post("/api/ai-search", json={"query":"海边"})
    assert response.status_code == 200
    assert [c[0] for c in provider] == ["chat/completions", "embeddings"]
    assert provider[1][1]["input"] == "海边\n海边玩沙"
    events = search_events(response)
    assert [event for event, _ in events] == ["stage", "stage", "result", "done"]
    assert [value["stage"] for event, value in events if event == "stage"] == ["understanding", "matching"]
    assert events[-2][1]["id"] == mid
    assert events[-1][1]["item_ids"] == [mid]


def test_exact_batch_name_takes_precedence_over_a_person_in_its_name(context, provider):
    name = "妈妈的行李"
    mom = child(context, "妈妈")["id"]
    other = upload(context, [mom], batch_name=name + "花絮")["media_id"]
    photo = upload(context, batch_name=name)["media_id"]
    video = upload(context, [mom], batch_name=name, files=[file_payload(name="clip.mov")], media_type="video")["media_id"]
    add_index(context, other)
    add_index(context, photo, "桌上的小包", vector(-1))
    sync_vectors(context)

    def search(**scope):
        return complete_search(context.client.post("/api/ai-search", json={"query": name, **scope}))

    result = search()
    assert result["total"] == 2 and result["filters"] is None
    assert [item["id"] for item in result["items"]] == [video, photo]
    assert result["items"][0]["search_description"] == "批次：" + name
    assert result["items"][0]["search_frame_seconds"] == []
    assert result["items"][1]["search_description"].startswith("画面：桌上的小包")
    assert [item["id"] for item in search(child_ids=[mom], media_type="video")["items"]] == [video]
    assert search(start="2030-01-01T00:00:00")["total"] == 0
    assert provider == []

    with context.db() as db:
        for mid in (photo, video):
            db.get(Media, mid).share_allowed = False
        db.commit()
    act(context, "viewer")
    assert [item["id"] for item in search()["items"]] == [other]


def test_batch_search_before_indexing_rechecks_membership_and_visibility_on_pages(context, provider, monkeypatch):
    monkeypatch.setattr(ai, "PAGE_SIZE", 2)
    name = "春游"
    ids = [upload(context, batch_name=name)["media_id"] for _ in range(4)]
    with context.db() as db:
        db.get(Media, ids[1]).share_allowed = False
        db.commit()
    act(context, "viewer")
    first = complete_search(context.client.post("/api/ai-search", json={"query": name}))
    assert (first["indexed"], first["total"]) == (0, 3)
    assert [item["id"] for item in first["items"]] == [ids[3], ids[2]]
    path = "/api/ai-search/results/" + first["search_id"]
    assert [item["id"] for item in context.client.get(path, params={"page": 2}).json()["items"]] == [ids[0]]
    with context.db() as db:
        db.get(Media, ids[0]).batch_name = "另一个批次"
        db.get(Media, ids[3]).share_allowed = False
        db.commit()
    refreshed = context.client.get(path, params={"page": 2}).json()
    assert (refreshed["page"], refreshed["total"]) == (1, 1)
    assert [item["id"] for item in refreshed["items"]] == [ids[2]]
    assert provider == []


@pytest.mark.parametrize("anchor_score", [0.62, 0.45])
def test_supplemental_recall_requires_a_strong_match_and_scene_evidence(context, provider, vector_index, monkeypatch, anchor_score):
    def planned(db, system, content, schema):
        return schema(scene="海边玩沙", recall_terms=[["海边", "沙"], ["海岸", "沙堡"]],
                      start=None, end=None, profile_ids=[], profile_mentions=[], media_type=None, location=None,
                      camera_location=None, conditions=[], verify_scene=None)

    stub_plan(monkeypatch, planned)
    ids = []
    for description, tags, score in [
        ("海边玩沙", [], anchor_score),
        ("在海岸堆了沙堡", [], 0.43),
        ("一个孩子蹲在地上", ["海边", "沙滩"], 0.40),
        ("另一张海岸沙堡照片", [], 0.37),
        ("在海岸散步", [], 0.445),
        ("在海岸堆了沙堡", [], 0.35),
    ]:
        mid = upload(context)["media_id"]
        ids.append(mid)
        add_index(context, mid, description, [score, (1 - score**2)**0.5] + [0] * (ai.DIMENSIONS - 2))
        if tags:
            assert context.client.put(f"/api/media/{mid}", json={"tags": tags}).status_code == 200
    sync_vectors(context)

    result = complete_search(context.client.post("/api/ai-search", json={"query": "海边玩沙"}))
    assert [item["id"] for item in result["items"]] == (ids[:4] if anchor_score > 0.46 else [])
    assert len(vector_index.searches) == 1
    assert [endpoint for endpoint, _ in provider] == ["embeddings"]
    assert "recall_terms" not in result["filters"]


def test_place_search_uses_gps_without_visual_keywords_and_excludes_similar_locations(context, provider, monkeypatch):
    wanted = upload(context, latitude=39.8794, longitude=116.3959)["media_id"]
    wrong = upload(context, latitude=35.7148, longitude=139.7967)["media_id"]
    caption = upload(context)["media_id"]
    similarity = upload(context)["media_id"]
    add_index(context, wanted, "树下站着几个人，背后有一面墙。", vector(-1))
    add_index(context, wrong, "北京天坛祈年殿前的游客。")
    add_index(context, caption, "北京天坛祈年殿和门口的游客。", vector(-1))
    add_index(context, similarity, "有一座外形类似北京天坛的楼。")

    def planned(db, system, content, schema):
        query = json.loads(content)["query"]
        return schema(scene="", recall_terms=[], start=None, end=None, profile_ids=[],
                      profile_mentions=[], media_type=None, conditions=[], verify_scene=None, camera_location=None, location={
                          "name": "天坛", "mention": query, "area": None,
                          "visual_description": None, "visual_features": [],
                      })

    stub_plan(monkeypatch, planned)
    result = complete_search(context.client.post("/api/ai-search", json={"query": "天坦"}))
    assert [item["id"] for item in result["items"]] == [wanted, caption]
    assert "天坛公园附近" in result["items"][0]["search_description"]
    assert "location" not in result["filters"]
    assert provider == [], "A place-only search does not need Qdrant or a query embedding"

    detail = context.client.get(f"/api/media/{wanted}").json()
    assert "北京市" in detail["capture_location"] and "天坛" in detail["capture_location"]
    assert float(detail["latitude"]) == 39.8794 and float(detail["longitude"]) == 116.3959
    assert context.client.get(f"/api/media/{caption}").json()["capture_location"] is None

    with context.db() as db:
        moved = db.get(Media, wanted)
        moved.latitude, moved.longitude = 35.7148, 139.7967
        db.commit()
    page = context.client.get(f"/api/ai-search/results/{result['search_id']}?page=1").json()
    assert [item["id"] for item in page["items"]] == [caption]


def test_named_capture_place_and_scene_both_apply(context, provider, vector_index, monkeypatch):
    tokyo = upload(context, latitude=35.65858, longitude=139.74543)["media_id"]
    beijing = upload(context, latitude=39.8821, longitude=116.4065)["media_id"]
    add_index(context, tokyo, "黄色和红色的灯光，黑夜。")
    add_index(context, beijing, "有红色灯光的黑夜。")
    sync_vectors(context)

    def planned(db, system, content, schema):
        return schema(scene="红色灯光的夜景", recall_terms=[], start=None, end=None, profile_ids=[],
                      profile_mentions=[], media_type=None, location=None,
                      camera_location={"name": "东京塔", "mention": "东京塔"},
                      conditions=[{"kind": "night", "mention": "夜景"}], verify_scene=None)

    stub_plan(monkeypatch, planned)
    result = complete_search(context.client.post("/api/ai-search", json={"query": "在日本东京塔拍的红色夜景"}))
    assert [item["id"] for item in result["items"]] == [tokyo]
    assert vector_index.searches[0]["filter"] == {"must": [{"has_id": [tokyo]}]}
    assert provider[0][1]["input"] == "红色灯光的夜景"


def test_landmark_recall_finds_distant_views_without_name_and_rechecks_evidence_on_paging(
    context, provider, vector_index, monkeypatch,
):
    close = upload(context, latitude=35.3608, longitude=138.7275, taken="2025-06-05T10:00:00")["media_id"]
    viewpoint = {"latitude": 35.508, "longitude": 138.764}
    distant = upload(context, **viewpoint, taken="2025-06-06T10:00:00")["media_id"]
    no_gps = upload(context)["media_id"]
    station = upload(context, **viewpoint)["media_id"]
    hills = upload(context, **viewpoint)["media_id"]
    similar_abroad = upload(context, latitude=39.88, longitude=116.4)["media_id"]
    filmed = upload(context, media_type="video", files=[file_payload(name="clip.mov")], taken="2025-06-06T10:00:00",
                    **viewpoint)["media_id"]
    caption = "远处一座对称的锥形山，山顶积雪沿沟壑延伸。"
    # The unlocated image falls just below the general similarity threshold.
    weak_embedding = [0.42, (1 - 0.42**2)**0.5] + [0] * (ai.DIMENSIONS - 2)
    for mid, description in (
        (close, "几个人在山道上休息。"), (distant, caption), (no_gps, caption), (filmed, caption),
        (station, "站台列车上的海报印着一座锥形山与白雪。"),
        (hills, "阴天里可见层叠的绿色山丘和田地。"),
        (similar_abroad, caption),
    ):
        add_index(context, mid, description, weak_embedding if mid == no_gps else None)
    sync_vectors(context)

    def planned(db, system, content, schema):
        query = json.loads(content)["query"]
        on_mountain = query == "在富士山拍的照片"
        date = "2025-06-06" if "2025年" in query else None
        return schema(scene="", recall_terms=[], start=date, end=date, profile_ids=[],
                      profile_mentions=[], media_type="photo" if date else None, conditions=[], verify_scene=None,
                      camera_location={"name": "富士山", "mention": "富士山"} if on_mountain else None,
                      location=None if on_mountain else {
                          "name": "富士山", "mention": "富士山", "area": None,
                          "visual_description": "对称锥形山体，山顶积雪",
                          "visual_features": [["圆锥", "锥形", "锥状"], ["积雪", "白雪", "雪顶"]],
                      })

    stub_plan(monkeypatch, planned)
    result = complete_search(context.client.post("/api/ai-search", json={"query": "富士山"}))
    assert [item["id"] for item in result["items"]] == [close, filmed, distant, no_gps]
    for search in vector_index.searches:
        assert set(search["filter"]["must"][0]["has_id"]) == {distant, no_gps, filmed}

    for query, expected in (
        ("拍到富士山的照片", [close, distant, no_gps]),
        ("在北京拍到富士山", []),
        ("在日本拍到富士山", [close, filmed, distant]),
        ("2025年6月6日的富士山", [filmed, distant]),
    ):
        page = complete_search(context.client.post("/api/ai-search", json={"query": query}))
        assert [item["id"] for item in page["items"]] == expected

    with context.db() as db:
        db.get(MediaSearchIndex, no_gps).description = "远处是海。"
        moved = db.get(Media, distant)
        moved.latitude, moved.longitude = 39.88, 116.4
        db.commit()
    page = context.client.get(f"/api/ai-search/results/{result['search_id']}?page=1").json()
    assert [item["id"] for item in page["items"]] == [close, filmed]

    search_count = len(vector_index.searches)
    capture = complete_search(context.client.post("/api/ai-search", json={"query": "在富士山拍的照片"}))
    assert [item["id"] for item in capture["items"]] == [close]
    assert len(vector_index.searches) == search_count


def test_day_night_and_aliases_use_the_same_landmark(context, provider, monkeypatch):
    coordinates = {"latitude": 35.65858, "longitude": 139.74543}
    day = upload(context, **coordinates)["media_id"]
    night = upload(context, **coordinates)["media_id"]
    add_index(context, day, "钢架塔伸向浅蓝色的天空。")
    add_index(context, night, "夜晚的东京塔亮起橙色灯光，天空是深蓝色。")
    planned_queries = []

    def planned(db, system, content, schema):
        query = json.loads(content)["query"]
        planned_queries.append(query)
        conditions = [{"kind": kind, "mention": word} for kind, word in (("day", "白天"), ("night", "夜景")) if word in query]
        return schema(scene="", recall_terms=[], start=None, end=None, profile_ids=[], profile_mentions=[], media_type=None,
                      conditions=conditions, verify_scene=None, camera_location=None, location={
                          "name": "东京铁塔", "mention": "东京铁塔" if query.startswith("东京铁塔") else "东京塔", "area": None,
                          "visual_description": None, "visual_features": [],
                      })

    stub_plan(monkeypatch, planned)
    for query, expected in (
        ("东京塔", [night, day]), ("东京铁塔", [night, day]), ("东京塔的白天照片", [day]), ("东京塔的夜景", [night]),
    ):
        page = complete_search(context.client.post("/api/ai-search", json={"query": query}))
        assert [item["id"] for item in page["items"]] == expected
    assert planned_queries[:2] == ["东京铁塔", "东京铁塔"]

    with context.db() as db:
        db.get(MediaSearchIndex, night).description = "阳光照亮塔身。"
        db.commit()
    assert context.client.get(f"/api/ai-search/results/{page['search_id']}?page=1").json()["items"] == []
    assert not provider


def test_falling_snow_requires_evidence_in_the_scene(context, provider, monkeypatch):
    falling = upload(context)["media_id"]
    peak = upload(context)["media_id"]
    pattern = upload(context)["media_id"]
    add_index(context, falling, "路灯下，雪花正在缓缓飘落。")
    add_index(context, peak, "蓝天白云，锥形山体顶部有白色积雪。")
    add_index(context, pattern, "粉色布料上印有飘雪花状图案。")

    stub_plan(monkeypatch, lambda db, system, content, schema: schema(
        scene="", recall_terms=[], start=None, end=None, profile_ids=[], profile_mentions=[], media_type=None,
        location=None, camera_location=None, conditions=[{"kind": "snowfall", "mention": "下雪"}], verify_scene=None,
    ))
    page = complete_search(context.client.post("/api/ai-search", json={"query": "下雪的照片"}))
    assert [item["id"] for item in page["items"]] == [falling]
    assert not provider


def test_compound_scenes_verify_description_evidence_and_keep_semantic_recall(context, provider, monkeypatch):
    sitting = upload(context)["media_id"]
    running = upload(context)["media_id"]
    related = upload(context)["media_id"]
    wrong_subject = upload(context)["media_id"]
    video = upload(context, media_type="video", files=[file_payload(name="clip.mov")])["media_id"]
    hidden = upload(context)["media_id"]
    sitting_caption = "一只狗坐在草地上。"
    still_caption = "幼犬四爪离地，跃过一片青草。"
    related_caption = "一只小狗在干草坡上朝镜头迈步。"
    wrong_subject_caption = "一名小孩在草坪上奔跑。"
    video_caption = "0.0秒：犬进入青草覆盖的空地。\n0.6秒：犬侧身追逐同伴。"
    for mid, caption, score in (
        (sitting, sitting_caption, 1), (running, still_caption, 0.4), (related, related_caption, 1),
        (wrong_subject, wrong_subject_caption, 1), (video, video_caption, 0.44),
    ):
        add_index(context, mid, caption, [score, (1 - score**2)**0.5] + [0] * (ai.DIMENSIONS - 2))
    add_index(context, hidden, "一只狗在草地上奔跑。")
    with context.db() as db:
        db.get(Media, hidden).share_allowed = False
        db.commit()
    sync_vectors(context)
    original = ai.chat
    checks = []

    def planned(db, system, content, schema=None, *, model=None):
        if schema is ai.QueryPlan:
            return schema(scene="一只狗在草地上奔跑", recall_terms=[], start=None, end=None, profile_ids=[],
                          profile_mentions=[], media_type=None, location=None, camera_location=None, conditions=[],
                          verify_scene="action")
        if schema is ai.ActionMatches:
            descriptions = {entry["description"]: entry["n"] for entry in json.loads(content)["records"]}
            assert descriptions.keys() == {"画面：" + caption for caption in (
                sitting_caption, still_caption, related_caption, wrong_subject_caption, video_caption,
            )}
            checks.append(descriptions)
            return schema(matches=[
                {"n": descriptions["画面：" + sitting_caption], "relevance": "related",
                 "subject": "一只狗", "action": "坐在", "environment": "草地上"},
                {"n": descriptions["画面：" + still_caption], "relevance": "direct",
                 "subject": "幼犬", "action": "四爪离地跃过", "environment": "一片青草"},
                {"n": descriptions["画面：" + related_caption], "relevance": "direct",
                 "subject": "小狗", "action": "朝镜头迈步", "environment": "干草坡"},
                {"n": descriptions["画面：" + wrong_subject_caption], "relevance": "direct",
                 "subject": "小狗", "action": "奔跑", "environment": "草坪"},
                {"n": descriptions["画面：" + video_caption], "relevance": "direct",
                 "subject": "犬", "action": "侧身追逐同伴", "environment": "青草覆盖的空地"},
            ])
        if schema is ai.ActionCorrections:
            descriptions = {entry["description"]: entry["n"] for entry in json.loads(content)["records"]}
            assert "画面：" + wrong_subject_caption not in descriptions
            checks.append(descriptions)
            return schema(corrections=[
                {"n": descriptions["画面：" + sitting_caption], "relevance": "exclude"},
                {"n": descriptions["画面：" + related_caption], "relevance": "related"},
            ])
        return original(db, system, content, schema, model=model)

    monkeypatch.setattr(ai, "chat", planned)
    act(context, "viewer")
    result = complete_search(context.client.post("/api/ai-search", json={"query": "一只狗在草地上奔跑"}))
    assert [item["id"] for item in result["items"]] == [video, running, related]
    assert len(checks) == 2
    with context.db() as db:
        db.get(MediaSearchIndex, running).description = "幼犬在草地上趴着。"
        db.commit()
    page = context.client.get(f"/api/ai-search/results/{result['search_id']}?page=1").json()
    assert [item["id"] for item in page["items"]] == [video, related]
    assert len(checks) == 2


def test_celebration_keeps_explicit_visual_evidence_when_model_omits_it(context, provider, monkeypatch):
    birthday = upload(context)["media_id"]
    first_hundred_days = upload(context)["media_id"]
    ambiguous = upload(context)["media_id"]
    add_index(context, birthday, "一人戴着写有 Happy Birthday 的帽子，手里端着蛋糕。")
    add_index(context, first_hundred_days, "桌上摆着插有蜡烛的蛋糕，蛋糕上写着 100days。")
    add_index(context, ambiguous, "人群围坐着，桌面放了一个蛋糕。")
    sync_vectors(context)
    original = ai.chat

    def planned(db, system, content, schema=None):
        if schema is ai.QueryPlan:
            return schema(scene="生日庆祝、生日蛋糕、蜡烛", recall_terms=[], start=None, end=None, profile_ids=[],
                          profile_mentions=[], media_type=None, location=None, camera_location=None, conditions=[],
                          verify_scene="event")
        if schema is ai.SceneMatches:
            records = json.loads(content)["records"]
            assert records == [{"n": 1, "description": "画面：人群围坐着，桌面放了一个蛋糕。"}]
            return schema(matches=[])
        return original(db, system, content, schema)

    monkeypatch.setattr(ai, "chat", planned)
    result = complete_search(context.client.post("/api/ai-search", json={"query": "过生日"}))
    assert [item["id"] for item in result["items"]] == [birthday]


def test_query_with_a_state_in_a_place_gets_verified(context, provider, monkeypatch):
    closed_eyes = upload(context)["media_id"]
    awake = upload(context)["media_id"]
    in_bed = upload(context)["media_id"]
    add_index(context, closed_eyes, "婴儿双眼闭合，躺在带遮阳篷的婴儿车里。")
    add_index(context, awake, "婴儿睁着眼，在推车里举起玩具。")
    add_index(context, in_bed, "婴儿在床上睡着了。")
    sync_vectors(context)
    original = ai.chat

    def planned(db, system, content, schema=None, *, model=None):
        if schema is ai.QueryPlan:
            return schema(scene="宝宝在推车里睡着", recall_terms=[], start=None, end=None, profile_ids=[],
                          profile_mentions=[], media_type=None, location=None, camera_location=None, conditions=[],
                          verify_scene=None)
        if schema is ai.ActionCorrections:
            records = {entry["description"]: entry["n"] for entry in json.loads(content)["records"]}
            return schema(corrections=[
                {"n": records["画面：婴儿双眼闭合，躺在带遮阳篷的婴儿车里。"], "relevance": "direct"},
                {"n": records["画面：婴儿睁着眼，在推车里举起玩具。"], "relevance": "exclude"},
                {"n": records["画面：婴儿在床上睡着了。"], "relevance": "exclude"},
            ])
        return original(db, system, content, schema, model=model)

    monkeypatch.setattr(ai, "chat", planned)
    result = complete_search(context.client.post("/api/ai-search", json={"query": "宝宝在推车里睡着"}))
    assert [item["id"] for item in result["items"]] == [closed_eyes]


def test_located_state_uses_semantic_setting_and_keeps_high_scene_scores(context, provider, monkeypatch):
    unrelated = [upload(context)["media_id"] for _ in range(ai.STATE_REVIEW_SIZE)]
    for mid in unrelated:
        add_index(context, mid, "一个人在屋里走动。")
    high_score = upload(context)["media_id"]
    implied_setting = upload(context)["media_id"]
    omitted = upload(context)["media_id"]
    different_state = upload(context)["media_id"]
    weak_setting = upload(context)["media_id"]
    weak_caption = "画面：小婴儿在带轮座椅内闭眼，遮阳棚挡住头顶。"
    add_index(context, weak_setting, weak_caption.removeprefix("画面："))
    implied_caption = "画面：婴儿在带轮遮阳篷座椅中双眼闭合。"
    omitted_caption = "画面：宝宝枕着靠垫，闭眼躺在有遮阳篷的带轮小车中。"
    different_caption = "画面：宝宝睁着眼坐在有遮阳篷的推车里。"
    add_index(context, high_score, "婴儿在推车内闭眼休息。")
    for mid, caption in ((implied_setting, implied_caption), (omitted, omitted_caption), (different_state, different_caption)):
        add_index(context, mid, caption.removeprefix("画面："))
    candidates = [(high_score, 0.8), *((mid, 0.55) for mid in unrelated),
                  (implied_setting, 0.40), (omitted, 0.39), (different_state, 0.38), (weak_setting, 0.37)]
    searches, reviewed = [], set()

    def search(vector_value, ids, floor):
        searches.append((vector_value[0], set(ids)))
        return candidates if vector_value[0] > 0 else [(mid, 0.55) for mid in (implied_setting, omitted, different_state)]

    def embed_scenes(db, texts):
        assert texts == ["宝宝在推车里睡着", "推车"]
        return [vector(), vector(-1)]

    original = ai.chat
    monkeypatch.setattr(ai.settings(), "ai_analysis_model", "gpt-6.1-sol")

    def planned(db, system, content, schema=None, *, model=None):
        if schema is ai.QueryPlan:
            return schema(scene="宝宝在推车里睡着", recall_terms=[], start=None, end=None, profile_ids=[],
                          profile_mentions=[], media_type=None, location=None, camera_location=None, conditions=[],
                          verify_scene="action")
        if schema is ai.ActionCorrections:
            records = {entry["description"]: entry["n"] for entry in json.loads(content)["records"]}
            if model == ai.CHAT_MODEL:
                assert {implied_caption, omitted_caption, different_caption, weak_caption} <= records.keys()
                return schema(corrections=[{"n": records[implied_caption], "relevance": "direct"},
                                           {"n": records[different_caption], "relevance": "exclude"}])
            reviewed.update(records)
            return schema(corrections=[{"n": n, "relevance": "direct" if "闭眼" in caption or "双眼闭合" in caption else "exclude"}
                                       for caption, n in records.items()])
        if schema is ai.ActionMatches:
            pytest.fail("Situated states should be screened one candidate at a time")
        return original(db, system, content, schema, model=model)

    monkeypatch.setattr(ai, "search_vector_index", lambda: SimpleNamespace(search=search))
    monkeypatch.setattr(ai, "embed_texts", embed_scenes)
    monkeypatch.setattr(ai, "chat", planned)
    result = complete_search(context.client.post("/api/ai-search", json={"query": "宝宝在推车里睡着"}))
    assert [item["id"] for item in result["items"]] == [high_score, implied_setting, omitted, weak_setting]
    assert searches == [(1, {mid for mid, _ in candidates}), (-1, {mid for mid, _ in candidates})]
    assert {implied_caption, omitted_caption, weak_caption} <= reviewed
    assert different_caption not in reviewed


def test_unlimited_results_page_in_stable_order_with_current_visibility(context, provider):
    ids = [upload(context)["media_id"] for _ in range(41)]
    for mid in ids:
        add_index(context, mid)
    for caption in ["室内睡觉", "没有海边场景", "印着海边图案的衣服"]:
        add_index(context, upload(context)["media_id"], caption, vector(-1))
    sync_vectors(context)
    act(context, "viewer")
    first = complete_search(context.client.post("/api/ai-search", json={"query": "海边"}))
    path = "/api/ai-search/results/" + first["search_id"]
    expected = sorted(ids, reverse=True)
    initial_calls = list(provider)
    assert first["page_size"] == 20
    for page in [1, 2, 3, 2, 1]:
        result = context.client.get(path, params={"page": page}).json()
        assert result["page"] == page and result["total"] == 41
        assert [item["id"] for item in result["items"]] == expected[(page - 1)*20:page*20]
    assert first["items"] == context.client.get(path, params={"page": 1}).json()["items"]
    with context.db() as db:
        db.get(Media, expected[20]).share_allowed = False
        db.commit()
    last = context.client.get(path, params={"page": 3}).json()
    assert last["total"] == 40 and last["page"] == 2
    assert [item["id"] for item in last["items"]] == expected[21:]
    assert context.client.get(path, params={"page": 0}).status_code == 422
    act(context, "member")
    assert context.client.get(path, params={"page": 1}).status_code == 410
    assert provider == initial_calls
    assert [call[0] for call in initial_calls] == ["chat/completions", "embeddings"]


def test_equally_relevant_photos_are_sorted_by_vector_score(context, provider):
    old = upload(context, taken="2026-11-03T20:36:00")["media_id"]
    newest = upload(context, taken="2026-10-14T21:11:00")["media_id"]
    add_index(context, old, "旧照片海边", [0.8, 0.6] + [0] * (ai.DIMENSIONS - 2))
    add_index(context, newest, "新上传照片海边", vector())
    sync_vectors(context)
    response = context.client.post("/api/ai-search", json={"query": "海边"})
    assert response.status_code == 200, response.text
    assert [x["id"] for x in complete_search(response)["items"]] == [newest, old]
    assert [c[0] for c in provider] == ["chat/completions", "embeddings"]
    assert "candidates" not in json.loads(provider[0][1]["messages"][1]["content"])


def test_vector_service_failure_keeps_search_retryable(context, provider, vector_index, monkeypatch):
    mid = upload(context)["media_id"]
    add_index(context, mid)
    sync_vectors(context)
    body = {"query": "海边"}

    def unavailable(*args):
        raise httpx.ConnectError("test connection failure")

    with monkeypatch.context() as patch:
        patch.setattr(vector_index.index, "search", unavailable)
        events = search_events(context.client.post("/api/ai-search", json=body))
    assert events[-1] == ("error", {"status": 503, "detail": "影像搜索索引暂时不可用，请稍后重试"})
    assert [item["id"] for item in complete_search(context.client.post("/api/ai-search", json=body))["items"]] == [mid]


def test_vector_sync_retains_mysql_embeddings_and_rebuilds_from_them(context, vector_index):
    mid = upload(context)["media_id"]
    add_index(context, mid, "蛋糕", vector(-1))
    assert context.client.put(f"/api/media/{mid}", json={"tags": ["过生日"]}).status_code == 200
    with context.db() as db:
        row = db.get(MediaSearchIndex, mid)
        row.context_fingerprint = ai.search_context(db.get(Media, mid), row)[1]
        row.context_embedding = vector()
        db.commit()

    assert sync_vectors(context) == 1
    assert vector_index.points[mid]["vector"] == [vector(-1), vector()]
    assert sync_vectors(context) == 0
    vector_index.points.clear()
    assert sync_vectors(context) == 1
    assert vector_index.points[mid]["vector"] == [vector(-1), vector()]
    assert context.client.put(f"/api/media/{mid}", json={"tags": []}).status_code == 200
    assert sync_vectors(context) == 1
    assert vector_index.points[mid]["vector"] == [vector(-1)]
    with context.db() as db:
        row = db.get(MediaSearchIndex, mid)
        assert row.embedding == vector(-1) and row.context_embedding == vector()
        db.get(Media, mid).status = "deleted"
        db.commit()
    assert sync_vectors(context) == 1
    assert vector_index.points == {}


@pytest.mark.parametrize("duration,expected",[(12,6),(120,24),(600,60)])
def test_video_frame_coverage_scales_with_duration(tmp_path,monkeypatch,duration,expected):
    import shutil,subprocess
    source=tmp_path/"preview.mp4"
    subprocess.run([ai.imageio_ffmpeg.get_ffmpeg_exe(),"-hide_banner","-loglevel","error","-f","lavfi","-i",
                    "color=c=blue:s=16x16:r=1","-t",str(duration),"-c:v","libx264","-threads","1",str(source)],check=True)
    storage=SimpleNamespace(download_object=lambda key,target:shutil.copyfile(source,target))
    db=SimpleNamespace(get=lambda *args:SimpleNamespace(object_key="previews/video.mp4"))
    captured=[]
    monkeypatch.setattr(ai,"chat",lambda db,system,content,**kwargs: captured.extend(content) or "蓝色画面")
    monkeypatch.setattr(ai,"embed",lambda *args:vector())
    description,embedding,seconds=ai.analyze_media(db,storage,SimpleNamespace(media_type="video",duration_ms=duration*1000),SimpleNamespace(sha256="test"))
    assert len(seconds)==expected
    assert seconds[-1] >= duration*.8
    assert len([x for x in captured if x["type"]=="image_url"])==expected


@pytest.mark.parametrize("has_motion", [True, False])
def test_live_photo_search_combines_still_with_available_motion(monkeypatch, has_motion):
    db = SimpleNamespace(
        get=lambda *args: SimpleNamespace(image_key="previews/still.webp"),
        scalar=lambda _: SimpleNamespace(object_key="previews/motion.mp4") if has_motion else None,
    )
    storage = SimpleNamespace(read_object=lambda _: b"still")
    monkeypatch.setattr(ai, "image_input", lambda raw: {"type": "image_url", "image_url": raw.decode()})
    calls, captured = [], []

    def frames(storage, preview, interval, count):
        calls.append((preview.object_key, interval, count))
        return [{"type": "image_url", "image_url": "motion"}], [0.0, 0.5]

    monkeypatch.setattr(ai, "video_description_frames", frames)
    monkeypatch.setattr(ai, "chat", lambda db, system, content, **kwargs: captured.extend(content) or "实况描述")
    monkeypatch.setattr(ai, "embed", lambda *args: vector())
    description, _, seconds = ai.analyze_media(
        db, storage, SimpleNamespace(media_type="live_photo"), SimpleNamespace(sha256="test", media_id=1),
    )
    assert description == "实况描述"
    assert [part["image_url"] for part in captured if part["type"] == "image_url"] == (
        ["still", "motion"] if has_motion else ["still"]
    )
    assert seconds == ([0.0, 0.5] if has_motion else [])
    assert calls == ([("previews/motion.mp4", 0.5, 7)] if has_motion else [])


def test_live_motion_backfill_handles_existing_and_late_previews(context, provider, monkeypatch):
    def add_live(content):
        media = upload(context, content=content, media_type="live_photo", files=[
            file_payload(content, "still.heic"), file_payload(content, "motion.mov", "live_video"),
        ])
        mid = media["media_id"]
        add_index(context, mid, "室内软垫上的宝宝。")
        return mid

    first = add_live(b"test-ready-live")
    late = add_live(b"test-late-live")
    still = upload(context)["media_id"]
    add_index(context, still, "一张静态照片。")
    calls = []
    available = True

    def describe(db, prompt, content, schema=None, *, model=None):
        assert schema is ai.LiveMotionBatch
        calls.append(content)
        if not available:
            raise HTTPException(502, "Temporary error")
        return schema(clips=[{"n": 1, "description": "幼儿双手撑地，交替移动手脚向前。"}])

    monkeypatch.setattr(ai, "chat", describe)
    monkeypatch.setattr(ai, "video_description_frames", lambda *args: ([{"type": "image_url"}], [0.0, 0.5]))

    def ready(db, mid):
        file = db.scalar(select(MediaFile).where(MediaFile.media_id == mid, MediaFile.file_role == "live_video"))
        db.add(VideoPreview(sha256=file.sha256, status="ready", object_key=f"previews/{mid}.mp4"))
        db.commit()

    with context.db() as db:
        ready(db, first)
        original_updated = db.get(MediaSearchIndex, first).updated_at
        retry_at = {}
        assert ai.index_live_motion(db, context.storage, 12, retry_at) == 1
        db.expire_all()
        row = db.get(MediaSearchIndex, first)
        assert row.updated_at == original_updated and row.status == "ready"
        assert row.description == "室内软垫上的宝宝。\n实况动态：幼儿双手撑地，交替移动手脚向前。"
        assert row.frame_seconds == [0.0, 0.5] and row.context_embedding
        assert "实况动态" in row.context_description
        assert not db.get(MediaSearchIndex, late).frame_seconds
        assert ai.index_live_motion(db, context.storage, 12, retry_at) == 0
        assert len(calls) == 1

        ready(db, late)
        available = False
        assert ai.index_live_motion(db, context.storage, 12, retry_at) == 0
        assert db.get(MediaSearchIndex, late).status == "ready" and not db.get(MediaSearchIndex, late).frame_seconds
        assert ai.index_live_motion(db, context.storage, 12, retry_at) == 0
        assert len(calls) == 2
        available = True
        retry_at[late] = 0
        assert ai.index_live_motion(db, context.storage, 12, retry_at) == 1
        db.expire_all()
        assert db.get(MediaSearchIndex, late).frame_seconds == [0.0, 0.5]
        assert not db.get(MediaSearchIndex, still).frame_seconds
        assert ai.index_live_motion(db, context.storage, 12, retry_at) == 0
    assert len(calls) == 3


def test_parallel_budget_reservations_do_not_deadlock_or_exceed_limit(mysql_engine, monkeypatch):
    from concurrent.futures import ThreadPoolExecutor
    from threading import Barrier
    from uuid import uuid4
    from sqlalchemy import delete
    from sqlalchemy.orm import sessionmaker
    month = 'T' + uuid4().hex[:6]
    monkeypatch.setattr(ai, 'datetime', SimpleNamespace(now=lambda tz: SimpleNamespace(strftime=lambda fmt: month)))
    monkeypatch.setattr(settings(), 'ai_search_enabled', True)
    monkeypatch.setattr(settings(), 'openai_api_key', 'test-key')
    monkeypatch.setattr(settings(), 'ai_monthly_budget_usd', 0.02)
    monkeypatch.setattr(httpx.Client, 'post', lambda self, url, **kwargs: httpx.Response(200, request=httpx.Request('POST', url), json={'data': []}))
    factory = sessionmaker(bind=mysql_engine, expire_on_commit=False)
    barrier = Barrier(8)
    def reserve(_):
        barrier.wait()
        with factory() as db:
            try:
                ai.openai_call(db, 'embeddings', {})
                return 'sent'
            except HTTPException as exc:
                assert exc.status_code == 429
                return 'budget'
    try:
        with ThreadPoolExecutor(max_workers=8) as pool:
            results = list(pool.map(reserve, range(8)))
        assert results.count('sent') == 4
        assert results.count('budget') == 4
        with factory() as db:
            assert db.get(AISpend, month).amount == Decimal('0.020000')
    finally:
        with factory() as db:
            db.execute(delete(AISpend).where(AISpend.month == month)); db.commit()


def test_analysis_and_online_search_use_separate_models(monkeypatch):
    payloads=[]
    def request(db, endpoint, payload):
        payloads.append(payload)
        return {"choices":[{"finish_reason":"stop","message":{"content":"画面描述"}}]}
    monkeypatch.setattr(ai,"openai_call",request)
    ai.chat(None,"system","query")
    model = type(ai.settings()).model_fields["ai_analysis_model"].default
    ai.chat(None,"system","image",model=model)
    assert payloads[0]["model"]=="gpt-4.1-mini"
    assert payloads[0]["temperature"]==0
    assert payloads[1]["model"]=="gpt-6.2-sol"
    assert payloads[1]["reasoning_effort"]=="low"
    assert payloads[1]["max_completion_tokens"]==3000
    assert "temperature" not in payloads[1] and "max_tokens" not in payloads[1]


@pytest.mark.parametrize("model,budget,expected",[
    ("gpt-4.1-mini",80,"0.000500"),
    ("gpt-6.1-sol",0.1,"0.002620"),
    ("gpt-6.2-sol",0.1,"0.002620"),
])
def test_model_specific_cached_token_accounting(mysql_engine,monkeypatch,model,budget,expected):
    from uuid import uuid4
    from sqlalchemy import delete
    from sqlalchemy.orm import sessionmaker
    month='T'+uuid4().hex[:6]
    monkeypatch.setattr(ai,'datetime',SimpleNamespace(now=lambda tz:SimpleNamespace(strftime=lambda fmt:month)))
    monkeypatch.setattr(settings(),'ai_search_enabled',True)
    monkeypatch.setattr(settings(),'openai_api_key','test-key')
    monkeypatch.setattr(settings(),'ai_monthly_budget_usd',budget)
    monkeypatch.setattr(httpx.Client,'post',lambda self,url,**kwargs:httpx.Response(200,request=httpx.Request('POST',url),json={"usage":{"prompt_tokens":1000,"prompt_tokens_details":{"cached_tokens":200},"completion_tokens":100}}))
    factory=sessionmaker(bind=mysql_engine,expire_on_commit=False)
    try:
        with factory() as db:
            ai.openai_call(db,'chat/completions',{'model':model})
            db.expire_all()
            assert db.get(AISpend,month).amount==Decimal(expected)
            if budget == 0.1:
                with pytest.raises(HTTPException) as failure:
                    ai.openai_call(db,'chat/completions',{'model':model})
                assert failure.value.status_code==429
    finally:
        with factory() as db:db.execute(delete(AISpend).where(AISpend.month==month));db.commit()
