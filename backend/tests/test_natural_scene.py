"""Verify both early evidence and the independent semantic tail without real provider calls."""
from datetime import date
import json
from threading import Event

import pytest

from app import ai_search as ai, natural_scene as natural, scene_index
from app.models import Child, Media, MediaSearchIndex, User
from conftest import child, upload
from test_accounts import act
from test_ai_search import add_index, complete_search, provider, sync_vectors, vector_index, vector


TODAY = date(2026, 1, 2)


def scene_request(text, profiles=()):
    return ai._visual_plan(text, profiles, TODAY, natural.parse)


@pytest.mark.parametrize("phrase,start,end,kind", [
    ("帮我找一下昨天的照片", "2026-01-01", "2026-01-01", "photo"),
    ("前天拍的实况照片", "2025-12-31", "2025-12-31", "live_photo"),
    ("上周的照片", "2025-12-22", "2025-12-28", "photo"),
    ("这周拍到的视频", "2025-12-29", "2026-01-04", "video"),
    ("上个月的图片", "2025-12-01", "2025-12-31", "photo"),
    ("本月", "2026-01-01", "2026-01-31", None),
    ("最近七天", "2025-12-27", "2026-01-02", None),
    ("近30天", "2025-12-04", "2026-01-02", None),
    ("今年夏天拍的视频", "2026-06-01", "2026-08-31", "video"),
])
def test_relative_windows_include_the_requested_end_day(phrase, start, end, kind):
    plan = ai.direct_plan(natural.describe(phrase), [], TODAY)
    assert (plan.start.isoformat(), plan.end.isoformat(), plan.media_type) == (start, end, kind)


@pytest.mark.parametrize("phrase,caption", [
    ("请帮我找找宝宝在推车里睡觉的照片", "婴儿平躺在婴儿车内，正在熟睡。"),
    ("躺在沙发上的小朋友", "小孩仰躺在客厅的沙发上。"),
    ("看看宝宝趴在床上抬头的照片", "幼儿俯卧在床单上，抬起头看镜头。"),
    ("宝宝戴着帽子看镜头", "一名幼儿头戴浅棕色针织帽，正看着镜头。"),
    ("帮我找上周在草地上奔跑的小狗", "一只柴犬在草坡上向前跑动。"),
    ("小狗叼着飞盘", "金毛嘴里叼着飞盘。"),
    ("宝宝拿着拨浪鼓", "幼儿手持一个拨浪鼓。"),
    ("穿着黄色衣服的宝宝", "孩子穿着一件黄色的长袖上衣。"),
    ("小朋友在帐篷里吹泡泡", "幼儿在帐篷里吹泡泡。"),
    ("孩子在游泳池里游泳", "小孩在泳池里游泳。"),
    ("戴着帽子看镜头的宝宝", "幼儿戴着蓝色毛线帽，看向镜头。"),
    ("小猫在窗台上睡觉", "猫咪在窗台上睡着了。"),
    ("帮我找找宝宝趴在床上抬头看镜头的照片", "幼儿俯卧在床单上。幼儿抬头看向镜头。左侧边缘露出另一人的部分手臂。"),
    ("上周拍的小朋友在海边玩球的视频", "孩子正在海边玩球。"),
    ("宝宝在推车里睡觉", "婴儿躺在推车里，处于睡眠状态。"),
    ("宝宝拿着风车", "幼儿一只手抓着风车，另一只手向前伸。"),
])
def test_combinations_and_unlisted_objects(phrase, caption):
    plan, scene = scene_request(phrase)
    assert scene and plan.verify_scene == "action"
    assert natural.compare(scene, caption, scene_index.evidence(caption)) == "direct"


