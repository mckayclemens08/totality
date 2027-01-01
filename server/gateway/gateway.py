"""The only way in to search. It checks a Totality sign-in, applies a limit per account, and passes the
search to SearXNG, which is never public. It keeps no record of what was searched: the only thing held
is a count per account, in memory, and nothing it logs contains a search.

It also looks up foods for Health (issue 304): names at USDA FoodData Central, whose key lives only here,
and barcodes at Open Food Facts, so neither database sees the person's device. Same rules: signed in,
counted, nothing kept."""
import base64
import hashlib
import hmac
import http.client
import json
import os
import re
import threading
import time
import urllib.error
import urllib.parse
import urllib.request
from email.utils import formatdate
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

MAX_BODY = 4_096
MAX_QUERY = 400
MAX_RESULTS = 40
MAX_IMAGE = 3_000_000
MAX_PAGE = 10
PER_MINUTE = 30
PER_DAY = 1_000
# A sign-out takes effect within this, so a token isn't checked with Supabase for every search.
SIGN_IN_SECONDS = 60
CATEGORIES = {"web": "general", "images": "images", "news": "news", "videos": "videos"}
TOKEN = re.compile(r"^[A-Za-z0-9._-]{1,4096}$")
JSON_HEADERS = {"Content-Type": "application/json", "Cache-Control": "no-store"}
MAX_FOOD_QUERY = 200
MAX_FOODS = 25
BARCODE = re.compile(r"^[0-9]{6,14}$")
USER_AGENT = "Totality/1.0 (https://usetotality.com)"
# USDA's nutrient IDs: energy in kcal (and the Atwater energies some foods use instead), protein, carbs, fat.
USDA_ENERGY = (1008, 2047, 2048)
USDA_ENERGY_KJ = 1062
USDA_PROTEIN, USDA_CARBS, USDA_FAT = 1003, 1005, 1004


def signature(secret, url):
    """What SearXNG's image proxy expects, so a thumbnail can only be one this gateway handed out."""
    return hmac.new(secret.encode(), url.encode(), hashlib.sha256).hexdigest()


def thumbnail(secret, url):
    if not isinstance(url, str) or not url.startswith(("http://", "https://")):
        return None
    return {"url": url, "signature": signature(secret, url)}


def trimmed(secret, answer):
    """Only what the app draws, and only links a browser should follow."""
    results = []
    for result in answer.get("results", []):
        if not isinstance(result, dict):
            continue
        url = result.get("url")
        if not isinstance(url, str) or not url.startswith(("http://", "https://")):
            continue
        host = urllib.parse.urlsplit(url).hostname
        if not host:
            continue
        results.append({
            "title": str(result.get("title") or host)[:300],
            "url": url,
            "site": host.removeprefix("www."),
            "snippet": str(result.get("content") or "")[:500],
            "thumbnail": thumbnail(secret, result.get("thumbnail") or result.get("img_src")),
        })
        if len(results) == MAX_RESULTS:
            break
    return {"results": results, "partial": bool(answer.get("unresponsive_engines"))}


def _number(value):
    try:
        number = float(value)
    except (TypeError, ValueError):
        return 0.0
    return number if number == number and 0 <= number < 100_000 else 0.0


def _name(text):
    """USDA's branded names are in capitals; those read better as titles."""
    text = " ".join(str(text or "").split())[:200]
    return text.title() if text.isupper() else text


def _serving(name, grams):
    grams = _number(grams)
    name = " ".join(str(name or "").split())[:80]
    return {"name": name, "grams": round(grams, 2)} if name and 0 < grams <= 5_000 else None


def usda_food(found):
    """One USDA search result as Health's food, per 100 g, or None if it has no usable numbers."""
    values = {}
    for nutrient in found.get("foodNutrients") or []:
        if isinstance(nutrient, dict):
            values.setdefault(nutrient.get("nutrientId"), _number(nutrient.get("value")))
    energy = next((values[key] for key in USDA_ENERGY if values.get(key)), 0.0)
    if not energy and values.get(USDA_ENERGY_KJ):
        energy = values[USDA_ENERGY_KJ] / 4.184
    per100g = {
        "kilocalories": round(energy, 1), "protein": round(values.get(USDA_PROTEIN, 0.0), 2),
        "carbs": round(values.get(USDA_CARBS, 0.0), 2), "fat": round(values.get(USDA_FAT, 0.0), 2),
    }
    if not any(per100g.values()) or not found.get("fdcId") or not found.get("description"):
        return None
    servings = []
    if str(found.get("servingSizeUnit") or "").lower() in ("g", "grm", "ml", "mlt"):
        size = _number(found.get("servingSize"))
        label = found.get("householdServingFullText") or f"{size:g} g"
        servings.append(_serving(label, size))
    for measure in (found.get("foodMeasures") or [])[:8]:
        if isinstance(measure, dict) and measure.get("disseminationText") != "Quantity not specified":
            servings.append(_serving(measure.get("disseminationText"), measure.get("gramWeight")))
    brand = found.get("brandName") or found.get("brandOwner")
    return {
        "id": f"usda.{int(found['fdcId'])}", "name": _name(found["description"]),
        "brand": _name(brand) if brand else None, "per100g": per100g,
        "servings": [serving for serving in servings if serving][:6], "source": "usda",
    }


