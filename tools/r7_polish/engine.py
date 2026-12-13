"""Conservative local proofreading for R7 dictation."""
from collections import Counter
from difflib import SequenceMatcher
import re
from time import monotonic

from host.edge_speech.local_qwen import accepted, pieces
from tools.r7_polish.models import LocalModel

# Entries describe complete terms, including multi-word terms. A spelling here
# is recognized for counting only. It does not authorize a spelling change.
TERMS = ("RAG", "context compression", "prompt caching", "prompt catchching",
         "prompt engineering", "fine tuning", "LoRA", "LLM", "CPU", "GPU",
         "FPGA", "NPU", "DSP", "ASR", "TTS", "OCR", "VAD", "CNN", "RNN",
         "UART", "SPI", "I2C", "USB", "DMA", "TCP", "UDP", "HTTP", "HTTPS",
         "语音识别", "语音合成", "语音增强", "回声消除", "降噪", "分词", "量化", "剪枝", "蒸馏")
TERM = "(?:" + "|".join(map(re.escape, TERMS)) + ")"
ENUMERATION = re.compile(
    r"(?P<lead>(?:^|[。！？：；]|使用|采用|比较|包括|介绍|结合|选择|选择了|对比|讨论|利用)[ \t]*)"
    rf"(?P<items>{TERM}(?:(?:[ \t]*[、,，][ \t]*|[ \t]+){TERM}){{0,4}})"
    rf"(?P<conjunction>[ \t]*[和与及][ \t]*)(?P<last>{TERM})(?P<suffix>[ \t]*这)"
    r"[。.]?[ \t]*(?:\r?\n[ \t]*)?(?P<noun>技术(?!员|人员)|方案|方法|策略|平台|模型|工具|模块)",
    re.IGNORECASE,
)
SENTENCE_END = re.compile(r"[。！？.!?；\r\n]")
DOMAIN = re.compile(r"上下文|大模型|检索增强|向量检索|提示词|(?<![a-z])LLM(?![a-z])|context compression|prompt cach|prompt catch", re.I)
RAG_ALIAS = re.compile(r"(?<![A-Za-z0-9_./+-])(?:RA[ \t]+AG|R[ \t]+A[ \t]+G|RA[ \t]+G)(?![A-Za-z0-9_./+-])", re.I)
TOKEN_ALIAS = re.compile(
    r"(?P<verb>输入|输出|消耗|节省|生成)[ \t]*[。.]?(?:[ \t]*\r?\n)?[ \t]*"
    r"talker(?P<end>[.。](?:[ \t]*(?:\r?\n)?[ \t]*[.。])?(?=[ \t]*(?:\r?\n|$))|(?=[，、。！？]|数量|数目|$))",
    re.IGNORECASE,
)
SOFT_BREAK = re.compile(r"(?<=[\u3400-\u9fff，、；：])[ \t]*\r?\n[ \t]*(?!第[一二三四五六七八九十\d])(?=[\u3400-\u9fff])")
FALSE_STOP = re.compile(
    r"(?:(?<=(?:[昨今明]天|[上下本这]次|[上下本]周)的)|(?<=我们需要)|(?<=我们可以)|"
    r"(?<=接下来要)|(?<=主要包括)|(?<=目的是)|(?<=为了能够)|(?<=被)(?<!棉被)(?<!床被)|(?<=由于))。[ \t]*\r?\n[ \t]*(?=[\u3400-\u9fff])"
)
# Only collapse adjacent discourse restarts at a clause boundary. Repeated
# numbers, names and negatives may be intentional and are never deduplicated.
RESTART = re.compile(
    r"(^|[，。！？；：])(?:嗯+[，、 ]*)?(然后|接下来|就是说|我们先|我觉得)(?:[，、 ]*\2)+(?=[\u3400-\u9fff])"
)
MARKS = re.compile("[，。！？、；：]")
SENSITIVE = re.compile(
    r"(?:不要|不能|不许|无需|没有|不得|禁止|必须|不可|不是|没能|未曾|未|无|不|别|勿|没|非|严禁|并非|并不|请勿)"
    r"[\u3400-\u9fffA-Za-z0-9]|"
    r"(?:[百千万]分之|[正负])(?:[零〇一二两三四五六七八九十百千万亿点]+|\d+(?:\.\d+)?)|"
    r"(?:发给|交给|转给|通知|联系|名叫|姓名是)[\u3400-\u9fff]{2}(?:(?!然后|接着|再|并且)[\u3400-\u9fff])?|"
    r"[+\-−±￥¥负正]?(?:\d+(?:[.,:/]\d+)*|[零〇一二两三四五六七八九十百千万亿点]+)"
    r"(?:[%％℃°]|[A-Za-zμΩ]+(?:/[A-Za-z]+)?|毫秒|秒|分钟|小时|个|千克|千米|公里|摄氏度|万元|美元|"
    r"毫伏|伏特|毫安|安培|兆赫兹|千赫兹|赫兹|毫升|毫米|厘米|公斤|毫克|元|年|月|日|天|次)?|"
    r"[a-zA-Z][a-zA-Z0-9_.+@/-]*"
)


