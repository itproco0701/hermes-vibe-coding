#!/bin/bash
# =============================================================================
# Vibe Coding Skill v2 — Install Script
# Closes the gap with Claude Code across 6 core dimensions
# =============================================================================

set -e

SKILL_DIR="$(cd "$(dirname "$0")" && pwd)"
SKILL_NAME="vibe-coding"
REQUIRED_PYTHON="3.11"

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'
CYAN='\033[0;36m'; BOLD='\033[1m'; NC='\033[0m'

info()    { echo -e "${GREEN}[INFO]${NC}  $1"; }
warn()    { echo -e "${YELLOW}[WARN]${NC}  $1"; }
error()   { echo -e "${RED}[ERROR]${NC} $1"; }
section() { echo -e "\n${BOLD}${CYAN}── $1 ──${NC}"; }

echo ""
echo -e "${BOLD}=============================================="
echo -e "  Vibe Coding Skill v2"
echo -e "  Claude Code-parity agent loop for Hermes"
echo -e "==============================================${NC}"
echo ""

# ─────────────────────────────────────────────
# Step 1: Verify Hermes
# ─────────────────────────────────────────────
section "Step 1: Verify Hermes"
HERMES_DIR="${HERMES_DIR:-$HOME/.hermes}"
CONFIG_FILE="$HERMES_DIR/config.yaml"

if [[ ! -f "$CONFIG_FILE" ]]; then
    error "Hermes config not found at $CONFIG_FILE"
    error "Install Hermes first:"
    echo "  curl -fsSL https://raw.githubusercontent.com/NousResearch/hermes-agent/main/scripts/install.sh | bash"
    exit 1
fi
info "Hermes config found: $CONFIG_FILE"

# ─────────────────────────────────────────────
# Step 2: Python version check
# ─────────────────────────────────────────────
section "Step 2: Python version"
if ! command -v python3 &>/dev/null; then
    error "python3 not found. Install Python 3.11+."
    exit 1
fi

PY_VER=$(python3 -c "import sys; print(f'{sys.version_info.major}.{sys.version_info.minor}')")
PY_OK=$(python3 -c "import sys; print('ok' if sys.version_info >= (3,11) else 'old')")
if [[ "$PY_OK" == "old" ]]; then
    warn "Python $PY_VER detected. Python 3.11+ recommended (tomllib required)."
    warn "Continuing — some repo-explorer features may be limited."
else
    info "Python $PY_VER ✓"
fi

# ─────────────────────────────────────────────
# Step 3: Python dependencies
# ─────────────────────────────────────────────
section "Step 3: Python dependencies"

pip_install() {
    local pkg="$1"
    python3 -c "import ${pkg//-/_}" 2>/dev/null && { info "$pkg already installed ✓"; return; }
    pip install "$pkg" --quiet --break-system-packages 2>/dev/null \
    || pip install "$pkg" --quiet 2>/dev/null \
    || warn "Could not install $pkg — some features may be limited"
    info "Installed: $pkg"
}

pip_install "ruamel.yaml"

# Optional but recommended
if command -v pip3 &>/dev/null || command -v pip &>/dev/null; then
    read -r -p "Install pyright for Python LSP diagnostics? [Y/n] " ans
    if [[ ! "$ans" =~ ^[Nn]$ ]]; then
        pip install pyright --quiet --break-system-packages 2>/dev/null \
        || pip install pyright --quiet 2>/dev/null \
        || warn "pyright install failed — Python LSP will fall back to syntax-only"
        info "pyright installed ✓"
    fi
fi

# ─────────────────────────────────────────────
# Step 4: Optional system tools
# ─────────────────────────────────────────────
section "Step 4: Optional tools"

check_tool() {
    local cmd="$1" label="$2" hint="$3"
    if command -v "$cmd" &>/dev/null; then
        info "$label ✓ ($(command -v $cmd))"
    else
        warn "$label not found — $hint"
    fi
}

check_tool "rg"          "ripgrep"    "install: brew install ripgrep / apt install ripgrep"
check_tool "git"         "git"        "required — please install git"
check_tool "gh"          "GitHub CLI" "optional for PR creation: https://cli.github.com"
check_tool "madge"       "madge"      "optional for TS import graphs: npm install -g madge"
check_tool "staticcheck" "staticcheck" "optional for Go: go install honnef.co/go/tools/cmd/staticcheck@latest"

# Warn if git is missing (it's actually required)
if ! command -v git &>/dev/null; then
    error "git is required. Please install git before continuing."
    exit 1
fi

# ─────────────────────────────────────────────
# Step 5: Register all skill directories in Hermes config
# ─────────────────────────────────────────────
section "Step 5: Register skill directories"

