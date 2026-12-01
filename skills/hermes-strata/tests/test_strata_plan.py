#!/usr/bin/env python3
"""Regression tests for strata_plan.py.

These cover the defects found reviewing v2.5.0 (PR #1):

  1. sampling collapsed to a single strategy (P1)
  2. v2.4 bundle.json raised TypeError on load (P1)
  3. `--project-path` threshold_overrides never reached the judge (P1)
  4. Japanese/Korean steps always scored 0.0 (P1)
  5. step extraction counted non-"Implementation steps" sections (P2)
  6. README listed template names that did not exist (P2)

Stdlib only (unittest) — Python 3.10+, matching the rest of the repo.

Run:
    python3 -m unittest discover -s skills/hermes-strata/tests -v
    python3 skills/hermes-strata/tests/test_strata_plan.py
"""
from __future__ import annotations

import importlib.util
import json
import os
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[3]
SCRIPT = REPO_ROOT / "skills" / "hermes-strata" / "scripts" / "strata_plan.py"


def _load_module():
    """Import strata_plan.py as a module (it is not on sys.path)."""
    name = "strata_plan_under_test"
    spec = importlib.util.spec_from_file_location(name, SCRIPT)
    assert spec and spec.loader
    mod = importlib.util.module_from_spec(spec)
    # dataclasses resolves annotations through sys.modules — register first.
    sys.modules[name] = mod
    spec.loader.exec_module(mod)
    return mod


strata_plan = _load_module()


class StrataPlanTestCase(unittest.TestCase):
    """Base class: each test runs in its own temp cwd."""

    def setUp(self) -> None:
        self._orig_cwd = os.getcwd()
        self.tmp = tempfile.TemporaryDirectory()
        self.workdir = Path(self.tmp.name)
        os.chdir(self.workdir)

    def tearDown(self) -> None:
        os.chdir(self._orig_cwd)
        self.tmp.cleanup()

    # ── helpers ──────────────────────────────────────────────────────────
    def run_cli(self, *args: str) -> subprocess.CompletedProcess:
        return subprocess.run(
            [sys.executable, str(SCRIPT), *args],
            cwd=str(self.workdir),
            capture_output=True,
            text=True,
        )

    def judge(self, plan_text: str, outcome: str, *extra: str) -> dict:
        """Run `judge` on a plan and return the parsed Judgment dict."""
        plan_path = self.workdir / "plan.md"
        plan_path.write_text(plan_text, encoding="utf-8")
        proc = self.run_cli("judge", str(plan_path), "--outcome", outcome, *extra)
        self.assertEqual(proc.returncode, 0, msg=f"judge failed: {proc.stderr}")
        # judge prints the Judgment JSON, then a "Logged to ..." line.
        start = proc.stdout.index("{")
        payload, _ = json.JSONDecoder().raw_decode(proc.stdout[start:])
        return payload

    def sample_tags(self, intent: str, n: int = 4) -> list[str]:
        proc = self.run_cli("sample", intent, "-n", str(n))
        self.assertEqual(proc.returncode, 0, msg=f"sample failed: {proc.stderr}")
        bundles = sorted((self.workdir / ".strata-plans").glob("bundle-*.json"))
        self.assertTrue(bundles, msg="sample wrote no bundle")
        bundle = json.loads(bundles[-1].read_text(encoding="utf-8"))
        return [c["tag"] for c in bundle["cards"]]