def complete_list(match):
    items = re.findall(TERM, match["items"], re.IGNORECASE)
    n = len(items) + 1
    if len({item.casefold() for item in items + [match["last"]]}) != n:
        return match[0]
    return (match["lead"] + "、".join(items) + match["conjunction"] + match["last"]
            + match["suffix"] + "零一两三四五六"[n] + "个" + match["noun"])


ORDINAL = r"第[一二三四五六七八九十\d]+[份个项条步章段种]"
LIST_LINE = re.compile(r"^" + ORDINAL)
ENGLISH_LINE = re.compile(r"(?=.*[a-zA-Z])[a-zA-Z0-9 ,.'’!?;:()\-]+$")


def clean_batches(block):
    """Recognize clusters of stray ASR tokens, not individual short replies."""
    lines = block.splitlines(keepends=True)
    words = [line.strip() for line in lines]
    fragments = {"The.", "I.", "嗯。", "呃。", ".", "。"}
    noise = [w for w in words if w in fragments]
    repeated = (noise.count(".") + noise.count("。") >= 2
                and any(noise.count(w) >= 2 for w in ("The.", "I.")))
    # Text-only replays lack the PCM evidence used in SpeechConnection.
    # Require a stray stop, multiple different fragments and substantial speech.
    archive_noise = re.compile(r"(?:yeah|一夜|ok(?:ay)?|the)[.。!?！？]*", re.I)
    stray = {w.casefold().rstrip(".。!?！？") for w in words if archive_noise.fullmatch(w)}
    cluster = bool(words and words[0] in (".", "。") and len(stray) >= 3)
    noisy = ((repeated or cluster) and sum(len(w) >= 6 for w in words) >= 2
             and not re.search("原样|逐行|字母|罗马数字|音标|单词|编号|姓名|原话", block))
    out = []
    for i, line in enumerate(lines):
        word = words[i]
        if noisy and (word in fragments or (cluster and archive_noise.fullmatch(word))):
            if word in {"The.", "I."} and i+1 < len(lines) and re.match(r"^[a-z]", words[i+1]):
                out.append(word[:-1] + " ")
            continue
        if word in {".", "。"} and i and i+1 < len(lines) and LIST_LINE.match(words[i-1]) and LIST_LINE.match(words[i+1]):
            continue
        out.append(line)
    clean = "".join(out)
    if noisy and not block.endswith("\n"):
        clean = clean.rstrip("\r\n")
    # A parallel item can disambiguate an ASR error. Never infer a type
    # from the ordinal alone or overwrite a different valid draft type.
    clean = re.sub(r"(?m)^(第[一二三四五六七八九十\d]+份是整理稿[。，]\s*"
                   r"第[一二三四五六七八九十\d]+份是)(?:成离|整离|成理)稿(?=[。！？]|$)",
                   r"\1整理稿", clean)
    # The local app calls its output a 试整理稿. A lone 是 is an ordinary verb.
    labels = re.findall(r"(?m)^第([一二三四五六七八九十\d]+)份([市是试])整理稿[。.]?\s*$", clean)
    if len({n for n, _ in labels}) > 1 and any(c in "市试" for _, c in labels):
        clean = re.sub(r"(?m)^(第[一二三四五六七八九十\d]+份)[市是](?=整理稿[。.]?\s*$)", r"\1试", clean)
    # Only resolve the project name in English project descriptions.
    def project_name(match):
        sentence = (re.split(r"[.!?\n]", clean[:match.start()])[-1] + " " +
                    re.split(r"[.!?\n]", clean[match.end():], 1)[0])
        if re.search(r"\bproject\b", sentence, re.I) and not re.search(
                r"\b(age|years?|elderly|children|speaker|group|gender)\b", sentence, re.I):
            return "Edge Speech Recognition"
        return match[0]
    clean = re.sub(r"(?i)\b(?:age|edge) speech recognition(?:ing)?\b", project_name, clean)
    clean = re.sub(r"\b(finished|completed|started) Edge Speech Recognition project\b",
                   r"\1 the Edge Speech Recognition project", clean)
    clean = re.sub(r"\bthe project of Edge Speech Recognition(?=[.?!]|$)",
                   "the Edge Speech Recognition project", clean)
    clean = re.sub(r"(?<=请)看一下以下|(?<=可以)看一下以下", "查看以下", clean)
    if len(re.findall(ORDINAL, clean)) >= 2:
        clean = re.sub(r"(以下[^。！？，\n]{1,16})。(?:\r?\n)?(?=第一[份项条步章段种])",
                       r"\1：\n", clean)
        clean = re.sub(r"(?m)^(第一[份项条步章段种][^。！？\n，]{1,50})[。，](?=第二[份项条步章段种])",
                       r"\1。\n", clean)
    return clean


