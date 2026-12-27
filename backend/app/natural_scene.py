"""Compositional visual searches over existing captions.

A fast plan consumes the complete expression. Each part is checked against the
same scene before early publication. More distant or implied cues can nominate
a record for semantic review, never veto an unrelated part of the ranking.
"""
from dataclasses import dataclass
import re

from . import scene_index as index
from .capture_geography import normalize_name, places_named


@dataclass(frozen=True)
class Cue:
    key: str
    text: str
    explicit: re.Pattern
    implied: re.Pattern | None = None


# Search words, additional visible evidence, and clues that require review.
# Keep the latter separate: a child closing their eyes can be blinking.
PLACES = {
    "stroller": ("婴儿手推车|婴儿推车|小推车|手推车|婴儿车|儿童推车|宝宝车|推车|遛娃神器|伞车",
                 "婴幼儿推车|童车|推行车", "遮阳[篷棚]|带轮|有轮|推行|座椅|提篮|小车|折叠车|车篷|车厢"),
    "grass": ("草地|草坪|草丛|草坡|草原|草皮|草场|草甸|绿茵地|绿地|草堆", "青草|绿茵|绿草|长草|高草|草间|草覆盖|草中|草叶",
              "植被|野草|草木|草边|草滩|草本|草坪旁|草色|长满草|绿色地面"),
    "bed": ("小床|大床|婴儿床|床铺|床垫|床", "床单|床面", "被褥|被子|被窝|枕头|床笠"),
    "sofa": ("沙发|沙发椅", "沙發", "靠垫|布艺.*椅|软垫椅|长椅|长沙发"),
    "chair": ("餐椅|高脚椅|宝宝椅|儿童餐椅", "婴儿餐椅|高脚座椅", "餐盘|餐桌|围兜|托盘"),
    "mat": ("地垫|爬行垫|游戏垫|爬爬垫|泡沫垫", "拼接垫", "软垫|地毯|垫子"),
    "floor": ("地板|地面|地上", "木地板|地砖", "瓷砖|水泥地|地毯|地垫"),
    "water": ("泳池|游泳池|水池|水里|水中", "池水|泳道", "浴池|浴缸|浴盆|水面|泳圈"),
    "bath": ("浴盆|浴缸|澡盆|洗澡盆", "澡桶|浴桶", "浴池|浴室|洗浴|水盆"),
    "shore": ("沙滩|海边|海滩|海岸|海滨", "海浪|海水|海面", "沙地|浪花|海湾|礁石"),
    "street": ("街道|街边|街上|路边|路上|马路|街头|道路", "街景|公路|车道|人行道|巷道|街巷|街区|小巷", "路灯|斑马线|店铺|沿街|行人|路面|步道|车灯|商铺"),
    "park": ("公园|游乐园|游乐场|乐园", "园区", "步道|绿地|长椅|滑梯|秋千"),
    "outdoor": ("户外|室外|外面", "露天|野外", "天空|围栏|树木|步道|阳光下"),
    "indoor": ("室内|屋里|屋内|房间里", "房间内|卧室|客厅", "墙壁|地板|窗帘|墙面|天花板"),
    "car": ("车里|车内|汽车里|汽车内|后座", "车厢里|座舱|后排座位", "车窗|安全带|驾驶座|安全座椅"),
    "window": ("窗前|窗边|窗户旁|窗台", "窗旁|窗户边|落地窗前", "窗户|窗帘|窗外"),
    "snow": ("雪地|积雪|雪中", "雪景|冰雪|雪面", "白雪|雪花|飘雪"),
}
ACTIONS = {
    "sleep": ("睡觉|睡着了|睡着|入睡|熟睡|睡眠|安睡|睡在|打盹|午睡|睡梦中|睡", "酣睡|睡得|睡相|睡姿|沉睡|小憩|睡中",
              "闭.{0,3}眼|闭目|眼.{0,5}(?:闭|合上|阖|眯)|双眸.{0,3}合|合上.{0,2}眼|眼皮.{0,3}垂|休息|打瞌睡|打哈欠|睡意"),
    "run": ("奔跑|跑步|飞奔|跑动|跑来跑去|跑|追逐|撒欢", "疾驰|快跑|冲刺|奔向|奔驰|飞驰",
            "跳跃|跃起|跳起|跃过|快步|腾空|追赶|冲向|窜|抬腿|抬起.{0,4}爪|离地|迈步|迈出|步行|行走|走动|走来|向前走|小步|前行|穿行|跨过|步态"),
    "smile": ("笑眯眯|笑嘻嘻|哈哈大笑|微笑|大笑|笑起来|笑|开心的笑", "咧嘴笑|笑容|笑意|笑得|笑着|发笑|欢笑",
              "嘴角.{0,4}(?:上扬|扬起|上翘)|咧嘴|露齿|眯眼|张嘴|弯起|笑脸|露出.{0,3}牙"),
    "gaze": ("看着镜头|看向镜头|看镜头|望向镜头|看着相机|看相机|看向相机|看着摄像头|望着镜头|直视镜头",
             "(?:目光|视线|眼睛|正脸|双眼|眼神).{0,4}(?:望向|看向|朝向|直视|看着|注视|盯着|对着|望着)(?:镜头|相机)|(?:直视|望着|注视|盯着)镜头|朝镜头(?:方向)?看",
             "面向镜头|朝向镜头|朝镜头|望向前方|看向前方|面朝镜头|正对镜头|看向拍摄者|面向相机|视线朝向?前方|向前方看|目视前方|眼神向前|正脸面对|直视前方"),
    "camera": ("对着镜头|朝着镜头|对镜头|面向镜头|面对镜头|冲着镜头", "正对镜头|面朝镜头|朝镜头", "相机|镜头|拍摄者"),
    "prone": ("趴下|趴着|趴|俯卧|趴卧|俯趴", "腹部朝下|俯身趴", "伏在|前臂撑|双手撑|趴伏|匍匐|爬行"),
    "head": ("抬头|抬起头|仰头|仰着头", "头部抬起|昂头|头抬起|扬起头", "下巴上扬|仰望|往上看|头部上扬"),
    "lie": ("躺着|躺下|平躺|侧卧|仰卧|仰躺|躺|侧躺", "躺卧|斜躺|半躺", "枕着|靠坐|卧在|倚靠|靠在"),
    "sit": ("坐着|坐下|坐|坐姿", "端坐|靠坐|盘腿|跪坐", "倚靠|靠在|坐姿|屈膝|座椅|座位|椅子"),
    "stand": ("站着|站立|站|站起来", "直立|立于", "扶着|双脚着地|立在|起身"),
    "crawl": ("爬行|学爬|爬来爬去|爬", "匍匐|向前爬", "手膝|手脚并用|四肢着地|趴|双膝|向前挪"),
    "walk": ("走路|散步|行走|走|走动|学走路", "迈步|迈出|步行|前行|踱步|漫步", "抬脚|小步|步态|牵引绳|移动|踏步"),
    "jump": ("蹦蹦跳跳|蹦跳|跳跃|跳起来|跳起|跳", "腾空|跃起|蹦起", "离地|悬空|屈膝|跳动"),
    "cry": ("哭泣|大哭|哭闹|哭", "流泪|啼哭", "泪水|眼泪|泪痕|皱眉|瘪嘴"),
    "wave": ("挥手|招手|摆手", "挥动.{0,4}手", "举手|抬手|手臂.*抬起|手掌朝"),
    "clap": ("鼓掌|拍手", "双手拍合", "双手.*合拢|手掌.*相对"),
    "swim": ("游泳|游水|戏水|玩水", "漂浮|浮在|划水", "泳圈|浮圈|游泳圈|水面|水下|水花|浮力圈"),
    "wash": ("洗澡|洗浴|沐浴|泡澡", "擦洗|淋浴|洗头", "浴缸|浴盆|浴巾|水盆|肥皂|澡盆"),
    "meal": ("吃饭|吃东西|喂饭|进食|吃辅食|喂食", "吃着|咀嚼|喂到", "勺|碗|嘴里|嘴边|嘴唇|餐盘|餐椅|围兜"),
    "hat": ("戴着帽子|戴帽子|戴了帽子|戴帽|戴着帽",
            "(?:头戴|戴有|戴一|戴着|戴了|戴上|戴)[^。；，,\\n]{0,14}帽", "帽子|帽檐|毛线帽|遮阳帽|针织帽|棒球帽|渔夫帽|帽沿|头戴"),
    "reading": ("看书|读书|看绘本|读绘本|翻书", "翻阅|翻看.{0,5}书", "书本|图书|绘本|书页|图画书"),
    "play": ("玩耍|嬉戏|玩闹|玩儿", "玩得|玩弄|玩乐", "嬉闹|玩具|摆弄|玩着|手里拿|追逐"),
    "lights": ("彩灯|灯光|亮灯|灯火|灯饰|灯串|霓虹灯", "发光招牌|照明灯|灯带|灯亮|灯笼|路灯", "灯|光斑|照亮|霓虹|发光"),
}


