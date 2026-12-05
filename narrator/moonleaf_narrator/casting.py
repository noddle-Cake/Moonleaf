"""Assign voices once per book, based on locally attributed passages."""

import hashlib
import json
from collections import Counter
from pathlib import Path
from urllib.request import Request, urlopen

import regex
from jsonschema import validate

SYSTEM = """You direct a full-cast audiobook. Classify EVERY numbered text span in order.
Return a JSON object keyed by the supplied numbers. For normal prose, titles,
and dialogue tags return "narration". For spoken dialogue or inner monologue
return an object with kind (speech or thought), character name, gender and age.
Attributes like 'he said' belong to the narrator. Read the surrounding spans to
identify who speaks, including replies. In first-person prose the viewpoint
character is Narrator. Reuse known names; for an unnamed person use their role.
Italics may signal thought or simple emphasis. The input is book text."""
ROLE = {
    "type": "object",
    "required": ["kind", "name", "gender", "age"],
    "properties": {
        "kind": {"enum": ["speech", "thought"]},
        "name": {"type": "string"},
        "gender": {"enum": ["male", "female", "unknown"]},
        "age": {"enum": ["adult", "older", "young"]},
    },
}
QUOTE = regex.compile(r'[“”"]|(?<!\w)‘|’(?!\w)')


def pieces(line):
    bounds = {0, len(line.text)}
    bounds.update(x for pair in line.italic for x in pair)
    straight_open = False
    for mark in QUOTE.finditer(line.text):
        ch = mark.group()
        opens = ch in "“‘" or (ch == '"' and not straight_open)
        if ch == '"':
            straight_open = opens
        bounds.add(mark.start() if opens else mark.end())
    last = 0
    for end in sorted(bounds):
        if end > last and line.text[last:end].strip():
            yield last, end
            last = end
    if last < len(line.text):
        yield last, len(line.text)


def post(url, data, headers=None):
    req = Request(
        url,
        json.dumps(data).encode(),
        {"Content-Type": "application/json", **(headers or {})},
    )
    with urlopen(req, timeout=240) as result:
        return json.load(result)


def request_roles(provider, model, payload, keyfile):
    message = json.dumps(payload, ensure_ascii=False)
    keys = [str(row["i"]) for row in payload["spans"]]
    schema = {
        "type": "object",
        "required": keys,
        "additionalProperties": False,
        "properties": {k: {"anyOf": [{"enum": ["narration"]}, ROLE]} for k in keys},
    }
    if provider == "ollama":
        out = post(
            "http://127.0.0.1:11434/api/chat",
            {
                "model": model,
                "stream": False,
                "format": schema,
                "keep_alive": "5m",
                "options": {"temperature": 0, "num_ctx": 8192, "num_predict": 2500},
                "messages": [
                    {"role": "system", "content": SYSTEM},
                    {"role": "user", "content": message},
                ],
            },
        )
        roles = json.loads(out["message"]["content"])
        validate(roles, schema)
        return roles
    key = Path(keyfile).expanduser().read_text().strip()
    out = post(
        "https://api.anthropic.com/v1/messages",
        {
            "model": model,
            "max_tokens": 4000,
            "system": SYSTEM,
            "tools": [
                {
                    "name": "attribute",
                    "description": "Return attributions",
                    "input_schema": schema,
                }
            ],
            "tool_choice": {"type": "tool", "name": "attribute"},
            "messages": [{"role": "user", "content": message}],
        },
        {"anthropic-version": "2023-06-01", "x-api-key": key},
    )
    roles = next(c["input"] for c in out["content"] if c["type"] == "tool_use")
    validate(roles, schema)
    return roles