def normalize(block):
    """A blank line bounds all repairs. A name alone is never a token alias."""
    def rag(match):
        before = SENTENCE_END.split(block[max(0, match.start()-45):match.start()])[-1]
        after = SENTENCE_END.split(block[match.end():match.end()+45], 1)[0]
        if re.search(r"公司|品牌|人名|姓名|代号|专名|名称|型号|叫做|名为", before + after):
            return match[0]
        return "RAG" if DOMAIN.search(before) or DOMAIN.search(after) else match[0]

    def token(match):
        before = SENTENCE_END.split(block[max(0, match.start()-100):match.start()])[-1]
        if not DOMAIN.search(before) or re.search(r"说话人|发言人|姓名|名字|名称|原文|字段|标签", before):
            return match[0]
        return match["verb"] + "token" + ("。" if match["end"] else "")

    block = RAG_ALIAS.sub(rag, block)
    block = TOKEN_ALIAS.sub(token, block)
    block = clean_batches(block)
    # A redundant period after a complete English sentence, or at the end
    # of a batch, is not an utterance. Leave decimals and ellipses intact.
    block = re.sub(r"(?<=[A-Za-z][.!?])(?:\r?\n[ \t]*\.(?=[ \t]*(?:\r?\n|$))[ \t]*)+", "", block)
    block = re.sub(r"(?<=[。！？!?])(?:\r?\n[ \t]*(?:嗯+|呃+)[。.]?)?"
                   r"(?:\r?\n[ \t]*[.。][ \t]*)+(?=\r?\n?$)", "", block)
    # Correct common ASR confusions only within a matching phrase.
    def phrase(match):
        scope = SENTENCE_END.split(block[:match.start()])[-1] + SENTENCE_END.split(block[match.end():], 1)[0]
        if NAME_CONTEXT.search(scope) or re.search("原样|原文是|写作|这个字", scope):
            return match[0]
        return {"语进": "语境", "样力": "样例", "竹字": "逐字"}[match[0]]

    block = re.sub(r"(?<=明确)语进(?=的|时)|(?<=行)样力(?=与|和|的|中)|竹字(?=一致|相同|核对|比对|匹配)",
                   phrase, block)
    block = re.sub(r"([与和跟][\u3400-\u9fffA-Za-z]{1,12})。[ \t]*\r?\n(?=逐字|完全一致|相符)", r"\1", block)
    block = SOFT_BREAK.sub("", FALSE_STOP.sub("", block))
    return RESTART.sub(r"\1\2", ENUMERATION.sub(complete_list, block))


