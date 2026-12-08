"""Backend seguro para WHATCANICOOK.

La clave de Groq se lee SOLO desde variables de entorno del servidor.
Nunca se envía al APK ni se guarda en el repositorio.

Endpoints:
    GET  /api/health
    POST /api/vision/ingredients
    GET  /api/recipes
    GET  /api/recipes/<id>
    POST /api/recipes/generate

El reconocimiento visual usa Groq cuando está configurado. La generación de
recetas del flujo normal de la app se resuelve localmente en Flutter con el
catálogo verificado; el endpoint /api/recipes/generate existe como servicio
backend separado y no debe exponer claves al cliente.
"""

import atexit
import threading
import base64
import hashlib
import json
import logging
import os
import re
import time
import unicodedata
import uuid
from typing import Any, Dict, List, Tuple

import requests
from dotenv import load_dotenv

import mealdb_images
from flask import Flask, jsonify, request
from flask_cors import CORS

BASE_DIR = os.path.dirname(os.path.abspath(__file__))
PROJECT_DIR = os.path.dirname(BASE_DIR)
load_dotenv(os.path.join(BASE_DIR, ".env"))
load_dotenv(os.path.join(PROJECT_DIR, ".env"))

GROQ_API_KEY = os.getenv("GROQ_API_KEY", "").strip()
GROQ_MODEL_FROM_ENV = os.getenv("GROQ_MODEL", "").strip()
GROQ_MODEL = GROQ_MODEL_FROM_ENV or "qwen/qwen3.8-27b"
GROQ_URL = "https://api.groq.com/openai/v1/chat/completions"
CORS_ORIGINS = os.getenv("CORS_ORIGINS", "*").strip()
MAX_IMAGE_BYTES = 12 * 1024 * 1024
ALLOWED_MIMES = {
    "image/jpeg",
    "image/jpg",
    "image/png",
    "image/webp",
    "image/heic",
    "image/heif",
}
# Cachés simples en memoria para evitar solicitudes repetidas.
_VISION_CACHE: Dict[str, Dict[str, Any]] = {}
_GENERATION_CACHE: Dict[str, Dict[str, Any]] = {}
_CACHE_MAX_ITEMS = 64
RECIPES_PATH = os.path.join(PROJECT_DIR, "assets", "data", "recipes.json")
INGREDIENT_CATALOG_PATH = os.path.join(PROJECT_DIR, "assets", "data", "ingredients.json")

SYSTEM_INSTRUCTION = (
    "Eres un asistente de cocina. Analiza la imagen y devuelve SOLO un objeto JSON v?lido. "
    "El objeto debe tener la forma: "
    '{"ingredients":[{"name":"texto en español","confidence":0.0,"quantity":"opcional","uncertain":false}]}. '
    "Incluye únicamente alimentos claramente visibles. No inventes alimentos. "
    "No confundas utensilios, envases, platos o decoración con ingredientes. "
    "Si un ingrediente no es claro, inclúyelo con uncertain=true y confidence baja. "
    "quantity debe ser una cantidad aproximada solo cuando sea razonable (ej. \"2 piezas\", \"1/2 taza\"); "
    "si no es razonable estimarla, usa null u omítela. "
    "No inventes fechas de caducidad, marcas ni valores nutricionales. "
    "No incluyas texto explicativo, bloques de código ni Markdown. confidence debe ser un número entre 0 y 1."
)

RANKING_SYSTEM_INSTRUCTION = (
    "Eres un seleccionador de recetas. Trabajas SOLO con un catálogo cerrado de recetas "
    "verificadas. NUNCA inventes recetas, nombres, tiempos ni ingredientes. "
    "Devuelve SOLO un objeto JSON válido con la forma: "
    '{"selected":["id1","id2"],"reasons":{"id1":"razón breve en español"}}. '
    "selected debe contener únicamente IDs que aparezcan en la lista proporcionada, "
    "sin duplicados, ordenados de mejor a peor. No incluyas Markdown ni texto explicativo."
)

app = Flask(__name__)
if CORS_ORIGINS == "*":
    CORS(app)
else:
    CORS(app, origins=[origin.strip() for origin in CORS_ORIGINS.split(",")])

logger = logging.getLogger("whatcanicook")
if not logger.handlers:
    logging.basicConfig(
        level=os.getenv("LOG_LEVEL", "INFO").upper(),
        format="%(asctime)s %(levelname)s %(message)s",
    )


def _load_recipes() -> List[Dict[str, Any]]:
    try:
        with open(RECIPES_PATH, "r", encoding="utf-8") as handle:
            data = json.load(handle)
    except (OSError, json.JSONDecodeError):
        return []
    recipes = data.get("recipes", [])
    return [item for item in recipes if isinstance(item, dict)]


def _load_ingredient_catalog() -> List[Dict[str, Any]]:
    try:
        with open(INGREDIENT_CATALOG_PATH, "r", encoding="utf-8") as handle:
            data = json.load(handle)
    except (OSError, json.JSONDecodeError):
        return []
    items = data.get("ingredients", [])
    return [item for item in items if isinstance(item, dict)]


RECIPES = _load_recipes()
RECIPE_BY_ID = {str(item.get("id", "")): item for item in RECIPES}
INGREDIENT_CATALOG = _load_ingredient_catalog()