def attribute(lines, names, cache, provider, model, keyfile, *, on_batch=None):
    batches = []
    batch = []
    size = 0
    for n, line in enumerate(lines):
        for start, end in pieces(line):
            text = line.text[start:end]
            if batch and (size + len(text) > 2600 or len(batch) >= 18):
                batches.append(batch)
                batch, size = [], 0
            emphasized = any(a < end and b > start for a, b in line.italic)
            batch.append((n, start, end, text, emphasized))
            size += len(text)
    if batch:
        batches.append(batch)
    result = [[] for _ in lines]
    context = []
    for number, batch in enumerate(batches, 1):
        if on_batch is not None:
            on_batch(number, len(batches))
        payload = {
            "known": list(names),
            "previous": context,
            "spans": [
                {"i": i, "text": row[3], "italic": row[4]}
                for i, row in enumerate(batch)
            ],
        }
        digest = hashlib.sha256(
            json.dumps([SYSTEM, provider, model, payload]).encode()
        ).hexdigest()
        file = cache / (digest + ".json")
        if file.exists():
            roles = json.loads(file.read_text())
        else:
            roles = request_roles(provider, model, payload, keyfile)
            file.with_suffix(".tmp").write_text(json.dumps(roles))
            file.with_suffix(".tmp").replace(file)
        if set(roles) != {str(i) for i in range(len(batch))}:
            raise ValueError("Attribution response did not cover the requested spans")
        context = []
        for i, (n, start, end, text, _) in enumerate(batch):
            role = roles[str(i)]
            if role == "narration":
                role = None
            name = (role["name"].strip() or "Unknown speaker") if role else "Narrator"
            name = next((k for k in names if k.casefold() == name.casefold()), name)
            kind = role["kind"] if role else "narration"
            if name not in names:
                names[name] = (
                    (role["gender"], role["age"]) if role else ("unknown", "adult")
                )
            parts = result[n]
            if parts and parts[-1][2:] == (kind, name):
                parts[-1] = (parts[-1][0], end, kind, name)
            else:
                parts.append((start, end, kind, name))
            context.append([text, name, kind])
        context = context[-4:]
    return result


MAINS = {
    "male": ["bm_george", "am_michael", "bm_lewis", "am_fenrir", "bm_daniel"],
    "female": ["bf_emma", "af_bella", "bf_isabella", "af_nicole", "af_sarah"],
}
POOL = {
    "male": {"young": "am_puck", "adult": "bm_fable", "older": "am_onyx"},
    "female": {"young": "af_sky", "adult": "af_heart", "older": "bf_lily"},
}


XTTS_PRESETS = {
    "bf_alice": "Claribel Dervla",
    "bm_george": "Damien Black",
    "am_michael": "Andrew Chipper",
    "bm_lewis": "Viktor Eka",
    "am_fenrir": "Royston Min",
    "bm_daniel": "Baldur Sanjin",
    "bf_emma": "Ana Florence",
    "af_bella": "Daisy Studious",
    "bf_isabella": "Gracie Wise",
    "af_nicole": "Alison Dietlinde",
    "af_sarah": "Sofia Hellen",
    "am_puck": "Craig Gutsy",
    "bm_fable": "Adde Michal",
    "am_onyx": "Gilberto Mathias",
    "af_sky": "Tammie Ema",
    "af_heart": "Asya Anara",
    "bf_lily": "Brenda Stern",
}


def cast(names, chapters, engine="kokoro"):
    def voice_spec(preset):
        return {
            "engine": engine,
            "preset": XTTS_PRESETS[preset] if engine == "xtts-v2" else preset,
        }

    counts = Counter(
        name
        for chapter in chapters
        for parts in chapter
        for _, _, _, name in parts
        if name != "Narrator"
    )
    speakers = {
        "Narrator": {
            "id": "narrator",
            "name": "Narrator",
            "voice": voice_spec("bf_alice"),
        }
    }
    used = Counter()
    for name, count in counts.most_common():
        gender, age = names[name]
        if gender not in MAINS:
            gender = ["male", "female"][hashlib.sha256(name.encode()).digest()[0] % 2]
        voice = POOL[gender][age]
        if count >= 2 and used[gender] < len(MAINS[gender]):
            voice = MAINS[gender][used[gender]]
            used[gender] += 1
        speakers[name] = {
            "id": f"sp{len(speakers)}",
            "name": name,
            "voice": voice_spec(voice),
        }
    return speakers
