#!/bin/bash
set -u

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd) || exit 1
. "$here/lib-install-dir.sh" || exit 1
resolve_install_dir "${BASH_SOURCE[0]}" skill-drafts.sh
export AUTODREAM_DIR
exec python3 -I "$here/skill-drafts.py" "$@"