def _compile(table):
    cues = {}
    for key, (query, support, hint) in table.items():
        for word in query.split("|"):
            cues[word] = Cue(key, word, re.compile("(?:" + query + "|" + support + ")"),
                             re.compile(hint) if hint else None)
    return cues


WORDS = _compile({**PLACES, **ACTIONS})
VOCABULARY = re.compile("|".join(re.escape(w) for w in sorted(WORDS, key=len, reverse=True)))


REQUEST = re.compile(r"^(?:请|麻烦)?(?:帮我|给我|我想|想)?(?:找找|搜搜|找出|搜索|查找|找|搜|看看|看一看|看一下|看|翻翻|有没有)(?:一下|一下子|一找|一搜)?")
JOIN = re.compile(r"(?:正在|在|的|里边|里面|上面|边上|当中|之中|里|内|上|中|着|了|时候|时|还|并且|并|也|同时|一边|[，,、])")
UNSUPPORTED = re.compile(r"不|没|无|别|仅|除了?|或|和|还是|与|跟|一起|之后|以前|之前|以后|刚才|最近|最早|第一|只要|只看|只有|附近|旁边|远处|后面|前面|左右|[年月日号]|[0-9]")
# Open object slots work with previously unseen nouns. Only consume a single
# object, never an extra actor, temporal qualifier or subordinate clause.
RELATIONS = {
    "hold": ("拿着|拿|握着|手持|手里拿着|捧着|抓着|举着", "手持|手捧|握住|抓住|手握|拿起|举起"),
    "hug": ("抱着|搂着|怀抱|抱住", "搂住|抱在怀里"),
    "carry": ("叼着|叼|衔着|嘴里叼着", "叼住|含着|咬住"),
    "wear": ("穿着|穿了|穿|身穿|戴着|戴|背着|头戴", "穿戴|穿上|佩戴|戴上|戴有|身着"),
    "use": ("用着|使用|玩着|摆弄|玩", "玩弄|操作"),
    "ride": ("骑着|骑|骑行", "跨坐在"),
    "push": ("推着|推", "推动"),
    "pull": ("拉着|牵着|牵", "拉住|牵住"),
    "food": ("吃着|啃着|喝着|品尝|咬着|吃|喝|啃|咬", "进食|喂食|咀嚼|送到嘴边|嘴边|靠近嘴"),
    "hang": ("挂着|悬挂着|悬挂|亮着", "挂有|吊着|吊挂|挂满|垂挂"),
}
RELATION = {alias: key for key, (terms, _) in RELATIONS.items() for alias in terms.split("|")}
VERB = re.compile("|".join(sorted(RELATION, key=len, reverse=True)))
BOUNDARY = re.compile(r"(?:[，,、]|正在|躺在|坐在|站在|趴在|走在|看向|看镜头|跑到|在|并且|一边|同时|抬头|微笑|大笑|奔跑|跑步|玩耍)")
CLOTHES = r"衣服|衣裤|上衣|外套|连体衣|衬衫|毛衣|卫衣|长袖|短袖|棉衣|小袄|衣裳|背心|裙子|连衣裙|睡衣|服装|T恤"
COLOR = re.compile(r"(粉红|粉|红|黄|橙|蓝|绿|白|黑|紫|灰|棕|咖啡|米白)(?:色的?|的)?(.+)")


