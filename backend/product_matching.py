"""
POST /match-products
  Finds real IKEA products for one piece of furniture detected in a generated
  room (a `FurnitureItem` from /segment-furniture).

Pipeline (choices follow pinecone-evaluation/EVALUATION_REPORT_EXPANDED_TH.md):

    cutout image ─► CLIP embedding (app.services.embedding, same model and
                    white-background preprocessing the catalog was embedded with)
                 ─► Pinecone query, filtered by furniture_type (+ price range)
                 ─► catalog rows from Supabase ─► one card per product
                    (collapse rows that share an image id)
                 ─► size: keep products within ±15% of the measured item,
                    or the closest ones when none is
                 ─► drop matches below MATCH_MIN_SCORE ─► drop dead links

- Filtering by type raised Hit@5 from 53.5% to 68.0% on room-like queries, so
  a label that maps to a furniture type is searched only within that type; an
  empty answer means the catalog has nothing close (it has no rugs at all).
  Image-only search is used only for labels with no type. `filter_level` in
  the response says which was used. A user's price range is never relaxed.
- A width filter helped only while the width was exact (84.5%) and fell to
  ~24% (worse than no filter) with a 10% error, so width only nudges ranking.
- The user can switch on a colour and/or a material filter in the app. The
  item's colours/materials then become extra Pinecone metadata conditions
  (match_features.metadata_filter) next to the type and price ones, so only
  products with a matching catalog colour / material tag are searched. It is a
  hard filter: it can leave nothing, and then the answer is empty (the app says
  so) rather than quietly dropping the condition.
- Product photos are IKEA's own URLs and the cutout arrives in the request:
  nothing here reads or writes object storage.
"""

import asyncio
import time
from dataclasses import dataclass, field
from io import BytesIO
from typing import Any

import httpx
from fastapi import APIRouter, File, Form, HTTPException, UploadFile
from PIL import Image

from app.core.config import settings
from app.services.furniture_types import FURNITURE_TYPES, image_group_key, label_to_type
from match_features import metadata_filter, parse_item_colors, parse_item_materials

router = APIRouter(tags=["product-matching"])

# Candidates fetched from Pinecone per filter level. One product often has many
# rows (one per country/language/size), so this is several times top_k to
# leave enough distinct products after collapsing them.
_CANDIDATE_POOL = 60

# Width within ±20% of the target costs nothing; further off costs up to
# _SIZE_PENALTY_MAX of the ranking score (cosine scores are ~0.6–1.0).
_SIZE_TOLERANCE = 0.20
_SIZE_PENALTY_MAX = 0.10

# The app's Size filter: a product fits when every size it lists is within this
# share of the item's measured size.
_SIZE_FIT_TOLERANCE = 0.15
# Most candidates are the wrong size, so fetch many more when filtering by it.
_SIZED_CANDIDATE_POOL = 300

# The same IKEA product appears once per country. Show the English listing
# when there is one with (practically) the same score.
_PREFERRED_COUNTRIES = ("gb", "us")


# ── Filters ─────────────────────────────────────────────────────────────────

@dataclass
class FilterLevel:
    name: str
    filter: dict[str, Any] | None


def build_filter_ladder(
    furniture_type: str | None,
    min_price: float | None = None,
    max_price: float | None = None,
    in_stock_only: bool = False,
    extra_filter: dict[str, Any] | None = None,
) -> list[FilterLevel]:
    """Filters to try, strictest first. The price range is part of every
    level: it is the user's budget, not a hint. So is `extra_filter` (the
    colour / material the user switched on): those levels are never relaxed.

    A label with a furniture type is only ever searched within that type. An
    image-only search is a fallback for labels the catalog can't be filtered by
    ("decoration"): for a typed label it returned products of other types with
    high scores (a lamp matched drawer fronts at 0.86), which is worse than
    saying nothing was found."""
    price: dict[str, float] = {}
    if min_price is not None:
        price["$gte"] = float(min_price)
    if max_price is not None:
        price["$lte"] = float(max_price)
    base: dict[str, Any] = {"thb_price": price} if price else {}
    base.update(extra_filter or {})

    levels: list[FilterLevel] = []
    if furniture_type:
        typed = {**base, "furniture_type": {"$eq": furniture_type}}
        if in_stock_only:
            levels.append(FilterLevel("type+stock", {**typed, "in_stock": {"$eq": True}}))
        levels.append(FilterLevel("type", typed))
        return levels
    if in_stock_only:
        levels.append(FilterLevel("stock", {**base, "in_stock": {"$eq": True}}))
    levels.append(FilterLevel("image_only", base or None))
    return levels


# ── Ranking ─────────────────────────────────────────────────────────────────

def _as_float(value: Any) -> float | None:
    try:
        return float(value) if value not in (None, "") else None
    except (TypeError, ValueError):
        return None


