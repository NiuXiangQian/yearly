"""High-recall interaction search over synthetic captions. No external calls."""
from collections import OrderedDict
from datetime import date
import json

import pytest
from fastapi import HTTPException

from app import ai_search as ai, scene_index as index
from app.models import Child, Media, MediaSearchIndex, User
from conftest import child, upload
from test_accounts import act
from test_ai_search import add_index, complete_search, provider, sync_vectors, vector, vector_index


@pytest.mark.parametrize("query,caption,decision", [
    ("宝宝吃苹果", "婴儿旁有泰迪熊，孩子双手捧着红富士，正在啃一口苹果。", "direct"),
    ("宝宝吃苹果", "婴儿使劲咬住手中的苹果。", "direct"),
    ("宝宝吃苹果", "小孩把苹果慢慢送到嘴边。", "direct"),
    ("宝宝吃苹果", "宝宝手持苹果，上面有咬痕，嘴里还在嚼。", "related"),
    ("宝宝吃苹果", "婴儿在看着爸爸吃苹果。", "conflict"),
    ("宝宝吃苹果", "小朋友旁边有狗，狗在啃苹果。", "conflict"),
    ("宝宝吃苹果", "小朋友没有吃苹果。", "conflict"),
    ("宝宝吃苹果", "幼儿不吃苹果。", "conflict"),
    ("宝宝吃苹果", "不远处小孩吃苹果。", "direct"),
    ("宝宝吃苹果", "手捧平安果，低下头。", "review"),
    ("宝宝吃苹果", "孩子咬着苹果形状的玩具。", "conflict"),
    ("宝宝吃苹果", "孩子在吃苹果味的饼干。", "conflict"),
    ("宝宝吃苹果", "孩子正在吃苹果派。", "conflict"),
    ("宝宝吃苹果", "宝宝吃香蕉。", "conflict"),
    ("宝宝吃苹果", "小家伙把红皮白瓤的果片送到唇边。", "review"),
    ("宝宝吃苹果", "[0.0s] 画着苹果图案的衣服。\n[3.0s] 幼儿啃苹果。", "direct"),
    ("宝宝吃水果", "小孩正在吃草莓。", "direct"),
    ("小狗踢球", "一只小狗踢着皮球。", "direct"),
    ("孩子喝奶", "幼儿喝着牛奶。", "direct"),
    ("小孩看书", "小朋友翻看绘本。", "direct"),
    ("宝宝骑平衡车", "小男孩骑着滑步车。", "direct"),
    ("小朋友玩积木", "小朋友摆弄乐高。", "direct"),
])
def test_interaction_evidence(query, caption, decision):
    assert index.compare(index.parse_interaction(query), index.extract(caption)) == decision


@pytest.mark.parametrize("query,caption,quote,supported", [
    ("宝宝吃苹果", "幼儿张嘴咬橙色果肉。", "橙色果肉", False),
    ("宝宝吃梨", "幼儿张嘴咬浅黄色的果肉。", "咬浅黄色的果肉", False),
    ("宝宝吃香蕉", "小朋友手里拿着一块水果。", "一块水果", False),
    ("宝宝吃水果", "幼儿张嘴咬橙色果肉。", "橙色果肉", True),
    ("宝宝吃苹果", "小朋友咬一块红皮白瓤的果肉。", "果肉", True),
    ("宝宝吃苹果", "小朋友咬了一口红富士。另一只手上拿着果肉。", "果肉", True),
    ("宝宝吃苹果", "孩子抱着红彤彤的圆果啃了几口。", "红彤彤的圆果", True),
])
def test_object_evidence_needs_more_than_a_generic_class(query, caption, quote, supported):
    assert index.supports_object(index.parse_interaction(query), caption, quote) is supported


