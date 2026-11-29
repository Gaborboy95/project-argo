# Resolve the IHS paired with an Argo release. Source this file from launchers.
argo_ihs_prefix() {
  if [[ -n ${IHS_PREFIX:-} ]]; then
    printf '%s\n' "$IHS_PREFIX"
  elif [[ -f "$1/argo-release.json" ]]; then
    python3 - "$1" "$2" <<'PY'
import json
from pathlib import Path
import sys

bundle = Path(sys.argv[1])
try:
    manifest = json.loads((bundle / 'argo-release.json').read_text())
    if not isinstance(manifest, dict):
        raise ValueError('expected a JSON object')
    if manifest.get('package_runtime') == 1:
        if 'ihs_prefix' in manifest:
            raise ValueError('packaged runtime also declares an external ihs_prefix')
        prefix = str(bundle.resolve())
    else:
        prefix = manifest.get('ihs_prefix', sys.argv[2])
    if not isinstance(prefix, str) or not Path(prefix).is_absolute():
        raise ValueError('ihs_prefix must be an absolute path')
    print(prefix)
except (OSError, ValueError) as error:
    sys.exit(f'Invalid IHS release manifest: {error}')
PY
  else
    printf '%s\n' "$2"
  fi
}
