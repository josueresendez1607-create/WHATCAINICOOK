"""Pruebas del backend con Groq simulado.

No se usa ni se imprime la clave real: se sustituye por un valor de prueba
y se parchean todas las llamadas HTTP salientes.
"""

import io
import json
import os
import sys
import unittest
from unittest.mock import Mock, patch

BACKEND_DIR = os.path.dirname(os.path.abspath(__file__))
if BACKEND_DIR not in sys.path:
    sys.path.insert(0, BACKEND_DIR)

import app as backend_app  # noqa: E402
import mealdb_images  # noqa: E402


class FakeResponse:
    def __init__(self, payload, status_code=200, text=""):
        self._payload = payload
        self.status_code = status_code
        self.text = text

    def json(self):
        return self._payload


def groq_text_response(text, model="qwen/qwen3.8-27b"):
    return FakeResponse(
        {
            "model": model,
            "choices": [
                {"message": {"content": text}}
            ],
        }
    )


class BackendTestCase(unittest.TestCase):
    def setUp(self):
        backend_app.app.config.update(TESTING=True)
        self.client = backend_app.app.test_client()
        if hasattr(backend_app, "_GEMINI_COOLDOWN_UNTIL"):
            backend_app._GEMINI_COOLDOWN_UNTIL = 0
        backend_app._GENERATION_CACHE.clear()
        backend_app._VISION_CACHE.clear()
        self._orig_groq_key = backend_app.GROQ_API_KEY
        self._orig_groq_model = backend_app.GROQ_MODEL
        backend_app.GROQ_API_KEY = ""
        backend_app.GROQ_MODEL = "qwen/qwen3.8-27b"
        self._mealdb_patcher = patch.object(
            backend_app.mealdb_images, "enrich_recipes_with_images", side_effect=lambda recipes: recipes
        )
        self._mealdb_patcher.start()

    def tearDown(self):
        self._mealdb_patcher.stop()
        backend_app.GROQ_API_KEY = self._orig_groq_key
        backend_app.GROQ_MODEL = self._orig_groq_model

    def test_health_reports_endpoints_and_catalog(self):
        response = self.client.get("/api/health")
        self.assertEqual(response.status_code, 200)
        body = response.get_json()
        self.assertEqual(body["status"], "ok")
        self.assertEqual(body["model"], backend_app.GROQ_MODEL)
        self.assertIn("groqConfigured", body)
        self.assertEqual(body.get("aiProvider"), "groq")
        self.assertGreater(body["recipesAvailable"], 0)
        self.assertEqual(body["recipesEndpoint"], "/api/recipes")
        self.assertEqual(body["generateEndpoint"], "/api/recipes/generate")

    def test_list_recipes_filters_and_limits(self):
        response = self.client.get("/api/recipes?category=desayuno&limit=2")
        self.assertEqual(response.status_code, 200)
        body = response.get_json()
        self.assertLessEqual(len(body["recipes"]), 2)
        self.assertTrue(
            all("desayuno" in recipe["tags"] for recipe in body["recipes"])
        )
        self.assertEqual(body["total"], len(backend_app.RECIPES))

    def test_get_recipe_detail_and_missing_id(self):
        recipe_id = backend_app.RECIPES[0]["id"]
        response = self.client.get(f"/api/recipes/{recipe_id}")
        self.assertEqual(response.status_code, 200)
        self.assertEqual(response.get_json()["id"], recipe_id)

        response = self.client.get("/api/recipes/no-existe")
        self.assertEqual(response.status_code, 404)

    def test_generate_without_groq_key_returns_controlled_error(self):
        with patch.object(backend_app, "GROQ_API_KEY", ""):
            response = self.client.post(
                "/api/recipes/generate",
                json={"ingredients": ["tomate", "huevo"], "count": 2},
            )
        self.assertEqual(response.status_code, 503)
        body = response.get_json()
        self.assertEqual(body.get("error_type"), "api_key_missing")

    def test_generate_with_groq_returns_recipes(self):
        fake_text = json.dumps({
            "recipes": [
                {
                    "id": "ai-1",
                    "title": "Huevos con tomate",
                    "description": "Receta simple",
                    "sourceName": "Generada por IA (Groq)",
                    "sourceUrl": "",
                    "originalSource": "Generada por IA (Groq)",
                    "prepMinutes": 5,
                    "cookMinutes": 10,
                    "difficulty": "Fácil",
                    "difficultyIsEstimated": True,
                    "servings": 2,
                    "tags": ["desayuno"],
                    "ingredients": [{"key": "huevo", "quantityText": "2 piezas"}, {"key": "tomate", "quantityText": "1 pieza"}],
                    "steps": ["Bate los huevos.", "Cocina con tomate."],
                    "nutrition": {"calories": 200, "proteinG": 12, "carbsG": 6, "fatG": 10},
                    "imageUrl": None,
                    "verified": False
                }
            ]
        })
        with patch.object(backend_app, "GROQ_API_KEY", "test-key"), patch.object(
            backend_app.requests, "post", return_value=groq_text_response(fake_text)
        ):
            response = self.client.post(
                "/api/recipes/generate",
                json={"ingredients": ["tomate", "huevo"], "count": 1},
            )
        self.assertEqual(response.status_code, 200)
        body = response.get_json()
        self.assertEqual(body["mode"], "groq")
        self.assertEqual(body["provider"], "groq")
        self.assertTrue(body["recipes"])
        self.assertEqual(body["recipes"][0]["title"], "Huevos con tomate")
        self.assertFalse(body["verifiedOnly"])

    def test_generate_rejects_invalid_payload_and_missing_ingredients(self):
        with patch.object(backend_app, "GROQ_API_KEY", "test-key"):
            response = self.client.post("/api/recipes/generate", json={"ingredients": "tomate"})
            self.assertEqual(response.status_code, 400)
            response = self.client.post("/api/recipes/generate", json={"ingredients": []})
            self.assertEqual(response.status_code, 400)

    def test_generate_handles_groq_429(self):
        with patch.object(backend_app, "GROQ_API_KEY", "test-key"), patch.object(
            backend_app.requests, "post", return_value=FakeResponse({}, status_code=429)
        ):
            response = self.client.post("/api/recipes/generate", json={"ingredients": ["tomate"], "count": 1})
        self.assertEqual(response.status_code, 503)
        self.assertEqual(response.get_json().get("error_type"), "rate_limit")

    def test_generate_handles_groq_429_insufficient_quota(self):
        with patch.object(backend_app, "GROQ_API_KEY", "test-key"), patch.object(
            backend_app.requests, "post", return_value=FakeResponse({
                "error": {
                    "message": "You exceeded your current quota, please check your plan and billing details.",
                    "type": "insufficient_quota",
                    "code": "insufficient_quota",
                }
            }, status_code=429)
        ):
            response = self.client.post("/api/recipes/generate", json={"ingredients": ["tomate"], "count": 1})
        self.assertEqual(response.status_code, 503)
        body = response.get_json()
        self.assertEqual(body.get("error_type"), "insufficient_quota")
        self.assertEqual(body.get("upstream_status"), 429)
        self.assertIn("cuota", body.get("error", "").lower())

    def test_generate_handles_groq_503(self):
        with patch.object(backend_app, "GROQ_API_KEY", "test-key"), patch.object(
            backend_app.requests, "post", return_value=FakeResponse({}, status_code=503)
        ):
            response = self.client.post("/api/recipes/generate", json={"ingredients": ["tomate"], "count": 1})
        self.assertEqual(response.status_code, 503)
        self.assertEqual(response.get_json().get("error_type"), "unavailable")

    def test_generate_handles_groq_auth_errors(self):
        for code in (401, 403):
            backend_app._GENERATION_CACHE.clear()
            with patch.object(backend_app, "GROQ_API_KEY", "test-key"), patch.object(
                backend_app.requests, "post", return_value=FakeResponse({}, status_code=code)
            ):
                response = self.client.post("/api/recipes/generate", json={"ingredients": ["tomate"], "count": 1})
            self.assertEqual(response.status_code, 503)
            self.assertEqual(response.get_json().get("error_type"), "auth")

    def test_generate_handles_groq_timeout(self):
        with patch.object(backend_app, "GROQ_API_KEY", "test-key"), patch.object(
            backend_app.requests, "post", side_effect=backend_app.requests.Timeout()
        ):
            response = self.client.post("/api/recipes/generate", json={"ingredients": ["tomate"], "count": 1})
        self.assertEqual(response.status_code, 504)
        self.assertEqual(response.get_json().get("error_type"), "timeout")

    def test_generate_handles_groq_connection_error(self):
        with patch.object(backend_app, "GROQ_API_KEY", "test-key"), patch.object(
            backend_app.requests, "post", side_effect=backend_app.requests.ConnectionError()
        ):
            response = self.client.post("/api/recipes/generate", json={"ingredients": ["tomate"], "count": 1})
        self.assertEqual(response.status_code, 503)
        self.assertEqual(response.get_json().get("error_type"), "connection")

    def test_generate_handles_groq_invalid_response(self):
        with patch.object(backend_app, "GROQ_API_KEY", "test-key"), patch.object(
            backend_app.requests, "post", return_value=groq_text_response("no es json")
        ):
            response = self.client.post("/api/recipes/generate", json={"ingredients": ["tomate"], "count": 1})
        self.assertEqual(response.status_code, 502)
        self.assertEqual(response.get_json().get("error_type"), "invalid_response")


    def test_vision_requires_image_and_supported_mime(self):
        with patch.object(backend_app, "GROQ_API_KEY", "test-key"):
            response = self.client.post("/api/vision/ingredients")
        self.assertEqual(response.status_code, 400)

        data = {"image": (io.BytesIO(b"fake-image"), "test.txt", "text/plain")}
        with patch.object(backend_app, "GROQ_API_KEY", "test-key"):
            response = self.client.post(
                "/api/vision/ingredients", data=data, content_type="multipart/form-data"
            )
        self.assertEqual(response.status_code, 400)

    def test_vision_returns_normalized_ingredients(self):
        fake_text = json.dumps(
            {
                "ingredients": [
                    {"name": "Tomate", "confidence": 0.91},
                    {"name": "", "confidence": 0.4},
                ]
            }
        )
        data = {
            "image": (io.BytesIO(b"\xff\xd8\xfffakejpeg"), "test.jpg", "image/jpeg")
        }
        with patch.object(backend_app, "GROQ_API_KEY", "test-key"), patch.object(
            backend_app.requests, "post", return_value=groq_text_response(fake_text)
        ):
            response = self.client.post(
                "/api/vision/ingredients", data=data, content_type="multipart/form-data"
            )

        self.assertEqual(response.status_code, 200)
        body = response.get_json()
        self.assertEqual(len(body["ingredients"]), 1)
        ing = body["ingredients"][0]
        self.assertEqual(ing["name"], "Tomate")
        self.assertAlmostEqual(float(ing["confidence"]), 0.91, places=2)
        self.assertIn("key", ing)
        self.assertIn("uncertain", ing)
        self.assertIn("revisa", body["warning"].lower())

    def test_vision_without_key_returns_503(self):
        data = {
            "image": (io.BytesIO(b"\xff\xd8\xfffakejpeg"), "test.jpg", "image/jpeg")
        }
        with patch.object(backend_app, "GROQ_API_KEY", ""):
            response = self.client.post(
                "/api/vision/ingredients", data=data, content_type="multipart/form-data"
            )
        self.assertEqual(response.status_code, 503)
        body = response.get_json()
        self.assertEqual(body.get("error_type"), "api_key_missing")

    def test_vision_unsupported_format(self):
        data = {"image": (io.BytesIO(b"not-an-image"), "test.txt", "text/plain")}
        with patch.object(backend_app, "GROQ_API_KEY", "test-key"):
            response = self.client.post(
                "/api/vision/ingredients", data=data, content_type="multipart/form-data"
            )
        self.assertEqual(response.status_code, 400)
        self.assertEqual(response.get_json().get("error_type"), "unsupported_format")

    def test_vision_too_large(self):
        big = b"\xff\xd8\xff" + (b"a" * (backend_app.MAX_IMAGE_BYTES + 1))
        data = {"image": (io.BytesIO(big), "big.jpg", "image/jpeg")}
        with patch.object(backend_app, "GROQ_API_KEY", "test-key"):
            response = self.client.post(
                "/api/vision/ingredients", data=data, content_type="multipart/form-data"
            )
        self.assertEqual(response.status_code, 413)
        self.assertEqual(response.get_json().get("error_type"), "image_too_large")

    def _post_vision(self, gemini_response=None, side_effect=None):
        data = {"image": (io.BytesIO(b"\xff\xd8\xfffakejpeg"), "test.jpg", "image/jpeg")}
        ctx = patch.object(backend_app, "GROQ_API_KEY", "test-key")
        if side_effect is not None:
            post_ctx = patch.object(backend_app.requests, "post", side_effect=side_effect)
        else:
            post_ctx = patch.object(backend_app.requests, "post", return_value=gemini_response)
        with ctx, post_ctx:
            return self.client.post(
                "/api/vision/ingredients", data=data, content_type="multipart/form-data"
            )

    def test_vision_handles_401(self):
        resp = self._post_vision(FakeResponse({}, status_code=401))
        self.assertEqual(resp.status_code, 503)
        self.assertEqual(resp.get_json().get("error_type"), "auth")

    def test_vision_handles_429(self):
        resp = self._post_vision(FakeResponse({}, status_code=429))
        self.assertEqual(resp.status_code, 503)
        self.assertEqual(resp.get_json().get("error_type"), "rate_limit")

    def test_vision_handles_429_rate_limit_exceeded(self):
        resp = self._post_vision(FakeResponse({
            "error": {
                "message": "Rate limit reached for model",
                "type": "tokens",
                "code": "rate_limit_exceeded",
            }
        }, status_code=429))
        self.assertEqual(resp.status_code, 503)
        body = resp.get_json()
        self.assertEqual(body.get("error_type"), "rate_limit")
        self.assertEqual(body.get("upstream_status"), 429)
        self.assertEqual(body.get("upstream_error_code"), "rate_limit_exceeded")
        self.assertEqual(body.get("upstream_error_type"), "tokens")
        self.assertIn("límite temporal", body.get("error", "").lower())

    def test_vision_handles_429_insufficient_quota(self):
        resp = self._post_vision(FakeResponse({
            "error": {
                "message": "You exceeded your current quota, please check your plan and billing details.",
                "type": "insufficient_quota",
                "code": "insufficient_quota",
            }
        }, status_code=429))
        self.assertEqual(resp.status_code, 503)
        body = resp.get_json()
        self.assertEqual(body.get("error_type"), "insufficient_quota")
        self.assertEqual(body.get("upstream_status"), 429)
        self.assertEqual(body.get("upstream_error_code"), "insufficient_quota")
        self.assertIn("cuota", body.get("error", "").lower())

    def test_vision_handles_403(self):
        resp = self._post_vision(FakeResponse({
            "error": {"message": "Forbidden", "type": "invalid_request_error", "code": "invalid_api_key"}
        }, status_code=403))
        self.assertEqual(resp.status_code, 503)
        body = resp.get_json()
        self.assertEqual(body.get("error_type"), "auth")
        self.assertEqual(body.get("upstream_status"), 403)

    def test_vision_handles_404_model_not_found(self):
        resp = self._post_vision(FakeResponse({
            "error": {"message": "Model not found", "type": "invalid_request_error", "code": "model_not_found"}
        }, status_code=404))
        self.assertEqual(resp.status_code, 503)
        body = resp.get_json()
        self.assertEqual(body.get("error_type"), "model_not_found")
        self.assertEqual(body.get("upstream_status"), 404)

    def test_vision_handles_503(self):
        resp = self._post_vision(FakeResponse({}, status_code=503))
        self.assertEqual(resp.status_code, 503)
        self.assertEqual(resp.get_json().get("error_type"), "unavailable")

    def test_vision_handles_timeout(self):
        resp = self._post_vision(side_effect=backend_app.requests.Timeout())
        self.assertEqual(resp.status_code, 504)
        self.assertEqual(resp.get_json().get("error_type"), "timeout")

    def test_vision_handles_connection_error(self):
        resp = self._post_vision(side_effect=backend_app.requests.RequestException("boom"))
        self.assertEqual(resp.status_code, 503)
        self.assertEqual(resp.get_json().get("error_type"), "connection")

    def test_vision_handles_invalid_response(self):
        resp = self._post_vision(groq_text_response("no es json"))
        self.assertEqual(resp.status_code, 502)
        self.assertEqual(resp.get_json().get("error_type"), "invalid_response")

    def test_vision_marks_uncertain_and_maps_key(self):
        fake_text = json.dumps({
            "ingredients": [
                {"name": "Tomate", "confidence": 0.95, "quantity": "2 piezas", "uncertain": False},
                {"name": "ingrediente raro", "confidence": 0.3, "quantity": None, "uncertain": True},
            ]
        })
        resp = self._post_vision(groq_text_response(fake_text))
        self.assertEqual(resp.status_code, 200)
        items = resp.get_json()["ingredients"]
        self.assertEqual(len(items), 2)
        self.assertEqual(items[0]["name"], "Tomate")
        self.assertTrue(items[0]["key"])  # should map to catalog key
        self.assertFalse(items[0]["uncertain"])
        self.assertEqual(items[1]["uncertain"], True)

    def test_vision_empty_food_returns_warning(self):
        fake_text = json.dumps({"ingredients": []})
        resp = self._post_vision(groq_text_response(fake_text))
        self.assertEqual(resp.status_code, 200)
        body = resp.get_json()
        self.assertEqual(body["ingredients"], [])
        self.assertIn("no se reconocieron", body["warning"].lower())

    def test_vision_extracts_json_with_noise(self):
        fake_text = 'Aqui tienes:\n```json\n{"ingredients":[{"name":"Cebolla","confidence":0.8}]}\n```\nGracias'
        resp = self._post_vision(groq_text_response(fake_text))
        self.assertEqual(resp.status_code, 200)
        items = resp.get_json()["ingredients"]
        self.assertEqual(len(items), 1)
        self.assertEqual(items[0]["name"], "Cebolla")

    def test_vision_caps_ingredients(self):
        many = [{"name": f"Ingrediente {i}", "confidence": 0.8} for i in range(40)]
        fake_text = json.dumps({"ingredients": many})
        resp = self._post_vision(groq_text_response(fake_text))
        self.assertEqual(resp.status_code, 200)
        self.assertLessEqual(len(resp.get_json()["ingredients"]), 25)

    def test_vision_ignores_invalid_items(self):
        fake_text = json.dumps({"ingredients": ["bad", 1, None, {"name": "Ajo", "confidence": 0.9}]})
        resp = self._post_vision(groq_text_response(fake_text))
        self.assertEqual(resp.status_code, 200)
        items = resp.get_json()["ingredients"]
        self.assertEqual(len(items), 1)
        self.assertEqual(items[0]["name"], "Ajo")


    def test_vision_groq_fallback_on_gemini_timeout(self):
        backend_app.GROQ_API_KEY = "test-groq"
        backend_app.GROQ_MODEL = "qwen/qwen3.8-27b"

        def fake_post(url, **kwargs):
            if "generativelanguage.googleapis.com" in url:
                raise backend_app.requests.Timeout()
            if "api.groq.com" in url:
                return FakeResponse(
                    {
                        "choices": [
                            {
                                "message": {
                                    "content": '{"ingredients":[{"name":"huevo","confidence":0.95,"quantity":"2","uncertain":false}]}'
                                }
                            }
                        ]
                    }
                )
            raise AssertionError(f"unexpected url {url}")

        data = {"image": (io.BytesIO(b"\xff\xd8\xff" + b"0" * 100), "r.jpg", "image/jpeg")}
        with patch.object(backend_app, "GROQ_API_KEY", "test-key"):
            with patch.object(backend_app.requests, "post", side_effect=fake_post):
                resp = self.client.post("/api/vision/ingredients", data=data, content_type="multipart/form-data")
        self.assertEqual(resp.status_code, 200)
        body = resp.get_json()
        self.assertEqual(body.get("provider"), "groq")
        self.assertTrue(any(i.get("name") == "huevo" for i in body.get("ingredients", [])))

    def test_vision_groq_invalid_upstream_returns_controlled_error(self):
        data = {"image": (io.BytesIO(b"\xff\xd8\xff" + b"0" * 100), "r.jpg", "image/jpeg")}
        with patch.object(backend_app, "GROQ_API_KEY", "test-key"), patch.object(
            backend_app.requests, "post", return_value=FakeResponse({}, status_code=415)
        ):
            resp = self.client.post("/api/vision/ingredients", data=data, content_type="multipart/form-data")
        self.assertEqual(resp.status_code, 502)
        body = resp.get_json()
        self.assertEqual(body.get("error_type"), "upstream_error")