def describe(text):
    term = re.sub(r"\s+", "", text).strip("，。！？!?")
    # Do not strip the action in 看书 or 看镜头.
    match = REQUEST.match(term)
    if match and match[0] != "看":
        term = term[match.end():]
    return term


def object_cue(verb, target):
    if (len(target) < 2 and target not in {"球", "书", "花", "琴", "伞", "水", "奶", "饭", "雪"}) or len(target) > 14:
        return None
    if not re.fullmatch(r"[\u3400-\u9fffA-Za-z]+", target):
        return None
    if index.ACTOR.search(target) or re.search(r"然后|照片|视频|时候|并|又|地方|附近|那天|昨天|今天", target):
        return None
    action = RELATION[verb]
    names, other = RELATIONS[action]
    predicate = "(?:" + names + "|" + other + ")"
    noun = re.escape(target)
    if shade := COLOR.fullmatch(target):
        color, item = shade.groups()
        shape = CLOTHES if item in {"衣服", "上衣", "衣"} else re.escape(item)
        noun = r"(?:深|浅|亮|暗|酒|砖|鲜|淡|大)?" + re.escape(color) + r"(?:色的?|的)?[^，。；\n]{0,5}(?:" + shape + ")"
    # Object and verb have to belong to the same short phrase.
    explicit = re.compile(predicate + r"(?:了|着|有|一|个|件|只|顶|条|块|小|大|的|双手|手里|手中){0,7}" + noun)
    return Cue("object", target, explicit, re.compile(noun))