def size_penalty(target_width_cm: float | None, product_width_cm: Any) -> float:
    width = _as_float(product_width_cm)
    if not target_width_cm or not width:
        return 0.0
    relative_error = abs(width - target_width_cm) / target_width_cm
    excess = max(relative_error - _SIZE_TOLERANCE, 0.0) / _SIZE_TOLERANCE
    return _SIZE_PENALTY_MAX * min(excess, 1.0)


def size_error(size_cm: tuple[float, float, float] | None, row: dict[str, Any]) -> float | None:
    """Largest relative difference between a product and the item's measured
    (width, depth, height). None when the product lists fewer than two sizes.

    The two floor sizes are compared as short and long side, because the scan
    and the catalog need not agree on which of them is the width."""
    if not size_cm:
        return None
    width, depth, height = size_cm
    listed = sorted(v for v in (_as_float(row.get("width_cm")), _as_float(row.get("depth_cm"))) if v)
    tall = _as_float(row.get("height_cm"))
    if len(listed) + bool(tall) < 2:
        return None
    errors = []
    if len(listed) == 2:
        errors += [abs(p - t) / t for p, t in zip(listed, sorted((width, depth)))]
    elif listed:
        errors.append(min(abs(listed[0] - t) / t for t in (width, depth)))
    if tall:
        errors.append(abs(tall - height) / height)
    return max(errors)


@dataclass
class Candidate:
    row: dict[str, Any]
    score: float  # cosine similarity of the images, what the threshold applies to
    rank_score: float = field(init=False)
    target_width_cm: float | None = None
    size_cm: tuple[float, float, float] | None = None
    size_error: float | None = field(init=False)
    fits_size: bool | None = field(init=False)  # None when size wasn't asked for

    def __post_init__(self) -> None:
        self.rank_score = self.score - size_penalty(self.target_width_cm, self.row.get("width_cm"))
        self.size_error = size_error(self.size_cm, self.row)
        self.fits_size = None if not self.size_cm else (
            self.size_error is not None and self.size_error <= _SIZE_FIT_TOLERANCE
        )


def collapse_products(
    matches: list[dict[str, Any]],
    rows: dict[str, dict[str, Any]],
    target_width_cm: float | None = None,
    size_cm: tuple[float, float, float] | None = None,
) -> list[Candidate]:
    """One candidate per product (image group), best ranking first.

    `matches` are Pinecone matches ({"id", "score"}); ids without a catalog
    row are skipped."""
    best: dict[str, Candidate] = {}
    for match in matches:
        row = rows.get(str(match["id"]))
        if row is None:
            continue
        candidate = Candidate(
            row=row, score=float(match["score"]), target_width_cm=target_width_cm, size_cm=size_cm
        )
        key = image_group_key(row.get("main_image"), row.get("sku"))
        current = best.get(key)
        if current is None or _better(candidate, current):
            best[key] = candidate
    return sorted(best.values(), key=lambda c: c.rank_score, reverse=True)


def apply_size_filter(candidates: list[Candidate]) -> list[Candidate]:
    """The candidates that fit; when none does, all of them, closest size first."""
    fitting = [c for c in candidates if c.fits_size]
    if fitting:
        return fitting
    return sorted(candidates, key=lambda c: (c.size_error is None, c.size_error or 0.0, -c.rank_score))


def _better(a: Candidate, b: Candidate) -> bool:
    # Sizes of one product can share a photo: keep the one that fits.
    if bool(a.fits_size) != bool(b.fits_size):
        return bool(a.fits_size)
    if round(a.score, 3) != round(b.score, 3):
        return a.score > b.score
    return _country_rank(a.row) < _country_rank(b.row)


def _country_rank(row: dict[str, Any]) -> int:
    country = (row.get("country_code") or "").lower()
    return _PREFERRED_COUNTRIES.index(country) if country in _PREFERRED_COUNTRIES else len(_PREFERRED_COUNTRIES)


def confidence_of(score: float) -> str:
    """How sure the picture match is: "high", "medium" or "low". Shown to the
    user instead of hiding the match, because scores of different furniture
    types are not on one scale."""
    if score >= settings.match_high_score:
        return "high"
    if score >= settings.match_medium_score:
        return "medium"
    return "low"


def material_label(row: dict[str, Any]) -> str | None:
    """Every material tag of a product, e.g. "Wood, Metal" for "Wood|Metal".
    Only the first tag used to be shown, so a product that passed the material
    filter on its Metal tag read as "Wood"."""
    tags: list[str] = []
    for part in str(row.get("material_tags") or row.get("material_tag") or "").split("|"):
        part = part.strip()
        if part and part.lower() not in {t.lower() for t in tags}:
            tags.append(part)
    return ", ".join(tags) or None