python3 - <<PYEOF
import sys
from pathlib import Path
try:
    from ruamel.yaml import YAML
except ImportError:
    print("SKIP: ruamel not available — add skills manually to $CONFIG_FILE")
    sys.exit(0)

config_file = Path("$CONFIG_FILE")
yaml = YAML()
yaml.preserve_quotes = True
config = yaml.load(config_file.read_text())

if 'skills' not in config:
    config['skills'] = {}
if 'external_dirs' not in config['skills']:
    config['skills']['external_dirs'] = []

external_dirs = config['skills']['external_dirs']
skill_dir = Path("$SKILL_DIR").resolve()

# Register both the root (for SKILL.md) and the skills/ subdir
dirs_to_add = [str(skill_dir), str(skill_dir / "skills")]

added = []
existing = [str(Path(d).resolve()) for d in external_dirs]
for d in dirs_to_add:
    if d not in existing:
        external_dirs.append(d)
        added.append(d)

config['skills']['external_dirs'] = external_dirs

import io
buf = io.StringIO()
yaml.dump(config, buf)
config_file.write_text(buf.getvalue())

if added:
    for a in added:
        print(f"  Registered: {a}")
else:
    print("  All skill directories already registered ✓")
PYEOF

# ─────────────────────────────────────────────
# Step 6: Make scripts executable
# ─────────────────────────────────────────────
section "Step 6: Script permissions"

chmod +x "$SKILL_DIR/scripts/vibe"
chmod +x "$SKILL_DIR/scripts/vibe_loop.py"
info "scripts/vibe ✓"
info "scripts/vibe_loop.py ✓"

# ─────────────────────────────────────────────
# Step 7: Create CLI symlinks
# ─────────────────────────────────────────────
section "Step 7: CLI symlinks"

link_or_path() {
    local src="$1" dest="$2" name="$3"
    if ln -sf "$src" "$dest" 2>/dev/null; then
        info "Linked: $dest → $src"
    else
        warn "Could not write to /usr/local/bin (no sudo). Adding to PATH instead."
        for rc in "$HOME/.bashrc" "$HOME/.zshrc" "$HOME/.profile"; do
            [[ -f "$rc" ]] && grep -q "$SKILL_DIR/scripts" "$rc" 2>/dev/null && continue
            echo "export PATH=\"$SKILL_DIR/scripts:\$PATH\"" >> "$rc" 2>/dev/null && \
                info "Added to $rc"
        done
        warn "Restart your shell or run: export PATH=\"$SKILL_DIR/scripts:\$PATH\""
    fi
}

link_or_path "$SKILL_DIR/scripts/vibe"         "/usr/local/bin/vibe"         "vibe"
link_or_path "$SKILL_DIR/scripts/vibe_loop.py" "/usr/local/bin/vibe_loop.py" "vibe_loop.py"
link_or_path "$SKILL_DIR/skills/hermes-strata/scripts/strata-plan" "/usr/local/bin/strata-plan" "strata-plan"

# ─────────────────────────────────────────────
# Step 8: Create memory directory
# ─────────────────────────────────────────────
section "Step 8: Memory directory"

MEMORY_DIR="$HOME/.hermes/project-memory"
mkdir -p "$MEMORY_DIR"
info "Project memory directory: $MEMORY_DIR ✓"

# ─────────────────────────────────────────────
# Step 9: Verify all skill files
# ─────────────────────────────────────────────
section "Step 9: Verify skill files"

REQUIRED_FILES=(
    "SKILL.md"
    "scripts/vibe"
    "scripts/vibe_loop.py"
    "skills/lsp-integration.skill.md"
    "skills/atomic-modify.skill.md"
    "skills/error-recovery.skill.md"
    "skills/repo-explorer.skill.md"
    "skills/git-integration.skill.md"
    "skills/project-memory.skill.md"
    "skills/hermes-strata/SKILL.md"
    "skills/hermes-strata/scripts/strata-plan"
)

ALL_OK=true
for f in "${REQUIRED_FILES[@]}"; do
    if [[ -f "$SKILL_DIR/$f" ]]; then
        info "$f ✓"
    else
        error "$f MISSING"
        ALL_OK=false
    fi
done

if [[ "$ALL_OK" == false ]]; then
    error "Some skill files are missing. Re-clone the repo and try again."
    exit 1
fi

# ─────────────────────────────────────────────
# Step 9b: Regression smoke test — confirm strata-plan actually works
# ─────────────────────────────────────────────
section "Step 9b: Regression smoke test"

SMOKE_OK=true
STRATA_BIN="$SKILL_DIR/skills/hermes-strata/scripts/strata_plan.py"