@pytest.mark.parametrize("phrase,caption", [
    ("宝宝在推车里睡觉", "婴儿在床上睡觉。\n[43.0s] 婴儿坐在推车里挥手。"),
    ("宝宝在推车里睡觉", "婴儿穿着睡衣在推车里看书。"),
    ("宝宝在推车里睡觉", "婴儿在推车里没有睡觉。"),
    ("宝宝在床上笑", "妈妈在床上微笑，婴儿闭着双眼。"),
    ("小狗在草地上奔跑", "猫在草地上跑动，小狗站在旁边。"),
    ("小狗在草地上奔跑", "小狗沿着步道奔跑，远处的草坡上有几棵树。"),
    ("小狗在草地上奔跑", "一只小狗在跑道上坐着，背景是草坪。"),
    ("小狗在草地上奔跑", "衣服上印有小狗在草地上奔跑的图案。"),
    ("宝宝在沙发上坐着", "婴儿坐在沙发旁的地毯上。"),
    ("宝宝穿红色衣服", "孩子穿着白色衬衫，背景有红色衣服。"),
    ("宝宝趴在床上笑", "孩子趴在床上，嘴巴张开，另一位家人在微笑。"),
    ("宝宝拿着风车", "宝宝握住小风车形状的饼干。"),
    ("戴帽子的小朋友", "椅子上放着一顶帽子，小孩在一旁玩耍。"),
    ("宝宝在床上笑", "小孩趴在床上。另一位家人在旁边笑。"),
    ("宝宝在床上笑", "两个小孩，一个躺在床上，另一个坐在沙发上大笑。"),
    ("宝宝在床上笑", "[0.0s] 小孩躺在床上。[5.2s] 小孩靠在沙发上笑。"),
    ("宝宝在床上笑", "0秒：小孩躺在床上。20秒：小孩靠在沙发上笑。"),
])
def test_ambiguous_evidence_must_not_be_published_early(phrase, caption):
    _, scene = scene_request(phrase)
    assert scene and natural.compare(scene, caption, scene_index.evidence(caption)) != "direct"


def test_name_time_and_unresolved_modifiers():
    profiles = [Child(id=4, name="小禾", nickname="豆豆", profile_type="child"),
                Child(id=7, name="毛球", profile_type="pet", species="犬")]
    plan, scene = scene_request("我想看看上个月晚上小禾在沙发上睡觉的视频", profiles)
    assert scene.subject == "child" and plan.profile_ids == [4] and plan.media_type == "video"
    assert "小禾" not in plan.scene and plan.profile_mentions == ["小禾"]
    assert plan.start == date(2025, 12, 1) and plan.end == date(2025, 12, 31)
    assert plan.conditions == [ai.SceneCondition(kind="night", mention="晚上")]
    pet, scene = scene_request("毛球在草地上跑", profiles)
    assert pet.profile_ids == [7] and scene.subject == "dog"
    profiles.append(Child(id=8, name="小雨", nickname="豆豆", profile_type="child"))
    for text in ["豆豆在床上笑", "宝宝不要在床上睡觉", "不是宝宝在笑", "宝宝和小狗在草地上玩",
                 "只要上个月小狗在草坡上奔跑", "妈妈抱着宝宝", "2025年2月29日宝宝在床上笑",
                 "小孩在推车旁边睡觉", "小孩在床上或者推车里睡觉", "上个月在富士山上奔跑的小狗",
                 "小孩在沙发上抱着小猫", "妈妈过生日", "带我去看海", "宝宝在北京奔跑"]:
        assert scene_request(text, profiles) == (None, None), text