def _build_ingredient_index() -> List[Dict[str, Any]]:
    index: List[Dict[str, Any]] = []
    for item in INGREDIENT_CATALOG:
        key = str(item.get("key", "")).strip()
        if not key:
            continue
        names = [str(item.get("name", "")).strip(), key]
        names.extend(str(a).strip() for a in item.get("aliases", []) if str(a).strip())
        norm_names = []
        token_sets = []
        seen = set()
        for n in names:
            nn = _normalize(n)
            if not nn or nn in seen:
                continue
            seen.add(nn)
            norm_names.append(nn)
            token_sets.append(_tokens(n))
        index.append(
            {
                "key": key,
                "name": str(item.get("name", "")).strip() or key,
                "category": str(item.get("category", "")).strip() or "otros",
                "norm_names": norm_names,
                "token_sets": token_sets,
            }
        )
    # Also index keys seen in recipes but missing from catalog
    seen_keys = {e["key"] for e in index}
    for recipe in RECIPES:
        for ing in recipe.get("ingredients", []):
            if not isinstance(ing, dict):
                continue
            key = str(ing.get("key", "")).strip()
            if not key or key in seen_keys:
                continue
            seen_keys.add(key)
            nn = _normalize(key)
            index.append(
                {
                    "key": key,
                    "name": key.replace("_", " ").strip().capitalize(),
                    "category": "otros",
                    "norm_names": [nn] if nn else [],
                    "token_sets": [_tokens(key)] if nn else [],
                }
            )
    return index


INGREDIENT_INDEX: List[Dict[str, Any]] = []


def _resolve_ingredient_key(name: str) -> Dict[str, Any] | None:
    _ensure_ingredient_index()
    nn = _normalize(name)
    if not nn:
        return None
    nt = _tokens(name)
    best = None
    best_score = 0
    for entry in INGREDIENT_INDEX:
        score = 0
        for en in entry["norm_names"]:
            if en == nn:
                score = max(score, 100)
            elif en in nn or nn in en:
                score = max(score, 80)
        if score < 100 and nt:
            for ts in entry["token_sets"]:
                if not ts:
                    continue
                overlap = len(nt & ts)
                if overlap == 0:
                    continue
                ratio = overlap / max(len(nt), len(ts))
                if overlap >= 2 or ratio >= 0.5:
                    score = max(score, int(60 + ratio * 30))
        if score > best_score:
            best_score = score
            best = entry
    if best and best_score >= 60:
        return {"key": best["key"], "category": best["category"], "matchScore": best_score}
    return None


def _error(message: str, status: int = 400, **extra: Any):
    payload: Dict[str, Any] = {"error": message}
    payload.update(extra)
    return jsonify(payload), status


def _gemini_in_cooldown() -> bool:
    return time.time() < _GEMINI_COOLDOWN_UNTIL


def _set_gemini_cooldown(response: Any = None) -> None:
    global _GEMINI_COOLDOWN_UNTIL
    seconds = GEMINI_COOLDOWN_SECONDS
    if response is not None:
        retry_after = str(getattr(response, "headers", {}).get("Retry-After", "")).strip()
        if retry_after.isdigit():
            seconds = max(1, min(int(retry_after), 300))
    _GEMINI_COOLDOWN_UNTIL = max(_GEMINI_COOLDOWN_UNTIL, time.time() + seconds)


def _cache_get(cache: Dict[str, Dict[str, Any]], key: str) -> Any:
    entry = cache.get(key)
    if not entry:
        return None
    if entry.get("expires", 0) < time.time():
        cache.pop(key, None)
        return None
    return entry.get("value")


def _cache_set(cache: Dict[str, Dict[str, Any]], key: str, value: Any, ttl: int = 300) -> None:
    if len(cache) >= _CACHE_MAX_ITEMS:
        oldest_key = min(cache, key=lambda k: cache[k].get("expires", 0))
        cache.pop(oldest_key, None)
    cache[key] = {"value": value, "expires": time.time() + ttl}


def _extract_json(text: str) -> Dict[str, Any]:
    cleaned = str(text or "").strip()
    cleaned = re.sub(r"^```(?:json)?\s*", "", cleaned, flags=re.IGNORECASE)
    cleaned = re.sub(r"\s*```$", "", cleaned)
    # Intento directo
    try:
        parsed = json.loads(cleaned)
        if isinstance(parsed, dict):
            return parsed
    except json.JSONDecodeError:
        pass
    # Buscar primer objeto JSON en texto con ruido
    start = cleaned.find("{")
    while start != -1:
        depth = 0
        in_str = False
        esc = False
        for i in range(start, len(cleaned)):
            ch = cleaned[i]
            if in_str:
                if esc:
                    esc = False
                elif ch == "\\":
                    esc = True
                elif ch == '"':
                    in_str = False
            else:
                if ch == '"':
                    in_str = True
                elif ch == "{":
                    depth += 1
                elif ch == "}":
                    depth -= 1
                    if depth == 0:
                        candidate = cleaned[start : i + 1]
                        try:
                            parsed = json.loads(candidate)
                            if isinstance(parsed, dict):
                                return parsed
                        except json.JSONDecodeError:
                            break
        start = cleaned.find("{", start + 1)
    raise ValueError("La respuesta de IA no es un objeto JSON.")


def _normalize(value: Any) -> str:
    text = unicodedata.normalize("NFKD", str(value or ""))
    text = "".join(char for char in text if not unicodedata.combining(char))
    text = text.lower().replace("_", " ")
    return re.sub(r"[^a-z0-9]+", " ", text).strip()


def _tokens(value: Any) -> set:
    return {token for token in _normalize(value).split() if len(token) > 2}


def _ensure_ingredient_index() -> None:
    if not INGREDIENT_INDEX:
        INGREDIENT_INDEX.extend(_build_ingredient_index())


def _total_minutes(recipe: Dict[str, Any]) -> int:
    prep = recipe.get("prepMinutes") or 0
    cook = recipe.get("cookMinutes") or 0
    return int(prep) + int(cook) if isinstance(prep, int) and isinstance(cook, int) else 9999


def _matches_filter(recipe: Dict[str, Any], filters: List[str]) -> bool:
    if not filters:
        return True
    tags = {str(tag) for tag in recipe.get("tags", [])}
    wanted = {_normalize(item).replace(" ", "_") for item in filters}
    if tags & wanted:
        return True
    if "rapida" in wanted and _total_minutes(recipe) <= 20:
        return True
    return False


