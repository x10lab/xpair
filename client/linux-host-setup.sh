#!/bin/bash
# linux-host-setup.sh — make a headless Linux remote-pair host GUI-capable. Idempotent.
# Run from the client:  remote-pair linux-setup <ssh-host>   (pipes this script over ssh)
#
#   • Virtual desktop: TigerVNC Xvnc :N (localhost-only) + XFCE, as systemd --user services (linger on)
#   • claude GUI control: launcher exports DISPLAY=:N into sessions; xdotool/ImageMagick/wmctrl
#     installed; ~/.claude/skills/linux-gui teaches claude to screenshot/click/type.
#     (Claude Code's built-in computer-use is macOS-only — this is the Linux equivalent.)
#   • Human view: client runs 'remote-pair gui <host>' → ssh tunnel → macOS Screen Sharing (VNC).
set -euo pipefail
DISP="${RP_DISPLAY:-1}"; GEOM="${RP_GEOMETRY:-1440x900}"

echo "▸ packages"
sudo DEBIAN_FRONTEND=noninteractive apt-get update -qq
sudo DEBIAN_FRONTEND=noninteractive apt-get install -y -qq --no-install-recommends \
  tigervnc-standalone-server tigervnc-tools xfce4 xfce4-terminal dbus-x11 at-spi2-core \
  xdotool wmctrl imagemagick x11-utils xclip fonts-noto-cjk >/dev/null

echo "▸ VNC password (localhost-only; reached through ssh tunnel)"
mkdir -p ~/.vnc && chmod 700 ~/.vnc
if [ ! -s ~/.vnc/passwd ]; then
  pw="$(head -c 32 /dev/urandom | base64 | tr -dc A-Za-z0-9 | cut -c1-8)"   # VNC auth uses max 8 chars
  printf '%s\n' "$pw" | vncpasswd -f > ~/.vnc/passwd
  printf '%s' "$pw" > ~/.vnc/passwd.txt   # read by 'remote-pair gui' to open Screen Sharing without a prompt
  chmod 600 ~/.vnc/passwd ~/.vnc/passwd.txt
fi

echo "▸ systemd --user services (rp-xvnc, rp-desktop)"
U=~/.config/systemd/user; mkdir -p "$U"
cat > "$U/rp-xvnc.service" <<EOF
[Unit]
Description=RemotePair virtual display (Xvnc :$DISP)
[Service]
ExecStart=/usr/bin/Xvnc :$DISP -geometry $GEOM -depth 24 -localhost yes -rfbport $((5900+DISP)) -rfbauth %h/.vnc/passwd -SecurityTypes VncAuth -AlwaysShared -AcceptSetDesktopSize
Restart=always
RestartSec=2
[Install]
WantedBy=default.target
EOF
cat > "$U/rp-desktop.service" <<EOF
[Unit]
Description=RemotePair XFCE desktop on :$DISP
Requires=rp-xvnc.service
After=rp-xvnc.service
[Service]
Environment=DISPLAY=:$DISP
ExecStartPre=/bin/sh -c 'for i in 1 2 3 4 5 6 7 8 9 10; do [ -S /tmp/.X11-unix/X$DISP ] && exit 0; sleep 0.5; done; exit 1'
ExecStart=/usr/bin/dbus-launch --exit-with-session /usr/bin/startxfce4
Restart=always
RestartSec=3
[Install]
WantedBy=default.target
EOF
sudo loginctl enable-linger "$(id -un)"   # keep user services running without an ssh login
export XDG_RUNTIME_DIR="/run/user/$(id -u)"
systemctl --user daemon-reload
systemctl --user enable --now rp-xvnc.service rp-desktop.service
systemctl --user restart rp-xvnc.service rp-desktop.service

echo "▸ claude skill (linux-gui)"
mkdir -p ~/.claude/skills/linux-gui
cat > ~/.claude/skills/linux-gui/SKILL.md <<EOF
---
name: linux-gui
description: Linux 호스트(remote-pair)에서 GUI 를 보거나 조작해야 할 때 — 스크린샷·클릭·타이핑·앱 실행·창 전환. 내장 computer-use 는 macOS 전용이므로, 이 호스트에서는 가상 데스크톱(DISPLAY=:$DISP, Xvnc+XFCE)을 xdotool/ImageMagick 으로 직접 제어한다. "GUI 불가"라고 건너뛰지 말 것.
---

# Linux 가상 데스크톱 제어 (DISPLAY=:$DISP, ${GEOM})

## 사용 가능 판별
\`\`\`bash
export DISPLAY="\${DISPLAY:-:$DISP}"; xdpyinfo >/dev/null 2>&1 && echo GUI_OK
\`\`\`
안 되면: \`systemctl --user restart rp-xvnc rp-desktop\` 후 재확인.

## 보기 (스크린샷 → Read 로 이미지 확인)
- 전체: \`import -window root /tmp/rp-shot.png\` → Read \`/tmp/rp-shot.png\` (해상도 ${GEOM}, 좌표 1:1)
- 확대(작은 글씨): \`import -window root -crop 400x300+X+Y +repage /tmp/rp-zoom.png\` → 좌표는 원래 화면 기준 X,Y 를 더해 계산
- 창 목록: \`wmctrl -l\` / 활성 창: \`xdotool getactivewindow getwindowname\`

## 조작 (xdotool)
- 클릭: \`xdotool mousemove X Y click 1\` (더블: \`click --repeat 2 1\`, 우클릭: \`click 3\`)
- 드래그: \`xdotool mousemove X1 Y1 mousedown 1 mousemove X2 Y2 mouseup 1\`
- 스크롤: \`xdotool click 4\`(위) / \`click 5\`(아래)
- 타이핑: \`xdotool type --delay 15 -- '텍스트'\` (한글 등 긴 문자열은 \`printf %s '텍스트' | xclip -selection clipboard >/dev/null 2>&1; xdotool key ctrl+v\` — 터미널 창은 \`ctrl+shift+v\`. xclip 은 클립보드를 쥐고 상주하므로 출력 리다이렉트 필수, 안 하면 명령이 끝나지 않음)
- 키: \`xdotool key Return\`, \`xdotool key ctrl+l\`, \`xdotool key alt+F4\`
- 창 활성화: \`wmctrl -a '제목 일부'\` 또는 \`xdotool search --name '제목' windowactivate --sync\`

## 앱 실행 (터미널에 묶이지 않게)
\`setsid -f <app> >/dev/null 2>&1\` (예: \`setsid -f xfce4-terminal\`). 브라우저가 없으면 설치 필요(사용자 확인 후).

## 작업 루프
스크린샷 → 대상 좌표 판단 → 조작 1~2개 → 다시 스크린샷으로 결과 검증. 추측 좌표로 연속 클릭하지 말 것.
사용자는 클라이언트에서 \`remote-pair gui <host>\` 로 같은 화면을 실시간으로 본다.
EOF

sleep 3
DISPLAY=":$DISP" xdpyinfo >/dev/null 2>&1 && echo "✓ GUI ready on :$DISP ($GEOM)" || { echo "✗ display :$DISP not up — journalctl --user -u rp-xvnc -u rp-desktop" >&2; exit 1; }