def test_local_stream_then_all_evidence_and_semantic_candidates(context, provider, vector_index, monkeypatch):
    captions = [
        "幼儿在小床上酣睡。",  # recognized even before the vector is synchronized
        "小孩闭着双眼，脸颊靠在枕头上。",  # below both floors
        "襁褓里的小家伙呼吸均匀，身下是铺好的被褥。",  # object vector only
        "襁褓中安静的幼童，裹着柔软的毯子。",  # no query words
        "婴儿坐在床上吃东西。",
        "婴儿推车里放着睡衣。",
        "坐在车里的大人。",
        "小家伙在被褥里发出轻微鼾声。",  # weak paraphrase in sparse sentence results
        "从窗外照到床单上的日光。",  # strong semantic decoy without an actor
    ]
    ids = []
    for caption in captions:
        mid = upload(context)["media_id"]
        ids.append(mid)
        add_index(context, mid, caption)
    hidden = upload(context)["media_id"]
    add_index(context, hidden, "宝宝在床上睡觉。")
    with context.db() as db:
        db.get(Media, hidden).share_allowed = False
        db.commit()
    calls = []

    def embeddings(db, inputs):
        assert inputs == ["宝宝在床上睡觉", "床"]
        calls.append("embedding")
        return [vector(), vector(-1)]

    def search(value, scope, floor):
        assert set(scope) == set(ids)
        calls.append("vector")
        if value[0] == 1:
            return [(ids[k], .83) for k in (3, 4, 5, 8)] + [(ids[7], .37)]
        return [(ids[k], .83) for k in (2, 4)]

    def judge(db, system, content, schema):
        assert schema == ai.SceneChoices
        calls.append("judge")
        entries = json.loads(content)["records"]
        original = {captions.index(row["description"].removeprefix("1 ")): row["n"] for row in entries}
        # The seated child eating and the sleepwear prop are locally ruled out.
        assert {4, 5}.isdisjoint(original)
        assert set(original) == {1, 2, 3, 7, 8}
        assert json.loads(content)["required"] == ["床", "睡觉"]
        return schema(direct=[{"n": original[1], "evidence": [1]},
                              {"n": original[3], "evidence": [1]}],
                      related=[{"n": original[2], "evidence": [1]},
                               {"n": original[7], "evidence": [1]}],
                      exclude=[original[8]])

    monkeypatch.setattr(ai, "embed_texts", embeddings)
    monkeypatch.setattr(vector_index.index, "search", search)
    monkeypatch.setattr(ai, "chat", judge)
    data = ai.SearchIn(query="帮我找一下宝宝在床上睡觉的照片")
    with context.db() as db:
        response = ai.search(data, db=db, user=db.get(User, 3))
        first = next(e for e in response if e.event == "result")
        assert first.data["id"] == ids[0] and calls == []
        rest = list(response)
        assert calls == ["embedding", "vector", "vector", "judge"]
        assert rest[-1].data["item_ids"] == [ids[i] for i in (0, 3, 1, 2, 7)]
        assert rest[-1].data["item_ids"] == [ids[0]] + [e.data["id"] for e in rest if e.event == "result"]
    act(context, "viewer")
    assert complete_search(context.client.post("/api/ai-search", json=data.model_dump()))["total"] == 5
    assert calls == ["embedding", "vector", "vector", "judge", "vector", "vector"]


def test_omitted_or_duplicate_decisions_are_rechecked_and_page_stays_current(context, provider, monkeypatch):
    person = child(context, "小禾")["id"]
    ids = [upload(context, [person], taken="2024-08-01T21:25:00")["media_id"] for _ in range(4)]
    outside = [upload(context, [person], taken="2024-02-01T21:25:00")["media_id"],
               upload(context, taken="2024-08-01T21:25:00")["media_id"],
               upload(context, [person], taken="2024-08-01T12:00:00")["media_id"]]
    for i, mid in enumerate(ids):
        caption = "小孩在窗台上笑着。" if i == 3 else f"小家伙在窗边，嘴角上扬。片段{i}"
        add_index(context, mid, "夜晚。" + caption)
    for i, mid in enumerate(outside):
        add_index(context, mid, ("夜晚。" if i != 2 else "白天。") + "宝宝在窗台上笑着。")
    sync_vectors(context)
    calls = []

    def judge(db, system, content, schema, *, model=None):
        records = json.loads(content)["records"]
        calls.append([r["description"][-1] for r in records])
        if schema == ai.SceneChoices:
            assert len(records) == 3
            return schema(direct=[{"n": n, "evidence": [2]} for n in [1, 2, 98]],
                          related=[], exclude=[2])
        assert schema == ai.ActionCorrections and len(records) == 2
        return schema(corrections=[{"n": 1, "relevance": "direct"}, {"n": 2, "relevance": "related"}])

    monkeypatch.setattr(ai, "chat", judge)
    monkeypatch.setattr(ai, "PAGE_SIZE", 2)
    act(context, "viewer")
    page = complete_search(context.client.post("/api/ai-search", json={"query": "2024年夏天夜里小禾在窗台上笑的照片"}))
    assert calls == [["2", "1", "0"], ["1", "0"]]
    assert [r["id"] for r in page["items"]] == ids[3:1:-1] and page["total"] == 4
    url = "/api/ai-search/results/" + page["search_id"] + "?page=2"
    assert [r["id"] for r in context.client.get(url).json()["items"]] == ids[1::-1]
    with context.db() as db:
        db.get(Media, ids[0]).share_allowed = False
        db.get(MediaSearchIndex, ids[3]).description = "白天。宝宝在窗户边睡觉。"
        db.commit()
    revised = context.client.get(url).json()
    assert revised["total"] == 2 and [r["id"] for r in revised["items"]] == ids[2:0:-1]
    assert len(calls) == 2