@dataclass(frozen=True)
class Scene:
    subject: str
    cues: tuple[Cue, ...]

    @property
    def situated(self):
        return len(self.cues) == 2 and any(c.key in PLACE_KEYS for c in self.cues)

    @property
    def scenery(self):
        return not self.subject and all(c.key in PLACE_KEYS or c.key == "lights" for c in self.cues)

    @property
    def focus(self):
        if len(self.cues) == 1 and not self.subject:
            return ""
        return next((c.text for c in self.cues if c.key in PLACE_KEYS or c.key in {"object", "phrase"}), "")


# Open place and verb phrases cover new objects and settings without
# guessing named landmarks, relationships or an identity from the caption.
OPEN_PLACE = re.compile(r"在([\u3400-\u9fff]{2,10}?)(里|上|中|下|内|旁|边)(?=.)")
VERB_PHRASE = re.compile(r"(?:踢|吹|弹|拍|洗|晒|喂|堆|搭|捡|放|听|画|写|摸|刷|打|剪|敲|滑|荡|玩|喝|睡|转|跳|扔|抛|练|学|骑|浇|做|拉|抬|捏|摘|穿)[\u3400-\u9fff]{1,8}$")
SPECIFIC_SUBJECT = re.compile(r"男|女|柯基|柴犬|金毛|泰迪")
PLACE_KEYS = set(PLACES) | {"place"}


def parse(text):
    """Do not send a conditional sentence down a simpler search path."""
    if not text or len(text) > 72 or UNSUPPORTED.search(text):
        return None
    subject, cues = "", {}
    tail = text
    while tail:
        word = VOCABULARY.match(tail)
        who = index.SUBJECT.match(tail)
        place = OPEN_PLACE.match(tail)
        if not subject and tail.startswith(("一只", "一个", "一名", "有只", "有个", "有名")) and index.SUBJECT.match(tail[2:]):
            tail = tail[2:]
            continue
        if who and (not word or who.end() > word.end()):
            if subject:
                return None
            subject = index.ACTORS[who[0]]
            if SPECIFIC_SUBJECT.search(who[0]):
                cues["detail"] = Cue("detail", who[0], re.compile(re.escape(who[0])))
            tail = tail[who.end():]
        elif word:
            cue = WORDS[word[0]]
            if cue.key in cues:
                return None
            cues[cue.key] = cue
            tail = tail[word.end():]
        elif place and not VOCABULARY.match(tail[1:]):
            name, position = place.groups()
            if (index.ACTOR.search(name) or places_named(normalize_name(name))
                    or "place" in cues or re.search(r"在|着|的|园区|旁|下|上|里|城市|省|县|区|市", name)):
                return None
            literal = re.escape(name)
            cues["place"] = Cue("place", name, re.compile(literal + position), re.compile(literal))
            tail = tail[place.end():]
        elif join := JOIN.match(tail):
            if not cues and not subject and join[0] not in ("正在", "在"):
                return None
            tail = tail[join.end():]
        elif verb := VERB.match(tail):
            rest = tail[verb.end():]
            end = BOUNDARY.search(rest)
            target = rest[:end.start()] if end else rest
            if suffix := re.search("的(" + index.SUBJECT.pattern + ")$", target):
                target = target[:suffix.start()]
            cue = object_cue(verb[0], target)
            if not cue or "object" in cues:
                return None
            cues["object"] = cue
            tail = rest[len(target):]
        elif subject and VERB_PHRASE.fullmatch(tail) and not index.ACTOR.search(tail):
            cues["phrase"] = Cue("phrase", tail, re.compile(re.escape(tail)), re.compile(re.escape(tail[1:])))
            tail = ""
        else:
            return None
    places = cues.keys() & PLACE_KEYS
    if len(places) > 1 or not cues or (not subject and not cues.keys() - places):
        return None
    if set(cues) == {"detail"} or (not subject and len(cues) == 1 and "object" not in cues):
        return None
    return Scene(subject, tuple(cues.values()))


