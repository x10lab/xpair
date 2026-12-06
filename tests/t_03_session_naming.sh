#!/usr/bin/env bash
# t_03_session_naming — 런처의 결정론적 세션명(_readable + _sess_base) 검증.
#
# 관측: --local 경로(MOCK_HASSESSION=0 → aqua 서버 있음)에서 런처가 내는
#       `new-session -s <NAME>` 의 NAME 을 MLOG 에서 뽑아 검증.
# 세션명 = "<device>_<engine>_<folder>_<N>"  (경로 해시 없음, '.'/':' → '_'), 전체 ≤ 40자.
#   folder: ASCII 면 그대로, 아니면 hangul-romanize(macOS ICU) 결과. claude -p 번역은 더 이상 없음.
#   길이 초과 시 folder 만 잘림(기기명·엔진명은 유지), "_<N>" 용 3자 예약.
# (v0.4.16 부터 레거시 레퍼런스 런처와 명명 스킴이 의도적으로 다르므로 동일성 비교는 제거.)
cd "$(dirname "$0")"; . ./lib.sh

LOCAL_HOST="$(hostname -s)"
HOST_SAFE="$(printf '%s' "$LOCAL_HOST" | tr '.:' '__')"

extract_session() {
  printf '%s\n' "$MLOG" | awk -F'|' '
    /new-session/ {
      for (i=1;i<=NF;i++) if ($i=="-s") { print $(i+1); exit }
    }'
}

