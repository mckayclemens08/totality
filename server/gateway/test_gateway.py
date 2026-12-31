import base64
import contextlib
import io
import json
import pathlib
import re
import unittest

import gateway
from gateway import Gateway, account_from, signature

SECRET = "not-a-real-secret"
# Alice's sign-in gave a code, so it's remembered. Bob's is a password alone.
ALICE_TOKEN = "h." + base64.urlsafe_b64encode(b'{"aal":"aal2"}').decode().rstrip("=") + ".s"
ALICE = "Bearer " + ALICE_TOKEN
BOB = "Bearer bob.token"


class Clock:
    def __init__(self):
        self.now = 1_000_000.0

    def __call__(self):
        return self.now


class Fakes:
    def __init__(self):
        self.clock = Clock()
        self.checks = 0
        self.searches = []
        self.image = ("image/png", b"png")
        self.answer = {"results": [
            {"title": "Tram 28", "url": "https://www.carris.pt/28", "content": "The yellow tram.", "thumbnail": "https://img.example/a.jpg"},
        ]}
        self.gateway = Gateway(self.check, self.search, self.fetch, SECRET, self.clock)

    def check(self, token):
        self.checks += 1
        return {ALICE_TOKEN: "alice", "bob.token": "bob"}.get(token)

    def search(self, query, category, page, safety):
        self.searches.append((query, category, page, safety))
        if isinstance(self.answer, Exception):
            raise self.answer
        return self.answer

    def fetch(self, url, given):
        return self.image

    def post(self, path="/web/search", auth=ALICE, **body):
        return self.gateway.handle("POST", path, auth, json.dumps(body).encode())


class Access(unittest.TestCase):
    def test_a_signed_out_caller_is_refused(self):
        fakes = Fakes()
        self.assertEqual(fakes.post(auth=None, query="tram")[0], 401)
        self.assertEqual(fakes.post(auth="Bearer nobody", query="tram")[0], 401)
        self.assertEqual(fakes.post(auth="Basic " + ALICE_TOKEN, query="tram")[0], 401)
        self.assertEqual(fakes.searches, [])

    def test_a_token_with_a_line_break_never_reaches_supabase(self):
        fakes = Fakes()
        self.assertEqual(fakes.post(auth="Bearer a\r\nX: y", query="tram")[0], 401)
        self.assertEqual(fakes.checks, 0)

    def test_sign_ins_are_checked_again_after_a_minute(self):
        fakes = Fakes()
        fakes.post(query="one")
        fakes.post(query="two")
        self.assertEqual(fakes.checks, 1)
        fakes.clock.now += gateway.SIGN_IN_SECONDS + 1
        fakes.post(query="three")
        self.assertEqual(fakes.checks, 2)

    def test_a_password_alone_is_never_remembered(self):
        fakes = Fakes()
        self.assertEqual(fakes.post(auth=BOB, query="tram")[0], 200)
        fakes.gateway.check_sign_in = lambda token: None  # two-factor was just turned on
        self.assertEqual(fakes.post(auth=BOB, query="tram")[0], 401)

    def test_one_account_does_not_reuse_anothers_check(self):
        fakes = Fakes()
        fakes.post(query="one")
        fakes.post(auth=BOB, query="two")
        self.assertEqual(fakes.checks, 2)

    def test_only_the_two_paths_exist(self):
        fakes = Fakes()
        self.assertEqual(fakes.gateway.handle("POST", "/search", ALICE, b"{}")[0], 404)
        self.assertEqual(fakes.gateway.handle("POST", "/web/search?q=tram", ALICE, b"{}")[0], 404)
        self.assertEqual(fakes.gateway.handle("GET", "/web/search", ALICE, b"")[0], 405)

    def test_an_outage_at_supabase_is_not_a_sign_out(self):
        fakes = Fakes()

        def down(token):
            raise OSError()

        fakes.gateway.check_sign_in = down
        self.assertEqual(fakes.post(query="tram")[0], 502)


