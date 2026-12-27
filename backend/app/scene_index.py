"""In-process evidence for common interactions in the album's visual captions.

Only derived concepts are cached. Callers scope the original records by current
permissions on every request, including the ones used for semantic review.
"""
import asyncio
from collections import OrderedDict
from contextlib import asynccontextmanager, suppress
from dataclasses import dataclass
import hashlib
import logging
import re
from threading import Lock

from sqlalchemy import select

from .config import settings
from .db import SessionLocal
from .map_geography import boundary_indexes
from .models import MediaSearchIndex as Index

log = logging.getLogger(__name__)

# Each expression has to consume the entire scene. Names, times, locations,
# exclusions and other modifiers that remain unresolved go to the full planner.
SUBJECTS = {
    "child": "小宝宝|宝宝|小宝贝|宝贝|婴幼儿|婴儿|幼儿|小婴儿|小朋友|小孩儿|小孩|孩子|幼童|男童|女童|儿童|小男孩|小女孩|娃娃|小家伙|萌娃",
    "dog": "小狗|狗狗|幼犬|小犬|狗|犬|柴犬|柯基|金毛|泰迪",
    "cat": "小猫|猫咪|幼猫|猫",
}
VERBS = {
    "eat": "吃|啃|咬|品尝|尝|咀嚼",
    "drink": "喝|饮用|吸吮|吮吸",
    "read": "看|读|翻阅|翻看",
    "kick": "踢",
    "ride": "骑|骑着|骑行",
    "play": "玩|摆弄",
}
FRUITS = {
    "苹果": "苹果|蘋果|红富士|蛇果|花牛果|平安果",
    "香蕉": "香蕉|芭蕉", "橙子": "橙子|橙瓣|脐橙|甜橙",
    "橘子": "橘子|桔子|橘瓣|橘肉|柑橘|砂糖橘", "西瓜": "西瓜|瓜瓤",
    "梨": "雪梨|香梨|梨子|梨片|梨", "葡萄": "葡萄|提子", "草莓": "草莓",
    "桃子": "桃子|蜜桃|水蜜桃", "樱桃": "樱桃|车厘子", "蓝莓": "蓝莓",
    "水果": "水果|果肉|果片|果块|果子|鲜果",
}
FOODS = {**FRUITS,
    "饼干": "饼干|曲奇|米饼", "蛋糕": "蛋糕|奶油糕点", "面包": "面包|吐司|土司",
    "面条": "面条|面食|面线", "冰淇淋": "冰淇淋|冰激凌|雪糕|甜筒",
    "玉米": "玉米|苞米", "米饭": "米饭|白饭|饭团", "鸡蛋": "鸡蛋|水煮蛋",
}
DRINKS = {"奶": "奶|牛奶|母乳|奶粉|配方奶|奶瓶", "水": "水|白开水|饮用水|温水",
          "果汁": "果汁|橙汁|苹果汁", "汤": "汤|汤汁", "酸奶": "酸奶"}
TOYS = {"球": "球|皮球|足球|篮球", "积木": "积木|乐高", "泡泡": "泡泡|肥皂泡",
        "玩具": "玩具|玩偶", "玩具车": "玩具车|小汽车模型"}
OBJECTS = {**FOODS, **DRINKS, **TOYS, "书": "书|绘本|图画书|故事书|读物|书本",
           "自行车": "自行车|单车|脚踏车", "平衡车": "平衡车|滑步车", "三轮车": "三轮车"}
ALLOWED = {"eat": set(FOODS), "drink": set(DRINKS), "read": {"书"}, "kick": {"球"},
           "ride": {"自行车", "平衡车", "三轮车"}, "play": set(TOYS)}


def _choice(table):
    # Match longer expressions before their suffixes, e.g. 苹果汁 before 苹果.
    labels = {alias: key for key, names in table.items() for alias in names.split("|")}
    return re.compile("|".join(map(re.escape, sorted(labels, key=len, reverse=True)))), labels