# Keep frame boundaries. Subject, location and action from different moments
# need a judgement on continuity before they can be used together.
SHOTS = re.compile(r"[\n；;]+|\[\d+(?:\.\d+)?s\]|\d+(?:\.\d+)?秒[：:]|"
                   r"(?:实况动态|连续预览|动态画面|静态画面|镜头切换|画面切换|转场到)[：:]?")
UNCERTAIN = re.compile(
    r"不再|并不|没有|没在|并未|未见|看不到|不是|不像|似乎|仿佛|可能|疑似|假装|拒绝|"
    r"印有|画着|图案中|屏幕上|电视里|背景是|背景中|远处的|对面的|旁边的|紧挨着|照片中的"
)
DEPICTION = re.compile(r"(?:的)?(?:纹样|贴纸|图案|造型|印花|玩具|玩偶|标识|卡通|雕塑|广告|剪影|插画|照片上)")
AMBIGUOUS = {
    "sleep": re.compile(r"睡(?:衣|袋|裤|帽|垫|袍|眠袋|前|醒|不着|椅|床|枕)|眨眼|睁开|清醒"),
    "smile": re.compile(r"笑脸(?:的|图案|贴纸|气球|表情|玩具)|笑声|笑容消失"),
    "run": re.compile(r"跑狗|跑道|跑鞋|跑车|跑步机|跑步道|跑步的人|跑过的行人|沿.{0,9}(?:路|步道)"),
    "walk": re.compile(r"走廊|走道|行走的路人"),
    "jump": re.compile(r"跳绳|跳动的|心跳|蹦床旁"),
    "stand": re.compile(r"车站|站台|站点|加油站|地铁站"),
    "crawl": re.compile(r"爬行垫|爬爬垫|爬梯|爬山虎|爬架"),
    "bed": re.compile(r"床边|床旁|床下|床头柜|床尾凳|床前|床头灯"),
    "sofa": re.compile(r"沙发旁|沙发边|沙发前|沙发后"),
    "stroller": re.compile(r"推车(?:边|旁|后|前方)|婴儿车旁|车外|抱出|推着|购物车|手推购物"),
    "grass": re.compile(r"草(?:坪|地|丛|坡)(?:边|旁|附近|外|上的步道)|路边.{0,6}草|沿.{0,6}(?:路|步道)"),
}


OTHER_ACTOR = re.compile(
    r"一(?:名|位|个)人|路人|行人|成年人|人影|他人|男性|女性|男士|另一(?:人|位|名|只(?:狗|猫|犬)|个(?:人|孩子|小孩))|"
    r"(?:两个|两名|两位|别的|第二个)(?:宝宝|小孩|孩子|小朋友|婴儿|幼儿)|(?:两只|别的)(?:狗|猫|小狗|小猫)"
)


def same_scene(scene, shot):
    # Ignore an incidental person described only after a complete sentence
    # already establishes the action. Never remove intervening actors.
    if scene.subject and (other := OTHER_ACTOR.search(shot)):
        boundary = shot.rfind("。", 0, other.start())
        if boundary < 0:
            return False
        shot = shot[:boundary]
    actors = set(index._actors(shot))
    if (not scene.scenery and len(actors) > 1) or (scene.subject and actors != {scene.subject}):
        return False
    spans = []
    for cue in scene.cues:
        for match in cue.explicit.finditer(shot):
            # A later clause can describe an unrelated object beside a lawn
            # even when the action itself is explicitly on the grass.
            prefix = re.split("[，,。]", shot[max(0, match.start() - 16):match.start()])[-1]
            suffix = re.split("[，,。]", shot[match.end():match.end() + 16])[0]
            if (ambiguous := AMBIGUOUS.get(cue.key)) and ambiguous.search(prefix + match[0] + suffix):
                continue
            if UNCERTAIN.search(prefix) or index.NEGATION.search(prefix) or index.PICTURE.search(prefix):
                continue
            if DEPICTION.match(suffix) or (cue.key == "object" and index.PROP.match(suffix)):
                continue
            spans.append(match.start())
            break
        else:
            return False
    return scene.scenery or max(spans) - min(spans) <= 96


def compare(scene, caption, facts):
    """Keep complete cue sets and longer scenes missing just one detail for review."""
    explicit = True
    missing = 0
    for cue in scene.cues:
        if not cue.explicit.search(caption):
            if not cue.implied or not cue.implied.search(caption):
                missing += 1
                if missing > 1 or len(scene.cues) < 3:
                    return "semantic"
            explicit = False
    if missing and scene.subject and scene.subject not in facts.subjects:
        return "semantic"
    if explicit and (not scene.subject or scene.subject in facts.subjects):
        # Scenery can remain visible for a whole Live Photo or continuous
        # video, even while the camera pans. Keep actual scene cuts separate.
        split = TRANSITION if scene.scenery else SHOTS
        if any(same_scene(scene, shot) for shot in split.split(caption)):
            return "direct"
    return "review"