class Searching(unittest.TestCase):
    def test_a_search_gets_only_what_the_app_draws(self):
        status, headers, body = Fakes().post(query=" tram ")
        self.assertEqual(status, 200)
        self.assertEqual(headers["Cache-Control"], "no-store")
        result = json.loads(body)["results"][0]
        self.assertEqual(result["site"], "carris.pt")
        self.assertEqual(result["snippet"], "The yellow tram.")
        self.assertEqual(set(result), {"title", "url", "site", "snippet", "thumbnail"})
        self.assertEqual(result["thumbnail"]["signature"], signature(SECRET, "https://img.example/a.jpg"))

    def test_the_search_reaches_searxng_tidied(self):
        fakes = Fakes()
        fakes.post(query=" tram ", category="news", page=2, safety=0)
        self.assertEqual(fakes.searches, [("tram", "news", 2, 0)])

    def test_web_means_general_and_safe_search_defaults_to_moderate(self):
        fakes = Fakes()
        fakes.post(query="tram")
        self.assertEqual(fakes.searches, [("tram", "general", 1, 1)])

    def test_bad_requests_never_reach_searxng(self):
        fakes = Fakes()
        for body in (
            {}, {"query": ""}, {"query": "   "}, {"query": 5}, {"query": "x" * (gateway.MAX_QUERY + 1)},
            {"query": "tram", "category": "files"}, {"query": "tram", "page": 0},
            {"query": "tram", "page": gateway.MAX_PAGE + 1}, {"query": "tram", "page": True},
            {"query": "tram", "safety": 3}, {"query": "tram", "safety": "1"},
        ):
            self.assertEqual(fakes.post(**body)[0], 400, body)
        self.assertEqual(fakes.gateway.handle("POST", "/web/search", ALICE, b"[1]")[0], 400)
        self.assertEqual(fakes.gateway.handle("POST", "/web/search", ALICE, b"nope")[0], 400)
        self.assertEqual(fakes.searches, [])

    def test_a_large_body_is_refused_before_anything_else(self):
        fakes = Fakes()
        self.assertEqual(fakes.gateway.handle("POST", "/web/search", ALICE, b" " * (gateway.MAX_BODY + 1))[0], 413)
        self.assertEqual(fakes.checks, 0)

    def test_links_a_browser_should_not_follow_are_dropped(self):
        fakes = Fakes()
        fakes.answer = {"results": [
            {"title": "Bad", "url": "javascript:alert(1)"}, {"title": "Bad", "url": "file:///etc/passwd"},
            {"title": "Bad", "url": "https://"}, {"title": "Bad"}, {"title": "Good", "url": "http://example.com/"},
        ]}
        results = json.loads(fakes.post(query="tram")[2])["results"]
        self.assertEqual([result["title"] for result in results], ["Good"])

    def test_results_are_capped(self):
        fakes = Fakes()
        fakes.answer = {"results": [{"title": "Page", "url": f"https://example.com/{n}"} for n in range(100)]}
        self.assertEqual(len(json.loads(fakes.post(query="tram")[2])["results"]), gateway.MAX_RESULTS)

    def test_an_engine_that_stopped_answering_is_reported(self):
        fakes = Fakes()
        self.assertFalse(json.loads(fakes.post(query="tram")[2])["partial"])
        fakes.answer = {"results": [], "unresponsive_engines": [["brave", "CAPTCHA"]]}
        self.assertTrue(json.loads(fakes.post(query="tram")[2])["partial"])

    def test_searxng_being_down_is_a_502(self):
        fakes = Fakes()
        fakes.answer = OSError()
        self.assertEqual(fakes.post(query="tram")[0], 502)

    def test_a_reply_nothing_can_be_made_of_is_a_502_not_an_empty_search(self):
        fakes = Fakes()
        for answer in ({}, {"results": None}, [], "no", ValueError(), TimeoutError()):
            fakes.answer = answer
            self.assertEqual(fakes.post(query="tram")[0], 502, repr(answer))
        fakes.answer = {"results": []}
        self.assertEqual(fakes.post(query="tram")[0], 200)

    def test_the_words_searched_are_written_nowhere(self):
        fakes = Fakes()
        out = io.StringIO()
        with contextlib.redirect_stdout(out), contextlib.redirect_stderr(out):
            fakes.post(query="private words")
            fakes.answer = OSError("private words")
            fakes.post(query="private words")
        self.assertEqual(out.getvalue(), "")