def test_fast_plan_never_drops_query_constraints():
    today = date(2026, 3, 1)
    people = [Child(id=i, name=f"姓名{i}", nickname="小禾", profile_type="child") for i in (1, 2)]
    plan, intent = ai.interaction_plan("去年夏天小禾在吃苹果的实况照片", people[:1], today)
    assert (plan.start, plan.end, plan.media_type) == (date(2025, 6, 1), date(2025, 8, 31), "live_photo")
    assert plan.profile_ids == [1] and intent.subject == "child"
    assert ai.interaction_plan("宝宝吃苹果", people, today)[0].profile_ids == []
    night, action = ai.interaction_plan("夜里宝宝吃苹果", people, today)
    assert night.conditions == [ai.SceneCondition(kind="night", mention="夜里")]
    assert action == index.parse_interaction("宝宝吃苹果")
    for text in ("小禾吃苹果", "宝宝没吃苹果", "在公园吃苹果", "宝宝吃苹果和梨", "宝宝吃苹果派",
                 "2025年2月29日宝宝吃苹果", "小狗在草地奔跑", "宝宝在推车里睡觉"):
        assert ai.interaction_plan(text, people, today) == (None, None)


def test_candidate_union_no_top_k_and_no_literal_requirement():
    # The full sentence, target alone and uncertain physical clues can each
    # recover a match. Explicit evidence never needs a second judgement.
    states = {i: "semantic" for i in range(1540)}
    states.update({140: "direct", 99: "related", 2: "conflict", 1539: "review"})
    sentence = [(i, 0.75 if i < 45 else 0.38) for i in range(1539)]
    obj = [(1538, 0.82), (140, 0.81), (2, 0.80)]
    selected = index.candidates(states, [sentence, obj], 0.46, 0.10)
    assert set(selected) == (set(range(45)) - {2}) | {1538, 1539}
    assert len(selected) == len(set(selected))
    assert index.candidates(states, [[(6, .43), (7, .43)]], .46, .10) == [6, 7, 1539]


def test_first_result_precedes_embedding_and_final_includes_both_rankings(context, provider, monkeypatch):
    captions = [
        "小朋友咬着红富士。",  # exact match, not yet synchronized
        "幼儿双手捧着有咬痕的苹果，嘴里在嚼。",  # near, follows all direct matches
        "小家伙把红皮白瓤的果片送到唇边。",  # below both vector thresholds
        "幼童正大口品尝脆甜的红色圆果。",  # only identified by the object search
        "小孩正在进食一碗白粥。",  # fake reviewer omits a genuine object quote
        "婴儿在旁边，爸爸正在吃苹果。",
        "娃娃在啃苹果形状的玩具。",
        "小家伙咬开红彤彤的圆果。",  # only identified by the scene search
        "幼儿张嘴咬橙色果肉。",  # a real quote, but not a fruit identification
    ]
    ids = [upload(context)["media_id"] for _ in captions]
    for mid, caption in zip(ids, captions):
        add_index(context, mid, caption)
    calls = []

    def embed(db, inputs):
        assert inputs == ["宝宝吃苹果", "苹果"]
        calls.append("embed")
        return [vector(), vector(-1)]

    def lookup(v, allowed, floor):
        assert set(allowed) == set(ids)
        calls.append("lookup")
        return [(ids[i], 0.8) for i in ([7, 4, 5, 6] if v[0] > 0 else [3, 4, 5, 6])]

    def review(db, prompt, content, schema):
        assert schema is ai.ActionMatches
        calls.append("review")
        rows = json.loads(content)["records"]
        assert {r["description"] for r in rows} == {"画面：" + captions[i] for i in (2, 3, 4, 7, 8)}
        matches = []
        for row in rows:
            caption = row["description"][3:]
            matches.append(dict(n=row["n"], relevance="direct", subject=caption[:2], action=caption[3:5],
                                environment="根本没出现的水果" if "白粥" in caption else caption[5:-1]))
        return schema(matches=matches)

    monkeypatch.setattr(ai, "embed_texts", embed)
    monkeypatch.setattr(ai.search_vector_index(), "search", lookup)
    monkeypatch.setattr(ai, "chat", review)
    with context.db() as db:
        response = ai.search(ai.SearchIn(query="宝宝吃苹果"), db=db, user=db.get(User, 1))
        first = next(m for m in response if m.event == "result")
        assert first.data["id"] == ids[0] and not calls
        rest = list(response)
        results = rest[-1].data["item_ids"]
        assert results[0] == ids[0] and results[-1] == ids[1]
        assert results == [ids[0]] + [m.data["id"] for m in rest if m.event == "result"]
        assert set(results) == {ids[i] for i in (0, 1, 2, 3, 7)}
        assert calls == ["embed", "lookup", "lookup", "review"] and not provider
    again = complete_search(context.client.post("/api/ai-search", json={"query": "宝宝吃苹果"}))
    assert [row["id"] for row in again["items"]] == results
    assert calls == ["embed", "lookup", "lookup", "review", "lookup", "lookup"]