def _ingredient_tokens(raw_ingredients: Any) -> Tuple[set, List[str]]:
    """Convierte la entrada Flutter en tokens y nombres limpios."""
    tokens: set = set()
    names: List[str] = []

    if not isinstance(raw_ingredients, list):
        return tokens, names

    for item in raw_ingredients:
        if isinstance(item, str):
            name = item.strip()
            key = ""
        elif isinstance(item, dict):
            name = str(item.get("name", "")).strip()
            key = str(item.get("key", "")).strip()
        else:
            continue

        if not name and not key:
            continue
        if len(name) > 80 or len(key) > 80:
            continue
        if name:
            names.append(name)
        if key:
            tokens.add(_normalize(key))
            tokens.update(_tokens(key))
        if name:
            tokens.add(_normalize(name))
            tokens.update(_tokens(name))

    # Deduplica nombres conservando el orden.
    unique_names: List[str] = []
    seen = set()
    for name in names:
        marker = _normalize(name)
        if marker and marker not in seen:
            seen.add(marker)
            unique_names.append(name)
    return tokens, unique_names


def _score_recipe(recipe: Dict[str, Any], available_tokens: set) -> Tuple[int, int, int]:
    keys = {
        str(item.get("key", ""))
        for item in recipe.get("ingredients", [])
        if isinstance(item, dict) and item.get("key")
    }
    matched = 0
    for key in keys:
        normalized = _normalize(key)
        if normalized in available_tokens or (_tokens(key) & available_tokens):
            matched += 1
    missing = len(keys) - matched
    return matched, missing, _total_minutes(recipe)


def _rank_local(candidates: List[Dict[str, Any]], available_tokens: set) -> List[str]:
    scored = []
    for recipe in candidates:
        matched, missing, minutes = _score_recipe(recipe, available_tokens)
        scored.append((-matched, missing, minutes, str(recipe.get("id", ""))))
    scored.sort()
    return [item[3] for item in scored if item[3]]


def _recipe_summaries(recipes: List[Dict[str, Any]], limit: int) -> List[Dict[str, Any]]:
    summaries = []
    for recipe in recipes[:limit]:
        summaries.append(
            {
                "id": recipe.get("id", ""),
                "title": recipe.get("title", ""),
                "description": recipe.get("description", ""),
                "tags": recipe.get("tags", []),
                "minutes": _total_minutes(recipe),
                "ingredients": [
                    str(item.get("key", ""))
                    for item in recipe.get("ingredients", [])
                    if isinstance(item, dict) and item.get("key")
                ],
            }
        )
    return summaries



@app.get("/api/health")
def health():
    return jsonify(
        {
            "status": "ok",
            "app": "whatcanicook",
            "service": "whatcanicook-backend",
            "integration": "ready" if GROQ_API_KEY else "api_key_missing",
            "aiConfigured": bool(GROQ_API_KEY),
            "aiProvider": "groq",
            "model": GROQ_MODEL,
            "modelSource": "env" if GROQ_MODEL_FROM_ENV else "default",
            "groqConfigured": bool(GROQ_API_KEY),
            "groqModel": GROQ_MODEL if GROQ_API_KEY else None,
            "groqIntegration": "ready" if GROQ_API_KEY else "api_key_missing",
            "recipesAvailable": len(RECIPES),
            "visionEndpoint": "/api/vision/ingredients",
            "recipesEndpoint": "/api/recipes",
            "generateEndpoint": "/api/recipes/generate",
        }
    )


def _normalize_vision_items(items: Any) -> List[Dict[str, Any]]:
    clean_items: List[Dict[str, Any]] = []
    if not isinstance(items, list):
        return clean_items
    for item in items[:25]:
        if not isinstance(item, dict):
            continue
        name = str(item.get("name", "")).strip()
        if not name:
            continue
        confidence = item.get("confidence", 0.5)
        try:
            confidence = max(0.0, min(1.0, float(confidence)))
        except (TypeError, ValueError):
            confidence = 0.5
        uncertain = bool(item.get("uncertain", False)) or confidence < 0.55
        qty = item.get("quantity")
        quantity = None
        if isinstance(qty, str):
            q = qty.strip()
            if q and q.lower() not in {"null", "none", "desconocida", "n/a"}:
                quantity = q[:60]
        elif isinstance(qty, (int, float)) and qty > 0:
            quantity = str(qty)
        resolved = _resolve_ingredient_key(name)
        key = resolved["key"] if resolved else None
        category = resolved["category"] if resolved else None
        if not resolved:
            uncertain = True
        clean_items.append({"name": name[:80], "confidence": confidence, "uncertain": uncertain, "key": key, "category": category, "quantity": quantity})
    return clean_items


def _safe_upstream_error_detail(resp: requests.Response) -> Dict[str, str]:
    """Extrae campos seguros del error de Groq sin exponer secretos."""
    detail: Dict[str, str] = {}
    try:
        body = resp.json()
    except Exception:
        body = None
    err = body.get("error") if isinstance(body, dict) else None
    if isinstance(err, dict):
        code = err.get("code")
        etype = err.get("type")
        msg = err.get("message")
        if isinstance(code, str) and code.strip():
            detail["code"] = code.strip()[:120]
        if isinstance(etype, str) and etype.strip():
            detail["type"] = etype.strip()[:120]
        if isinstance(msg, str) and msg.strip():
            # Mensaje seguro para diagnóstico; no incluir secretos.
            detail["message"] = msg.strip()[:300]
    elif isinstance(err, str) and err.strip():
        detail["message"] = err.strip()[:300]
    if not detail and isinstance(body, dict):
        # Algunos proveedores devuelven {message:...}
        msg = body.get("message")
        if isinstance(msg, str) and msg.strip():
            detail["message"] = msg.strip()[:300]
    return detail