CORRECTIONS = {
    "会议记要": "会议纪要", "会意纪要": "会议纪要", "开会讨伦": "开会讨论",
    "解决方按": "解决方案", "语音识别模形": "语音识别模型", "人工智嫩": "人工智能",
    "重起电脑": "重启电脑", "从新启动": "重新启动", "硬件接扣": "硬件接口",
    "编译报措": "编译报错", "操作系同": "操作系统", "神经网落": "神经网络",
}
FILLER = re.compile(
    r"(^|[，。！？；：]|然后|就是|所以)(?P<sound>嗯+|呃+|额嗯+)[，、 ]*"
    r"(?P<extra>那个[，、 ]*(?=我|你|他|咱|大家|请|今天|这次|接下来))?(?=[\u3400-\u9fff])"
)
STUTTER = re.compile(
    r"((?:这个|那个)[ ]*[a-zA-Z][a-zA-Z0-9_+-]{1,20}(?![a-zA-Z0-9_+-])|"
    r"这个|那个|我们|你们|他们|今天|明天|昨天|然后|就是|现在|需要|可以|准备|已经|接下来|我觉得|我认为|我想|"
    r"如果|因为|所以|但是|不过|虽然|而且|或者|那么|然后再|(?:^|(?<=[请要先再是得能会想]))把)"
    r"(?:[，、 ]*\1)+"
)
HESITATION = re.compile(r"(问一下|想知道|请问|我想说|我觉得)那个(?=我们|你们|他们|咱们|大家)")
DEBUG_CONTEXT = re.compile(r"(嵌入式|硬件|软件|固件|电路|串口|程序|代码|驱动|接口|在线|远程)调式")
INCOMPLETE = re.compile(r"(?:是|为|包括|分别是|等于|在于|取决于|接下来要|然后|因为|所以|例如)$")

# Readings are restricted to these engineering nouns. In particular 率 is
# lǜ here, never the shuài reading in 率领.
HOMOPHONES = ("率绿律滤", "器汽气", "值直职", "址纸止", "频贫", "制志质")
ENGINEERING_NOUNS = {
    "波特率": r"串口|串行|串行总线|通信|通讯|收发|UART|RS485",
    "采样率": r"音频|声卡|录音|麦克风|示波器|采集|采样点|采样频率|ADC|赫兹|kHz",
    "分辨率": r"屏幕|显示器|像素|图像|摄像头|视频|相机",
    "误码率": r"信道|传输|通信|链路|接收|发送",
    "寄存器": r"芯片|单片机|处理器|地址|读写|外设|总线",
    "滤波器": r"低通|高通|带通|信号|频率|电路",
    "缓冲区地址": r"内存|分配|指针|读写|寄存器|DMA",
    "峰值电压": r"示波器|电路|测量|探头|波形",
    "时钟频率": r"芯片|处理器|晶振|单片机|外设|总线",
    "控制器": r"电机|总线|驱动|芯片|外设",
}
NAME_CONTEXT = re.compile(r"名字|姓名|昵称|名为|叫作|叫做|名叫|品牌|商标|名称|代号|型号|公司|先生|女士|同学|老师|[“”‘’「」《》\"]")


def engineering_edit(source, candidate):
    """Validate each aligned technical term independently, in its original context."""
    def indices(text):
        return [i for i, c in enumerate(text) if not c.isspace() and not MARKS.fullmatch(c)]

    a, b = indices(source), indices(candidate)
    if len(a) != len(b):
        return source
    changes = [(i, j) for i, j in zip(a, b) if source[i] != candidate[j]]
    result = list(source)
    for i, j in changes:
        if engineering_match(source, candidate, i, j):
            result[i] = candidate[j]
    return "".join(result)


def engineering_match(source, candidate, i, j):
    if not any(source[i] in group and candidate[j] in group for group in HOMOPHONES):
        return False
    before = SENTENCE_END.split(source[:i])[-1]
    after = SENTENCE_END.split(source[i+1:], 1)[0]
    if NAME_CONTEXT.search(before + after):
        return False
    revised = source[:i] + candidate[j] + source[i+1:]
    for noun, context in ENGINEERING_NOUNS.items():
        if not re.search(context, before[-32:] + " " + after[:32], re.I):
            continue
        for offset, char in enumerate(noun):
            if (char == candidate[j] and min(i, j) >= offset
                    and revised.startswith(noun, i-offset) and candidate.startswith(noun, j-offset)):
                return True
    return False