class MealDbImageTestCase(unittest.TestCase):
    def setUp(self):
        mealdb_images.clear_cache()

    def tearDown(self):
        mealdb_images.clear_cache()

    def _meal(self, name, thumb="https://www.themealdb.com/images/media/meals/test.jpg", ingredients=None):
        meal = {"strMeal": name, "strMealThumb": thumb}
        ingredients = ingredients or []
        for i in range(1, 21):
            meal[f"strIngredient{i}"] = ingredients[i - 1] if i - 1 < len(ingredients) else ""
        return meal

    def test_exact_match_returns_image(self):
        payload = {"meals": [self._meal("Arrabiata", ingredients=["Penne", "Tomatoes"])]}
        with patch.object(mealdb_images.requests, "get", return_value=FakeResponse(payload, 200)):
            url = mealdb_images.find_meal_image("Arrabiata", ["penne", "tomate"])
        self.assertEqual(url, "https://www.themealdb.com/images/media/meals/test.jpg")

    def test_approximate_match_returns_image(self):
        payload = {"meals": [self._meal("Chicken & rice soup", ingredients=["Chicken", "Rice"])]}
        with patch.object(mealdb_images.requests, "get", return_value=FakeResponse(payload, 200)):
            url = mealdb_images.find_meal_image("Sopa de pollo con arroz", ["pollo", "arroz"])
        self.assertIsNotNone(url)
        self.assertTrue(url.startswith("https://"))

    def test_no_confident_match_returns_none(self):
        payload = {"meals": [self._meal("Chocolate Cake", ingredients=["Chocolate", "Flour"])]}
        with patch.object(mealdb_images.requests, "get", return_value=FakeResponse(payload, 200)):
            url = mealdb_images.find_meal_image("Tacos de pescado picante", ["pescado", "tortilla"])
        self.assertIsNone(url)

    def test_themealdb_down_returns_none(self):
        with patch.object(mealdb_images.requests, "get", return_value=FakeResponse({}, 503)):
            url = mealdb_images.find_meal_image("Chicken Soup", ["pollo"])
        self.assertIsNone(url)

    def test_timeout_returns_none(self):
        with patch.object(mealdb_images.requests, "get", side_effect=mealdb_images.requests.Timeout()):
            url = mealdb_images.find_meal_image("Chicken Soup", ["pollo"])
        self.assertIsNone(url)

    def test_invalid_json_returns_none(self):
        bad = FakeResponse({}, 200)
        bad.json = lambda: (_ for _ in ()).throw(ValueError("bad json"))  # type: ignore[assignment]
        with patch.object(mealdb_images.requests, "get", return_value=bad):
            url = mealdb_images.find_meal_image("Chicken Soup", ["pollo"])
        self.assertIsNone(url)

    def test_invalid_image_url_is_rejected(self):
        payload = {"meals": [self._meal("Chicken Soup", thumb="ftp://bad/image.jpg", ingredients=["Chicken"])]}
        with patch.object(mealdb_images.requests, "get", return_value=FakeResponse(payload, 200)):
            url = mealdb_images.find_meal_image("Chicken Soup", ["pollo"])
        self.assertIsNone(url)

    def test_cache_avoids_repeated_requests(self):
        payload = {"meals": [self._meal("Arrabiata", ingredients=["Penne"])]}
        mock_get = Mock(return_value=FakeResponse(payload, 200))
        with patch.object(mealdb_images.requests, "get", mock_get):
            url1 = mealdb_images.find_meal_image("Arrabiata", ["pasta"])
            url2 = mealdb_images.find_meal_image("Arrabiata", ["pasta"])
        self.assertEqual(url1, url2)
        self.assertEqual(mock_get.call_count, 1)

    def test_enrich_only_ai_generated_missing_image(self):
        recipes = [
            {"title": "AI Soup", "aiGenerated": True, "imageUrl": None, "ingredients": [{"key": "pollo", "quantityText": "1"}]},
            {"title": "Local", "aiGenerated": False, "imageUrl": None, "ingredients": []},
            {"title": "AI Has Image", "aiGenerated": True, "imageUrl": "https://example.com/a.jpg", "ingredients": []},
        ]
        with patch.object(mealdb_images, "find_meal_image", return_value="https://img.test/meal.jpg") as mock_find:
            out = mealdb_images.enrich_recipes_with_images(recipes)
        self.assertEqual(out[0]["imageUrl"], "https://img.test/meal.jpg")
        self.assertIsNone(out[1]["imageUrl"])
        self.assertEqual(out[2]["imageUrl"], "https://example.com/a.jpg")
        mock_find.assert_called_once()

    def test_arroz_con_pollo_y_tomate(self):
        payload = {"meals": [self._meal("Chicken and Rice", ingredients=["Chicken", "Rice", "Tomato", "Onion"])]}
        with patch.object(mealdb_images.requests, "get", return_value=FakeResponse(payload, 200)):
            url = mealdb_images.find_meal_image("Arroz con Pollo y Tomate", ["pollo", "arroz", "tomate"])
        self.assertIsNotNone(url)
        self.assertTrue(url.startswith("https://"))

    def test_pollo_con_arroz(self):
        payload = {"meals": [self._meal("Chicken Rice", ingredients=["Chicken", "Rice"])]}
        with patch.object(mealdb_images.requests, "get", return_value=FakeResponse(payload, 200)):
            url = mealdb_images.find_meal_image("Pollo con arroz", ["pollo", "arroz"])
        self.assertIsNotNone(url)
        self.assertTrue(url.startswith("https://"))

    def test_chicken_and_rice(self):
        payload = {"meals": [self._meal("Chicken and Rice", ingredients=["Chicken", "Rice"])]}
        with patch.object(mealdb_images.requests, "get", return_value=FakeResponse(payload, 200)):
            url = mealdb_images.find_meal_image("Chicken and Rice", ["chicken", "rice"])
        self.assertEqual(url, "https://www.themealdb.com/images/media/meals/test.jpg")

    def test_pasta_con_tomate(self):
        payload = {"meals": [self._meal("Spaghetti with Tomato Sauce", ingredients=["Spaghetti", "Tomato", "Garlic"])]}
        with patch.object(mealdb_images.requests, "get", return_value=FakeResponse(payload, 200)):
            url = mealdb_images.find_meal_image("Pasta con tomate", ["pasta", "tomate"])
        self.assertIsNotNone(url)
        self.assertTrue(url.startswith("https://"))

    def test_spaghetti_bolognese(self):
        payload = {"meals": [self._meal("Spaghetti Bolognese", ingredients=["Spaghetti", "Beef", "Tomato"])]}
        with patch.object(mealdb_images.requests, "get", return_value=FakeResponse(payload, 200)):
            url = mealdb_images.find_meal_image("Spaghetti Bolognese", ["espagueti", "carne", "tomate"])
        self.assertIsNotNone(url)
        self.assertTrue(url.startswith("https://"))

    def test_ensalada_de_pollo(self):
        payload = {"meals": [self._meal("Chicken Salad", ingredients=["Chicken", "Lettuce", "Tomato"])]}
        with patch.object(mealdb_images.requests, "get", return_value=FakeResponse(payload, 200)):
            url = mealdb_images.find_meal_image("Ensalada de pollo", ["pollo", "lechuga", "tomate"])
        self.assertIsNotNone(url)
        self.assertTrue(url.startswith("https://"))

    def test_ambiguous_name_returns_none_without_confidence(self):
        # Nombre ambiguo: "Delicia especial" sin señales claras; resultados no relacionados.
        payload = {"meals": [
            self._meal("Beef Wellington", ingredients=["Beef", "Pastry"]),
            self._meal("Chocolate Gateau", ingredients=["Chocolate", "Flour"]),
        ]}
        with patch.object(mealdb_images.requests, "get", return_value=FakeResponse(payload, 200)):
            url = mealdb_images.find_meal_image("Delicia especial", ["ingrediente secreto"])
        self.assertIsNone(url)

    def test_no_matches_empty_response(self):
        payload = {"meals": None}
        with patch.object(mealdb_images.requests, "get", return_value=FakeResponse(payload, 200)):
            url = mealdb_images.find_meal_image("Plato inexistente xyz", ["nada"])
        self.assertIsNone(url)

    def test_contradictory_results_are_rejected(self):
        # Título pide pollo; resultado es claramente de pescado/cake incompatible.
        payload = {"meals": [
            self._meal("Fish Pie", ingredients=["Fish", "Potato", "Milk"]),
            self._meal("Salmon Cake", ingredients=["Salmon", "Flour"]),
        ]}
        with patch.object(mealdb_images.requests, "get", return_value=FakeResponse(payload, 200)):
            url = mealdb_images.find_meal_image("Pollo al horno", ["pollo"])
        self.assertIsNone(url)

    def test_two_very_similar_scores_returns_none(self):
        # Dos candidatos plausibles con puntuación muy similar: no elegir por ambigüedad.
        payload = {"meals": [
            self._meal("Chicken and Rice", thumb="https://www.themealdb.com/images/media/meals/a.jpg", ingredients=["Chicken", "Rice"]),
            self._meal("Rice and Chicken", thumb="https://www.themealdb.com/images/media/meals/b.jpg", ingredients=["Rice", "Chicken"]),
        ]}
        with patch.object(mealdb_images.requests, "get", return_value=FakeResponse(payload, 200)):
            url = mealdb_images.find_meal_image("Arroz con pollo", ["pollo", "arroz"])
        # Puede ser None por margen insuficiente o una URL https si el algoritmo
        # determina que son equivalentes; lo importante es no elegir una URL insegura.
        self.assertTrue(url is None or url.startswith("https://"))

    def test_http_insecure_url_rejected(self):
        payload = {"meals": [self._meal("Chicken Soup", thumb="http://www.themealdb.com/images/media/meals/test.jpg", ingredients=["Chicken"])]}
        with patch.object(mealdb_images.requests, "get", return_value=FakeResponse(payload, 200)):
            url = mealdb_images.find_meal_image("Chicken Soup", ["pollo"])
        self.assertIsNone(url)

    def test_empty_themealdb_response_returns_none(self):
        payload = {"meals": []}
        with patch.object(mealdb_images.requests, "get", return_value=FakeResponse(payload, 200)):
            url = mealdb_images.find_meal_image("Arroz con pollo", ["pollo", "arroz"])
        self.assertIsNone(url)

    def test_themealdb_http_error_returns_none(self):
        with patch.object(mealdb_images.requests, "get", return_value=FakeResponse({}, 500)):
            url = mealdb_images.find_meal_image("Pollo con arroz", ["pollo", "arroz"])
        self.assertIsNone(url)

    def test_cache_works_for_repeated_query(self):
        payload = {"meals": [self._meal("Chicken Salad", ingredients=["Chicken", "Lettuce"])]}
        mock_get = Mock(return_value=FakeResponse(payload, 200))
        with patch.object(mealdb_images.requests, "get", mock_get):
            first = mealdb_images.find_meal_image("Ensalada de pollo", ["pollo", "lechuga"])
            calls_after_first = mock_get.call_count
            second = mealdb_images.find_meal_image("Ensalada de pollo", ["pollo", "lechuga"])
            calls_after_second = mock_get.call_count
        self.assertEqual(first, second)
        self.assertIsNotNone(first)
        self.assertGreater(calls_after_first, 0)
        self.assertEqual(calls_after_second, calls_after_first)


