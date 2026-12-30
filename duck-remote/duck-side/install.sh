#!/bin/bash
# Sends duck_pose.py to the duck and sets it up. The password is typed into ssh and sudo, never stored.
# Usage: install.sh [user@duck] [uninstall]
set -euo pipefail
if [[ "${1:-}" == install || "${1:-}" == uninstall ]]; then set -- "" "$1"; fi
target="${1:-radxa@192.168.1.140}"
action="${2:-install}"
[[ "$action" == install || "$action" == uninstall ]] || { echo "install 或 uninstall"; exit 2; }
code="$(base64 < "$(dirname "$0")/duck_pose.py" | tr -d '\n')"
echo "接下来输入鸭子的密码（输入时看不见字，正常）。可能会问两次。"
ssh -t -o ConnectTimeout=8 "$target" "d=\$(mktemp -d) && echo $code | base64 -d > \$d/duck_pose.py && sudo /usr/bin/python3 -I -B \$d/duck_pose.py $action; r=\$?; rm -r \$d; exit \$r"