def _classify_groq_error(resp: requests.Response, *, context: str) -> Dict[str, Any]:
    upstream = resp.status_code
    detail = _safe_upstream_error_detail(resp)
    code = str(detail.get("code", "")).lower()
    etype = str(detail.get("type", "")).lower()
    msg = str(detail.get("message", "")).lower()
    combined = " ".join([code, etype, msg])

    def _base(error_type: str, status: int, error: str) -> Dict[str, Any]:
        out: Dict[str, Any] = {
            "ok": False,
            "status": status,
            "error_type": error_type,
            "upstream_status": upstream,
            "error": error,
        }
        if detail.get("code"):
            out["upstream_error_code"] = detail["code"]
        if detail.get("type"):
            out["upstream_error_type"] = detail["type"]
        if detail.get("message"):
            out["upstream_error_message"] = detail["message"]
        return out

    if upstream == 429:
        quota_signals = [
            "insufficient_quota",
            "insufficient quota",
            "quota exceeded",
            "exceeded your current quota",
            "you exceeded your current quota",
            "billing",
            "plan and billing",
            "check your plan",
        ]
        if any(s in combined for s in quota_signals) or code == "insufficient_quota":
            return _base(
                "insufficient_quota",
                503,
                "La cuota del servicio de IA está agotada o no disponible. Espera el restablecimiento de la cuota o revisa el plan de Groq en el servidor.",
            )
        return _base(
            "rate_limit",
            503,
            "El servicio de IA alcanzó un límite temporal de solicitudes. Espera un momento antes de volver a intentar.",
        )

    if upstream in (401, 403):
        if any(s in combined for s in ["invalid_api_key", "invalid api key", "authentication", "unauthorized"]):
            return _base(
                "auth",
                503,
                "Error de autenticación con el servicio de IA. Verifica GROQ_API_KEY en el servidor.",
            )
        return _base(
            "auth",
            503,
            "Error de autenticación o permisos con el servicio de IA. Verifica la configuración del servidor.",
        )

    if upstream == 404:
        return _base(
            "model_not_found",
            503,
            "El modelo de IA configurado no está disponible. Verifica GROQ_MODEL en el servidor.",
        )

    if upstream >= 500:
        return _base(
            "unavailable",
            503,
            "El servicio de IA está temporalmente no disponible. Intenta más tarde.",
        )

    if context == "vision":
        return _base(
            "upstream_error",
            502,
            "El servicio de IA no pudo procesar la imagen en este momento.",
        )
    return _base(
        "upstream_error",
        502,
        "El servicio de IA no pudo completar la solicitud en este momento.",
    )


def _call_groq_vision(raw: bytes, mime: str) -> Dict[str, Any]:
    if not GROQ_API_KEY:
        return {"ok": False, "status": 503, "error_type": "groq_not_configured", "error": "El análisis de fotos no está configurado en el servidor. Configura GROQ_API_KEY en backend/.env."}
    data_url = f"data:{mime};base64,{base64.b64encode(raw).decode('ascii')}"
    payload = {
        "model": GROQ_MODEL,
        "temperature": 0.1,
        "max_tokens": 1200,
        "response_format": {"type": "json_object"},
        "messages": [
            {"role": "system", "content": "Eres un asistente de cocina. Analiza la imagen y devuelve SOLO un objeto JSON válido. El objeto debe tener la forma: {\"ingredients\":[{\"name\":\"texto en español\",\"confidence\":0.0,\"quantity\":\"opcional\",\"uncertain\":false}]}. Incluye únicamente alimentos claramente visibles. No inventes alimentos. Si un alimento no es claro, inclúyelo con uncertain=true y confidence baja. quantity debe ser aproximada solo cuando sea razonable; si no, usa null u omítela. No incluyas texto explicativo ni Markdown."},
            {"role": "user", "content": [
                {"type": "text", "text": "Identifica los alimentos visibles en esta imagen (puede ser un refrigerador o ingredientes). Si no hay alimentos reconocibles, devuelve ingredients vacío."},
                {"type": "image_url", "image_url": {"url": data_url}},
            ]},
        ],
    }
    try:
        resp = requests.post(GROQ_URL, headers={"Authorization": f"Bearer {GROQ_API_KEY}", "Content-Type": "application/json"}, json=payload, timeout=45)
    except requests.Timeout:
        return {"ok": False, "status": 504, "error_type": "timeout", "error": "El servicio de IA tardó demasiado en responder. Intenta de nuevo."}
    except requests.RequestException:
        return {"ok": False, "status": 503, "error_type": "connection", "error": "No se pudo conectar con el servicio de IA. Verifica la conexión del servidor."}
    if resp.status_code != 200:
        return _classify_groq_error(resp, context="vision")
    try:
        body = resp.json()
        content = body["choices"][0]["message"]["content"]
        parsed = _extract_json(content)
        items = _normalize_vision_items(parsed.get("ingredients", []))
    except Exception:
        return {"ok": False, "status": 502, "error_type": "invalid_response", "error": "La respuesta del servicio de IA no tuvo el formato esperado."}
    warning = "La IA puede equivocarse. Revisa, edita y confirma los ingredientes antes de continuar."
    if not items:
        warning = "No se reconocieron alimentos con suficiente claridad en la foto. Prueba con otra imagen o agrega ingredientes manualmente."
    return {"ok": True, "model": GROQ_MODEL, "ingredients": items, "warning": warning, "provider": "groq"}