if ! python3 -c "import ast; ast.parse(open(\"$STRATA_BIN\").read())" 2>/dev/null; then
    error "strata_plan.py has a syntax error — installation broken"
    SMOKE_OK=false
else
    info "strata_plan.py parses ✓"
fi

# Run a synthetic judge round-trip in a temp dir to confirm CLI works end-to-end
SMOKE_DIR="$(mktemp -d)"
SMOKE_PLAN="$SMOKE_DIR/plan.md"
SMOKE_OUT="$SMOKE_DIR/outcome.txt"
cat > "$SMOKE_PLAN" <<SMP
# Plan: smoke test

## Implementation steps
- First step
- Second step
SMP
echo "completed the First step and the Second step" > "$SMOKE_OUT"

if ! python3 "$STRATA_BIN" sample "smoke test" -n 2 > "$SMOKE_DIR/sample.log" 2>&1; then
    error "strata-plan sample failed — see $SMOKE_DIR/sample.log"
    SMOKE_OK=false
else
    info "strata-plan sample ✓"
fi

if ! python3 "$STRATA_BIN" judge "$SMOKE_PLAN" "$SMOKE_OUT" > "$SMOKE_DIR/judge.log" 2>&1; then
    error "strata-plan judge failed — see $SMOKE_DIR/judge.log"
    SMOKE_OK=false
else
    info "strata-plan judge ✓"
fi

if ! python3 "$STRATA_BIN" templates > "$SMOKE_DIR/templates.log" 2>&1; then
    error "strata-plan templates failed"
    SMOKE_OK=false
else
    info "strata-plan templates ✓"
fi

# ─────────────────────────────────────────────
# Step 9c: Behavioural regression assertions
# ─────────────────────────────────────────────
# The v2.5.0 release shipped 4 P1 defects that all still exited 0, so the
# exit-code-only smoke test above stayed green. These assertions check the
# behaviour that actually broke.
section "Step 9c: Behavioural regression assertions"

if ! python3 "$STRATA_BIN" --help > /dev/null 2>&1; then
    error "strata-plan --help failed"
    SMOKE_OK=false
fi

# 1. sample -n 4 must produce >= 3 distinct strategies (P1: sampling collapsed)
if ! ( cd "$SMOKE_DIR" && python3 "$STRATA_BIN" sample "smoke test" -n 4 >/dev/null 2>&1 ); then
    error "strata-plan sample -n 4 failed"
    SMOKE_OK=false
else
    DISTINCT=$(python3 - "$SMOKE_DIR" <<'PYEOF'
import glob, json, sys
files = sorted(glob.glob(sys.argv[1] + "/.strata-plans/bundle-*.json"))
if not files:
    print(0)
else:
    bundle = json.load(open(files[-1]))
    print(len({c["tag"] for c in bundle.get("cards", [])}))
PYEOF
)
    if [ "${DISTINCT:-0}" -lt 3 ]; then
        error "sample produced $DISTINCT distinct strategies (expected >= 3)"
        SMOKE_OK=false
    else
        info "sample yields $DISTINCT distinct strategies ✓"
    fi
fi

# 2. A v2.4 bundle.json (with the removed `best_for` field) must still load (P1)
python3 - "$SMOKE_DIR" <<'PYEOF'
import json, pathlib, sys
d = pathlib.Path(sys.argv[1])
(d / ".strata-plans").mkdir(parents=True, exist_ok=True)
(d / ".strata-plans" / "bundle-legacy.json").write_text(json.dumps({
    "intent": "old", "created_at": "2026-01-01T00:00:00", "template": "default",
    "cards": [{"tag": "minimal", "one_liner": "x", "tradeoff": "y", "risk": "low",
               "steps": ["a"], "best_for": ["fix"]}],
}))
PYEOF
if ! ( cd "$SMOKE_DIR" && python3 "$STRATA_BIN" pick .strata-plans/bundle-legacy.json --auto-select first ) > "$SMOKE_DIR/legacy.log" 2>&1; then
    error "legacy v2.4 bundle.json failed to load — see $SMOKE_DIR/legacy.log"
    SMOKE_OK=false
elif grep -q "TypeError" "$SMOKE_DIR/legacy.log"; then
    error "legacy v2.4 bundle.json raised TypeError"
    SMOKE_OK=false
else
    info "legacy v2.4 bundle.json loads ✓"
fi