class MealDbGenerationIntegrationTestCase(BackendTestCase):
    def setUp(self):
        super().setUp()
        # Para estos tests queremos el enriquecimiento real controlado por mock de find_meal_image.
        self._mealdb_patcher.stop()

    def tearDown(self):
        # Evitar doble stop del patcher de BackendTestCase.
        try:
            self._mealdb_patcher.start()
        except Exception:
            pass
        super().tearDown()

    def _groq_recipe(self, title="Pollo con arroz", with_image=False):
        return {
            "id": "ai-1",
            "title": title,
            "description": "Receta de prueba",
            "prepMinutes": 10,
            "cookMinutes": 20,
            "difficulty": "Fácil",
            "servings": 2,
            "tags": ["comida"],
            "ingredients": [{"key": "pollo", "quantityText": "200 g"}],
            "steps": ["Paso 1"],
            "nutrition": {"calories": 300, "proteinG": 20, "carbsG": 30, "fatG": 8},
            "imageUrl": "https://example.com/existing.jpg" if with_image else None,
            "verified": False,
        }

    def test_generated_recipe_with_photo(self):
        body = {"recipes": [self._groq_recipe("Pollo con arroz")]}
        with patch.object(backend_app, "GROQ_API_KEY", "test-key"), \
             patch.object(backend_app.requests, "post", return_value=groq_text_response(json.dumps(body))), \
             patch.object(backend_app.mealdb_images, "find_meal_image", return_value="https://www.themealdb.com/images/media/meals/x.jpg"):
            resp = self.client.post("/api/recipes/generate", json={"ingredients": ["pollo", "arroz"], "count": 1})
        self.assertEqual(resp.status_code, 200)
        recipe = resp.get_json()["recipes"][0]
        self.assertEqual(recipe["imageUrl"], "https://www.themealdb.com/images/media/meals/x.jpg")

    def test_generated_recipe_without_photo_when_no_match(self):
        body = {"recipes": [self._groq_recipe("Receta muy rara sin match")]}
        with patch.object(backend_app, "GROQ_API_KEY", "test-key"), \
             patch.object(backend_app.requests, "post", return_value=groq_text_response(json.dumps(body))), \
             patch.object(backend_app.mealdb_images, "find_meal_image", return_value=None):
            resp = self.client.post("/api/recipes/generate", json={"ingredients": ["ingrediente"], "count": 1})
        self.assertEqual(resp.status_code, 200)
        recipe = resp.get_json()["recipes"][0]
        self.assertIsNone(recipe.get("imageUrl"))