SUBJECT, _ = _choice(SUBJECTS)
ACTOR, ACTORS = _choice({**SUBJECTS, "adult": "大人|成人|成年人|女士|男子|女子|男人|女人|爸爸|妈妈|父亲|母亲|家长"})
VERB, ACTIONS = _choice(VERBS)
NOUN, NOUNS = _choice(OBJECTS)
QUERY = re.compile(
    rf"(?:一[个只名])?(?P<subject>{SUBJECT.pattern})?(?:正在|在)?"
    rf"(?P<verb>{VERB.pattern})(?:着|了|一个|一块|一只)?(?P<object>{NOUN.pattern})"
)
PROP = re.compile(r"(?:形状的?|造型的?|形的?|状的?|味(?:的|道)?|口味|派|馅|酱|图案|印花|纹样|贴纸|玩具|玩偶|道具|靠垫|抱枕|毛绒|帽|装饰|头饰|摆件|标志|标识|手机|电脑|平板|品牌|图标|商标)")
PICTURE = re.compile(r"(?:印有|印着|画有|画着|图案是|绘着|装饰着|卡通|墙上的画中|屏幕上显示)[^，。；]{0,5}$")
NEGATION = re.compile(r"(?:没(?:有|在)?|并未|未见|并非|不再|假装|不是在|不像是|拒绝)[^，。；]{0,5}$|(?:不|未)(?:曾|在)?$")
MOUTH = re.compile(r"嘴边|嘴里|嘴中|嘴前|口中|唇边|嘴唇|贴嘴|嘴贴|张嘴|送入口|送进口|咬痕|啃痕|嚼|进食|喂食")
CONTACT = re.compile(r"(?:贴|伸|送|递|放|靠|含|凑|抵|碰|移)[^，。；]{0,5}(?:嘴|唇|口中)|(?:嘴|唇)(?:贴|紧靠|紧挨|含|碰|靠近)|含在|送入口中")
HOLD = re.compile(r"抱着|捧着|握着|拿着|握住|抓住|托着|双手捧|手持|递来")
BITTEN = re.compile(r"咬痕|啃痕|咬过|缺口|缺了|被咬|啃过|露出.{0,6}果肉")
FRUIT_HINT = re.compile(r"果实|果瓣|带皮.{0,4}果|红皮白肉|红皮白瓤|红色圆形食物")
SENTENCES = re.compile(r"[。！？；;\n]+")
CLAUSES = re.compile(r"[，,]+")
ACCESSORY = re.compile(r"(?:熊|座椅|安全椅|椅|推车|车|床|服饰|装|玩具|玩偶|图案|奶瓶)")
# Constrain the verb/object link to a short phrase within one clause.
LINK = re.compile(r"(?:着|住|了|向|下|起|过|一|口|个|只|本|块|颗|小|大|手中|面前|递来|手里|的|新鲜|红|青|黄|绿|白|深|浅|色|被|剥开|半|这|那|上|在)*")


@dataclass(frozen=True, slots=True)
class Interaction:
    subject: str
    verb: str
    target: str


def parse_interaction(scene):
    matched = QUERY.fullmatch(re.sub(r"\s+", "", scene).rstrip("。！？!?"))
    if matched:
        verb, target = ACTIONS[matched["verb"]], NOUNS[matched["object"]]
        if target in ALLOWED[verb]:
            return Interaction(ACTORS.get(matched["subject"], ""), verb, target)
    return None


@dataclass(frozen=True, slots=True)
class Signals:
    subjects: frozenset
    objects: frozenset
    actions: frozenset
    direct: frozenset
    contact: frozenset
    ignored: frozenset
    mouth: bool
    held: bool
    bitten: bool
    fruit: bool


def _actors(text):
    for match in ACTOR.finditer(text):
        if not ACCESSORY.match(text, match.end()) and not PICTURE.search(text[:match.start()]):
            yield ACTORS[match[0]]


def _clauses(caption):
    for sentence in SENTENCES.split(caption):
        previous = ""
        for clause in CLAUSES.split(sentence):
            yield clause, previous
            subjects = list(_actors(clause))
            if subjects:
                previous = subjects[-1]


def extract(caption):
    actors = set(_actors(caption))
    objects, actions, direct, contact, ignored = set(), set(), set(), set(), set()
    for clause, previous in _clauses(caption):
        nouns = list(NOUN.finditer(clause))
        verbs = [m for m in VERB.finditer(clause) if not NEGATION.search(clause[:m.start()])]
        actions.update(ACTIONS[m[0]] for m in verbs)
        for noun in nouns:
            target = NOUNS[noun[0]]
            prefix, suffix = clause[:noun.start()], clause[noun.end():]
            if PROP.match(suffix) or PICTURE.search(prefix) or NEGATION.search(prefix) or any(
                NEGATION.search(clause[:m.start()]) and LINK.fullmatch(clause[m.end():noun.start()])
                for m in VERB.finditer(prefix)
            ):
                ignored.add(target)
                continue
            objects.add(target)
            if CONTACT.search(clause) and len(nouns) == 1:
                contact.add(target)
            for verb in verbs:
                gap = clause[verb.end():noun.start()]
                if verb.start() >= noun.start() or len(gap) > 10 or not LINK.fullmatch(gap):
                    continue
                # Do not attribute a parent's or pet's action to the child nearby.
                before = list(_actors(clause[:verb.start()]))
                actor = before[-1] if before else previous
                if not actor and len(actors) == 1:
                    actor = next(iter(actors))
                direct.add(Interaction(actor, ACTIONS[verb[0]], target))
    return Signals(frozenset(actors), frozenset(objects), frozenset(actions), frozenset(direct),
                   frozenset(contact), frozenset(ignored), bool(MOUTH.search(caption)), bool(HOLD.search(caption)),
                   bool(BITTEN.search(caption)), bool(FRUIT_HINT.search(caption)))