class TestSamplingDiversity(StrataPlanTestCase):
    """Defect 1 — `sample -n 4` must yield >= 3 distinct strategies."""

    def test_auto_sampling_yields_three_distinct_strategies(self):
        for intent in (
            "add OAuth to login flow",
            "debug why the server crashes",
            "schema migration for the orders table",
        ):
            with self.subTest(intent=intent):
                tags = self.sample_tags(intent, n=4)
                self.assertGreaterEqual(
                    len(set(tags)), 3,
                    msg=f"expected >= 3 distinct strategies for {intent!r}, got {tags}",
                )

    def test_sampling_yields_at_least_as_many_cards_as_requested(self):
        tags = self.sample_tags("refactor the auth module", n=4)
        self.assertEqual(len(tags), 4)

    def test_sampling_does_not_collapse_for_fix_intent(self):
        # "fix" used to map to a single template (minimal only).
        tags = self.sample_tags("fix the broken login button", n=3)
        self.assertGreaterEqual(len(set(tags)), 3, msg=f"got {tags}")

    def test_auto_pool_always_has_three_distinct_templates(self):
        for category in strata_plan.INTENT_KEYWORD_ALIASES:
            with self.subTest(category=category):
                pool = strata_plan._auto_pool(category)
                self.assertGreaterEqual(len({c["tag"] for c in pool}), 3)


class TestLegacyBundleCompatibility(StrataPlanTestCase):
    """Defect 2 — a v2.4 bundle.json must still load."""

    LEGACY_BUNDLE = {
        "intent": "old",
        "created_at": "2026-01-01T00:00:00",
        "template": "default",
        "cards": [
            {
                "tag": "minimal",
                "one_liner": "x",
                "tradeoff": "y",
                "risk": "low",
                "steps": ["a"],
                "best_for": ["fix"],          # v2.4 field, removed in v2.5
            }
        ],
    }

    def test_legacy_bundle_loads_without_typeerror(self):
        plans_dir = self.workdir / ".strata-plans"
        plans_dir.mkdir(parents=True, exist_ok=True)
        bundle_path = plans_dir / "bundle-legacy.json"
        bundle_path.write_text(json.dumps(self.LEGACY_BUNDLE), encoding="utf-8")

        proc = self.run_cli("pick", str(bundle_path), "--auto-select", "first")
        self.assertEqual(proc.returncode, 0, msg=f"pick failed: {proc.stderr}")
        self.assertNotIn("TypeError", proc.stdout + proc.stderr)
        self.assertIn("Plan saved:", proc.stdout)

    def test_legacy_bundle_card_fields_are_preserved(self):
        card = strata_plan._card_from_dict(self.LEGACY_BUNDLE["cards"][0])
        self.assertEqual(card.tag, "minimal")
        self.assertEqual(card.steps, ["a"])
        self.assertFalse(hasattr(card, "best_for"))

    def test_current_bundle_still_round_trips(self):
        self.run_cli("sample", "add retry logic", "-n", "3")
        bundles = sorted((self.workdir / ".strata-plans").glob("bundle-*.json"))
        self.assertTrue(bundles)
        obj = strata_plan._load_bundle_obj(bundles[-1])
        self.assertGreaterEqual(len(obj.cards), 3)


class TestProjectPathThreshold(StrataPlanTestCase):
    """Defect 3 — `--project-path` config must reach the judge."""

    def _project_with_threshold(self, threshold: float = 0.95) -> Path:
        proj = self.workdir / "proj"
        (proj / ".hermes").mkdir(parents=True, exist_ok=True)
        (proj / ".hermes" / "strata-config.json").write_text(
            json.dumps({"threshold_overrides": {"default": threshold}}), encoding="utf-8")
        return proj

    def test_threshold_override_applies(self):
        proj = self._project_with_threshold(0.95)
        plan = "# Plan: t\n\n## Implementation steps\n- alpha beta gamma delta\n"
        judgment = self.judge(plan, "alpha beta gamma delta", "--project-path", str(proj))
        self.assertAlmostEqual(judgment["threshold"], 0.95)

    def test_default_threshold_used_without_project_path(self):
        plan = "# Plan: t\n\n## Implementation steps\n- alpha beta gamma delta\n"
        judgment = self.judge(plan, "alpha beta gamma delta")
        self.assertAlmostEqual(judgment["threshold"], 0.60)

    def test_explicit_threshold_flag_still_wins(self):
        proj = self._project_with_threshold(0.95)
        plan = "# Plan: t\n\n## Implementation steps\n- alpha beta gamma delta\n"
        judgment = self.judge(plan, "alpha beta gamma delta",
                              "--project-path", str(proj), "--threshold", "0.10")
        self.assertAlmostEqual(judgment["threshold"], 0.10)

    def test_score_is_computed_against_the_outcome(self):
        proj = self._project_with_threshold(0.95)
        plan = "# Plan: t\n\n## Implementation steps\n- alpha beta gamma delta\n"
        judgment = self.judge(plan, "nothing relevant happened here",
                              "--project-path", str(proj))
        self.assertEqual(judgment["score"], 0.0)
        self.assertEqual(judgment["steps_total"], 1)
        self.assertEqual(judgment["steps_addressed"], 0)