# 3. judge must score a fully-addressed plan as 1.0, and only count
#    "Implementation steps" (P1: CJK always scored 0; P2: steps_total inflated)
JUDGE_OUT=$( cd "$SMOKE_DIR" && python3 "$STRATA_BIN" judge "$SMOKE_PLAN" "$SMOKE_OUT" 2>/dev/null | sed -n '/^{/,/^}/p' )
SCORE=$(printf '%s' "$JUDGE_OUT" | python3 -c "import json,sys; print(json.load(sys.stdin).get('score'))" 2>/dev/null )
STEPS=$(printf '%s' "$JUDGE_OUT" | python3 -c "import json,sys; print(json.load(sys.stdin).get('steps_total'))" 2>/dev/null )
if [ "${SCORE:-none}" != "1.0" ]; then
    error "judge score was '${SCORE:-none}' for an addressed plan (expected 1.0)"
    SMOKE_OK=false
else
    info "judge scores an addressed plan 1.0 ✓"
fi
if [ "${STEPS:-none}" != "2" ]; then
    error "judge steps_total was '${STEPS:-none}' (expected 2)"
    SMOKE_OK=false
else
    info "judge counts only Implementation steps ✓"
fi

# 4. --project-path threshold_overrides must reach the judge (P1)
#    Both "default" and "test" are overridden so the assertion holds whatever
#    category the plan's intent is detected as.
PROJ_DIR="$SMOKE_DIR/proj"
mkdir -p "$PROJ_DIR/.hermes"
echo '{"threshold_overrides":{"default":0.95,"test":0.95}}' > "$PROJ_DIR/.hermes/strata-config.json"
PROJ_OUT=$( cd "$SMOKE_DIR" && python3 "$STRATA_BIN" judge "$SMOKE_PLAN" "$SMOKE_OUT" --project-path "$PROJ_DIR" 2>/dev/null | sed -n '/^{/,/^}/p' )
PROJ_THR=$(printf '%s' "$PROJ_OUT" | python3 -c "import json,sys; print(json.load(sys.stdin).get('threshold'))" 2>/dev/null )
if [ "${PROJ_THR:-none}" != "0.95" ]; then
    error "--project-path threshold was '${PROJ_THR:-none}' (expected 0.95)"
    SMOKE_OK=false
else
    info "judge honours --project-path threshold ✓"
fi

# 5. Japanese / Korean steps must score 1.0 (P1)
for pair in "JA:認証トークンを検証する" "KO:인증 토큰을 검증한다" "ZH:修復資料庫連線"; do
    lang="${pair%%:*}"; step="${pair#*:}"
    printf '# Plan: t\n\n## Implementation steps\n1. %s\n' "$step" > "$SMOKE_DIR/cjk.md"
    CJK_SCORE=$( cd "$SMOKE_DIR" && python3 "$STRATA_BIN" judge cjk.md --outcome "$step" 2>/dev/null | sed -n '/^{/,/^}/p' | python3 -c "import json,sys; print(json.load(sys.stdin).get('score'))" 2>/dev/null )
    if [ "${CJK_SCORE:-none}" != "1.0" ]; then
        error "judge scored a $lang step as '${CJK_SCORE:-none}' (expected 1.0)"
        SMOKE_OK=false
    else
        info "judge scores a $lang step as addressed ✓"
    fi
done

# 6. The full unit test suite must pass
if ! python3 -m unittest discover -s "$SKILL_DIR/skills/hermes-strata/tests" > "$SMOKE_DIR/unittest.log" 2>&1; then
    error "strata-plan unit tests failed — see $SMOKE_DIR/unittest.log"
    SMOKE_OK=false
else
    info "strata-plan unit tests ✓"
fi

rm -rf "$SMOKE_DIR"

if [[ "$SMOKE_OK" == false ]]; then
    error "Regression smoke test failed — do not proceed."
    exit 1
fi

# ─────────────────────────────────────────────
# Step 10: Check Hermes skill discovery
# ─────────────────────────────────────────────
section "Step 10: Hermes skill discovery"

if command -v hermes &>/dev/null; then
    if hermes skills list 2>/dev/null | grep -q "vibe-coding"; then
        info "Hermes can see vibe-coding ✓"
    else
        warn "Hermes doesn't see the skill yet — restart Hermes after install"
    fi
else
    warn "hermes not in PATH — ensure Hermes is installed"
fi

# ─────────────────────────────────────────────
# Done
# ─────────────────────────────────────────────
echo ""
echo -e "${BOLD}${GREEN}✅ Installation complete!${NC}"
echo ""
echo "Usage:"
echo "  vibe \"add retry logic to API client\" -p ~/myproject"
echo "  vibe \"refactor auth module\" --plan-only"
echo "  vibe undo"
echo ""
echo "Inside Hermes:"
echo "  /vibe-coding \"write tests for the payment service\""
echo ""
echo "Restart Hermes to activate the new skills:"
echo "  hermes restart"
echo ""