def model_edits(source, candidate):
    """Require both a matching source context and evidence in the proposal."""
    def remove_restart(match):
        word = match[1]
        repetitions = match[0].count(word)
        if word == "把" and source[match.end():].startswith(("都", "赢", "输", "过")):
            return match[0]
        proposed = "".join(candidate.split())
        if source.count(word) - proposed.count("".join(word.split())) == repetitions - 1:
            return word
        return match[0]

    source = STUTTER.sub(remove_restart, source)

    def remove_filler(match):
        sound = match["sound"] if match["sound"] in candidate else ""
        extra = match["extra"] or ""
        if extra and source.count("那个") > candidate.count("那个"):
            extra = ""
        if sound and extra == (match["extra"] or ""):
            return match[0]
        return match[1] + sound + extra

    source = FILLER.sub(remove_filler, source)
    if "那个" not in candidate:
        source = HESITATION.sub(r"\1", source)
    # The musical sense of 调式 is valid elsewhere. Require both technical
    # context and a matching model edit before changing it to 调试.
    source = DEBUG_CONTEXT.sub(
        lambda m: m[1] + "调试" if m[1] + "调试" in candidate else m[0], source
    )
    for old, new in CORRECTIONS.items():
        if old in source and new in candidate and old not in candidate:
            source = source.replace(old, new)
    return source


def restore_transition(source, candidate):
    """Retain a spoken transition even if the model punctuated it away."""
    if source.count("然后") != 1 or "然后" in candidate:
        return candidate
    left, right = source.split("然后")
    # Only repair a unique, internal boundary with identical adjacent content.
    def compact(text):
        return MARKS.sub("", "".join(text.split()))

    prefix, suffix = compact(left), compact(right)
    if not prefix or not suffix:
        return candidate
    for alternative in ("", "再"):
        if compact(candidate) != prefix + alternative + suffix:
            continue
        n = 0
        for i, char in enumerate(candidate):
            if char.isspace() or MARKS.fullmatch(char):
                continue
            if n == len(prefix):
                return candidate[:i] + "然后" + candidate[i + len(alternative):]
            n += 1
    return candidate


CONTRACTIONS = {"i'm": "i am", "you're": "you are", "we're": "we are", "they're": "they are",
                "i've": "i have", "you've": "you have", "we've": "we have", "they've": "they have"}


def english_edit(source, candidate):
    """Require every content word in order, with narrowly scoped grammar changes."""
    if not all(re.fullmatch(r"[A-Za-z][A-Za-z'’ ,.!?\r\n-]*", s) for s in (source, candidate)):
        return False
    if re.search(r"[,.!?]{2}|[,.!?](?=\S)|[\r\n]", candidate):
        return False
    if re.search(r"\b(?:not|never|no|don't|can't|cannot|won't|must|without)\b", source, re.I):
        return False

    def tokens(s):
        for word in re.findall(r"[A-Za-z'’-]+", s.replace("’", "'")):
            yield from CONTRACTIONS.get(word.lower(), word).split()

    a, b = list(tokens(source)), list(tokens(candidate))
    i = 0
    for j, word in enumerate(b):
        if i >= len(a):
            return False
        if word == a[i] or (word.lower() == a[i].lower() and word.lower() in {"i", "you", "we", "they"}):
            i += 1
            continue
        previous = a[i-1].lower() if i else ""
        if (word in ("a", "an") and j and b[j-1] not in ("a", "an")
                and previous in {"is", "am", "are", "was", "were"}
                and j+1 < len(b) and b[j+1] == a[i] and a[i].islower()
                and a[i] not in ("not", "no", "the", "a", "an", "one", "two", "three")):
            continue
        if (previous in {"like", "love", "hate", "prefer", "dislike"}
                and re.fullmatch("[a-z]{3,}", a[i]) and word == a[i] + "s"):
            i += 1
            continue
        return False
    return i == len(a) and len(re.findall(r"[.!?]", candidate)) >= len(re.findall(r"[.!?]", source))