def off_food(product, code=None):
    """One Open Food Facts product as Health's food, per 100 g, or None if it has no usable numbers."""
    nutriments = product.get("nutriments") or {}
    energy = _number(nutriments.get("energy-kcal_100g"))
    if not energy and nutriments.get("energy_100g"):
        energy = _number(nutriments.get("energy_100g")) / 4.184
    per100g = {
        "kilocalories": round(energy, 1), "protein": round(_number(nutriments.get("proteins_100g")), 2),
        "carbs": round(_number(nutriments.get("carbohydrates_100g")), 2), "fat": round(_number(nutriments.get("fat_100g")), 2),
    }
    code = str(code or product.get("code") or "")
    name = product.get("product_name")
    if not any(per100g.values()) or not BARCODE.match(code) or not name:
        return None
    serving = _serving(product.get("serving_size"), product.get("serving_quantity"))
    brands = product.get("brands") or ""
    # The newer search service sends brands as a list; the product API sends one string.
    first = brands[0] if isinstance(brands, list) and brands else brands
    # It also puts a language in front of some, as in "xx:Chiquita".
    brand = re.sub(r"^[a-z]{2}:", "", (first if isinstance(first, str) else "").split(",")[0].strip())
    return {
        "id": f"off.{code}", "name": _name(name), "brand": brand[:100] or None, "per100g": per100g,
        "servings": [serving] if serving else [], "source": "openFoodFacts",
    }


def blocklist(file):
    """The weekly blocking list, the same for everyone, so no sign-in is asked for or logged. NOT DEPLOYED:
    it answers 404 until BLOCKLIST_FILE names a list, and the app keeps the one it shipped with."""
    try:
        with open(file, "rb") as source:
            body = source.read()
            made = formatdate(os.fstat(source.fileno()).st_mtime, usegmt=True)
    except (OSError, TypeError):
        return 404, JSON_HEADERS, b"{}"
    return 200, {**JSON_HEADERS, "Last-Modified": made}, body


