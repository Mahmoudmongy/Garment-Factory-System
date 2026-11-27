"""Local development server for the garment factory app.

Serves static files from preview/ and exposes /api/* endpoints that call the same
Postgres functions Supabase would. **The shipped frontend no longer uses this**:
`preview/db.js` talks to PostgREST directly, in production and locally alike.

Keep it for what it is still good at: driving the UI against a local Postgres
without a Supabase project, and checking what a non-admin sees by setting
PREVIEW_AS to a profile id. The /api contract it mimics is defined by db.js.

Run: PREVIEW_AS=<profile-uuid> python tools/preview_server.py
"""
import json
import os
import re
import sys
from http.server import ThreadingHTTPServer, SimpleHTTPRequestHandler
from urllib.parse import urlparse, parse_qs

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))

import psycopg
from psycopg.rows import dict_row

DB_DSN = os.environ.get(
    "PREVIEW_DSN", "postgresql://postgres:postgres@127.0.0.1:55432/postgres"
)
PREVIEW_DIR = os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))), "preview")

# Modules served as their own <script> tag, so /app.js must not include them.
# Kept in step with server.js and tools/build-static.js.
STANDALONE = {"12-cut-orders.js", "30-reports.js", "34-help.js", "40-paging.js"}

# The preview acts as one fixed identity; the real app uses the JWT subject.
# PREVIEW_AS lets you check what a non-admin sees without a real Supabase login.
ADMIN_ID = "11111111-1111-1111-1111-111111111111"
PREVIEW_AS = os.environ.get("PREVIEW_AS", ADMIN_ID)

# The UI asks for tables and views by name, so the bridge must know which names
# exist. Reading them from the database at startup keeps this list from drifting
# away from the migrations — the old hardcoded copy went stale silently and every
# missing name surfaced as E_UNKNOWN_TABLE in the browser.
_SCHEMA_SQL = """
select table_name as name, table_type
  from information_schema.tables
 where table_schema = 'public'
"""


def _discover():
    with psycopg.connect(DB_DSN, autocommit=True) as conn:
        rows = conn.execute(_SCHEMA_SQL).fetchall()
    tables = {r[0] for r in rows if r[1] == 'BASE TABLE'}
    views = {r[0] for r in rows if r[1] == 'VIEW'}
    return tables, views


TABLES, VIEWS_DB = _discover()

# Friendly aliases the UI uses for its read models. A name that is already a real
# object needs no entry: `view('customers')` resolves to the view of that name.
VIEWS = {v: v for v in VIEWS_DB}
VIEWS.update({
    "orders": "v_ui_orders" if "v_ui_orders" in VIEWS_DB else "v_order_quantities",
    "order_stages": "v_ui_order_stages" if "v_ui_order_stages" in VIEWS_DB else "v_order_stage_progress",
    "bundles": "v_ui_bundles" if "v_ui_bundles" in VIEWS_DB else "v_order_stage_progress",
    "workers": "v_ui_workers" if "v_ui_workers" in VIEWS_DB else "v_worker_balances",
    "customers": "v_ui_customers" if "v_ui_customers" in VIEWS_DB else "v_customer_balances",
    "accounts": "v_ui_accounts" if "v_ui_accounts" in VIEWS_DB else "v_account_balances",
    "stock": "v_ui_stock" if "v_ui_stock" in VIEWS_DB else "v_supply_stock",
    "fabric": "v_ui_fabric" if "v_ui_fabric" in VIEWS_DB else "v_customer_fabric",
    "costing": "v_ui_costing" if "v_ui_costing" in VIEWS_DB else "v_order_quantities",
    "template_stages": "v_ui_template_stages" if "v_ui_template_stages" in VIEWS_DB else "v_template_stage_rates",
})
VIEWS = {k: v for k, v in VIEWS.items() if v in VIEWS_DB}

# Columns that may be used to filter a read. Anything else is ignored rather than
# interpolated into SQL.
FILTER_COLS = {"order_id", "customer_id", "bundle_id", "employee_id", "template_id",
               "delivery_id", "machine_id", "item_id", "warehouse_id", "code",
               "assignment_id", "production_order_id", "stage_code",
               "invoice_id", "payment_id", "purchase_invoice_id", "profile_id",
               "role_id"}