def to_product_match(candidate: Candidate, link_ok: bool | None) -> dict[str, Any]:
    """The JSON the app reads into its ProductMatch model."""
    row = candidate.row
    return {
        "id": str(row.get("unique_id")),
        "name": row.get("main_title") or "",
        "image_url": row.get("main_image") or None,
        "price": _as_float(row.get("thb_price")),
        "category": row.get("category") or "",
        "width_cm": _as_float(row.get("width_cm")),
        "depth_cm": _as_float(row.get("depth_cm")),
        "height_cm": _as_float(row.get("height_cm")),
        "color_name": row.get("measured_color") or row.get("color_extracted") or None,
        "material": material_label(row),
        "in_stock": bool(row.get("in_stock")),
        "url": row.get("url") or None,
        "country_code": row.get("country_code") or None,
        "fits_size": candidate.fits_size,
        "score": round(candidate.score, 4),
        "confidence": confidence_of(candidate.score),
        "link_ok": link_ok,
    }


# ── Reference-link check ────────────────────────────────────────────────────

_LINK_CACHE_TTL = 24 * 3600
_link_cache: dict[str, tuple[bool | None, float]] = {}


async def check_link(client: httpx.AsyncClient, url: str) -> bool | None:
    """True if the product page answers, False if it is gone (404/410), None
    when it can't be told (timeouts, or the shop refusing automated requests),
    in which case the product is still shown."""
    cached = _link_cache.get(url)
    if cached and time.monotonic() - cached[1] < _LINK_CACHE_TTL:
        return cached[0]
    try:
        response = await client.head(url, follow_redirects=True)
        if response.status_code in (404, 410):
            ok: bool | None = False
        elif response.status_code < 400:
            ok = True
        else:
            ok = None
    except httpx.HTTPError:
        ok = None
    _link_cache[url] = (ok, time.monotonic())
    return ok


async def pick_with_live_links(candidates: list[Candidate], top_k: int) -> list[dict[str, Any]]:
    """The first `top_k` candidates whose link isn't known to be dead, checking
    links a batch at a time so a dead one is replaced by the next candidate."""
    picked: list[dict[str, Any]] = []
    position = 0
    async with httpx.AsyncClient(timeout=4.0, headers={"User-Agent": "SmartDecorator/1.0"}) as client:
        while len(picked) < top_k and position < len(candidates):
            batch = candidates[position : position + (top_k - len(picked))]
            position += len(batch)
            results = await asyncio.gather(*(check_link(client, c.row.get("url") or "") for c in batch))
            for candidate, ok in zip(batch, results):
                if ok is not False:
                    picked.append(to_product_match(candidate, ok))
    return picked


# ── Matching ────────────────────────────────────────────────────────────────

@dataclass
class MatchResult:
    furniture_type: str | None
    filter_level: str
    candidates: list[Candidate]  # above the threshold, best first
    below_threshold: int


def _rerank_with_vlm(image: Image.Image, candidates: list[Candidate]) -> list[Candidate]:
    """Reorder the best candidates with the vision model; the rest keep their
    place behind them. Returns the list unchanged when the model isn't used."""
    from app.services import vlm_rerank

    if len(candidates) < 2 or not vlm_rerank.enabled():
        return candidates
    head, tail = candidates[: vlm_rerank.RERANK_POOL], candidates[vlm_rerank.RERANK_POOL :]
    by_id = {str(c.row["unique_id"]): c for c in head}
    order = vlm_rerank.rerank_ids(
        image, list(by_id), {item: c.row.get("main_image") for item, c in by_id.items()}
    )
    return [by_id[item] for item in order] + tail


def find_candidates(
    image: Image.Image,
    label: str,
    min_price: float | None = None,
    max_price: float | None = None,
    target_width_cm: float | None = None,
    in_stock_only: bool = False,
    top_k: int = 5,
    min_score: float | None = None,
    furniture_type: str | None = None,
    extra_filter: dict[str, Any] | None = None,
    size_cm: tuple[float, float, float] | None = None,
) -> MatchResult:
    """Blocking part of a match (CLIP, Pinecone, Supabase); run it in a thread."""
    # Imported here so the app starts (and other endpoints work) even before
    # the matching dependencies/keys are set up on a machine.
    from app.services.embedding import encode_image, pad_to_square
    from app.services.pinecone_client import query_similar
    from app.services.product_repo import fetch_products_by_ids

    threshold = settings.match_min_score if min_score is None else min_score
    # A type the user chose beats the one guessed from the label.
    furniture_type = furniture_type or label_to_type(label)
    vector = encode_image(pad_to_square(image))

    levels = build_filter_ladder(furniture_type, min_price, max_price, in_stock_only, extra_filter)
    result = MatchResult(furniture_type, levels[-1].name, [], 0)
    for level in levels:
        pool = _SIZED_CANDIDATE_POOL if size_cm else _CANDIDATE_POOL
        matches = query_similar(vector, top_k=pool, metadata_filter=level.filter, dedupe=False)
        rows = fetch_products_by_ids([str(m["id"]) for m in matches])
        collapsed = collapse_products(matches, rows, target_width_cm, size_cm)
        passing = [c for c in collapsed if c.score >= threshold]
        below = len(collapsed) - len(passing)
        if size_cm:
            passing = apply_size_filter(passing)
        # With no product of the right size the list is ordered by how close
        # the size is; the vision model must not undo that.
        if not size_cm or any(c.fits_size for c in passing):
            passing = _rerank_with_vlm(image, passing)
        result = MatchResult(furniture_type, level.name, passing, below)
        # Relax only when a level found nothing: two products of the right
        # type are better than five padded out with other types.
        if passing:
            break
    return result