@app.post("/api/vision/ingredients")
def analyze_ingredients():
    if not GROQ_API_KEY:
        return _error(
            "El análisis de fotos no está configurado en el servidor. Configura GROQ_API_KEY en backend/.env. Mientras tanto, puedes agregar ingredientes manualmente.",
            503,
            error_type="api_key_missing",
        )

    upload = request.files.get("image")
    if upload is None:
        return _error("Falta la imagen en el campo 'image'.", 400, error_type="missing_image")

    declared_mime = (upload.mimetype or "").lower().split(";")[0].strip()
    head = upload.stream.read(12)
    upload.stream.seek(0)

    detected_mime = ""
    if head.startswith(b"\xff\xd8\xff"):
        detected_mime = "image/jpeg"
    elif head.startswith(b"\x89PNG\r\n\x1a\n"):
        detected_mime = "image/png"
    elif head[:4] == b"RIFF" and head[8:12] == b"WEBP":
        detected_mime = "image/webp"
    elif len(head) >= 12 and head[4:8] == b"ftyp" and head[8:12] in {
        b"heic", b"heix", b"hevc", b"hevx", b"mif1", b"msf1",
    }:
        detected_mime = "image/heic"

    mime = detected_mime or declared_mime
    if mime == "image/jpg":
        mime = "image/jpeg"
    if mime not in ALLOWED_MIMES:
        return _error(
            "Formato de imagen no compatible. Usa JPEG, PNG, WebP o HEIC.",
            400,
            error_type="unsupported_format",
        )

    raw = upload.read()
    if not raw:
        return _error("La imagen está vacía o no se pudo leer.", 400, error_type="invalid_image")
    if len(raw) > MAX_IMAGE_BYTES:
        return _error(
            "La imagen supera el límite de 12 MB. Elige una imagen más ligera.",
            413,
            error_type="image_too_large",
        )

    cache_key = hashlib.sha256(raw).hexdigest()
    cached = _cache_get(_VISION_CACHE, cache_key)
    if cached:
        return jsonify(cached)

    groq = _call_groq_vision(raw, mime)
    if groq.get("ok"):
        _cache_set(_VISION_CACHE, cache_key, groq, ttl=600)
        return jsonify(groq)

    status = int(groq.get("status", 503) or 503)
    err_type = str(groq.get("error_type", "upstream_error"))
    logger.info(
        "event=vision_error provider=groq error_type=%s status=%s upstream_status=%s upstream_error_code=%s upstream_error_type=%s",
        err_type,
        status,
        groq.get("upstream_status"),
        groq.get("upstream_error_code", ""),
        groq.get("upstream_error_type", ""),
    )
    return _error(
        groq.get("error", "No se pudo analizar la foto en este momento. Intenta de nuevo o agrega ingredientes manualmente."),
        status,
        error_type=err_type,
        upstream_status=groq.get("upstream_status"),
        upstream_error_code=groq.get("upstream_error_code"),
        upstream_error_type=groq.get("upstream_error_type"),
        upstream_error_message=groq.get("upstream_error_message"),
    )

@app.get("/api/recipes")
def list_recipes():
    query = _normalize(request.args.get("q", ""))
    category = _normalize(request.args.get("category", "")).replace(" ", "_")
    try:
        limit = int(request.args.get("limit", str(len(RECIPES))))
    except (TypeError, ValueError):
        return _error("El parámetro 'limit' debe ser un número entero.")
    limit = max(1, min(limit, 100))

    filtered = []
    for recipe in RECIPES:
        if category and category not in {str(tag) for tag in recipe.get("tags", [])}:
            continue
        if query:
            haystack = " ".join(
                [
                    str(recipe.get("title", "")),
                    str(recipe.get("description", "")),
                    " ".join(str(tag) for tag in recipe.get("tags", [])),
                    " ".join(
                        str(item.get("key", ""))
                        for item in recipe.get("ingredients", [])
                        if isinstance(item, dict)
                    ),
                ]
            )
            if query not in _normalize(haystack):
                continue
        filtered.append(recipe)

    return jsonify(
        {
            "count": len(filtered[:limit]),
            "total": len(RECIPES),
            "recipes": filtered[:limit],
        }
    )


@app.get("/api/recipes/<recipe_id>")
def get_recipe(recipe_id: str):
    recipe = RECIPE_BY_ID.get(recipe_id)
    if recipe is None:
        return _error("No existe una receta verificada con ese ID.", 404)
    return jsonify(recipe)


def _safe_int(value: Any, default: int = 0) -> int:
    try:
        return int(value)
    except (TypeError, ValueError):
        return default