class TestCjkScoring(StrataPlanTestCase):
    """Defect 4 — Japanese / Korean / Chinese steps must be scored."""

    def _score_for(self, step: str, outcome: str) -> dict:
        plan = f"# Plan: t\n\n## Implementation steps\n{step}\n"
        return self.judge(plan, outcome)

    def test_japanese_step_is_addressed(self):
        judgment = self._score_for("1. 認証トークンを検証する", "認証トークンを検証する")
        self.assertEqual(judgment["score"], 1.0)
        self.assertEqual(judgment["steps_addressed"], 1)

    def test_korean_step_is_addressed(self):
        judgment = self._score_for("1. 인증 토큰을 검증한다", "인증 토큰을 검증한다")
        self.assertEqual(judgment["score"], 1.0)
        self.assertEqual(judgment["steps_addressed"], 1)

    def test_chinese_step_is_addressed(self):
        judgment = self._score_for("1. 修復資料庫連線", "修復資料庫連線")
        self.assertEqual(judgment["score"], 1.0)
        self.assertEqual(judgment["steps_addressed"], 1)

    def test_unrelated_cjk_outcome_is_not_addressed(self):
        judgment = self._score_for("1. 認証トークンを検証する", "全く別の作業を実施しました")
        self.assertEqual(judgment["score"], 0.0)
        self.assertEqual(judgment["steps_addressed"], 0)

    def test_english_step_still_scored(self):
        judgment = self._score_for("1. alpha beta gamma delta", "alpha beta gamma delta")
        self.assertEqual(judgment["score"], 1.0)


class TestStepExtraction(StrataPlanTestCase):
    """Defect 5 — only "Implementation steps" count as verifiable steps."""

    MULTI_SECTION_PLAN = (
        "# Plan: t\n"
        "\n"
        "## Implementation steps\n"
        "1. alpha beta gamma\n"
        "2. delta epsilon zeta\n"
        "\n"
        "## Definition of done\n"
        "- [ ] one two three four\n"
        "\n"
        "## Rollback\n"
        "- nine ten eleven twelve\n"
    )

    def test_steps_total_counts_only_implementation_steps(self):
        judgment = self.judge(self.MULTI_SECTION_PLAN,
                              "alpha beta gamma delta epsilon zeta")
        self.assertEqual(judgment["steps_total"], 2)
        self.assertEqual(judgment["steps_addressed"], 2)

    def test_definition_of_done_items_are_not_steps(self):
        steps = strata_plan._extract_steps(self.MULTI_SECTION_PLAN)
        self.assertEqual(steps, ["alpha beta gamma", "delta epsilon zeta"])

    def test_plan_without_heading_still_yields_steps(self):
        plan = "# Plan: t\n\n- alpha beta gamma\n- delta epsilon zeta\n"
        steps = strata_plan._extract_steps(plan)
        self.assertEqual(steps, ["alpha beta gamma", "delta epsilon zeta"])