def test_more_than_one_page_without_vector_points_remains_searchable(context, provider):
    ids = []
    for _ in range(23):
        mid = upload(context)["media_id"]
        add_index(context, mid, "小孩坐在沙发上微笑。")
        ids.append(mid)
    with context.db() as db:
        events = list(ai.search(ai.SearchIn(query="宝宝坐在沙发上微笑"), db=db, user=db.get(User, 1)))
    done = events[-1].data
    assert [e.data["id"] for e in events if e.event == "result"] == done["item_ids"] == ids[::-1][:20]
    assert done["total"] == len(ids) and [p[0] for p in provider] == ["embeddings"]
    url = "/api/ai-search/results/" + done["search_id"] + "?page=2"
    assert [r["id"] for r in context.client.get(url).json()["items"]] == ids[::-1][20:]


def test_dual_evidence_and_partial_clues_do_not_depend_on_a_top_k():
    _, scene = scene_request("宝宝趴在床上抬头看镜头")
    caption = "小孩俯卧在床单上，抬起头朝拍摄的人望去。"
    assert natural.compare(scene, caption, scene_index.evidence(caption)) == "review"
    sentence = [(i, .84) for i in range(141)] + [(141, .49), (142, .38)]
    focused = [(0, .8), (141, .48)]
    states = {i: "semantic" for i in range(143)}
    states.update({0: "direct", 143: "review"})
    pending = natural.candidates(states, sentence, focused, .46, .10)
    assert set(pending) == set(range(1, 142)) | {143}
    assert len(pending) == len(set(pending))


@pytest.mark.parametrize("query,caption", [
    ("宝宝在推车里睡觉", "婴儿闭着双眼，被大人抱在怀中。实况动态：婴儿坐在婴儿车中，眼睛注视前方。"),
    ("宝宝在推车里睡觉", "婴儿穿着睡衣坐在推车中，先眯眼又睁开眼睛。"),
    ("宝宝在推车里睡觉", "孩子坐在汽车后排的安全座椅里安睡。"),
    ("宝宝在推车里睡觉", "闭着眼睛的婴儿躺在透明婴儿床里。护士在婴儿车旁写字。"),
    ("小狗在草地上奔跑", "小狗站在草地上，低头嗅闻一根树枝。"),
])
def test_positive_conflicts_override_a_stray_vote(query, caption):
    assert natural.contradicts(natural.parse(query), caption)


@pytest.mark.parametrize("query,caption", [
    ("宝宝在推车里睡觉", "婴儿在婴儿车里安静躺着，双眼闭合。"),
    ("宝宝在推车里睡觉", "婴儿躺在推车里，闭着双眼。实况动态：宝宝睁眼微笑。"),
    ("小狗在草地上奔跑", "金毛从草坪上快步向前。"),
])
def test_strong_indirect_evidence_can_survive_a_missed_vote(query, caption):
    scene = natural.parse(query)
    assert not natural.contradicts(scene, caption)
    assert natural.supported_alternative(scene, caption)


def test_references_must_exist_in_the_record_and_do_not_bridge_a_cut():
    parts = list(natural.passages("[0.0s] 孩子趴在床单上。[1.2s] 小孩微笑。"))
    assert natural.grounded(parts, [1, 2])
    assert natural.grounded(parts, [1, 1, 2])
    assert natural.grounded(parts, [2])
    assert not natural.grounded(parts, [0])
    assert not natural.grounded(parts, [1, 3])
    assert not natural.grounded(parts, [])
    cuts = list(natural.passages("孩子趴在床单上。画面切换：小孩在外面微笑。"))
    assert not natural.grounded(cuts, [1, 2])


