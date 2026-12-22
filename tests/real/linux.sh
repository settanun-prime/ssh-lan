#!/usr/bin/env bash
# Runs what the app does on Linux machines on a real one: the join script, the scripts that change its firewall and sshd, and
# ssh-lan.sh from the command line and from its menu. Changes the machine it runs on: only for a throw-away build machine
set -uo pipefail
[[ "${GITHUB_ACTIONS:-}" == true ]] || { echo 'only on a build machine'; exit 1; }
here=$(cd "$(dirname "$0")" && pwd); root=$(cd "$here/../.." && pwd); w=$(mktemp -d); chmod 755 "$w"
bad=0; rows=''
note() { echo "$1 | $2 | ${3:-}"; rows+="| $2 | $1 | ${3:-} |"$'\n'; [[ $1 == ok ]] || bad=$((bad + 1)); }
check() { local what="$1"; shift; if out=$("$@" 2>&1); then note ok "$what"; else note FAILED "$what" "$(tail -n 3 <<<"$out" | tr '\n|' ' /')"; fi; }
# a person at a terminal: $1 is what is typed, one line each
typed() { local keys="$1"; shift; (sleep 2; while IFS= read -r l; do printf '%s\n' "$l"; sleep 4; done <<<"$keys"; sleep 6) | timeout 240 script -qefc "$*" /dev/null; }

me=$(ip -4 route get 192.0.2.1 | awk '{for (i=1;i<NF;i++) if ($i=="src") print $(i+1)}')
dev=$(ip -4 route get 192.0.2.1 | awk '{for (i=1;i<NF;i++) if ($i=="dev") print $(i+1)}')
lan=$(ip -o -4 route show dev "$dev" scope link | awk '$1 ~ /\// {print $1; exit}')
echo "address $me, network $lan"
sudo apt-get update -qq; sudo apt-get install -y -qq ufw >/dev/null
sudo systemctl disable --now ssh.socket ssh >/dev/null 2>&1
sudo useradd -m -s /bin/bash joiner; echo 'joiner ALL=(ALL) NOPASSWD:ALL' | sudo tee /etc/sudoers.d/joiner >/dev/null
sudo ufw --force enable >/dev/null
# the way a cloud image leaves it: passwords on, in a file of its own
echo 'PasswordAuthentication yes' | sudo tee /etc/ssh/sshd_config.d/50-cloud-init.conf >/dev/null

# --- the invite link on a Linux machine ---
ssh-keygen -q -t ed25519 -N '' -f "$w/inviter" -C 'inviter@test'
mkdir "$w/web"; cp "$w/inviter.pub" "$w/web/inviter.pub"
sed "s#{{BASEURL}}#http://$me:8099/#; s#{{KEYNAME}}#id_ed25519_lan#" "$root/scripts/ssh-lan/join.sh.template" > "$w/web/join.sh"
cat > "$w/server.py" <<'P'
import http.server, os, sys
class H(http.server.SimpleHTTPRequestHandler):
    def do_POST(s):
        open(sys.argv[1], 'wb').write(s.rfile.read(int(s.headers['Content-Length']))); s.send_response(200); s.end_headers(); s.wfile.write(b'ok')