def _normalize_generated_recipe(raw: Any, idx: int) -> Dict[str, Any] | None:
    if not isinstance(raw, dict):
        return None
    title = str(raw.get("title") or raw.get("name") or "").strip()[:120]
    if not title:
        return None
    rid = str(raw.get("id") or "").strip() or f"ai-{uuid.uuid4().hex[:10]}-{idx+1}"
    description = str(raw.get("description") or "").strip()[:400]
    source_name = str(raw.get("sourceName") or "Generada por IA (Groq)").strip()[:120]
    source_url = str(raw.get("sourceUrl") or "").strip()
    original_source = str(raw.get("originalSource") or source_name).strip()[:200]

    prep = raw.get("prepMinutes")
    cook = raw.get("cookMinutes")
    prep_minutes = max(0, min(600, _safe_int(prep, 0))) if prep is not None else None
    cook_minutes = max(0, min(600, _safe_int(cook, 0))) if cook is not None else None
    if prep_minutes == 0 and prep is None:
        prep_minutes = None
    if cook_minutes == 0 and cook is None:
        cook_minutes = None

    difficulty = str(raw.get("difficulty") or "Media").strip()[:40] or "Media"
    servings = max(1, min(20, _safe_int(raw.get("servings"), 2)))

    tags_raw = raw.get("tags") if isinstance(raw.get("tags"), list) else []
    tags = []
    for t in tags_raw[:12]:
        ts = str(t).strip().lower().replace(" ", "_")
        if ts:
            tags.append(ts[:40])
    if "generada_ia" not in tags:
        tags.append("generada_ia")

    ingredients_raw = raw.get("ingredients") if isinstance(raw.get("ingredients"), list) else []
    ingredients = []
    for ing in ingredients_raw[:30]:
        if isinstance(ing, dict):
            key = str(ing.get("key") or ing.get("name") or ing.get("ingredient") or "").strip().lower()[:80]
            qty = str(ing.get("quantityText") or ing.get("quantity") or ing.get("amount") or "").strip()[:120]
            name = str(ing.get("name") or key or "").strip()[:80]
        else:
            name = str(ing).strip()[:80]
            key = name.lower()
            qty = ""
        if not name and not key:
            continue
        if not key:
            key = _normalize(name).replace(" ", "_")[:80]
        ingredients.append({"key": key, "quantityText": qty or name})

    steps_raw = raw.get("steps") if isinstance(raw.get("steps"), list) else []
    steps = [str(s).strip()[:500] for s in steps_raw if str(s).strip()][:20]
    if not steps:
        return None

    nutrition_raw = raw.get("nutrition") if isinstance(raw.get("nutrition"), dict) else {}
    nutrition = {}
    for k in ["calories", "proteinG", "carbsG", "fatG"]:
        v = nutrition_raw.get(k)
        if isinstance(v, (int, float)) and v >= 0:
            nutrition[k] = int(round(v))

    return {
        "id": rid[:80],
        "title": title,
        "originalTitle": str(raw.get("originalTitle") or title).strip()[:120],
        "description": description or f"Receta personalizada generada con tus ingredientes.",
        "sourceName": source_name,
        "sourceUrl": source_url,
        "originalSource": original_source,
        "prepMinutes": prep_minutes,
        "cookMinutes": cook_minutes,
        "difficulty": difficulty,
        "difficultyIsEstimated": bool(raw.get("difficultyIsEstimated", True)),
        "servings": servings,
        "tags": tags,
        "ingredients": ingredients,
        "steps": steps,
        "nutrition": nutrition,
        "imageUrl": raw.get("imageUrl") if isinstance(raw.get("imageUrl"), str) else None,
        "verified": False,
        "aiGenerated": True,
        "provider": "groq",
    }


def _call_groq_generate(names: List[str], count: int, category: str, filters: List[str]) -> Dict[str, Any]:
    if not GROQ_API_KEY:
        return {"ok": False, "status": 503, "error_type": "api_key_missing",
                "error": "La generación de recetas con IA no está configurada en el servidor. Configura GROQ_API_KEY en backend/.env."}
    prompt = {
        "ingredients": names[:30],
        "count": count,
        "category": category or None,
        "preferences": filters[:20],
    }
    payload = {
        "model": GROQ_MODEL,
        "temperature": 0.4,
        "max_tokens": 3000,
        "response_format": {"type": "json_object"},
        "messages": [
            {
                "role": "system",
                "content": (
                    "Eres un chef asistente. Genera recetas personalizadas usando principalmente los ingredientes proporcionados por el usuario. "
                    "No inventes que el usuario tiene ingredientes que no proporcionó; si necesitas extras, inclúyelos claramente en ingredients con quantityText y menciónalo en description/steps. "
                    "Devuelve SOLO JSON válido con forma: {\"recipes\":[{\"id\":\"string\",\"title\":\"string\",\"description\":\"string\",\"sourceName\":\"Generada por IA (Groq)\",\"sourceUrl\":\"\",\"originalSource\":\"Generada por IA (Groq)\",\"prepMinutes\":0,\"cookMinutes\":0,\"difficulty\":\"Fácil|Media|Difícil\",\"difficultyIsEstimated\":true,\"servings\":2,\"tags\":[\"...\"],\"ingredients\":[{\"key\":\"nombre\",\"quantityText\":\"cantidad aproximada\"}],\"steps\":[\"...\"],\"nutrition\":{\"calories\":0,\"proteinG\":0,\"carbsG\":0,\"fatG\":0},\"imageUrl\":null,\"verified\":false}]}. "
                    "Incluye cantidades aproximadas, pasos claros y ordenados, tiempos de preparación/cocción y porciones. "
                    "Responde en español. No incluyas markdown ni texto fuera del JSON."
                ),
            },
            {
                "role": "user",
                "content": "Genera recetas personalizadas con esta solicitud JSON: " + json.dumps(prompt, ensure_ascii=False),
            },
        ],
    }
    try:
        resp = requests.post(GROQ_URL, headers={"Authorization": f"Bearer {GROQ_API_KEY}", "Content-Type": "application/json"}, json=payload, timeout=60)
    except requests.Timeout:
        return {"ok": False, "status": 504, "error_type": "timeout", "error": "El servicio de IA tardó demasiado en generar recetas. Intenta de nuevo."}
    except requests.RequestException:
        return {"ok": False, "status": 503, "error_type": "connection", "error": "No se pudo conectar con el servicio de IA para generar recetas."}
    if resp.status_code != 200:
        return _classify_groq_error(resp, context="generate")
    try:
        body = resp.json()
        content = body["choices"][0]["message"]["content"]
        parsed = _extract_json(content)
        raw_recipes = parsed.get("recipes")
        if not isinstance(raw_recipes, list):
            raise ValueError("recipes missing")
        recipes = []
        for i, item in enumerate(raw_recipes[:count]):
            nr = _normalize_generated_recipe(item, i)
            if nr:
                recipes.append(nr)
    except Exception:
        return {"ok": False, "status": 502, "error_type": "invalid_response", "error": "La respuesta del servicio de IA no tuvo el formato esperado."}
    if not recipes:
        return {"ok": False, "status": 502, "error_type": "invalid_response", "error": "La IA no generó recetas válidas. Intenta de nuevo."}
    return {"ok": True, "model": GROQ_MODEL, "recipes": recipes, "provider": "groq"}