def candidates(states, sentence, focus, minimum, margin):
    """Keep independent semantic evidence even if the text has no literal cues."""
    selected = dict.fromkeys(index.candidates(states, (sentence, focus), minimum, margin))
    # A narrow search fits in one review wave. Include the entire semantic
    # tail, even if a very strong leading result makes its score look low.
    # For broad searches also keep dual support outside both leading bands.
    focused = dict(focus)
    for mid, score in sentence:
        if states.get(mid) != "semantic":
            continue
        if len(sentence) <= 96 or (score >= minimum and focused.get(mid, -1) >= minimum):
            selected[mid] = None
    if "direct" not in states.values():
        # Prioritize physical clues while retaining the relative relevance
        # order within both groups. Review all the remaining records too.
        return sorted(selected, key=lambda mid: states[mid] != "review")
    return list(selected)


# A visual match can be described in a different vocabulary. Veto positive
# contradictions, not a low vector score or a missing literal word.
TRANSITION = re.compile(r"(?:镜头切换|画面切换|转场到)[：:]?")
CUT = re.compile(r"(?:实况动态|连续预览|动态画面|静态画面|镜头切换|画面切换|转场到)[：:]?")
STREET_CONTEXT = re.compile(r"街|路|人行|车道|车灯|巷|步道|斑马线|商铺|店铺|红绿灯|交通灯|车辆|广场|道路|行人|车流|沿途|市集|摊位|集市")
OTHER_VIEW = re.compile(r"室内|餐桌|蛋糕|房间|烛光|室内灯|顶灯|仰拍|城楼|屋顶|建筑|城墙|栏杆|立柱|城门|大殿|卧室")
CLOSED = re.compile(r"闭(?:着|上|紧|合着|起)?(?:双|两)?眼|闭目|(?:双眼|眼睛|双眸|眼皮|眼睑|眼).{0,3}(?:闭合|紧闭|合上|紧合|阖上)|合上.{0,2}眼|眼睛闭着|阖眼")
ASLEEP = re.compile(r"睡着|入睡|熟睡|睡眠(?!袋)|安睡|打盹|睡梦|酣睡|沉睡|小憩|睡觉|午睡|睡在|睡得|睡了|打鼾|鼾声|呼吸均匀|瞌睡|昏昏欲睡|小睡|安眠|熟眠|睡意|入梦|酣眠|打哈欠|呼呼大睡|头部垂|眼皮下垂|眼睛略闭|打盹儿|睡姿|休息")
AWAKE = re.compile(r"眨眼|眯眼|睁|眼睛?眯|眼睛?(?:半|微)闭|清醒|注视|看向|盯着|张望|玩耍|玩弄|抓握|拿起|挥手|睡衣|睡袋|张嘴|转头|头转|坐在|踢腿|伸腿|挥动|抬高")
IN_ARMS = re.compile(r"抱在怀|抱在身前|睡在怀|躺在怀|搂在怀|坐在腿|靠在.{0,4}肩|抱着.{0,6}(?:宝宝|婴儿|小孩)")
OTHER_SEAT = re.compile(r"车内座椅|安全座椅|汽车后排|车窗|安全座|婴儿床|病床|摇篮")
IN_CART = re.compile(r"(?:婴儿车|推车|童车|伞车)(?:内|里|中)|躺在.{0,8}(?:推车|婴儿车)|带轮.{0,6}座椅|推车式|车篷|车把|遮阳篷")
MOTION = re.compile(
    r"跑(?!车|道|鞋)|奔|追逐|跃|蹦|腾空|跳|疾驰|冲向|迈|跨|飞驰|追赶|穿行|穿过|快步|"
    r"(?:走|步行|行走|前进|前行|踏步|移动|疾行)|交替.{0,5}(?:爪|腿)|(?:四|两|双|前|后)(?:爪|脚|腿).{0,5}离地"
)
STILL = re.compile(r"坐在|站在|坐着|站着|站立|趴在|卧在|躺在|原地|静止|嗅闻|低头|被抱|停留|一动不动")
STRIDE = re.compile(r"迈步|快步|小跑|疾驰|飞奔|穿过(?:一片)?(?:草地|草坪|草丛)|跨进草|跃过|四(?:脚|爪|肢)离地")


