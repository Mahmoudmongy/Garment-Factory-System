#!/usr/bin/env python3
"""Guard that every Cloudflare Worker target uses the canonical Production Supabase project."""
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
manual_deploy = (ROOT / "tools" / "deploy-cloudflare.sh").read_text(encoding="utf-8")

if "buildSupabaseConfig" not in build:
    problems.append("static build must generate config.js through buildSupabaseConfig")
for token in ("SUPABASE_PRODUCTION_PUBLISHABLE_KEY", "SUPABASE_URL", "SUPABASE_PUBLISHABLE_KEY"):
    if token not in workflow:
        problems.append(f"deploy workflow is missing the Production Supabase configuration: {token}")
if "SUPABASE_TEST_PROJECT_REF" in workflow or "SUPABASE_TEST_PUBLISHABLE_KEY" in workflow:
    problems.append("Cloudflare workflow must not configure a separate Testing Supabase project")
if "workflow_dispatch:" not in workflow or "default: preview" not in workflow or "- production" not in workflow:
    problems.append("Cloudflare workflow must expose an explicit preview/production dispatch choice")
production_gate = "if: github.event_name == 'workflow_dispatch' && inputs.target == 'production' && github.actor == 'Mahmoudmongy' && github.ref == 'refs/heads/main'"
if production_gate not in workflow:
    problems.append("Production deployment must require owner dispatch from main with target=production")
preview_gate = "if: github.event_name == 'pull_request' || github.event_name == 'push' || (github.event_name == 'workflow_dispatch' && inputs.target == 'preview')"
if preview_gate not in workflow:
    problems.append("Preview must run for PR/main and explicit preview dispatch only")
if "if: github.event_name == 'push' && vars.PRODUCTION_AUTO_DEPLOY_ENABLED == 'true'" in workflow:
    problems.append("Production must never deploy automatically on push")
if "WORKER_NAME: garment-factory-system-preview" not in workflow:
    problems.append("all Preview deployments must target the one shared garment-factory-system-preview Worker")
if "format('garment-factory-system-pr-" in workflow or "garment-factory-system-pr-${" in workflow:
    problems.append("Preview workflow must never create per-PR Workers")
if "group: garment-factory-system-preview" not in workflow or "cancel-in-progress: false" not in workflow:
    problems.append("shared Preview deployments must be serialized without cancelling the active deployment")
if "refs/pull/" not in workflow or "Reject stale Preview commits" not in workflow:
    problems.append("Preview workflow must reject stale PR commits before deployment")
if "PR_MERGE_SHA" not in workflow or "refs/pull/${PR_NUMBER}/merge" not in workflow:
    problems.append("Preview workflow must reject stale PR merge commits when the main base changes")
if "refs/heads/main" not in workflow:
    problems.append("Preview workflow must reject stale main commits before deployment")
if "environment:\n      name: production" not in workflow:
    problems.append("Production deploy job must use the protected production Environment")
if "PRODUCTION_AUTO_DEPLOY_ENABLED" in workflow or "PRODUCTION_AUTO_DEPLOY_ENABLED" in docs:
    problems.append("Production auto-deploy variable must not be used")
if "git ls-remote" not in workflow or "GITHUB_SHA" not in workflow:
    problems.append("Production deploy must reject an approval if main has advanced beyond the approved commit")
if "--expected-supabase-url" not in workflow:
    problems.append("deployed Worker smoke test must assert the exact Production Supabase URL")
if "SUPABASE_TEST_PROJECT_REF" in docs or "SUPABASE_TEST_PUBLISHABLE_KEY" in docs:
    problems.append("Cloudflare deployment docs must not instruct use of a separate Testing project")
for token in ("Production", "Publishable Key", "workflow_dispatch", "Mahmoudmongy", "Required reviewers"):
    if token not in docs:
        problems.append(f"Cloudflare deployment docs must explain {token}")
if "BUILD_TARGET=production" in manual_deploy:
    problems.append("manual deploy script must not offer a Production deployment path")
for token in ("SUPABASE_PRODUCTION_PUBLISHABLE_KEY", "garment-factory-system-preview", "--expected-supabase-url"):
    if token not in manual_deploy:
        problems.append(f"manual Preview script is missing the Production-backed Preview guard: {token}")
if "garment-factory-system-pr-" in manual_deploy:
    problems.append("manual Preview script must use only the shared Preview Worker")
if "PRODUCTION_SUPABASE_URL" not in helper or "target === 'preview'" not in helper:
    problems.append("build helper must validate the fixed Production project for Preview")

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
    elif target == "preview" and not url and not key:
        # Allowed for local static-only builds; the Cloudflare workflow requires credentials.
        pass
    elif url != PRODUCTION_URL or not key:
        problems.append(f"{target} dist/config.js must use the fixed Production URL and a publishable key")
    if "service_role" in key.lower() or key.startswith("sb_secret_"):
        problems.append("dist/config.js must never contain a service_role/secret key")

if problems:
    for problem in problems:
        print("ERROR:", problem)
    sys.exit(1)

print("Cloudflare Production Supabase and approval-gate contract passed.")