def recover_questions(source, proposal):
    """Salvage question marks even when an English response drops other speech."""
    if not re.fullmatch(r"[A-Za-z'’ ,.!?\r\n-]+", source):
        return source
    questions = re.findall(r"(?:^|[.?!]\s+)((?:What|Who|Why|Which|Where|When|How|Can|Could|"
                           r"Will|Would|Are|Is|Do|Did|Does|Have|Has)\s+[A-Za-z'’ -]+)\?", proposal)
    for question in questions:
        if source.count(question) == 1:
            source = re.sub(r"(^|[.?!]\s+)(" + re.escape(question) + r")[,.](?=\s|$)", r"\1\2?", source)
    return source


def check_span(source, candidate):
    """Apply supported lexical edits first, then validate every punctuation change."""
    if source == candidate or prompt_text(source) == candidate:
        return source, None
    if source.endswith("。") and source[:-1] == candidate:
        return source, None
    if english_edit(source, candidate):
        return candidate, None
    if LIST_LINE.match(source):
        # An equivalent display of ordinals should not count as a rejected
        # number change. The text still has to agree, including every digit.
        def ordinal(match):
            return "第" + "零一二三四五六七八九"[int(match[1])]
        canonical = re.sub(r"第([1-9])(?=[份个项条步章段种])", ordinal, "".join(candidate.split()))
        if canonical == "".join(source.split()):
            return source, None
    # A common compression in model replies. Keep the original spoken words.
    for word in ("其实", "请问"):
        if source.count(word) == 1 and word not in candidate:
            prefix = source.split(word)[0]
            if not prefix or prefix == "你好":
                candidate = re.sub(r"^(" + prefix + r"[， ]*)", r"\1" + word, candidate)
    revised = model_edits(source, candidate)
    candidate = restore_transition(revised, candidate)
    revised = engineering_edit(revised, candidate)
    if not accepted(revised, candidate):
        return source, "原文保护"
    # Model punctuation is indexed between content characters. Existing
    # punctuation wins, including a sentence stop omitted by the model.
    def split_marks(text):
        chars, marks = [], {}
        for char in text:
            if MARKS.fullmatch(char):
                marks[len(chars)] = marks.get(len(chars), "") + char
            elif not char.isspace():
                chars.append(char)
        return "".join(chars), marks

    compact, original_marks = split_marks(revised)
    proposal, proposed_marks = split_marks(candidate)
    if compact != proposal:
        return source, "字词或符号改动"
    # Only join a batch-supplied full stop if the model joins the same
    # characters. A real sentence boundary within a batch stays intact.
    if "。" in revised and "\n" in revised:
        def boundary(match):
            pos = len(split_marks(revised[:match.start()])[0])
            if pos in proposed_marks or re.search(r"不要|禁止|不许|请勿|不能", revised[max(0, match.start()-5):match.start()]):
                return match[0]
            return ""
        revised = re.sub(r"(?<=[\u3400-\u9fff])。[ \t]*\r?\n[ \t]*(?=[\u3400-\u9fff])", boundary, revised)
        _, original_marks = split_marks(revised)
    if original_marks == proposed_marks:
        return revised, None
    # Overlapping matches protect both the negation and a following quantity.
    protected = set()
    for i in range(len(compact)):
        match = SENSITIVE.match(compact, i)
        if match:
            protected.update(range(i + 1, match.end()))
    additions = {}
    for pos, char in proposed_marks.items():
        if pos in original_marks and char == original_marks[pos]:
            continue
        if pos in original_marks and len(char) == 1:
            continue
        if pos == len(compact) and INCOMPLETE.search(revised):
            return source, "疑似未完句"
        if (not pos or pos in protected or len(char) > 1
                or compact[pos-1] in ",.!?;:" or compact[pos:pos+1] in tuple(",.!?;:")):
            return source, "标点位置异常"
        if pos not in original_marks:
            additions[pos] = char
    if not additions and revised == source:
        return source, "原标点被删除"
    pos = 0
    output = []
    for char in revised:
        output.append(char)
        if not char.isspace() and not MARKS.fullmatch(char):
            pos += 1
            if pos in additions:
                output.append(additions[pos])
    return "".join(output), None