def connect(identity=None):
    conn = psycopg.connect(DB_DSN, row_factory=dict_row, autocommit=True)
    # SET does not accept bind parameters; set_config does.
    conn.execute("select set_config('request.jwt.claims', %s, false)",
                 (json.dumps({"sub": identity or PREVIEW_AS, "role": "authenticated"}),))
    return conn


class Handler(SimpleHTTPRequestHandler):
    def __init__(self, *a, **kw):
        super().__init__(*a, directory=PREVIEW_DIR, **kw)

    def log_message(self, fmt, *args):
        sys.stderr.write("%s\n" % (fmt % args))

    def end_headers(self):
        # The preview is edited live; a cached app.js silently serves stale UI.
        self.send_header("Cache-Control", "no-store, must-revalidate")
        super().end_headers()

    def identity(self):
        """Profile id from the Bearer token the UI sends, falling back to PREVIEW_AS.

        Without this every request ran as the same fixed identity, so a limited
        user looked identical to the admin and permission bugs could not surface.
        """
        header = self.headers.get("Authorization") or ""
        token = header[7:].strip() if header.lower().startswith("bearer ") else ""
        if token.startswith("local-"):
            token = token[len("local-"):]
        return token or PREVIEW_AS

    def _json(self, payload, status=200):
        body = json.dumps(payload, default=str, ensure_ascii=False).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        parsed = urlparse(self.path)
        if parsed.path == "/config.js" and os.environ.get("PREVIEW_LOCAL_CONFIG") == "1":
            return self._local_config()
        if parsed.path == "/app.js":
            return self._app_js()
        if parsed.path.startswith("/rest/v1/"):
            return self._rest_get(parsed)
        if parsed.path == "/api/view":
            return self._view(parse_qs(parsed.query))
        if parsed.path == "/api/table":
            return self._table(parse_qs(parsed.query))
        if parsed.path == "/api/meta":
            return self._meta()
        return super().do_GET()

    def do_POST(self):
        parsed = urlparse(self.path)
        length = int(self.headers.get("Content-Length") or 0)
        raw = self.rfile.read(length) if length else b"{}"
        try:
            payload = json.loads(raw or b"{}")
        except json.JSONDecodeError:
            return self._json({"error": "E_BAD_JSON"}, 400)

        if parsed.path == "/api/rpc":
            return self._rpc(payload)
        if parsed.path.startswith("/rest/v1/rpc/"):
            return self._rest_rpc(parsed.path.rsplit("/", 1)[-1], payload)
        if parsed.path.startswith("/auth/v1/token") and os.environ.get("PREVIEW_LOCAL_CONFIG") == "1":
            return self._local_token(parse_qs(parsed.query), payload)
        if parsed.path in ("/api/admin-create-user", "/functions/v1/admin-create-user"):
            return self._admin_create_user(payload)
        return self._json({"error": "E_NOT_FOUND"}, 404)

    # ------------------------------------------------------------ PostgREST bridge
    # The shipped frontend calls PostgREST (db.js), not /api/*. This is the smallest
    # honest subset of that protocol — `?col=eq.value` and `limit` — so the real UI
    # can be driven against local Postgres. Not a PostgREST reimplementation.
    READABLE = set(TABLES) | set(VIEWS.values())

    def _app_js(self):
        """The UI lives in preview/js/ as modules; a browser asking for /app.js
        still gets one file, exactly as server.js serves it in production.

        The standalone modules must be skipped here too. They open a block
        comment at the top and close it at the bottom, so concatenating them
        into app.js leaves a comment spanning the following module and the
        whole bundle fails to parse — while dist/, which is built by
        build-static.js, stays correct and hides the problem.
        """
        js_dir = os.path.join(PREVIEW_DIR, "js")
        names = sorted(
            n for n in os.listdir(js_dir)
            if n.endswith(".js") and n not in STANDALONE
        )
        body = "".join(
            open(os.path.join(js_dir, n), encoding="utf-8").read() for n in names
        ).encode("utf-8")
        self.send_response(200)
        self.send_header("Content-Type", "application/javascript; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def _local_config(self):
        """Points the shipped UI at this server instead of Supabase.

        Only when PREVIEW_LOCAL_CONFIG=1. The token endpoints below stand in for
        GoTrue, which does not exist locally; production always uses real auth.
        """
        body = (
            'window.OB_SUPABASE_URL = "";\n'
            'window.OB_SUPABASE_KEY = "local";\n'
            'window.OB_LOCAL = true;\n'
        ).encode()
        self.send_response(200)
        self.send_header("Content-Type", "application/javascript; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def _local_token(self, qs, payload):
        """Stand-in for GoTrue so the real UI can log in against local Postgres.

        Passwords are not verified here: local Postgres has no GoTrue to check
        them, and the point is to exercise screens, not to be an auth server.
        Anything that looks like a login succeeds as PREVIEW_AS.
        """
        username = str(payload.get("email") or "").split("@")[0]
        if not username:
            return self._json({"error": "invalid_grant", "error_description": "missing email"}, 400)
        try:
            with connect(self.identity()) as conn:
                profile = conn.execute(
                    "select id, username, display_name from public.profiles"
                    " where username = %s and is_active", (username,)).fetchone()
        except Exception as exc:
            return self._json({"error": "E_DB", "detail": str(exc)}, 500)
        if not profile:
            return self._json({"error": "invalid_grant",
                               "error_description": "Invalid login credentials"}, 400)
        return self._json({
            "access_token": "local-" + str(profile["id"]),
            "refresh_token": "local-" + str(profile["id"]),
            "expires_in": 3600,
            "user": {"id": str(profile["id"]), "email": username + "@factory.internal"},
        })

    def _rest_get(self, parsed):
        name = parsed.path[len("/rest/v1/"):].strip("/")
        if name not in self.READABLE:
            return self._json({"error": "E_UNKNOWN_TABLE", "name": name}, 400)

        where, params, limit = [], [], 500
        for key, values in parse_qs(parsed.query).items():
            if key == "limit":
                limit = min(int(values[0]), 5000)
                continue
            if key == "select" or key == "order":
                continue
            value = values[0]
            if value.startswith("eq."):
                where.append(f"{key} = %s")
                params.append(value[3:])
            elif value == "true" or value == "false":
                where.append(f"{key} = %s")
                params.append(value == "true")
            else:
                return self._json({"error": "E_UNSUPPORTED_FILTER", "filter": value}, 400)

        sql = f"select * from public.{name}"
        if where:
            sql += " where " + " and ".join(where)
        sql += f" limit {limit}"
        try:
            with connect(self.identity()) as conn:
                rows = conn.execute(sql, params).fetchall()
            return self._json(rows)
        except Exception as exc:
            return self._json({"error": "E_DB", "detail": str(exc)}, 500)

    def _rest_rpc(self, fn, payload):
        # db.js posts the arguments as the whole body, not wrapped in {fn,args}.
        return self._rpc({"fn": fn, "args": payload})

    def _view(self, qs):
        name = (qs.get("name") or [""])[0]
        table = VIEWS.get(name)
        if not table:
            return self._json({"error": "E_UNKNOWN_VIEW", "name": name}, 400)
        sql = f"select * from public.{table}"
        where, params = [], []
        # A filter the SQL layer does not know about must fail loudly, never be
        # dropped: dropping it returns every row (this is how the new-order screen
        # ended up showing all templates' stages).
        for key, values in qs.items():
            if key == "name":
                continue
            if key not in FILTER_COLS:
                return self._json({"error": "E_UNKNOWN_FILTER", "key": key}, 400)
            where.append(f"{key} = %s")
            params.append(values[0])
        if where:
            sql += " where " + " and ".join(where)
        sql += " limit 500"
        try:
            with connect(self.identity()) as conn:
                rows = conn.execute(sql, params).fetchall()
            return self._json({"rows": rows})
        except Exception as exc:  # surfaced to the UI so failures are never silent
            return self._json({"error": "E_DB", "detail": str(exc)}, 500)

    def _table(self, qs):
        name = (qs.get("name") or [""])[0]
        if name not in TABLES:
            return self._json({"error": "E_UNKNOWN_TABLE", "name": name}, 400)
        where, params = [], []
        for key, values in qs.items():
            if key == "name" or key not in FILTER_COLS:
                continue
            where.append(f"{key} = %s")
            params.append(values[0])
        sql = f"select * from public.{name}"
        if where:
            sql += " where " + " and ".join(where)
        sql += " limit 1000"
        try:
            with connect(self.identity()) as conn:
                rows = conn.execute(sql, params).fetchall()
            return self._json({"rows": rows})
        except Exception as exc:
            return self._json({"error": "E_DB", "detail": str(exc)}, 500)

    def _meta(self):
        try:
            with connect(self.identity()) as conn:
                perms = conn.execute(
                    "select code, group_ar, name_ar from public.permissions order by sort_order"
                ).fetchall()
                profile = conn.execute(
                    "select id, username, display_name, is_superuser from public.profiles where id = %s",
                    (PREVIEW_AS,),
                ).fetchone()
                stages = conn.execute(
                    "select name_ar, code, piece_price, depends_on, is_final "
                    "from public.stage_template_stages where template_id = "
                    "(select id from public.stage_templates where is_default limit 1) order by seq"
                ).fetchall()
                accts = conn.execute(
                    "select id, code, name from public.financial_accounts where is_active order by code"
                ).fetchall()
                roles = conn.execute(
                    "select r.key, r.name_ar,"
                    "       coalesce((select jsonb_agg(rp.perm_code order by rp.perm_code)"
                    "                   from public.role_permissions rp"
                    "                  where rp.role_key = r.key), '[]'::jsonb) as perms"
                    "  from public.roles r order by r.name_ar"
                ).fetchall()
            return self._json({"permissions": perms, "profile": profile,
                               "stages": stages, "accounts": accts, "roles": roles})
        except Exception as exc:
            return self._json({"error": "E_DB", "detail": str(exc)}, 500)

    def _admin_create_user(self, payload):
        """Local stand-in for the admin-create-user edge function.

        Production creates the Supabase Auth user with the service-role key and
        then calls rpc_create_profile with the caller's JWT. There is no GoTrue
        here, so this writes the auth.users row directly and then takes the same
        RPC path, which keeps the permission check and the audit row in the DB.
        """
        username = (payload.get("username") or "").strip()
        password = payload.get("password") or ""
        display = (payload.get("display_name") or "").strip() or username
        roles = payload.get("roles") or []
        employee = payload.get("employee_id")

        if payload.get("action") == "set-password":
            user_id = payload.get("user_id") or payload.get("id")
            if not user_id:
                return self._json({"error": "E_NOT_FOUND", "detail": "user_id"}, 400)
            if len(password) < 8:
                return self._json({"error": "E_PASSWORD_SHORT"}, 400)
            try:
                with connect(self.identity()) as conn:
                    row = conn.execute(
                        "update auth.users set encrypted_password = %s where id = %s"
                        " returning id", (password, user_id)).fetchone()
            except Exception as exc:
                return self._json({"error": "E_DB", "detail": str(exc)}, 500)
            if not row:
                return self._json({"error": "E_NOT_FOUND", "detail": "user"}, 404)
            return self._json({"ok": True, "id": str(row["id"])})

        if not re.fullmatch(r"[a-z0-9._-]{3,30}", username):
            return self._json({"error": "E_USERNAME_INVALID", "detail": username}, 400)
        if len(password) < 8:
            return self._json({"error": "E_PASSWORD_SHORT"}, 400)

        try:
            with connect(self.identity()) as conn:
                if conn.execute("select 1 from public.profiles where username = %s",
                                (username,)).fetchone():
                    return self._json({"error": "E_USERNAME_TAKEN", "detail": username}, 400)

                uid = conn.execute(
                    "insert into auth.users (email, encrypted_password) values (%s, %s)"
                    " returning id",
                    (f"{username}@factory.internal", password)).fetchone()["id"]
                try:
                    conn.execute(
                        "select public.rpc_create_profile(%s, %s, %s, %s, %s)",
                        (uid, username, display, employee, roles))
                except Exception:
                    # Mirrors the edge function: never leave a login behind with no
                    # profile, or the username is burned and the account is unusable.
                    conn.execute("delete from auth.users where id = %s", (uid,))
                    raise
            return self._json({"id": str(uid), "username": username})
        except psycopg.errors.RaiseException as exc:
            msg = str(exc).split("\n")[0]
            code, _, detail = msg.partition(" — ")
            return self._json({"error": code, "detail": detail or None}, 400)
        except psycopg.errors.UniqueViolation:
            # A leftover login with no profile would land here; treat it as taken.
            return self._json({"error": "E_USERNAME_TAKEN", "detail": username}, 400)
        except Exception as exc:
            return self._json({"error": "E_DB", "detail": str(exc)}, 500)

    def _rpc(self, payload):
        fn = payload.get("fn")
        args = payload.get("args") or {}
        if not fn or not fn.startswith("rpc_"):
            return self._json({"error": "E_UNKNOWN_RPC", "fn": fn}, 400)
        try:
            with connect(self.identity()) as conn:
                sig = conn.execute(
                    "select coalesce(p.proargnames, '{}') as names,"
                    "       coalesce(p.proargtypes::oid[], '{}') as types"
                    "  from pg_proc p join pg_namespace n on n.oid = p.pronamespace"
                    " where n.nspname = 'public' and p.proname = %s"
                    " order by p.oid desc limit 1", (fn,)).fetchone()
                if not sig:
                    return self._json({"error": "E_UNKNOWN_RPC", "fn": fn}, 400)

                # JSON numbers arrive as int/float, which Postgres types as
                # integer/double precision. Neither casts implicitly to numeric,
                # so every argument is cast to the type the function declares —
                # otherwise named-argument lookup fails with "no function matches".
                types = {}
                for name, oid in zip(sig["names"], sig["types"]):
                    types[name] = conn.execute(
                        "select format_type(%s::oid, null) as t", (oid,)).fetchone()["t"]

                parts, params = [], {}
                for k, v in args.items():
                    cast = types.get(k, "text")
                    if isinstance(v, list) and cast.endswith("[]"):
                        # Postgres array literals are not JSON: a list has to go
                        # through psycopg's array adapter, not json.dumps.
                        params[k] = [x if not isinstance(x, (dict, list)) else json.dumps(x, ensure_ascii=False) for x in v]
                    elif isinstance(v, (dict, list)):
                        params[k] = json.dumps(v, ensure_ascii=False)
                    else:
                        params[k] = v
                    parts.append(f"{k} => %({k})s::{cast}")
                sql = f"select public.{fn}({', '.join(parts)}) as result"
                row = conn.execute(sql, params).fetchone()
            # PostgREST returns the function's value as the response body itself,
            # not wrapped in {"result": ...}. Wrapping here made every caller read
            # undefined (r.id, r.code) and turned rpc_my_permissions into an object,
            # so the permission list broke for any non-superuser.
            return self._json(row["result"] if row else None)
        except psycopg.errors.RaiseException as exc:
            # PostgREST puts the SQLSTATE in `code`, the message in `message`, and
            # a raise's detail in `details` — and fn_raise carries the stable E_
            # code in that detail. Reading the fields beats splitting str(exc) on
            # an em-dash, which mis-split messages that contain one themselves
            # ("...والباقي 0 — مينفعش تقص 1") and dropped the code entirely.
            return self._json({
                "code": exc.sqlstate,
                "details": exc.diag.message_detail,
                "hint": None,
                "message": exc.diag.message_primary,
            }, 400)
        except Exception as exc:
            return self._json({"error": "E_DB", "detail": str(exc)}, 500)


def main():
    port = int(os.environ.get("PREVIEW_PORT", "12001"))
    server = ThreadingHTTPServer(("0.0.0.0", port), Handler)
    print(f"preview server on http://0.0.0.0:{port}  (db: {DB_DSN})")
    server.serve_forever()


if __name__ == "__main__":
    main()