@app.post("/api/recipes/generate")
def generate_recipes():
    request_id = uuid.uuid4().hex[:12]
    started = time.perf_counter()
    body = request.get_json(silent=True)
    if not isinstance(body, dict):
        logger.info("event=generate request_id=%s status=400 error_type=invalid_payload", request_id)
        return _error("Se espera un objeto JSON.")

    raw_ingredients = body.get("ingredients", [])
    if not isinstance(raw_ingredients, list):
        logger.info("event=generate request_id=%s status=400 error_type=invalid_ingredients", request_id)
        return _error("'ingredients' debe ser una lista.")
    if len(raw_ingredients) > 50:
        logger.info("event=generate request_id=%s status=413 error_type=too_many_ingredients", request_id)
        return _error("Máximo 50 ingredientes por solicitud.", 413)

    try:
        count = int(body.get("count", 5))
    except (TypeError, ValueError):
        logger.info("event=generate request_id=%s status=400 error_type=invalid_count", request_id)
        return _error("'count' debe ser un número entero.")
    count = max(1, min(count, 10))

    raw_filters = body.get("filters", [])
    if not isinstance(raw_filters, list):
        logger.info("event=generate request_id=%s status=400 error_type=invalid_filters", request_id)
        return _error("'filters' debe ser una lista.")
    filters = [str(item).strip() for item in raw_filters if str(item).strip()][:20]

    raw_category = body.get("category")
    category = ""
    if raw_category is not None:
        if not isinstance(raw_category, str):
            return _error("'category' debe ser texto.")
        category = _normalize(raw_category).replace(" ", "_")

    tokens, names = _ingredient_tokens(raw_ingredients)
    if not names:
        logger.info("event=generate request_id=%s status=400 error_type=missing_ingredients", request_id)
        return _error("Debes proporcionar al menos un ingrediente para generar recetas.")

    cache_key = json.dumps({
        "provider": "groq",
        "ingredients": sorted({_normalize(n) for n in names if _normalize(n)}),
        "category": _normalize(category),
        "filters": sorted({_normalize(f) for f in filters if _normalize(f)}),
        "count": count,
    }, ensure_ascii=False, sort_keys=True)
    cached = _cache_get(_GENERATION_CACHE, cache_key)
    if cached:
        return jsonify(cached)

    groq = _call_groq_generate(names, count, category, filters)
    duration_ms = int((time.perf_counter() - started) * 1000)
    if not groq.get("ok"):
        logger.info(
            "event=generate request_id=%s status=%s provider=groq error_type=%s upstream_status=%s upstream_error_code=%s upstream_error_type=%s duration_ms=%s",
            request_id,
            groq.get("status"),
            groq.get("error_type"),
            groq.get("upstream_status"),
            groq.get("upstream_error_code", ""),
            groq.get("upstream_error_type", ""),
            duration_ms,
        )
        return _error(
            groq.get("error", "No se pudieron generar recetas en este momento."),
            int(groq.get("status", 503) or 503),
            error_type=groq.get("error_type", "upstream_error"),
            upstream_status=groq.get("upstream_status"),
            upstream_error_code=groq.get("upstream_error_code"),
            upstream_error_type=groq.get("upstream_error_type"),
            upstream_error_message=groq.get("upstream_error_message"),
        )

    recipes = groq.get("recipes", [])
    try:
        recipes = mealdb_images.enrich_recipes_with_images(recipes)
    except Exception as exc:
        logger.info("event=generate_image_enrich_failed request_id=%s error=%s", request_id, exc.__class__.__name__)
    result_payload = {
        "mode": "groq",
        "model": groq.get("model", GROQ_MODEL),
        "selected": [r.get("id") for r in recipes if r.get("id")],
        "recipes": recipes,
        "reasons": {},
        "filledLocally": [],
        "totalCandidates": len(recipes),
        "verifiedOnly": False,
        "warning": "Recetas generadas por IA. Revisa ingredientes, cantidades y pasos antes de cocinar.",
        "geminiErrorCode": None,
        "geminiErrorType": None,
        "geminiMessageSafe": None,
        "provider": "groq",
    }
    _cache_set(_GENERATION_CACHE, cache_key, result_payload, ttl=600)
    logger.info("event=generate request_id=%s status=200 provider=groq duration_ms=%s selected=%s cached=True",
                request_id, duration_ms, len(recipes))
    return jsonify(result_payload)


_MDNS_ZC = None
_MDNS_INFO = None
_MDNS_PORT = None
_MDNS_LOCK = threading.Lock()
_MDNS_REFRESH_STOP = threading.Event()
_MDNS_REFRESH_THREAD = None


def _is_valid_advertise_ip(ip: str) -> bool:
    """True para IPv4 utilizable en LAN (no loopback/APIPA/vacía)."""
    value = (ip or "").strip()
    if not value:
        return False
    parts = value.split(".")
    if len(parts) != 4:
        return False
    try:
        nums = [int(p) for p in parts]
    except Exception:
        return False
    if any(n < 0 or n > 255 for n in nums):
        return False
    if nums[0] == 127:
        return False
    if nums[0] == 169 and nums[1] == 254:
        return False
    if nums[0] == 0:
        return False
    return True


def _collect_advertise_ips() -> list[str]:
    """Recopila IPv4 activas para anuncio mDNS, priorizando ruta por defecto."""
    import socket

    found: list[str] = []
    seen: set[str] = set()

    def add(ip: str) -> None:
        value = (ip or "").strip()
        if not _is_valid_advertise_ip(value) or value in seen:
            return
        # Evita IPs no asignadas actualmente cuando el SO lo permite.
        try:
            probe = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
            try:
                probe.bind((value, 0))
            finally:
                probe.close()
        except OSError:
            return
        except Exception:
            # Si no podemos probar, preferimos no bloquear el anuncio.
            pass
        seen.add(value)
        found.append(value)

    # 1) IP de la ruta por defecto (la más probable para el cliente).
    try:
        s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        try:
            s.connect(("8.8.8.8", 80))
            add(s.getsockname()[0])
        finally:
            s.close()
    except Exception:
        pass

    # 2) IPs asociadas al hostname.
    try:
        hostname = socket.gethostname()
        for ip in socket.gethostbyname_ex(hostname)[2]:
            add(ip)
    except Exception:
        pass

    # 3) getaddrinfo puede exponer interfaces adicionales.
    try:
        hostname = socket.gethostname()
        for info in socket.getaddrinfo(hostname, None, socket.AF_INET, socket.SOCK_DGRAM):
            sockaddr = info[4]
            if sockaddr:
                add(sockaddr[0])
    except Exception:
        pass

    return found