os.chdir(sys.argv[2]); http.server.HTTPServer(('', 8099), H).serve_forever()
P
python3 -I "$w/server.py" "$w/hello.json" "$w/web" >/dev/null 2>&1 & web=$!; sleep 1
as() { ssh -o BatchMode=yes -o ConnectTimeout=8 -o StrictHostKeyChecking=accept-new -o UserKnownHostsFile="$w/kh" -o IdentitiesOnly=yes -i "$w/inviter" "joiner@$me" "$@"; }
typed n "sudo -iu joiner sh -c 'curl -fsS http://$me:8099/join.sh | sh'" > "$w/join0.txt" 2>&1
check 'join.sh: ตอบว่ารหัสไม่ตรง ไม่เปลี่ยนอะไร' sudo test ! -e /home/joiner/.ssh/authorized_keys
typed y "sudo -iu joiner sh -c 'curl -fsS http://$me:8099/join.sh | sh'" > "$w/join1.txt" 2>&1 || true
check 'join.sh: ส่งชื่อเครื่อง ผู้ใช้ และกุญแจกลับมา' python3 -c "import json,sys; d=json.load(open('$w/hello.json')); assert d['user']=='joiner' and d['pubkey'].startswith('ssh-ed25519 ') and '$me' in d['ips'] and d['os']=='Linux', d"
check 'join.sh: เครื่องที่เชิญเข้าได้ด้วยกุญแจ' as true
check 'join.sh: ไฟร์วอลล์เปิดให้เฉพาะวงนี้' bash -c "sudo ufw show added | grep -q 'from $lan to any port 22' && ! sudo ufw show added | grep -qE 'allow (22|OpenSSH)'"
typed y "sudo -iu joiner sh -c 'curl -fsS http://$me:8099/join.sh | sh'" > "$w/join2.txt" 2>&1 || true
check 'join.sh: รันซ้ำ กุญแจไม่ซ้ำ' test "$(sudo grep -c ssh-ed25519 /home/joiner/.ssh/authorized_keys)" = 1
sed "s#{{BASEURL}}##; s#{{KEYNAME}}#id_ed25519_lan#" "$root/scripts/ssh-lan/join.sh.template" > "$w/usb.sh"; mkdir "$w/usb"; mv "$w/usb.sh" "$w/usb/join.sh"; cp "$w/inviter.pub" "$w/usb/"; chmod -R a+rX "$w/usb"
typed y "sudo -iu joiner sh $w/usb/join.sh" > "$w/join3.txt" 2>&1 || true
check 'join.sh จาก USB: ทิ้งข้อมูลไว้ให้เครื่องที่เชิญมาอ่าน' bash -c "sudo cat /home/joiner/.config/ssh-lan/hello.json | python3 -m json.tool"
kill $web

# --- what the app sends over SSH ---
mkdir "$w/s"; pwsh -NoProfile -File "$here/linux-emit.ps1" -Out "$w/s" -Lan "$lan" || note FAILED 'the scripts could not be made'
send() { as 'sh -s' < "$w/s/$1"; }
check 'ปิดล็อกอินด้วยรหัสผ่านทางไกล' as "$(cat "$w/s/harden.txt")"
check 'หลังปิดรหัสผ่าน ยังเข้าได้ด้วยกุญแจ' as true
check 'รหัสผ่านถูกปิดจริง แม้ไฟล์ของ cloud-init เปิดไว้' bash -c "sudo sshd -T | grep -qi '^passwordauthentication no'"
sudo ufw --force disable >/dev/null
python3 -m http.server 8080 >/dev/null 2>&1 & web=$!
check 'เปิดไฟร์วอลล์จากแอป' send fw-on.sh
check 'เปิดแล้ว ยังเข้า SSH ได้' as true
check 'ปิดพอร์ต 8080' bash -c "$(declare -f as send); w=$w me=$me; send close.sh && sudo ufw status | grep -E '8080/tcp +DENY'"
check 'คืนพอร์ต 8080' bash -c "$(declare -f as send); w=$w me=$me; send reopen.sh && ! sudo ufw status | grep -E '8080/tcp +DENY'"
check 'ปิดพอร์ตแบบถามรหัส sudo (คำสั่งเดียวผ่าน ssh)' bash -c "$(declare -f as); w=$w me=$me; as \"\$(cat $w/s/sudo-close.txt)\" && sudo ufw status | grep -E '8080/tcp +DENY'"
send reopen.sh >/dev/null 2>&1; kill $web
check 'เปิดจากนอกบ้าน 4 ชั่วโมง' bash -c "$(declare -f as send); w=$w me=$me; send temp-long.sh && sudo ufw status | grep -E '9090/tcp.*100.64.0.0/10.*sshlan-temp-9090'"
check 'เปิดซ้ำด้วยเวลาใหม่ ตัวจับเวลาเหลืออันเดียว' bash -c "$(declare -f as send); w=$w me=$me; send temp-short.sh && test \$(ls /etc/systemd/system/sshlan-temp-9090-*.timer | wc -l) = 1 && systemctl list-timers --all | grep sshlan-temp-9090"
check 'แอปอ่านเวลาที่เปิดไว้ได้' bash -c "$(declare -f as send); w=$w me=$me; send facts.sh | grep -E '# sshlan-temp-9090-[0-9]{12}'"
check 'เปิดแล้วปิดเองตอนนี้' bash -c "$(declare -f as send); w=$w me=$me; send temp-other.sh && send temp-close.sh; ! sudo ufw status | grep 9091 && ! ls /etc/systemd/system/sshlan-temp-9091-* 2>/dev/null"
sudo ufw allow from 100.64.0.0/10 to any port 9091 proto tcp >/dev/null
check 'กฎเดิมของเจ้าของเครื่องไม่ถูกแตะ' bash -c "$(declare -f as send); w=$w me=$me; ! send temp-other.sh && sudo ufw status | grep 9091 && ! ls /etc/systemd/system/sshlan-temp-9091-* 2>/dev/null"
for _ in $(seq 50); do sudo ufw status | grep -q 9090 || break; sleep 6; done
check 'หมดเวลาแล้วพอร์ตปิดเอง และไม่เหลือตัวจับเวลา' bash -c "! sudo ufw status | grep 9090 && ! ls /etc/systemd/system/sshlan-temp-9090-* 2>/dev/null"