def test_unconfirmed_search_checks_small_batch_first_and_drains_all(context, provider, monkeypatch):
    ids = []
    for n in range(30):
        mid = upload(context)["media_id"]
        ids.append(mid)
        add_index(context, mid, f"小孩戴着棉帽，面向镜头。片段{n}")
    waiting, release = Event(), Event()
    batches = []

    def judge(db, system, content, schema):
        records = json.loads(content)["records"]
        batches.append(len(records))
        if len(records) > 6:
            waiting.set()
            assert release.wait(timeout=8)
        return schema(direct=[{"n": r["n"], "evidence": [1]} for r in records],
                      related=[], exclude=[])

    monkeypatch.setattr(ai, "chat", judge)
    with context.db() as db:
        response = ai.search(ai.SearchIn(query="宝宝戴帽子看镜头"), db=db, user=db.get(User, 1))
        try:
            first = next(e for e in response if e.event == "result")
            assert first.data["id"] == ids[-1] and waiting.wait(timeout=2)
        finally:
            release.set()
        tail = list(response)
    assert sorted(batches) == [6, 24]
    assert tail[-1].data["total"] == 30
    assert tail[-1].data["item_ids"] == ids[::-1][:20]


def test_bad_references_are_rechecked_and_unresolved_verdicts_do_not_finish(context, provider, monkeypatch):
    mid = upload(context)["media_id"]
    add_index(context, mid, "小孩身旁放着毛线帽，面向镜头。")
    attempts = []

    def judge(db, system, content, schema, *, model=None):
        attempts.append(len(json.loads(content)["records"]))
        if schema == ai.SceneChoices:
            return schema(direct=[{"n": 1, "evidence": [1, 42]}], related=[], exclude=[])
        assert schema == ai.ActionCorrections
        return schema(corrections=[])

    monkeypatch.setattr(ai, "chat", judge)
    with context.db() as db:
        events = list(ai.search(ai.SearchIn(query="宝宝戴帽子看镜头"), db=db, user=db.get(User, 1)))
    assert attempts == [1, 1]
    assert [e.event for e in events if e.event != "stage"] == ["error"]
    assert events[-1].data["status"] == 502


def test_environment_can_span_a_continuous_pan_but_never_a_scene_cut():
    _, scene = scene_request("晚上街上的灯光")
    still = "摊位前有大人抱着婴儿，背景灯光照亮商铺。"
    motion = "夜晚街头，成人抱着小孩，行人从后面走过。"
    continuous = still + "实况动态：" + motion
    switched = still + "画面切换：" + motion
    assert natural.compare(scene, continuous, scene_index.evidence(continuous)) == "direct"
    assert natural.compare(scene, switched, scene_index.evidence(switched)) == "review"
    assert natural.contradicts(scene, "夜间室内，餐桌上的蛋糕有两根点燃的蜡烛。")
    assert not natural.contradicts(scene, "室内望向窗外，巷道上的车灯连成线。")


@pytest.mark.parametrize("caption", [
    "男子面向镜头，怀里抱着一个戴毛线帽的宝宝。",
    "穿黑色长裤的人面向镜头。婴儿戴着针织帽子，左侧有人看书。",
    "小朋友戴着帽子坐在车上，抬起一只脚，鞋底朝向镜头。",
    "小朋友头戴蝴蝶结，看向镜头。",
])
def test_gaze_or_hat_cannot_be_borrowed_from_another_subject(caption):
    scene = natural.parse("戴着帽子看镜头的宝宝")
    assert natural.contradicts(scene, caption)


def test_a_separate_genuine_gaze_is_preserved_even_in_a_group_photo():
    scene = natural.parse("戴着帽子看镜头的宝宝")
    caption = "男子面向镜头。怀里的婴儿戴着针织帽，眼睛睁开注视镜头。"
    assert not natural.contradicts(scene, caption)
    assert natural.unsupported(scene, caption) == []
    assert natural.unsupported(scene, "幼儿穿着外套，抬头看向镜头。") == ["戴着帽子"]


