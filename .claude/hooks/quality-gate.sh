#!/usr/bin/env bash
# Claude の応答が終わるたびに動く品質チェック（Stop hook）。
# - 前回合格したときからコードが変わった側（frontend / backend）だけを検査する
# - 型チェック・Lint・RSpec は互いに依存しないので同時に実行する
# - 失敗したら exit 2 で差し戻し、stderr の内容を Claude に渡して直させる
# - 差し戻しは1回だけ。2回目も失敗したら、利用者に警告を出して終了する
set -uo pipefail

INPUT=$(cat)
ROOT="${CLAUDE_PROJECT_DIR:-$(git rev-parse --show-toplevel)}"
cd "$ROOT" || exit 1

CACHE_DIR="$(git rev-parse --absolute-git-dir)/quality-gate"
mkdir -p "$CACHE_DIR"
OUT_DIR=$(mktemp -d)
trap 'rm -rf "$OUT_DIR"' EXIT

FAILURES=""
SKIPPED=""

# コミット前後で値が変わらないよう、差分ではなくファイルの中身から計算する
fingerprint() {
  git ls-files -z --cached --others --exclude-standard -- "$@" |
    xargs -0 shasum 2>&1 | shasum | cut -d' ' -f1
}

is_unchanged() { [ "$(cat "$CACHE_DIR/$1" 2>/dev/null)" = "$2" ]; }

# run_in <作業ディレクトリ> <出力ファイル名> <コマンド...>
run_in() {
  local dir="$1" out="$OUT_DIR/$2"
  shift 2
  (cd "$dir" && "$@") >"$out" 2>&1
}

# collect <PID> <出力ファイル名> <表示名>: 終了を待ち、失敗なら出力を記録する
collect() {
  wait "$1" && return 0
  FAILURES+="## $3 が失敗"$'\n'"$(tail -n 40 "$OUT_DIR/$2")"$'\n\n'
  return 1
}

FRONTEND_HASH=$(fingerprint frontend)
BACKEND_HASH=$(fingerprint backend)
TSC_PID="" LINT_PID="" RSPEC_PID=""

if ! is_unchanged frontend "$FRONTEND_HASH"; then
  if [ -x frontend/node_modules/.bin/tsc ]; then
    run_in frontend tsc node_modules/.bin/tsc --noEmit & TSC_PID=$!
    run_in frontend lint npm run -s lint & LINT_PID=$!
  else
    SKIPPED+="frontend（node_modules がない） "
  fi
fi

if ! is_unchanged backend "$BACKEND_HASH"; then
  if pg_isready -q -h "${DB_HOST:-127.0.0.1}" -p "${DB_PORT:-5432}"; then
    # テストから有料の API を呼ばないよう、キーを外して実行する
    run_in backend rspec env -u OPENAI_API_KEY bundle exec rspec --format progress & RSPEC_PID=$!
  else
    SKIPPED+="backend（PostgreSQL が起動していない） "
  fi
fi

if [ -n "$TSC_PID" ]; then
  FRONTEND_OK=1
  collect "$TSC_PID" tsc "型チェック (tsc)" || FRONTEND_OK=0
  collect "$LINT_PID" lint "Lint (ESLint)" || FRONTEND_OK=0
  if [ "$FRONTEND_OK" = 1 ]; then echo "$FRONTEND_HASH" >"$CACHE_DIR/frontend"; fi
fi

if [ -n "$RSPEC_PID" ]; then
  collect "$RSPEC_PID" rspec "RSpec" && echo "$BACKEND_HASH" >"$CACHE_DIR/backend"
fi

if [ -n "$FAILURES" ]; then
  if [ "$(jq -r '.stop_hook_active // false' <<<"$INPUT")" = "true" ]; then
    jq -n --arg m "品質チェックは修正後も失敗しています。"$'\n'"$FAILURES" '{systemMessage: $m}'
    exit 0
  fi
  printf '品質チェックに失敗しました。原因を直してください。\nテストや型を弱めて通すのは禁止です。直せない場合は理由を報告してください。\n\n%s' "$FAILURES" >&2
  exit 2
fi

if [ -n "$SKIPPED" ]; then
  jq -n --arg m "品質チェックを省略: $SKIPPED" '{systemMessage: $m}'
fi
exit 0