def _stop_mdns_advertisement() -> None:
    """Cierra el anuncio mDNS si existe."""
    global _MDNS_ZC, _MDNS_INFO, _MDNS_PORT, _MDNS_REFRESH_THREAD
    with _MDNS_LOCK:
        _MDNS_REFRESH_STOP.set()
        thread = _MDNS_REFRESH_THREAD
        _MDNS_REFRESH_THREAD = None
        zc = _MDNS_ZC
        info = _MDNS_INFO
        _MDNS_ZC = None
        _MDNS_INFO = None
        _MDNS_PORT = None
    if thread is not None and thread.is_alive() and thread is not threading.current_thread():
        try:
            thread.join(timeout=1)
        except Exception:
            pass
    if zc is None:
        return
    try:
        if info is not None:
            zc.unregister_service(info)
    except Exception as exc:
        logger.info("mDNS unregister failed: %s", exc)
    try:
        zc.close()
    except Exception as exc:
        logger.info("mDNS close failed: %s", exc)


def _start_mdns_advertisement(port: int, *, force: bool = False) -> None:
    """Anuncia el backend en la red local via mDNS/DNS-SD (opcional)."""
    global _MDNS_ZC, _MDNS_INFO, _MDNS_PORT
    with _MDNS_LOCK:
        if _MDNS_ZC is not None and not force:
            return
        # Evita doble registro con el reloader de Flask en debug.
        if app.debug and os.environ.get("WERKZEUG_RUN_MAIN") != "true":
            return
        old_zc = _MDNS_ZC
        old_info = _MDNS_INFO
        _MDNS_ZC = None
        _MDNS_INFO = None
        _MDNS_PORT = port

    if force and old_zc is not None:
        try:
            if old_info is not None:
                old_zc.unregister_service(old_info)
        except Exception:
            pass
        try:
            old_zc.close()
        except Exception:
            pass

    try:
        import socket
        from zeroconf import NonUniqueNameException, ServiceInfo, Zeroconf

        hostname = socket.gethostname()
        ips = _collect_advertise_ips()
        if not ips:
            logger.info("mDNS advertisement skipped: no active IPv4 address found")
            return

        info = ServiceInfo(
            "_whatcanicook._tcp.local.",
            "WHATCANICOOK Backend._whatcanicook._tcp.local.",
            addresses=[socket.inet_aton(ip) for ip in ips],
            port=port,
            properties={b"app": b"whatcanicook", b"path": b"/api/health"},
            server=f"{hostname}.local.",
        )
        zc = Zeroconf()
        try:
            zc.register_service(info)
        except NonUniqueNameException:
            try:
                zc.unregister_service(info)
            except Exception:
                pass
            zc.register_service(info)
        with _MDNS_LOCK:
            # Si otro hilo ya registró mientras tanto, cerramos éste.
            if _MDNS_ZC is not None and not force:
                try:
                    zc.unregister_service(info)
                except Exception:
                    pass
                try:
                    zc.close()
                except Exception:
                    pass
                return
            _MDNS_ZC = zc
            _MDNS_INFO = info
            _MDNS_PORT = port
        app.config["_ZC"] = zc
        app.config["_ZC_INFO"] = info
        atexit.register(_stop_mdns_advertisement)
        logger.info("mDNS advertised at %s:%s", ",".join(ips), port)
        _ensure_mdns_refresh_thread()
    except Exception as exc:
        logger.info("mDNS advertisement unavailable: %s", exc)


def _mdns_addresses_current(ips: list[str]) -> bool:
    import socket

    with _MDNS_LOCK:
        info = _MDNS_INFO
    if info is None:
        return False
    try:
        current = sorted({socket.inet_ntoa(a) for a in info.addresses})
    except Exception:
        current = []
    return current == sorted(set(ips))


def _refresh_mdns_advertisement_if_needed() -> None:
    port = None
    with _MDNS_LOCK:
        port = _MDNS_PORT
        zc = _MDNS_ZC
    if port is None or zc is None:
        return
    ips = _collect_advertise_ips()
    if not ips:
        return
    if _mdns_addresses_current(ips):
        return
    logger.info("mDNS addresses changed, re-advertising: %s", ",".join(ips))
    _start_mdns_advertisement(port, force=True)


def _mdns_refresh_loop() -> None:
    # Revisa cambios de interfaz/IP para no quedar anunciando una IP obsoleta.
    while not _MDNS_REFRESH_STOP.wait(30):
        try:
            _refresh_mdns_advertisement_if_needed()
        except Exception as exc:
            logger.info("mDNS refresh failed: %s", exc)


def _ensure_mdns_refresh_thread() -> None:
    global _MDNS_REFRESH_THREAD
    with _MDNS_LOCK:
        if _MDNS_REFRESH_THREAD is not None and _MDNS_REFRESH_THREAD.is_alive():
            return
        _MDNS_REFRESH_STOP.clear()
        _MDNS_REFRESH_THREAD = threading.Thread(
            target=_mdns_refresh_loop,
            name="whatcanicook-mdns-refresh",
            daemon=True,
        )
        _MDNS_REFRESH_THREAD.start()


if __name__ == "__main__":
    port = int(os.getenv("PORT", "5000"))
    _start_mdns_advertisement(port)
    try:
        app.run(
            host="0.0.0.0",
            port=port,
            debug=os.getenv("FLASK_DEBUG", "0") == "1",
        )
    finally:
        _stop_mdns_advertisement()