@router.post("/match-products")
async def match_products(
    image: UploadFile = File(..., description="The item's cutout (PNG with transparency) or its crop."),
    label: str = Form(..., description="Segmentation label, e.g. 'armchair'."),
    min_price: float | None = Form(None, ge=0),
    max_price: float | None = Form(None, ge=0),
    target_width_cm: float | None = Form(None, gt=0),
    size_width_cm: float | None = Form(None, gt=0),
    size_depth_cm: float | None = Form(None, gt=0),
    size_height_cm: float | None = Form(None, gt=0, description="Send all three size_* fields when the Size filter is on."),
    in_stock_only: bool = Form(False),
    top_k: int = Form(5, ge=1, le=20),
    furniture_type: str | None = Form(None, description="A type the user picked; used instead of the one guessed from the label."),
    colors: str | None = Form(None, description="Send only when the Colour filter is on: JSON [{catalog_color, share}, ...] of the item; keeps products of those colours (and neighbouring ones)."),
    materials: str | None = Form(None, description="Send only when the Material filter is on: JSON [{name, confidence}, ...] of the item; keeps products with one of those materials."),
):
    if min_price is not None and max_price is not None and min_price > max_price:
        raise HTTPException(status_code=422, detail="min_price is greater than max_price.")
    if furniture_type is not None and furniture_type not in FURNITURE_TYPES:
        raise HTTPException(status_code=422, detail=f"Unknown furniture_type. Choose one of: {', '.join(FURNITURE_TYPES)}.")
    # A label the catalog can't be filtered by ("window", "pillows") is not
    # searched by picture alone: that returned unrelated products (a window
    # matched kitchen cabinets at 0.78). The app asks the user for a type.
    if furniture_type is None and label_to_type(label) is None:
        return {
            "label": label,
            "furniture_type": None,
            "filter_level": "no_type",
            "threshold": settings.match_min_score,
            "below_threshold": 0,
            "matches": [],
            "needs_type": True,
            "available_types": list(FURNITURE_TYPES),
        }
    try:
        picture = Image.open(BytesIO(await image.read()))
        picture.load()
    except Exception as exc:
        raise HTTPException(status_code=400, detail="Uploaded file is not a valid image.") from exc

    extra_filter = metadata_filter(
        parse_item_colors(colors) if colors is not None else None,
        parse_item_materials(materials) if materials is not None else None,
    )

    sizes = (size_width_cm, size_depth_cm, size_height_cm)
    size_cm = sizes if all(sizes) else None

    try:
        result = await asyncio.to_thread(
            find_candidates,
            picture,
            label,
            min_price=min_price,
            max_price=max_price,
            target_width_cm=target_width_cm,
            in_stock_only=in_stock_only,
            top_k=top_k,
            furniture_type=furniture_type,
            extra_filter=extra_filter or None,
            size_cm=size_cm,
        )
    except RuntimeError as exc:  # missing PINECONE_API_KEY / SUPABASE_* on this machine
        raise HTTPException(status_code=503, detail=str(exc)) from exc
    except ImportError as exc:  # sentence-transformers / pinecone not installed in this venv
        raise HTTPException(
            status_code=503,
            detail=(
                f"Product matching needs the Python package '{exc.name or exc}', which is not installed "
                "on the server. Run: pip install -r requirements.txt"
            ),
        ) from exc

    return {
        "label": label,
        "furniture_type": result.furniture_type,
        "filter_level": result.filter_level,
        "threshold": settings.match_min_score,
        "below_threshold": result.below_threshold,
        "matches": await pick_with_live_links(result.candidates, top_k),
        "needs_type": False,
        # Which of the user's filters were applied (they are never relaxed).
        "filters": [name for name, key in (("color", "measured_color"), ("material", "$or")) if key in extra_filter],
    }