# 독립 구현: 기대 세션명 (첫 세션 _1)
expect_name() { # $1=folder-slug  $2=engine(default claude)  $3=disambiguation digit when cut (default 0)
  local slug="$1" eng="${2:-claude}" k="${3:-0}" max
  max=$(( 40 - 3 - ${#HOST_SAFE} - 1 - ${#eng} - 1 ))
  slug="$(printf '%s' "$slug" | tr '.:' '__')"
  if [ "${#slug}" -gt "$max" ]; then
    slug="$(printf '%s' "$slug" | cut -c1-$((max - 1)) | LC_ALL=C sed 's/[-_]*$//')$k"
  else
    slug="$(printf '%s' "$slug" | LC_ALL=C sed 's/[-_]*$//')"
  fi
  printf '%s_%s_%s_1' "$HOST_SAFE" "$eng" "$slug"
}

install_romanizer() { cp "$MOCKBIN/hangul-romanize" "$RP_DIR/bin/hangul-romanize"; chmod +x "$RP_DIR/bin/hangul-romanize"; }

# ── 1: ASCII basename → 그대로. 번역/음역 미호출 ──
SBX_REMOTE_HOST="" new_sandbox
make_all_mocks
ASCII_DIR="$SBX/myproj"; mkdir -p "$ASCII_DIR"
MOCK_HASSESSION=0 run_launcher --local "$ASCII_DIR"
it "ascii/verbatim-name"
assert_rc "$RP_RC" 0 "ascii local launch 성공"
assert_eq "$(extract_session)" "$(expect_name myproj)" "세션명 = host_claude_myproj_1"
assert_absent "$MLOG" "claude|-p" "claude -p 번역 미호출"
assert_absent "$MLOG" "hangul-romanize|" "ASCII 면 음역 미호출"
cleanup_sandbox

# ── 2: 비ASCII → hangul-romanize 결과 사용, claude -p 미호출 ──
SBX_REMOTE_HOST="" new_sandbox
make_all_mocks; install_romanizer
HAN_DIR="$SBX/한글폴더"; mkdir -p "$HAN_DIR"
MOCK_HASSESSION=0 MOCK_HROMANIZE=hangeulpoldeo run_launcher --local "$HAN_DIR"
it "nonascii/romanize"
assert_rc "$RP_RC" 0 "비ASCII local launch 성공"
assert_contains "$MLOG" "hangul-romanize|" "음역기 호출"
assert_absent "$MLOG" "claude|-p" "claude -p 번역 미호출"
assert_eq "$(extract_session)" "$(expect_name hangeulpoldeo)" "세션명 = host_claude_<romanized>_1"
# ── 3: 캐시 — 같은 RP_DIR 로 재실행 → 음역기 재호출 없음, 이름 동일 ──
RUN1="$(extract_session)"; : > "$MOCKLOG"
MOCK_HASSESSION=0 MOCK_HROMANIZE=different run_launcher --local "$HAN_DIR"
it "nonascii/cache-hit"
assert_absent "$MLOG" "hangul-romanize|" "캐시 hit → 음역 재호출 없음"
assert_eq "$(extract_session)" "$RUN1" "캐시로 세션명 안정(2회 동일)"
cleanup_sandbox

# ── 4: 음역기 부재 → 원본 basename 폴백 ──
SBX_REMOTE_HOST="" new_sandbox
make_all_mocks
HAN_DIR4="$SBX/한글폴더"; mkdir -p "$HAN_DIR4"
MOCK_HASSESSION=0 run_launcher --local "$HAN_DIR4"
it "nonascii/raw-fallback"
assert_rc "$RP_RC" 0 "음역기 부재 → 원본 폴백 성공"
assert_absent "$MLOG" "claude|-p" "claude -p 번역 미호출"
assert_eq "$(extract_session)" "$(expect_name 한글폴더)" "세션명 = host_claude_한글폴더_1"
cleanup_sandbox

# ── 5: 결정론 — 같은 절대경로 → 신선한 샌드박스 2개에서도 동일 ──
SBX_REMOTE_HOST="" new_sandbox
make_all_mocks
DET_PATH="$SBX/detproj"; mkdir -p "$DET_PATH"
MOCK_HASSESSION=0 run_launcher --local "$DET_PATH"
DET_A="$(extract_session)"
cleanup_sandbox
SBX_REMOTE_HOST="" new_sandbox
make_all_mocks
mkdir -p "$DET_PATH"
MOCK_HASSESSION=0 run_launcher --local "$DET_PATH"
it "determinism/two-sandboxes"
assert_eq "$(extract_session)" "$DET_A" "같은 dir 경로 → 동일 세션명"
rm -rf "$DET_PATH"; cleanup_sandbox

# ── 6: 엔진명이 항상 이름에 들어감 ──
SBX_REMOTE_HOST="" new_sandbox
make_all_mocks; make_mock codex
ENG_DIR="$SBX/myproj"; mkdir -p "$ENG_DIR"
MOCK_HASSESSION=0 run_launcher --local --engine codex "$ENG_DIR"
it "engine/in-name"
assert_rc "$RP_RC" 0 "codex local launch 성공"
assert_eq "$(extract_session)" "$(expect_name myproj codex)" "세션명 = host_codex_myproj_1"
cleanup_sandbox

# ── 7: 40자 캡 — 폴더명만 잘리고 기기명·엔진명은 유지 ──
SBX_REMOTE_HOST="" new_sandbox
make_all_mocks; make_mock opencode
LONG_DIR="$SBX/a-very-long-folder-name-that-would-overflow-the-cap"; mkdir -p "$LONG_DIR"
MOCK_HASSESSION=0 run_launcher --local --engine opencode "$LONG_DIR"
GOT7="$(extract_session)"
it "length/cap-40"
assert_rc "$RP_RC" 0 "긴 폴더명 launch 성공"
if [ "${#GOT7}" -le 40 ]; then _pass "len ${#GOT7} ≤ 40"; else _fail "len ${#GOT7} > 40 :: $GOT7"; fi
assert_contains "$GOT7" "${HOST_SAFE}_opencode_a-very" "기기명·엔진명 유지, 폴더명 앞부분 유지"
assert_eq "$GOT7" "$(expect_name a-very-long-folder-name-that-would-overflow-the-cap opencode 0)" "잘린 이름 끝에 구분 번호 0"
# 같은 앞부분으로 잘리는 다른 폴더 → 구분 번호 1
: > "$MOCKLOG"
LONG_DIR2="$SBX/a-very-long-folder-name-that-would-overflow-the-cap-2"; mkdir -p "$LONG_DIR2"
MOCK_HASSESSION=0 run_launcher --local --engine opencode "$LONG_DIR2"
it "length/disambiguation-digit"
assert_eq "$(extract_session)" "$(expect_name a-very-long-folder-name-that-would-overflow-the-cap opencode 1)" "같은 접두 다른 폴더 → 구분 번호 1"
# 첫 폴더 재실행 → 번호 0 유지 (기록 기반, 안정)
: > "$MOCKLOG"
MOCK_HASSESSION=0 run_launcher --local --engine opencode "$LONG_DIR"
assert_eq "$(extract_session)" "$GOT7" "같은 폴더 → 같은 번호(0) 유지"
cleanup_sandbox

# ── 정적: 해시가 이름에 들어가지 않음 ──
it "static/no-path-hash"
SB="$(sed -n '/^_sess_base() {/,/^}/p' "$LAUNCHER_SRC")"
assert_contains "$SB" "SESS_MAX" "40자 캡 사용"
assert_absent "$SB" "shasum" "경로 해시 미사용"

finish