BOUNDARY = re.compile(r"(?:[。！？；，]|(?<=[a-zA-Z])[.!?,](?=\s|$)|(?<=\d)\.(?=\s+[A-Za-z]))\s*|\r?\n\s*")


def aligned_spans(source, candidate):
    """Cut only at corresponding boundaries. Never pair sentences by ordinal."""
    def indexed(text):
        body, ends = [], {}
        start = 0
        for m in BOUNDARY.finditer(text):
            body.extend("".join(text[start:m.start()].split()))
            ends[len(body)] = m.end()
            start = m.end()
        body.extend("".join(text[start:].split()))
        return "".join(body), ends

    a, left = indexed(source)
    b, right = indexed(candidate)
    i = j = 0
    for x, y, n in SequenceMatcher(None, a, b, autojunk=False).get_matching_blocks():
        if n < 2:
            continue
        for offset in range(n + 1):
            end, other = left.get(x + offset), right.get(y + offset)
            if end and other and i < end < len(source) and j < other < len(candidate):
                yield source[i:end], candidate[j:other]
                i, j = end, other
    yield source[i:], candidate[j:]


def check_candidate(source, reply):
    if reply.get("stopped_limit") or reply.get("truncated") or reply.get("stop_type") == "limit":
        return source, "输出截断"
    proposal = reply["content"].strip()
    if not proposal or "<|" in proposal or "|>" in proposal or len(proposal) > 2*len(source)+32:
        return source, "模型输出异常"
    result, reason = check_span(source, proposal)
    if not reason:
        return result, None
    spans = list(aligned_spans(source, proposal))
    if len(spans) == 1:
        return source, reason
    # A single unsupported edit must not discard unrelated good corrections.
    # Keep separators in the source, including CRLF, spaces and punctuation.
    parts = []
    blocked = None
    for before, after in spans:
        body = before.strip()
        if not body:
            parts.append(before)
            continue
        revised, issue = check_span(body, after.strip())
        parts.append(before.replace(body, revised, 1))
        blocked = blocked or issue
    result = "".join(parts)
    return result, blocked


def speech_groups(text):
    """Keep a run of standalone English speech away from Chinese list prompts."""
    lines = text.splitlines(keepends=True)
    labels = sum(bool(LIST_LINE.match(line.strip())) for line in lines)
    standalone = [line.strip() for line in lines if ENGLISH_LINE.fullmatch(line.strip())
                  and len(line.split()) >= 3]
    separate = len(standalone) > 1 or any(len(s.split()) >= 6 for s in standalone)
    group, kind = [], None
    for line in lines:
        s = line.strip()
        current = ("list" if labels > 1 and LIST_LINE.match(s) else
                   "english" if separate and ENGLISH_LINE.fullmatch(s) else "body")
        if group and kind != current:
            yield "".join(group)
            group = []
        kind = current
        group.append(line)
    if group:
        yield "".join(group)


def context_pieces(text):
    """Use the existing hard length limit without treating ASR batches as sentences."""
    for group in speech_groups(text):
        start = 0
        for part in pieces(group.replace("\n", " ")):
            yield group[start:start + len(part)]
            start += len(part)


def prompt_text(text):
    return re.sub(r"[ \t]*\r?\n[ \t]*",
                  lambda m: " " if text[m.start()-1:m.start()].isascii() and text[m.end():m.end()+1].isascii() else "",
                  text)


def lost_content(source, candidate):
    """Catch premature EOS even when the server reports a normal stop."""
    def words(s):
        return re.findall(r"[a-zA-Z0-9]+|[\u3400-\u9fff]", s.casefold())
    a, b = words(source), words(candidate)
    matcher = SequenceMatcher(None, a, b, autojunk=False)
    return (len(a) >= 5 and (len(b)*3 < len(a)*2 or matcher.ratio() < .45)
            or any(i2-i >= 4 and j2 == j for _, i, i2, j, j2 in matcher.get_opcodes())
            or any(line.strip() in {"I.", "The."} and line.strip() not in candidate
                   for line in source.splitlines()))