GAZE = WORDS["看镜头"]
DIRECTION = re.compile(f"(?:{GAZE.explicit.pattern})|(?:{GAZE.implied.pattern})")
OBJECT_FACING = re.compile(r"(?:鞋底|脚底|脚尖|鞋尖|手掌|掌心|车轮|车身|背部|背影|背包|玩具|包装盒|书封|图案|标志)(?:正|直接|略微|一侧)?$")
OTHER_VIEWER = re.compile(r"(?:男子|男人|男士|女士|女人|女子|大人|家长|成年人|成人|妈妈|爸爸|的人|路人|行人)(?:正|微笑着|抬头|转身|侧身|转头|抬起头|站着|坐着){0,3}$")
OTHER_FOCUS = re.compile(
    r"侧脸|背对镜头|闭(?:着|上)?(?:双|两)?眼|眼睛闭合|低头看|注视(?:玩具|手中)|盯着(?:手机|玩具)|"
    r"(?:望向|看向|视线|目光|眼神|头转|脸朝|头朝|注视|朝向).{0,5}(?:左|右|侧面|窗外|别处|下方|玩具|手机)|向[左右].{0,2}看"
)
# Broad perceptual cues for an implicit gaze. Include first-person wording,
# a photographer, a frontal face or eye contact, even without the word 镜头.
VIEW_TRACE = re.compile(
    r"拍摄者|摄影师|拍照的|拍摄的[人一]|拍摄方向|摄像头|相机|正脸|正面|正前|视线朝前|直视|正视|对视|眼神交流|"
    r"拍照者|取景器|对望|视线交汇|凝视|注视|仰望|看着我|拍照的|摄影者|迎面|眸子|瞳孔|直勾勾|这边看|"
    r"(?:看|望|朝|对|视|面|脸|盯|眸|目光|瞧|瞳).{0,6}(?:镜头|拍摄|摄像|前方|正中|这边|这儿|过来|观众|观者|面前|我们|我)|"
    r"(?:镜头|摄影机|摄像机|拍摄者).{0,5}(?:对视|直视|目光|眼神|对望)|看过来|望过来|迎着.{0,4}(?:拍照|取景)|"
    r"eye contact|camera|looking at|facing", re.I
)
HEAD_COVER = re.compile(r"帽|兜头|头罩|头套|头巾|遮阳|头顶|头上|头部.{0,4}(?:包|罩|戴|遮)|戴着|针织|毛线|软顶|圆檐|宽檐|遮住头|套在脑袋|发顶|编织头饰|hat|cap|bonnet|hood", re.I)
CHILD_TRACE = re.compile(
    r"婴|童|宝宝|宝贝|孩子|小孩|男孩|女孩|小朋友|小宝|小儿|小家伙|小不点|娃|幼|襁褓|稚嫩|乳牙|奶嘴|"
    r"小手|小脚|尿裤|爬行|学步|摇篮|婴孩|baby|child|infant|toddler|kid", re.I
)
GENERIC_PERSON = re.compile(r"人物|游客|成年人|大人|男子|女子|女士|男士|成人|行人|路人")


def needs_child_confirmation(scene, caption):
    # An unspecified tourist is not evidence of a baby. Never require a
    # profile for an untagged child or for an indirect physical description.
    return (scene.subject == "child" and GENERIC_PERSON.search(caption)
            and not CHILD_TRACE.search(caption))


def wrong_viewer(scene, caption):
    directions = list(DIRECTION.finditer(caption))
    if not directions:
        return bool(OTHER_FOCUS.search(caption) and not VIEW_TRACE.search(caption))
    for match in directions:
        before = caption[max(0, match.start() - 16):match.start()]
        if OBJECT_FACING.search(before) or (scene.subject and OTHER_VIEWER.search(before)):
            continue
        return False
    return True


SUBJECT_NAMES = {"child": "宝宝或儿童", "dog": "狗", "cat": "猫"}


def unsupported(scene, caption):
    gaps = []
    if scene.subject and scene.subject not in index.evidence(caption).subjects:
        gaps.append(SUBJECT_NAMES[scene.subject])
    return gaps + [c.text for c in scene.cues if not c.explicit.search(caption)
                   and not (c.implied and c.implied.search(caption))]


REST_TRACE = re.compile(r"闭|睡|合眼|眼.{0,3}(?:合|阖|垂)|安静|放松|休息|鼾|呼吸|鼻息|倦意|酣然|打哈欠|瞌睡|入梦|静卧|小憩|不动|昏沉|asleep|nap|sleep|rest|eyes shut", re.I)