def compare(intent, facts):
    """Return high-confidence evidence or a reason to include the whole caption in review."""
    role, verb, obj = intent.subject, intent.verb, intent.target
    targets = set(FRUITS) if obj == "水果" else {obj}
    present = targets & facts.objects
    links = [p for p in facts.direct if p.verb == verb and p.target in targets]
    if any(not role or p.subject == role for p in links):
        return "direct"
    if not present and targets & facts.ignored:
        return "conflict"
    if links and all(p.subject and p.subject != role for p in links):
        return "conflict"
    if present:
        if verb in ("eat", "drink") and (not role or facts.subjects == {role}):
            if targets & facts.contact:
                return "direct"
            if verb == "eat" and facts.held and facts.bitten and facts.mouth:
                return "related"
        # Roles and actions can be implicit or span adjacent frames. Keep these
        # even when no actor synonym or matching vector exists.
        return "review"
    if obj in FRUITS:
        if facts.objects & (FRUITS.keys() - {"水果"}) and not facts.fruit:
            return "conflict"
        if (facts.fruit or "水果" in facts.objects) and (facts.mouth or verb in facts.actions):
            return "review"
    return "semantic"


# A generic class with only a colour or quantity cannot establish the
# requested variety. A different name, shape, skin, core, etc. still can.
GENERIC_FRUIT = re.compile(r"水果|果肉|果片|果块|果子|果实|鲜果|果瓣")
GENERIC_WORDS = re.compile(
    r"小朋友|婴儿|幼儿|宝宝|孩子|手中|手里|手持|双手|嘴里|口中|嘴边|嘴唇|送到|拿着|握着|一口|咀嚼|"
    r"一|几|个|块|颗|片|瓣|些|大|小|咬|啃|吃|嚼|着|住|了|的|是|在|有|将|把|"
    r"新鲜|多汁|香甜|脆甜|熟透|浅|深|淡|鲜|亮|红|橙|橘|黄|绿|白|粉|紫|黑|色|[，。、“”\s]"
)
FRUIT_DETAILS = re.compile(r"果皮|果核|果籽|果梗|果蒂|果柄|果瓤|带皮|外皮|[红黄绿青紫橙白]皮|剥皮|分瓣|圆形|球形|弯曲")


def supports_object(intent, record, quote):
    if intent.target not in FRUITS or intent.target == "水果":
        return True
    if intent.target in evidence(record.removeprefix("画面：")).objects or FRUIT_DETAILS.search(record):
        return True
    # Keep non-literal evidence. Reject the model's inference only when its
    # object quotation reduces to the generic class and no identifying clue.
    return not GENERIC_FRUIT.search(quote) or bool(GENERIC_WORDS.sub("", GENERIC_FRUIT.sub("", quote)))


def candidates(decisions, rankings, minimum, margin):
    # Independent scene and object rankings catch paraphrases with no literal
    # match. Each uses a score band, never a fixed number of candidates.
    selected = {}
    for ranked in rankings:
        peak = max((score for _, score in ranked), default=minimum)
        strong = max(min(minimum, peak), peak - margin)
        for mid, score in ranked:
            state = decisions.get(mid)
            if state == "review" or (state == "semantic" and score >= strong):
                selected[mid] = None
    # Include uncertain physical evidence even below the vector floor or
    # before a new Qdrant point has been synchronized.
    selected.update(dict.fromkeys(mid for mid, state in decisions.items() if state == "review"))
    return list(selected)


# A digest covers all frames, including changes to an existing Live Photo.
# No raw caption, result ID list, or access decision is stored in this cache.
CAPACITY = 8192
_signals = OrderedDict()
_lock = Lock()


def evidence(caption):
    key = hashlib.sha256(caption.encode()).digest()
    with _lock:
        found = _signals.get(key)
        if found is not None:
            _signals.move_to_end(key)
            return found
    value = extract(caption)
    with _lock:
        _signals[key] = value
        if len(_signals) > CAPACITY:
            _signals.popitem(last=False)
    return value


def warm_index(db, previous):
    current = dict(db.execute(select(Index.media_id, Index.updated_at).where(Index.status == "ready")
                              .order_by(Index.media_id.desc()).limit(CAPACITY)).all())
    changed = [mid for mid, stamp in current.items() if previous.get(mid) != stamp]
    for i in range(0, len(changed), 256):
        captions = db.scalars(select(Index.description).where(
            Index.media_id.in_(changed[i:i + 256]), Index.status == "ready"))
        for caption in captions:
            evidence(caption)
    return current


async def _refresh():
    def refresh(previous):
        with SessionLocal() as db:
            return warm_index(db, previous)

    # Search results include a location label. Building the shared offline
    # boundary index on the first GPS photo would block that first response.
    try:
        await asyncio.to_thread(boundary_indexes)
    except Exception as error:
        log.warning("Geography preloading unavailable: %s", type(error).__name__)
    versions = {}
    while True:
        try:
            versions = await asyncio.to_thread(refresh, versions)
        except Exception as error:
            log.warning("Scene index refresh unavailable: %s", type(error).__name__)
        await asyncio.sleep(45)


@asynccontextmanager
async def worker():
    if not settings().ai_search_enabled or not settings().openai_api_key:
        yield
        return
    task = asyncio.create_task(_refresh())
    try:
        yield
    finally:
        task.cancel()
        with suppress(asyncio.CancelledError):
            await task