class TestTemplateNames(StrataPlanTestCase):
    """Defect 6 — README template names must resolve."""

    def test_documented_aliases_resolve(self):
        for alias in ("api-design", "db-migration", "perf", "docs", "test-fix"):
            with self.subTest(alias=alias):
                resolved = strata_plan._canonical_template(alias)
                self.assertIsNotNone(resolved, msg=f"{alias} did not resolve")
                self.assertIn(resolved, strata_plan.TEMPLATES)

    def test_real_template_names_resolve(self):
        for tag in strata_plan.TEMPLATES:
            with self.subTest(tag=tag):
                self.assertEqual(strata_plan._canonical_template(tag), tag)

    def test_unknown_template_resolves_to_none(self):
        self.assertIsNone(strata_plan._canonical_template("no-such-template"))

    def test_aliased_template_samples_without_warning(self):
        proc = self.run_cli("sample", "add OAuth to login flow", "-t", "api-design", "-n", "3")
        self.assertEqual(proc.returncode, 0, msg=proc.stderr)
        self.assertNotIn("unknown template", proc.stderr)
        self.assertIn("template: contract-first", proc.stdout)


class TestCliBehaviour(StrataPlanTestCase):
    """General CLI smoke checks."""

    def test_templates_command_lists_aliases(self):
        proc = self.run_cli("templates")
        self.assertEqual(proc.returncode, 0)
        self.assertIn("api-design", proc.stdout)

    def test_unknown_template_falls_back_to_auto(self):
        proc = self.run_cli("sample", "do a thing", "-t", "totally-bogus", "-n", "3")
        self.assertEqual(proc.returncode, 0)
        self.assertIn("unknown template", proc.stderr)
        self.assertIn("template: auto", proc.stdout)


class TestMistakeJournalBridge(StrataPlanTestCase):
    """The judge auto-bridges to the Mistake Journal unless told not to.

    vibe_loop calls the judge with --no-bridge and records the gap itself,
    so the two paths must not write the same failure twice.
    """

    FAILING_PLAN = ("# Plan: refactor the auth module\n"
                    "\n"
                    "## Implementation steps\n"
                    "- alpha beta gamma delta\n")

    def test_bridge_writes_mistake_journal_by_default(self):
        plan_path = self.workdir / "plan.md"
        plan_path.write_text(self.FAILING_PLAN, encoding="utf-8")
        proc = self.run_cli("judge", str(plan_path), "--outcome", "nothing relevant")
        self.assertEqual(proc.returncode, 0)
        journal = self.workdir / ".vibe-mistakes.json"
        self.assertTrue(journal.exists(), msg="default judge did not bridge to the journal")
        entries = json.loads(journal.read_text(encoding="utf-8"))["mistakes"]
        self.assertEqual(len(entries), 1)
        self.assertTrue(entries[0]["category"].startswith("strata_"))

    def test_no_bridge_skips_the_mistake_journal(self):
        plan_path = self.workdir / "plan.md"
        plan_path.write_text(self.FAILING_PLAN, encoding="utf-8")
        proc = self.run_cli("judge", str(plan_path), "--outcome", "nothing relevant",
                            "--no-bridge")
        self.assertEqual(proc.returncode, 0)
        self.assertIn("bridge disabled", proc.stdout)
        self.assertFalse((self.workdir / ".vibe-mistakes.json").exists(),
                         msg="--no-bridge still wrote to the Mistake Journal")


class TestConfigCommand(StrataPlanTestCase):
    """`config set` must accept the documented keys."""

    def test_config_set_threshold_override(self):
        proc = self.run_cli("config", "set", "threshold_overrides.default", "0.7")
        self.assertEqual(proc.returncode, 0, msg=f"config set failed: {proc.stderr}")
        written = json.loads(
            (self.workdir / ".hermes" / "strata-config.json").read_text(encoding="utf-8"))
        self.assertEqual(written["threshold_overrides"]["default"], 0.7)

    def test_config_set_known_key(self):
        proc = self.run_cli("config", "set", "default_n_cards", "5")
        self.assertEqual(proc.returncode, 0, msg=f"config set failed: {proc.stderr}")
        written = json.loads(
            (self.workdir / ".hermes" / "strata-config.json").read_text(encoding="utf-8"))
        self.assertEqual(written["default_n_cards"], 5)

    def test_config_set_rejects_unknown_key(self):
        proc = self.run_cli("config", "set", "no_such_key", "1")
        self.assertNotEqual(proc.returncode, 0)


if __name__ == "__main__":
    unittest.main(verbosity=2)