class TechnicalQwen(LocalModel):
    def _punctuate(self, source, timings, retry=True):
        messages = [{"role": "system", "content": self.prompt}, {"role": "user", "content": prompt_text(source)}]
        prompt = self.request("/apply-template", {
            "messages": messages, "chat_template_kwargs": {"enable_thinking": False},
        })["prompt"]
        if not self.legacy:
            # Match the fine-tuner's no-thinking prefix even when llama.cpp
            # ignores per-request template kwargs on /apply-template.
            prompt = (prompt.rsplit("<|im_start|>assistant", 1)[0]
                      + "<|im_start|>assistant\n<think>\n\n</think>\n\n")
        ids = self.request("/tokenize", {"content": prompt, "add_special": True, "parse_special": True})["tokens"]
        if len(ids) > 1536:
            return source, "输入超限", source
        reply = self.request("/completion", {
            "prompt": ids, "temperature": 0.0, "seed": 42, "n_predict": 512,
            "cache_prompt": False, "stop": ["<|im_end|>", "<|endoftext|>"],
        })
        timings.append(reply.get("timings", {}))
        result, reason = check_candidate(source, reply)
        review = source if reason in ("输出截断", "模型输出异常") else reply["content"].strip()
        if reason and result == source:
            result = recover_questions(source, review)
        if reason and lost_content(source, review):
            if retry and result == source and 1 <= source.count("\n") <= 5:
                outputs, reviews, issues = [], [], []
                for line in source.splitlines(keepends=True):
                    if self.cancel.is_set():
                        raise RuntimeError("已取消整理")
                    body = line.strip()
                    if not body or not any(c.isalnum() for c in body):
                        outputs.append(line)
                        reviews.append(line)
                        continue
                    new, issue, suggested = self._punctuate(body, timings, retry=False)
                    outputs.append(line.replace(body, new, 1))
                    reviews.append(line.replace(body, new if issue else suggested, 1))
                    if issue:
                        issues.append(issue)
                return "".join(outputs), next(iter(issues), None), "".join(reviews)
            return result, "疑似漏句", result
        return result, reason, review

    def polish(self, text):
        begin = monotonic()
        if self.cancel.is_set():
            raise RuntimeError("已取消整理")
        self.start()
        ready = monotonic()
        output, suggestions, timings = [], [], []
        reasons = Counter()
        rules = changed = unchanged = partial = rejected = 0
        for block in re.split(r"(\r?\n[ \t]*(?:\r?\n[ \t]*)+)", text):
            if self.cancel.is_set():
                raise RuntimeError("已取消整理")
            if not block.strip():
                output.append(block)
                suggestions.append(block)
                continue
            if "<|" in block or "|>" in block:
                output.append(block)
                suggestions.append(block)
                rejected += 1
                reasons["模板标记"] += 1
                continue
            prepared = normalize(block)
            rules += int(prepared != block)
            try:
                parts = list(context_pieces(prepared))
            except ValueError:
                reasons["连续标识符过长"] += 1
                rejected += 1
                output.append(prepared)
                suggestions.append(prepared)
                continue
            for index, part in enumerate(parts):
                if self.cancel.is_set():
                    raise RuntimeError("已取消整理")
                source = part.strip()
                if not source or not any(c.isalnum() for c in source):
                    output.append(part)
                    suggestions.append(part)
                    continue
                result, reason, review = self._punctuate(source, timings)
                if self.cancel.is_set():
                    raise RuntimeError("已取消整理")
                # A length cut or line break may split a name, word or unit.
                if index + 1 < len(parts) and result.endswith(tuple("，。！？、；：")) and result[-1] != source[-1]:
                    result = result[:-1]
                if reason:
                    reasons[reason] += 1
                    partial += int(result != source)
                    rejected += int(result == source)
                if result != source:
                    changed += 1
                elif not reason:
                    unchanged += 1
                output.append(part.replace(source, result, 1))
                suggestions.append(part.replace(source, review, 1))
        text = "".join(output)
        suggestion = "".join(suggestions)
        return text, dict(model=self.label, load_s=ready-begin, total_s=monotonic()-begin,
                                     timings=timings, rules=rules, changed=changed,
                                     unchanged=unchanged, rejected=rejected, partial=partial,
                                     suggestion=suggestion if suggestion != text else "",
                                     reasons=dict(reasons))
