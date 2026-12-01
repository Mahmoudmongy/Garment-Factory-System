#!/usr/bin/env python3
"""Guard that Preview cannot inherit the Production Supabase configuration."""
import os
import pathlib
import re
import sys

ROOT = pathlib.Path(__file__).resolve().parent.parent
PRODUCTION_REF = "xfttxitgwqvqztssbxra"
PRODUCTION_URL = f"https://{PRODUCTION_REF}.supabase.co"
problems = []

source_config = (ROOT / "preview" / "config.js").read_text(encoding="utf-8")
if PRODUCTION_URL in source_config or "sb_publishable_" in source_config:
    problems.append("preview/config.js must not contain a project URL or publishable key")
if not re.search(r'OB_SUPABASE_URL\s*=\s*""', source_config):
    problems.append("preview/config.js must start with an empty Supabase URL")
if not re.search(r'OB_SUPABASE_KEY\s*=\s*""', source_config):
    problems.append("preview/config.js must start with an empty Supabase key")

build = (ROOT / "tools" / "build-static.js").read_text(encoding="utf-8")
helper = (ROOT / "tools" / "preview_config.js").read_text(encoding="utf-8")
workflow = (ROOT / ".github" / "workflows" / "deploy-cloudflare.yml").read_text(encoding="utf-8")
docs = (ROOT / "docs" / "DEPLOY_CLOUDFLARE.md").read_text(encoding="utf-8")
local_server = (ROOT / "tools" / "preview_server.py").read_text(encoding="utf-8")
manual_deploy = (ROOT / "tools" / "deploy-cloudflare.sh").read_text(encoding="utf-8")

if "buildSupabaseConfig" not in build:
    problems.append("static build must generate config.js through buildSupabaseConfig")
for token in ("SUPABASE_TEST_PROJECT_REF", "SUPABASE_TEST_PUBLISHABLE_KEY",
              "SUPABASE_PRODUCTION_PUBLISHABLE_KEY", "SUPABASE_CONFIGURED"):
    if token not in workflow:
        problems.append(f"deploy workflow is missing the isolated target guard: {token}")
if "--static-only" not in workflow:
    problems.append("deploy workflow must use static-only smoke when Testing is not configured")
if "SUPABASE_TEST_PROJECT_REF" not in docs or "fail-closed" not in docs:
    problems.append("Cloudflare deployment docs must explain Testing configuration and fail-closed Preview")
if 'if parsed.path == "/config.js":' not in local_server or "PREVIEW_LOCAL_CONFIG" in local_server:
    problems.append("local Postgres preview must always serve OB_LOCAL config, never the static Supabase config")
if "PRODUCTION_PROJECT_REF" not in helper or "target === 'preview'" not in helper:
    problems.append("build helper must explicitly distinguish Preview from Production")
if 'TARGET="${BUILD_TARGET:-}"' not in manual_deploy:
    problems.append("manual deploy must require an explicit BUILD_TARGET")
for token in ("SUPABASE_PRODUCTION_PUBLISHABLE_KEY", "SUPABASE_TEST_PROJECT_REF",
              "SUPABASE_TEST_PUBLISHABLE_KEY", "--static-only", "--expected-supabase-url"):
    if token not in manual_deploy:
        problems.append(f"manual deploy is missing target isolation guard: {token}")
if 'WORKER="${CF_WORKER_NAME:-gfs}"' in manual_deploy:
    problems.append("manual Preview must not default to the Production Worker")
if 'WORKER="${CF_WORKER_NAME:-garment-factory-system-preview}"' not in manual_deploy:
    problems.append("manual Preview must default to the dedicated shared Preview Worker")
if 'if [[ "$WORKER" != "gfs" ]]' not in manual_deploy:
    problems.append("manual Production deploy must be restricted to the canonical gfs Worker")
if 'if [[ "$WORKER" != "garment-factory-system-preview" ]]' not in manual_deploy:
    problems.append("manual Preview deploy must be restricted to the shared Preview Worker")

dist_config = ROOT / "dist" / "config.js"
if dist_config.exists():
    config = dist_config.read_text(encoding="utf-8")
    url_match = re.search(r'OB_SUPABASE_URL\s*=\s*"([^"]*)"', config)
    key_match = re.search(r'OB_SUPABASE_KEY\s*=\s*"([^"]*)"', config)
    url = url_match.group(1) if url_match else ""
    key = key_match.group(1) if key_match else ""
    target = os.environ.get("BUILD_TARGET", "preview")
    if not url_match or not key_match:
        problems.append("dist/config.js must declare both Supabase settings")
    elif target == "preview":
        ref = os.environ.get("SUPABASE_TEST_PROJECT_REF", "").strip()
        if not url and not key and not ref:
            pass
        elif not ref or not url or not key:
            problems.append("Preview dist/config.js has partial Testing configuration")
        elif ref == PRODUCTION_REF or url != f"https://{ref}.supabase.co":
            problems.append("Preview dist/config.js does not match the dedicated Testing project ref")
    elif target == "production":
        if url != PRODUCTION_URL or not key:
            problems.append("Production dist/config.js must use the fixed Garment Factory Production URL and a publishable key")
    else:
        problems.append("BUILD_TARGET must be preview or production")
    if "service_role" in key.lower() or key.startswith("sb_secret_"):
        problems.append("dist/config.js must never contain a service_role/secret key")

if problems:
    for problem in problems:
        print("ERROR:", problem)
    sys.exit(1)

print("Preview Supabase isolation contract passed.")
