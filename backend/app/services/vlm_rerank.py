"""Reorder the products Pinecone returned by looking at them next to the item.

CLIP finds the right product among its top 20 far more often than it puts it
first, so a vision model (Claude Haiku 5.5 through OpenRouter) is shown the
cut-out and the candidates' catalog pictures under neutral codes, in a shuffled
order, with no scores or titles, and returns the codes best match first.

It is off unless VLM_RERANK=on, because every search it handles costs money and
adds a few seconds. It then needs OPENROUTER_API_KEY.

When it cannot run, the search is unaffected: with no API key, fewer than two
usable pictures, a failed call or an unusable answer, the CLIP order is kept.
"""

import base64
import hashlib
import json
import logging
import os
import random
import re
from concurrent.futures import ThreadPoolExecutor
from io import BytesIO
from typing import Any, Callable

import httpx
from PIL import Image

log = logging.getLogger(__name__)

OPENROUTER_CHAT_URL = "https://openrouter.ai/api/v1/chat/completions"
DEFAULT_MODEL = "anthropic/claude-haiku-5.5"
# How many of CLIP's best products the model is shown. More found few extra
# right products in testing (30 added 1 of 25) and the price grows with it.
RERANK_POOL = 20
IMAGE_PX = 384
MAX_OUTPUT_TOKENS = 2000
REQUEST_TIMEOUT = 40.0
PICTURE_TIMEOUT = 8.0

INSTRUCTIONS = (
    "You match furniture to a shop catalog. The first picture is one item cut out of an interior photo "
    "(its background removed). Each picture after it is a catalog product, preceded by its code. "
    "Order ALL product codes from the one most likely to be the very same product as the item to the least "
    "likely. Judge shape, proportions, parts and details first, then material and colour. Lighting, viewing "
    "angle, hidden parts and the product photo's background are not differences between products. "
    'Answer with JSON only: {"ranking": ["C01", ...]} using every code exactly once.'
)

Post = Callable[[dict], dict]


def enabled() -> bool:
    if os.getenv("VLM_RERANK", "off").strip().lower() not in ("on", "1", "true", "yes"):
        return False
    return bool(os.getenv("OPENROUTER_API_KEY"))


def picture_url(image: Image.Image, max_px: int = IMAGE_PX) -> str:
    """Flattened onto white, aspect kept, small JPEG."""
    rgba = image.convert("RGBA")
    flat = Image.new("RGB", rgba.size, (255, 255, 255))
    flat.paste(rgba, mask=rgba.split()[-1])
    flat.thumbnail((max_px, max_px), Image.LANCZOS)
    buffer = BytesIO()
    flat.save(buffer, format="JPEG", quality=88)
    return "data:image/jpeg;base64," + base64.b64encode(buffer.getvalue()).decode("ascii")


def shuffled_codes(ids: list[str], seed: str) -> list[tuple[str, str]]:
    """[(code, id)] in the order shown to the model; the same for the same seed."""
    order = list(ids)
    random.Random(seed).shuffle(order)
    return [(f"C{number:02d}", item) for number, item in enumerate(order, start=1)]


def build_payload(query_url: str, shown: list[tuple[str, str]], model: str, provider: str = "") -> dict[str, Any]:
    """`shown` is [(code, picture url)] in display order."""
    content: list[dict[str, Any]] = [
        {"type": "text", "text": INSTRUCTIONS},
        {"type": "text", "text": "Item:"},
        {"type": "image_url", "image_url": {"url": query_url}},
    ]
    for code, url in shown:
        content.append({"type": "text", "text": f"Product {code}:"})
        content.append({"type": "image_url", "image_url": {"url": url}})
    payload: dict[str, Any] = {
        "model": model,
        "messages": [{"role": "user", "content": content}],
        "temperature": 0,
        "max_tokens": MAX_OUTPUT_TOKENS,
        "usage": {"include": True},
        "response_format": {
            "type": "json_schema",
            "json_schema": {
                "name": "ranking",
                "strict": True,
                "schema": {
                    "type": "object",
                    "properties": {"ranking": {"type": "array", "items": {"type": "string"}}},
                    "required": ["ranking"],
                    "additionalProperties": False,
                },
            },
        },
    }
    if provider:
        payload["provider"] = {"order": [provider], "allow_fallbacks": False}
    return payload


def parse_ranking(text: str, codes: list[str]) -> list[str]:
    """The model's order of the known codes, each once. Unknown and repeated
    codes are dropped; ValueError when none is usable."""
    cleaned = re.sub(r"^```(?:json)?\s*|\s*```$", "", (text or "").strip())
    data = json.loads(cleaned)
    ranking = data.get("ranking") if isinstance(data, dict) else data
    if not isinstance(ranking, list):
        raise ValueError("no ranking list")
    known = set(codes)
    seen: list[str] = []
    for value in ranking:
        code = str(value).strip().upper()
        if code in known and code not in seen:
            seen.append(code)
    if not seen:
        raise ValueError("no known product code")
    return seen


def merge_order(original: list[str], ranked: list[str]) -> list[str]:
    """The ranked ids first, then every id the model left out, in search order."""
    chosen = set(ranked)
    return list(ranked) + [item for item in original if item not in chosen]


def post_openrouter(payload: dict) -> dict:
    response = httpx.post(
        OPENROUTER_CHAT_URL,
        headers={"Authorization": f"Bearer {os.environ['OPENROUTER_API_KEY']}"},
        json=payload,
        timeout=REQUEST_TIMEOUT,
    )
    response.raise_for_status()
    return response.json()


def download_picture(url: str | None) -> Image.Image | None:
    if not url:
        return None
    try:
        response = httpx.get(url, headers={"User-Agent": "SmartDecorator/1.0"}, timeout=PICTURE_TIMEOUT, follow_redirects=True)
        response.raise_for_status()
        image = Image.open(BytesIO(response.content))
        image.load()
        return image
    except Exception:
        return None


def rerank_ids(
    query: Image.Image,
    ids: list[str],
    picture_urls: dict[str, str | None],
    post: Post | None = None,
    fetch: Callable[[str | None], Image.Image | None] = download_picture,
) -> list[str]:
    """`ids` in search order -> the same ids, reordered. Ids without a usable
    picture are not shown to the model and stay behind the ranked ones. Never
    raises: any failure returns `ids` unchanged."""
    try:
        with ThreadPoolExecutor(max_workers=8) as pool:
            fetched = list(pool.map(lambda item: fetch(picture_urls.get(item)), ids))
        pictures = {item: img for item, img in zip(ids, fetched) if img is not None}
        available = [item for item in ids if item in pictures]
        if len(available) < 2:
            return list(ids)

        seed = hashlib.sha1("|".join(available).encode()).hexdigest()
        coded = shuffled_codes(available, seed)
        id_of = dict(coded)
        model = os.getenv("OPENROUTER_RERANK_MODEL", DEFAULT_MODEL).strip()
        provider = os.getenv("OPENROUTER_RERANK_PROVIDER", "").strip()
        payload = build_payload(
            picture_url(query), [(code, picture_url(pictures[item])) for code, item in coded], model, provider
        )
        body = (post or post_openrouter)(payload)
        codes = parse_ranking(body["choices"][0]["message"]["content"], [code for code, _ in coded])
        return merge_order(ids, [id_of[code] for code in codes])
    except Exception as exc:  # network, rejection, malformed answer: keep CLIP's order
        log.warning("VLM rerank skipped: %s: %s", type(exc).__name__, str(exc)[:200])
        return list(ids)