def contradicts(scene, caption):
    keys = {c.key for c in scene.cues}
    # A literal match for one condition (e.g. a hat) cannot substitute
    # for a second one (e.g. eye contact). Keep wholly paraphrased scenes
    # and short captions eligible for the independent semantic reviewer.
    if (len(scene.cues) > 1 and re.search(r"[，。；\n]\s*\S", caption)
            and any(c.explicit.search(caption) for c in scene.cues)):
        if "gaze" in keys and not DIRECTION.search(caption) and not VIEW_TRACE.search(caption):
            return True
        if "hat" in keys and not HEAD_COVER.search(caption):
            return True
        if "sleep" in keys and not ASLEEP.search(caption) and not CLOSED.search(caption) and not REST_TRACE.search(caption):
            return True
    if "gaze" in keys and wrong_viewer(scene, caption):
        return True
    if "hat" in keys and re.search(r"头戴.{0,8}(?:蝴蝶结|花朵|发带|发箍|耳机)", caption) and "帽" not in caption:
        return True
    if "street" in keys and OTHER_VIEW.search(caption) and not STREET_CONTEXT.search(caption):
        return True
    if "sleep" in keys:
        if not ASLEEP.search(caption) and not CLOSED.search(caption) and AWAKE.search(caption):
            return True
        if "stroller" in keys:
            # A child asleep in someone's arms in the still and awake in a
            # stroller in the motion clip must not become one invented event.
            sections = CUT.split(caption)
            resting = [s for s in sections if ASLEEP.search(s) or CLOSED.search(s)]
            if resting and all(IN_ARMS.search(s) and not IN_CART.search(s) for s in resting):
                return True
            if OTHER_SEAT.search(caption) and not IN_CART.search(caption) and not re.search("手推车|婴儿推车", caption):
                return True
    if "run" in keys and STILL.search(caption) and not MOTION.search(caption):
        return True
    return False


def supported_alternative(scene, caption):
    """Keep independently recognizable indirect evidence even if a vote misses it."""
    if not scene.subject or len(scene.cues) != 2 or not scene.situated:
        return False
    action = next(c for c in scene.cues if c.key not in PLACE_KEYS)
    place = next(c for c in scene.cues if c.key in PLACE_KEYS)
    if action.key == "run" and place.key == "grass":
        # An uninterrupted clip can show the path first, then the same
        # animal running along it. Require the actor and action together.
        for sequence in CUT.split(caption):
            if (not re.search(r"(?:草地|草坪|草坡).{0,18}(?:环绕|紧贴|相邻|挨着|围绕|靠着)(?:.{0,5})(?:步道|小路)", sequence)
                    or not re.search(r"(?:步道|小路).{0,9}(?:跑|奔|冲刺)", sequence)):
                continue
            for shot in SHOTS.split(sequence):
                for run in re.finditer(r"(?:步道|小路).{0,9}(?:跑|奔|冲刺)", shot):
                    phrase = re.split(r"[，,。]", shot[:run.start()])[-1]
                    if (set(index._actors(phrase)) == {scene.subject} and not OTHER_ACTOR.search(phrase)
                            and not index.NEGATION.search(phrase) and not UNCERTAIN.search(phrase)):
                        return True
    signal = {"sleep": CLOSED, "run": STRIDE}.get(action.key)
    if not signal or not signal.search(caption):
        return False
    implicit = Scene(scene.subject, (place, Cue(action.key, action.text, signal)))
    for shot in SHOTS.split(caption):
        if not signal.search(shot):
            continue
        if action.key == "sleep":
            if IN_ARMS.search(shot) or AWAKE.search(shot) or not re.search(r"躺|仰卧|侧卧|安静|放松|靠睡", shot):
                continue
        if same_scene(implicit, shot):
            return True
    return False


def passages(caption):
    """Group source sentences by continuous shot, with local reference numbers."""
    for section, text in enumerate(CUT.split(caption)):
        for line in re.split(r"(?<=。)|\n+|(?=\[\d+(?:\.\d+)?s\]|\b\d+(?:\.\d+)?秒[：:])", text):
            if body := line.strip(" ，；:：-*"):
                yield section, body


def grounded(sources, references):
    # Several cues can share one passage. Accept additional support for
    # the subject, but never a reference to another record or a scene cut.
    if not references or any(n < 1 or n > len(sources) for n in references):
        return False
    return len({sources[n - 1][0] for n in references}) == 1
