#!/usr/bin/env bash
# Usage: duration.sh <migration name>   Prints how long the migration ran, in seconds.
set -euo pipefail
S=$(oc get migration/"$1" -n openshift-mtv -o jsonpath='{.status.started}')
E=$(oc get migration/"$1" -n openshift-mtv -o jsonpath='{.status.completed}')
python3 -I - "$S" "$E" <<'PY'
import sys
from datetime import datetime
a, b = (datetime.fromisoformat(x.replace("Z", "+00:00")) for x in sys.argv[1:3])
print(f"{int((b - a).total_seconds())} seconds")
PY