class Limiter:
    """Counts per account, in memory. A restart forgets them, which is harmless."""

    def __init__(self, clock):
        self.clock = clock
        self.lock = threading.Lock()
        self.minutes = {}
        self.days = {}

    def allow(self, account):
        now = self.clock()
        minute, day = int(now // 60), int(now // 86_400)
        with self.lock:
            self.minutes = {key: value for key, value in self.minutes.items() if key[1] == minute}
            self.days = {key: value for key, value in self.days.items() if key[1] == day}
            if self.minutes.get((account, minute), 0) >= PER_MINUTE or self.days.get((account, day), 0) >= PER_DAY:
                return False
            self.minutes[(account, minute)] = self.minutes.get((account, minute), 0) + 1
            self.days[(account, day)] = self.days.get((account, day), 0) + 1
            return True


def account_from(user, token):
    """The account behind a sign-in Supabase has accepted, or None if the account has two-factor on and this
    sign-in is only a password (docs/two-factor-security.md). `aal2` in the token means a code was given."""
    if any(factor.get("status") == "verified" for factor in user.get("factors") or []) and not gave_code(token):
        return None
    return user.get("id")


def gave_code(token):
    try:
        part = token.split(".")[1]
        return json.loads(base64.urlsafe_b64decode(part + "=" * (-len(part) % 4))).get("aal") == "aal2"
    except (IndexError, ValueError, AttributeError):
        return False


class Gateway:
    """No sockets in here, so every rule can be tested. `check_sign_in` returns an account ID or None,
    and raises if Supabase can't be reached. `search` and `fetch_image` talk to SearXNG."""

    def __init__(self, check_sign_in, search, fetch_image, secret, clock=time.time, find_food=None):
        self.check_sign_in = check_sign_in
        self.search = search
        self.fetch_image = fetch_image
        # `find_food(kind, value)` takes "query" or "barcode" and returns Health's foods.
        self.find_food = find_food
        self.secret = secret
        self.clock = clock
        self.limiter = Limiter(clock)
        self.lock = threading.Lock()
        self.signed_in = {}

    def account(self, authorization):
        if not authorization or not authorization.startswith("Bearer "):
            return None
        token = authorization.removeprefix("Bearer ")
        if not TOKEN.match(token):
            return None
        # Hashed, so no usable token sits in memory longer than the request.
        key = hashlib.sha256(token.encode()).hexdigest()
        now = self.clock()
        with self.lock:
            known = self.signed_in.get(key)
        if known and known[1] > now:
            return known[0]
        account = self.check_sign_in(token)
        # A password-only sign-in stops counting the moment two-factor is turned on, so it's asked about every time.
        if account and gave_code(token):
            with self.lock:
                if len(self.signed_in) > 2_000:
                    self.signed_in.clear()
                self.signed_in[key] = (account, now + SIGN_IN_SECONDS)
        return account

    def handle(self, method, path, authorization, body):
        """Returns status, headers, and body."""
        if method == "GET" and path == "/web/health":
            return 200, JSON_HEADERS, b"{}"
        if method == "GET" and path == "/web/blocklist":
            return blocklist(os.environ.get("BLOCKLIST_FILE"))
        if path not in ("/web/search", "/web/image", "/web/food"):
            return 404, JSON_HEADERS, b"{}"
        if method != "POST":
            return 405, JSON_HEADERS, b"{}"
        if len(body) > MAX_BODY:
            return 413, JSON_HEADERS, b"{}"
        try:
            account = self.account(authorization)
            if not account:
                return 401, JSON_HEADERS, b"{}"
            try:
                request = json.loads(body)
            except ValueError:
                return 400, JSON_HEADERS, b"{}"
            if not isinstance(request, dict):
                return 400, JSON_HEADERS, b"{}"
            if path == "/web/image":
                return self.image(request)
            if path == "/web/food":
                return self.food(account, request)
            return self.searched(account, request)
        except (OSError, ValueError, http.client.HTTPException):
            return 502, JSON_HEADERS, b"{}"

    def searched(self, account, request):
        query = request.get("query")
        category = request.get("category", "web")
        page = request.get("page", 1)
        safety = request.get("safety", 1)
        valid = (
            isinstance(query, str) and 0 < len(query.strip()) <= MAX_QUERY
            and category in CATEGORIES
            and type(page) is int and 1 <= page <= MAX_PAGE
            and type(safety) is int and 0 <= safety <= 2
        )
        if not valid:
            return 400, JSON_HEADERS, b"{}"
        if not self.limiter.allow(account):
            return 429, JSON_HEADERS, b"{}"
        answer = self.search(query.strip(), CATEGORIES[category], page, safety)
        # A reply with no list of results is a failure upstream, not a search that found nothing.
        if not isinstance(answer, dict) or not isinstance(answer.get("results"), list):
            return 502, JSON_HEADERS, b"{}"
        return 200, JSON_HEADERS, json.dumps(trimmed(self.secret, answer)).encode()

    def food(self, account, request):
        query, barcode = request.get("query"), request.get("barcode")
        if self.find_food is None:
            return 404, JSON_HEADERS, b"{}"
        if isinstance(query, str) and 0 < len(query.strip()) <= MAX_FOOD_QUERY and barcode is None:
            kind, value = "query", query.strip()
        elif isinstance(barcode, str) and BARCODE.match(barcode) and query is None:
            kind, value = "barcode", barcode
        else:
            return 400, JSON_HEADERS, b"{}"
        if not self.limiter.allow(account):
            return 429, JSON_HEADERS, b"{}"
        foods = [food for food in self.find_food(kind, value) if food][:MAX_FOODS]
        return 200, JSON_HEADERS, json.dumps({"foods": foods}).encode()

    def image(self, request):
        url, given = request.get("url"), request.get("signature")
        if not isinstance(url, str) or not isinstance(given, str):
            return 400, JSON_HEADERS, b"{}"
        if not hmac.compare_digest(signature(self.secret, url), given):
            return 403, JSON_HEADERS, b"{}"
        kind, data = self.fetch_image(url, given)
        if not kind.startswith("image/") or kind.startswith("image/svg") or len(data) > MAX_IMAGE:
            return 502, JSON_HEADERS, b"{}"
        return 200, {"Content-Type": kind, "Cache-Control": "no-store"}, data


def live_gateway():
    """The real connections, from the environment."""
    supabase = os.environ["SUPABASE_URL"].rstrip("/")
    public_key = os.environ["SUPABASE_ANON_KEY"]
    secret = os.environ["SEARXNG_SECRET"]
    searxng = os.environ.get("SEARXNG_URL", "http://searxng:8080")

    def check_sign_in(token):
        headers = {"Authorization": f"Bearer {token}", "apikey": public_key}
        try:
            with urllib.request.urlopen(urllib.request.Request(f"{supabase}/auth/v1/user", headers=headers), timeout=6) as reply:
                return account_from(json.load(reply), token)
        except urllib.error.HTTPError as error:
            if error.code in (401, 403):
                return None
            raise

    def search(query, category, page, safety):
        form = urllib.parse.urlencode({
            "q": query, "categories": category, "pageno": page, "safesearch": safety, "format": "json",
        }).encode()
        with urllib.request.urlopen(urllib.request.Request(f"{searxng}/search", form), timeout=12) as reply:
            return json.load(reply)

    def fetch_image(url, given):
        address = f"{searxng}/image?" + urllib.parse.urlencode({"url": url, "h": given})
        with urllib.request.urlopen(address, timeout=8) as reply:
            return reply.headers.get_content_type(), reply.read(MAX_IMAGE + 1)

    usda_key = os.environ.get("FDC_API_KEY", "")

    def fetch_json(url, body=None, timeout=10):
        headers = {"User-Agent": USER_AGENT, "Accept": "application/json"}
        if body is not None:
            headers["Content-Type"] = "application/json"
            body = json.dumps(body).encode()
        with urllib.request.urlopen(urllib.request.Request(url, body, headers), timeout=timeout) as reply:
            return json.load(reply)

    def usda(query, data_types):
        address = "https://api.nal.usda.gov/fdc/v1/foods/search?" + urllib.parse.urlencode({"api_key": usda_key})
        answer = fetch_json(address, {"query": query, "pageSize": MAX_FOODS, "dataType": data_types})
        return answer.get("foods") or []

    fields = "code,product_name,brands,nutriments,serving_size,serving_quantity"

    def find_food(kind, value):
        if kind == "barcode":
            address = f"https://world.openfoodfacts.org/api/v2/product/{value}.json?" + urllib.parse.urlencode({"fields": fields})
            try:
                answer = fetch_json(address)
            except urllib.error.HTTPError as error:
                if error.code != 404:
                    raise
                answer = {}
            found = off_food(answer.get("product") or {}, value) if answer.get("status") == 1 else None
            if found or not usda_key:
                return [found]
            # Open Food Facts doesn't know it: USDA's branded foods carry their UPC.
            for item in usda(value, ["Branded"]):
                if str(item.get("gtinUpc") or "").lstrip("0") == value.lstrip("0"):
                    return [usda_food(item)]
            return []
        if usda_key:
            return [usda_food(item) for item in usda(value, ["Foundation", "SR Legacy", "Survey (FNDDS)", "Branded"])]
        # No USDA key on this server yet: Open Food Facts' search service. Its old cgi search answered
        # 503 for days (walkthrough 2026-12-13), so it's only the fallback now.
        try:
            address = "https://search.openfoodfacts.org/search?" + urllib.parse.urlencode({
                "q": value, "page_size": MAX_FOODS, "fields": fields,
            })
            # A short wait, so this and the fallback together fit inside the request's own 15 s.
            answer = fetch_json(address, timeout=5)
            hits = answer.get("hits") if isinstance(answer, dict) else None
            if not isinstance(hits, list):
                raise ValueError("unexpected search answer")
            return [off_food(product) for product in hits if isinstance(product, dict)]
        except (urllib.error.URLError, http.client.HTTPException, TimeoutError, ValueError):
            address = "https://world.openfoodfacts.org/cgi/search.pl?" + urllib.parse.urlencode({
                "search_terms": value, "search_simple": 1, "json": 1, "page_size": MAX_FOODS, "fields": fields,
            })
            return [off_food(product) for product in fetch_json(address).get("products") or []]

    return Gateway(check_sign_in, search, fetch_image, secret, find_food=find_food)


def serve(gateway, port):
    class Handler(BaseHTTPRequestHandler):
        protocol_version = "HTTP/1.1"
        timeout = 15

        def reply(self):
            try:
                length = int(self.headers.get("Content-Length") or 0)
            except ValueError:
                length = MAX_BODY + 1
            # An oversized body is refused unread, so the connection can't be reused after it.
            if length > MAX_BODY:
                self.close_connection = True
                body = bytes(MAX_BODY + 1)
            else:
                body = self.rfile.read(length)
            status, headers, content = gateway.handle(self.command, self.path, self.headers.get("Authorization"), body)
            self.send_response(status)
            for name, value in headers.items():
                self.send_header(name, value)
            self.send_header("Content-Length", str(len(content)))
            self.end_headers()
            self.wfile.write(content)

        do_GET = do_POST = do_PUT = do_DELETE = reply

        def log_message(self, format, *args):
            """Silent, because a request line is the one place a search could end up in a log."""

    ThreadingHTTPServer(("0.0.0.0", port), Handler).serve_forever()


if __name__ == "__main__":
    serve(live_gateway(), int(os.environ.get("PORT", "8080")))