# --- ssh-lan.sh ---
sh="$root/scripts/ssh-lan/ssh-lan.sh"
check 'ssh-lan.sh help' bash -c "TERM=xterm '$sh' help | grep -q SSH"
check 'ssh-lan.sh status' bash -c "sudo TERM=xterm '$sh' status | grep -q 'sshd: active'"
sudo rm -f /etc/ssh/sshd_config.d/10-ssh-lan.conf; sudo systemctl reload ssh
sudo ufw allow 22/tcp >/dev/null
[[ -f ~/.ssh/authorized_keys ]] || { mkdir -p ~/.ssh; chmod 700 ~/.ssh; touch ~/.ssh/authorized_keys; }
echo 'ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA already-here' >> ~/.ssh/authorized_keys; chmod 600 ~/.ssh/authorized_keys
check 'ssh-lan.sh harden' sudo "$sh" harden --subnet "$lan" --login-user "$USER" --pubkey-path "$w/inviter.pub"
check 'harden: กุญแจเดิมยังอยู่ กุญแจใหม่เข้าได้' bash -c "grep -q already-here ~/.ssh/authorized_keys && ssh -o BatchMode=yes -o StrictHostKeyChecking=accept-new -o UserKnownHostsFile=$w/kh -i $w/inviter $USER@$me true"
check 'harden: ปิดรหัสผ่าน และเปิดทั้งวงตามที่เลือก ไม่เหลือกฎที่เปิดให้ทุกคน' bash -c "sudo sshd -T | grep -qi '^passwordauthentication no' && sudo ufw show added | grep -q 'from $lan to any port 22' && ! sudo ufw show added | grep -q 'allow 22/tcp'"
ssh-keygen -q -t ed25519 -N '' -f "$w/second"
check 'ssh-lan.sh add-client' sudo "$sh" add-client --login-user "$USER" --pubkey-path "$w/second.pub"
check 'add-client: เข้าได้ด้วยกุญแจที่เพิ่ม' ssh -o BatchMode=yes -o UserKnownHostsFile="$w/kh" -o IdentitiesOnly=yes -i "$w/second" "$USER@$me" true
# pairing asks for the other machine's password once: here a small program types it
pw=$(head -c 12 /dev/urandom | base64 | tr -d '/+='); echo "::add-mask::$pw"; echo "joiner:$pw" | sudo chpasswd
echo -e "Match User joiner\n  PasswordAuthentication yes" | sudo tee /etc/ssh/sshd_config.d/99-test.conf >/dev/null; sudo sed -i 's/^AllowUsers.*/& joiner/' /etc/ssh/sshd_config.d/01-ssh-lan.conf; sudo sed -i 's/^AuthenticationMethods/#&/' /etc/ssh/sshd_config.d/01-ssh-lan.conf; sudo systemctl reload ssh
printf '#!/bin/sh\necho "%s"\n' "$pw" > "$w/ask"; chmod 700 "$w/ask"
printf 'Host other\n    HostName 192.0.2.9\n    User x\n' >> ~/.ssh/config
check 'ssh-lan.sh pair --both' env SSH_ASKPASS="$w/ask" SSH_ASKPASS_REQUIRE=force DISPLAY=:0 "$sh" pair --target "joiner@$me" --alias box --both
check 'pair: ssh box เข้าได้ และบล็อกเดิมในไฟล์ยังอยู่' bash -c "ssh -o BatchMode=yes box id -un | grep -qx joiner && grep -q 192.0.2.9 ~/.ssh/config"
check 'กุญแจส่วนตัวของเครื่องที่เชิญ คนอื่นอ่านไม่ได้' bash -c "test \$(sudo stat -c %a /home/joiner/.ssh/id_ed25519_lan) = 600"
host=$(hostname -s | tr 'A-Z' 'a-z')
check 'pair --both: เครื่องนั้นเข้ากลับมาได้ด้วยชื่อ' bash -c "ssh -o BatchMode=yes box 'ssh -n -o BatchMode=yes $host id -un' | grep -qx $USER"
# what the app sends for the way back, run on this machine
check 'ขากลับจากแอป: ตั้งชื่อเรียก แล้วเข้ากลับมาได้' bash -c "ssh -o BatchMode=yes box \"\$(cat $w/s/back.txt)\" | grep -q 'name=app-pc .* rc=0' && ssh -o BatchMode=yes box 'ssh -n -o BatchMode=yes app-pc id -un' | grep -qx $USER"
sed -i "/$(sudo awk '{print $2}' /home/joiner/.ssh/id_ed25519_lan.pub | cut -c30-60 | sed 's#[/+]#.#g')/d" ~/.ssh/authorized_keys
check 'ขากลับ: กุญแจถูกลบ ต้องรายงานว่าเข้าไม่ได้' bash -c "ssh -o BatchMode=yes box \"\$(cat $w/s/back-check.txt)\" | tr '\n' ' ' | grep -q 'rc=255.*Permission denied'"
check 'ssh-lan.sh remove' sudo "$sh" remove
check 'remove: พอร์ต 22 ไม่รับ และกฎของโปรแกรมหายไป' bash -c "! ss -ltn | grep -q ':22 ' && ! sudo ufw show added | grep -q 'port 22'"
sudo systemctl enable --now ssh >/dev/null 2>&1; sleep 1
TERM=xterm typed $'1\n1\n\n0' "sudo TERM=xterm bash '$sh'" > "$w/menu1.txt" 2>&1
check 'เมนู [1] จัดการให้ครบ' bash -c "grep -q 'Harden OK' $w/menu1.txt && sudo ufw show added | grep -qE 'from [0-9./]+ to any port 22'"
TERM=xterm typed $'3\n\n4\n1\nYES\n\n0' "sudo TERM=xterm bash '$sh'" > "$w/menu2.txt" 2>&1
check 'เมนู [3] สถานะ และ [4] ถอน' bash -c "grep -q 'sshd: active' $w/menu2.txt && ! ss -ltn | grep -q ':22 '"

if ((bad)); then for f in "$w"/join*.txt "$w"/menu*.txt; do echo "--- $f"; tail -n 25 "$f" | sed 's/\x1b\[[0-9;?]*[A-Za-z]//g'; done; sudo ufw status verbose; sudo sshd -T | grep -i 'password\|allowusers\|authenticationm'; ls -la /etc/ssh/sshd_config.d; fi
{ echo '| ที่ลองบน Linux | ผล | รายละเอียด |'; echo '|---|---|---|'; printf '%s' "$rows"; } >> "${GITHUB_STEP_SUMMARY:-/dev/null}"
echo "$bad failed"; exit $((bad > 0))