class Limits(unittest.TestCase):
    def test_the_minute_limit_is_per_account_and_passes(self):
        fakes = Fakes()
        for _ in range(gateway.PER_MINUTE):
            self.assertEqual(fakes.post(query="tram")[0], 200)
        self.assertEqual(fakes.post(query="tram")[0], 429)
        self.assertEqual(fakes.post(auth=BOB, query="tram")[0], 200)
        fakes.clock.now += 60
        self.assertEqual(fakes.post(query="tram")[0], 200)

    def test_the_daily_limit_holds_across_minutes(self):
        fakes = Fakes()
        fakes.clock.now = 86_400 * 12.0
        for search in range(gateway.PER_DAY):
            self.assertEqual(fakes.post(query="tram")[0], 200)
            if search % gateway.PER_MINUTE == gateway.PER_MINUTE - 1:
                fakes.clock.now += 60
        self.assertEqual(fakes.post(query="tram")[0], 429)
        fakes.clock.now += 86_400
        self.assertEqual(fakes.post(query="tram")[0], 200)

    def test_a_refused_search_never_reaches_searxng(self):
        fakes = Fakes()
        for _ in range(gateway.PER_MINUTE + 5):
            fakes.post(query="tram")
        self.assertEqual(len(fakes.searches), gateway.PER_MINUTE)


class Images(unittest.TestCase):
    url = "https://img.example/a.jpg"

    def post(self, fakes, **body):
        return fakes.post(path="/web/image", **body)

    def test_a_thumbnail_the_gateway_handed_out_comes_back(self):
        status, headers, body = self.post(Fakes(), url=self.url, signature=signature(SECRET, self.url))
        self.assertEqual((status, headers["Content-Type"], body), (200, "image/png", b"png"))

    def test_any_other_address_is_refused(self):
        for address in ("http://169.254.169.254/latest", "http://tuwunel:8008/_matrix", self.url + "x"):
            self.assertEqual(self.post(Fakes(), url=address, signature=signature(SECRET, self.url))[0], 403)
        self.assertEqual(self.post(Fakes(), url=self.url, signature="0" * 64)[0], 403)

    def test_it_needs_a_sign_in(self):
        self.assertEqual(self.post(Fakes(), auth=None, url=self.url, signature=signature(SECRET, self.url))[0], 401)

    def test_only_images_come_back(self):
        for kind in ("text/html", "application/json", "image/svg+xml"):
            fakes = Fakes()
            fakes.image = (kind, b"<script>")
            self.assertEqual(self.post(fakes, url=self.url, signature=signature(SECRET, self.url))[0], 502)

    def test_an_oversized_image_is_refused(self):
        fakes = Fakes()
        fakes.image = ("image/png", b"0" * (gateway.MAX_IMAGE + 1))
        self.assertEqual(self.post(fakes, url=self.url, signature=signature(SECRET, self.url))[0], 502)

    def test_a_missing_field_is_a_bad_request(self):
        self.assertEqual(self.post(Fakes(), url=self.url)[0], 400)