def test_fast_results_always_recheck_scope_revision_and_page(context, provider, vector_index, monkeypatch):
    person = child(context, "小禾")["id"]
    ids = [upload(context, [person])["media_id"] for _ in range(4)]
    other = upload(context)["media_id"]
    for mid in [*ids, other]:
        add_index(context, mid, "小孩子喝牛奶。")
    sync_vectors(context)
    with context.db() as db:
        assert set(index.warm_index(db, {})) == {*ids, other}
        db.get(Media, ids[3]).share_allowed = False
        db.commit()
    monkeypatch.setattr(ai, "PAGE_SIZE", 2)
    act(context, "viewer")
    query = {"query": "小禾喝奶的照片"}
    page = complete_search(context.client.post("/api/ai-search", json=query))
    assert page["total"] == 3 and [r["id"] for r in page["items"]] == ids[2::-1][:2]
    assert all(set(call["filter"]["must"][0]["has_id"]) == set(ids[:3]) for call in vector_index.searches)
    url = "/api/ai-search/results/" + page["search_id"] + "?page=2"
    assert [r["id"] for r in context.client.get(url).json()["items"]] == ids[:1]
    with context.db() as db:
        db.get(MediaSearchIndex, ids[0]).description = "婴儿没有喝奶。"
        db.get(Media, ids[1]).share_allowed = False
        db.commit()
    assert context.client.get(url).json()["total"] == 1
    assert complete_search(context.client.post("/api/ai-search", json=query))["total"] == 1
    assert [call[0] for call in provider] == ["embeddings"]


def test_background_index_is_bounded_and_never_masks_a_changed_caption(context, monkeypatch):
    monkeypatch.setattr(index, "_signals", OrderedDict())
    monkeypatch.setattr(index, "CAPACITY", 2)
    mid = upload(context)["media_id"]
    add_index(context, mid, "小朋友正在吃面包。")
    seen = []
    original = index.extract

    def track(caption):
        seen.append(caption)
        return original(caption)

    monkeypatch.setattr(index, "extract", track)
    with context.db() as db:
        versions = index.warm_index(db, {})
        assert index.warm_index(db, versions) == versions
        assert len(seen) == 1
        assert "面包" in index.evidence(seen[0]).objects and len(seen) == 1
        db.get(MediaSearchIndex, mid).description = "女孩翻看绘本。"
        db.commit()
        # Request-time checks use the caption itself, even before the next refresh.
        assert "书" in index.evidence(db.get(MediaSearchIndex, mid).description).objects
        index.evidence("街道")
        assert len(index._signals) == 2
        assert all(isinstance(key, bytes) and len(key) == 32 for key in index._signals)
        index.evidence(seen[0])
        assert len(seen) == 4


def test_provider_error_after_first_result_is_retryable_and_not_cached(context, provider, monkeypatch):
    mid = upload(context)["media_id"]
    add_index(context, mid, "小男孩骑着自行车。")
    with context.db() as db:
        data = ai.SearchIn(query="孩子骑自行车")
        user = db.get(User, 1)
        with monkeypatch.context() as patch:
            def unavailable(*args):
                raise HTTPException(503, "暂时不可用")
            patch.setattr(ai, "embed_texts", unavailable)
            events = list(ai.search(data, db=db, user=user))
            assert [m.event for m in events][-2:] == ["result", "error"]
            assert events[-1].data["status"] == 503
        assert list(ai.search(data, db=db, user=user))[-1].data["item_ids"] == [mid]