def test_broad_reviews_keep_tail_without_query_words_and_review_missing_subjects(context, monkeypatch):
    _, scene = scene_request("宝宝戴帽子看镜头")
    rows = {i: f"画面：人物戴着帽子，正看向镜头。序号{i}" for i in range(1, 137)}
    rows[136] = "画面：襁褓里那个小不点，头上套着针织御寒头套，正注视拍摄者。"
    rows[47] = "画面：婴儿戴着毛线帽，正面向镜头。"
    evaluated = []

    def judge(db, system, content, schema):
        records = json.loads(content)["records"]
        if schema == ai.SceneChoices:
            assert len(records) == 1 and "婴儿" in records[0]["description"]
            return schema(direct=[{"n": 1, "evidence": [1]}], related=[], exclude=[])
        assert schema == ai.SupplementaryMatches
        hits, excluded = [], []
        for row in records:
            evaluated.append(row["description"])
            assert "宝宝或儿童" in row["check"]
            if "小不点" in row["description"]:
                assert set(row["check"]) == {"宝宝或儿童", "戴帽子", "看镜头"}
                hits.append({"n": row["n"], "evidence": ["襁褓里那个小不点", "针织御寒头套", "注视拍摄者"]})
            else:
                excluded.append(row["n"])
        return schema(matches=hits, exclude=excluded)

    monkeypatch.setattr(ai, "scene_review_records", lambda *args: rows.items())
    monkeypatch.setattr(ai, "chat", judge)
    with context.db() as db:
        flow = ai.verify_scene_matches(db, db.query(Media), list(rows), "宝宝戴帽子看镜头", "action",
                                       "broad-test", lambda group: iter(()), intent=scene)
        with pytest.raises(StopIteration) as done:
            next(flow)
    assert list(done.value.value) == [47, 136]
    assert len(evaluated) == len(set(evaluated)) == 135


def test_adjacent_path_requires_the_requested_animal_to_move():
    scene = natural.parse("小狗在草坪上奔跑")
    setting = "0秒：户外草坪环绕蜿蜒步道。"
    assert natural.supported_alternative(scene, setting + "5秒：小狗沿步道向镜头跑来。")
    for wrong in ("小猫沿步道奔跑，小狗站在旁边。", "一名男子沿步道跑，小狗在旁边。", "小狗没有沿步道跑。"):
        assert not natural.supported_alternative(scene, setting + "5秒：" + wrong)


def test_description_with_only_one_matching_property_needs_evidence_for_the_other():
    scene = natural.parse("宝宝戴帽子看镜头")
    assert natural.contradicts(scene, "幼儿戴着白色花边帽，手抓着摇铃，镜头缓慢移动，孩子低头看手机。")
    assert natural.contradicts(scene, "幼儿身上穿着白色长袖衣服，双眼望向镜头。")
    assert not natural.contradicts(scene, "幼儿戴着白色花边帽，瞳孔正对着拍照的人。")
    assert not natural.contradicts(scene, "襁褓里的小不点，前额是带沿的柔软织物，正望着拍照者。")
    assert not natural.contradicts(natural.parse("宝宝在推车里睡觉"), "孩子在推车中，双眸合上，鼻息平稳。")


def test_generic_person_does_not_establish_child_but_new_or_untagged_children_survive(context, provider, monkeypatch):
    person = child(context, "小周")["id"]
    infant = child(context, "小宁")["id"]
    with context.db() as db:
        db.get(Child, person).profile_type = "person"
        db.commit()
    captions = ["一位长发人物戴着草帽，面向镜头。",
                "画面里有两位人物，戴着草帽，面向镜头。",
                "一位人物身边是戴着帽子朝镜头望去的小家伙。",
                "小孩戴着毛线帽看向镜头。"]
    ids = []
    for profiles, caption in zip([[person], [person, infant], [person], []], captions):
        mid = upload(context, profiles)["media_id"]
        add_index(context, mid, caption)
        ids.append(mid)
    sync_vectors(context)

    def judge(db, system, content, schema):
        records = json.loads(content)["records"]
        assert all("长发人物" not in r["description"] for r in records)
        return schema(direct=[{"n": row["n"], "evidence": [1]} for row in records], related=[], exclude=[])

    monkeypatch.setattr(ai, "chat", judge)
    with context.db() as db:
        events = list(ai.search(ai.SearchIn(query="宝宝戴帽子看镜头"), db=db, user=db.get(User, 1)))
    assert set(events[-1].data["item_ids"]) == set(ids[1:])