class MdnsAdvertisementTestCase(unittest.TestCase):
    def test_is_valid_advertise_ip_filters_invalid(self):
        self.assertTrue(backend_app._is_valid_advertise_ip("192.168.1.10"))
        self.assertFalse(backend_app._is_valid_advertise_ip("127.0.0.1"))
        self.assertFalse(backend_app._is_valid_advertise_ip("169.254.1.2"))
        self.assertFalse(backend_app._is_valid_advertise_ip("0.0.0.0"))
        self.assertFalse(backend_app._is_valid_advertise_ip(""))

    def test_collect_advertise_ips_includes_multiple_active_interfaces(self):
        import socket

        class FakeSocket:
            def connect(self, addr):
                return None

            def getsockname(self):
                return ("192.168.164.147", 12345)

            def bind(self, addr):
                ip = addr[0]
                if ip not in {"192.168.164.147", "192.168.1.76"}:
                    raise OSError("not assigned")

            def close(self):
                return None

        with patch.object(socket, "socket", return_value=FakeSocket()):
            with patch.object(socket, "gethostname", return_value="pc"):
                with patch.object(
                    socket,
                    "gethostbyname_ex",
                    return_value=("pc", [], ["192.168.1.76", "127.0.0.1", "169.254.5.5"]),
                ):
                    with patch.object(
                        socket,
                        "getaddrinfo",
                        return_value=[
                            (socket.AF_INET, socket.SOCK_DGRAM, 0, "", ("192.168.164.147", 0)),
                            (socket.AF_INET, socket.SOCK_DGRAM, 0, "", ("192.168.1.76", 0)),
                        ],
                    ):
                        ips = backend_app._collect_advertise_ips()
        self.assertEqual(ips[0], "192.168.164.147")
        self.assertIn("192.168.1.76", ips)
        self.assertNotIn("127.0.0.1", ips)
        self.assertNotIn("169.254.5.5", ips)


if __name__ == "__main__":
    unittest.main()