class FoodTests(unittest.TestCase):
    def gateway(self, foods=None, error=None):
        self.asked = []
        clock = Clock()

        def find_food(kind, value):
            self.asked.append((kind, value))
            if error:
                raise error
            return foods or []

        return Gateway(lambda token: {ALICE_TOKEN: "alice"}.get(token), None, None, SECRET, clock, find_food=find_food)

    def post(self, gateway_, body, auth=ALICE):
        return gateway_.handle("POST", "/web/food", auth, json.dumps(body).encode())

    def test_a_name_is_searched(self):
        food = {"id": "usda.1", "name": "Banana"}
        status, _, body = self.post(self.gateway([food, None]), {"query": " banana "})
        self.assertEqual(status, 200)
        self.assertEqual(json.loads(body), {"foods": [food]})
        self.assertEqual(self.asked, [("query", "banana")])

    def test_a_barcode_is_looked_up(self):
        status, _, _ = self.post(self.gateway(), {"barcode": "0123456789012"})
        self.assertEqual(status, 200)
        self.assertEqual(self.asked, [("barcode", "0123456789012")])

    def test_it_needs_a_sign_in(self):
        self.assertEqual(self.post(self.gateway(), {"query": "oats"}, auth=None)[0], 401)

    def test_bad_requests_are_refused_unsent(self):
        gateway_ = self.gateway()
        for body in ({}, {"query": ""}, {"query": "x" * 201}, {"barcode": "12ab"}, {"barcode": "1" * 15},
                     {"query": "oats", "barcode": "0123456789"}, {"query": 5}):
            self.assertEqual(self.post(gateway_, body)[0], 400, body)
        self.assertEqual(self.asked, [])

    def test_a_database_that_fails_is_a_bad_gateway(self):
        self.assertEqual(self.post(self.gateway(error=OSError("down")), {"query": "oats"})[0], 502)

    def test_usda_foods_are_per_100_g(self):
        food = gateway.usda_food({
            "fdcId": 173944, "description": "BANANAS, RAW", "dataType": "Branded", "brandOwner": "ACME FARMS",
            "servingSize": 118, "servingSizeUnit": "g", "householdServingFullText": "1 medium",
            "foodNutrients": [
                {"nutrientId": 1008, "value": 89}, {"nutrientId": 1003, "value": 1.09},
                {"nutrientId": 1005, "value": 22.84}, {"nutrientId": 1004, "value": 0.33},
            ],
            "foodMeasures": [{"disseminationText": "1 cup, sliced", "gramWeight": 150}, {"disseminationText": "Quantity not specified", "gramWeight": 118}],
        })
        self.assertEqual(food["id"], "usda.173944")
        self.assertEqual(food["name"], "Bananas, Raw")
        self.assertEqual(food["brand"], "Acme Farms")
        self.assertEqual(food["per100g"], {"kilocalories": 89, "protein": 1.09, "carbs": 22.84, "fat": 0.33})
        self.assertEqual(food["servings"], [{"name": "1 medium", "grams": 118}, {"name": "1 cup, sliced", "grams": 150}])

    def test_usda_energy_in_kilojoules_is_converted(self):
        food = gateway.usda_food({"fdcId": 1, "description": "Oats", "foodNutrients": [{"nutrientId": 1062, "value": 418.4}]})
        self.assertEqual(food["per100g"]["kilocalories"], 100)

    def test_foods_without_numbers_are_dropped(self):
        self.assertIsNone(gateway.usda_food({"fdcId": 1, "description": "Water", "foodNutrients": []}))
        self.assertIsNone(gateway.off_food({"product_name": "Water", "nutriments": {}}, "0123456789"))

    def test_open_food_facts_products(self):
        food = gateway.off_food({
            "product_name": "Skyr", "brands": "Siggi's, Other", "serving_size": "150 g", "serving_quantity": "150",
            "nutriments": {"energy-kcal_100g": 63, "proteins_100g": 11, "carbohydrates_100g": 4, "fat_100g": 0.2},
        }, "0898248001398")
        self.assertEqual(food["id"], "off.0898248001398")
        self.assertEqual(food["brand"], "Siggi's")
        self.assertEqual(food["servings"], [{"name": "150 g", "grams": 150}])
        self.assertEqual(food["source"], "openFoodFacts")

    def test_search_service_brand_lists(self):
        food = gateway.off_food({
            "code": "0898248001398", "product_name": "Skyr", "brands": ["Siggi's", "Other"],
            "nutriments": {"energy-kcal_100g": 63},
        })
        self.assertEqual(food["brand"], "Siggi's")

    def test_search_service_language_prefix_is_dropped(self):
        food = gateway.off_food({
            "code": "0074904040110", "product_name": "Banana", "brands": ["xx:Chiquita"],
            "nutriments": {"energy-kcal_100g": 89},
        })
        self.assertEqual(food["brand"], "Chiquita")

    def test_nonsense_numbers_count_as_none(self):
        food = gateway.off_food({"product_name": "X", "nutriments": {"energy-kcal_100g": "nan", "proteins_100g": -4, "fat_100g": 3}}, "0123456789")
        self.assertEqual(food["per100g"], {"kilocalories": 0, "protein": 0, "carbs": 0, "fat": 3})


class SecondStep(unittest.TestCase):
    def test_a_password_alone_is_refused_once_two_factor_is_on(self):
        def token(claims):
            return "h." + base64.urlsafe_b64encode(json.dumps(claims).encode()).decode().rstrip("=") + ".s"

        user = {"id": "0f0e0d0c-0b0a-4908-8706-050403020100"}
        on = user | {"factors": [{"status": "verified"}]}
        self.assertEqual(account_from(user, token({"aal": "aal1"})), user["id"])
        self.assertEqual(account_from(user | {"factors": [{"status": "unverified"}]}, token({"aal": "aal1"})), user["id"])
        self.assertEqual(account_from(on, token({"aal": "aal2"})), user["id"])
        for bad in (token({"aal": "aal1"}), token({}), token(None), "not-a-token", "a.!.c"):
            self.assertIsNone(account_from(on, bad), bad)


class Tunnel(unittest.TestCase):
    def test_every_address_the_app_asks_for_is_let_through(self):
        config = (pathlib.Path(__file__).parent.parent / "cloudflared.yml").read_text()
        rule = re.search(r"path: (\^/web/\S+)", config).group(1)
        for path in ("/web/search", "/web/image", "/web/food"):
            self.assertRegex(path, rule)
        self.assertNotRegex("/web/health", rule)


if __name__ == "__main__":
    unittest.main()
