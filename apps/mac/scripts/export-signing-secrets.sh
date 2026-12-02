#!/bin/bash
# Generates a .env file containing the GitHub Actions secrets required by
# .github/workflows/mac-nightly.yml and .github/workflows/mac-appstore-release.yml.
#
# Run interactively (prompts for each file; leave any blank to skip):
#   ./apps/mac/scripts/export-signing-secrets.sh
#   ./apps/mac/scripts/export-signing-secrets.sh --out .env.signing
#
# Or non-interactively with flags:
#   ./apps/mac/scripts/export-signing-secrets.sh \
#     --api-key ~/Downloads/AuthKey_ABC1234567.p8 \
#     --api-issuer 11111111-2222-3333-4444-555555555555 \
#     --dev-id-p12 ~/Desktop/developer-id.p12 \
#     --out .env.signing
#
# Then upload directly to GitHub Actions secrets:
#   gh secret set -f .env.signing
#   rm -f .env.signing
set -euo pipefail

usage() {
  cat <<'EOF'
Usage: export-signing-secrets.sh [options]

Outputs GitHub Actions signing secrets in .env format (compatible with `gh secret set -f`).
Any option omitted is prompted interactively (press Enter to skip a group).

Options:
  --out PATH               Write .env output to PATH (chmod 600) instead of stdout
  --upload                 Pipe generated secrets directly to `gh secret set -f -` (no file written)
  --repo OWNER/REPO        Target repository for --upload (passed to `gh secret set -R`)
  --no-prompt              Do not prompt for omitted options

  Shared (Nightly notarization + App Store upload):
  --api-key PATH           Path to App Store Connect AuthKey_<KEY_ID>.p8
  --api-key-id ID          App Store Connect API Key ID (auto-detected from filename)
  --api-issuer UUID        App Store Connect API Issuer ID

  Mac Nightly (Direct Developer ID):
  --dev-id-p12 PATH        Path to exported Developer ID Application .p12
  --dev-id-password PASS   Password for --dev-id-p12 (prompted if omitted)
  --dev-id-identity NAME   Override signing identity (auto-extracted from .p12)

  Mac App Store Release:
  --dist-p12 PATH          Path to exported Apple Distribution .p12
  --dist-password PASS     Password for --dist-p12 (prompted if omitted)
  --dist-identity NAME     Override distribution identity (auto-extracted from .p12)
  --installer-p12 PATH     Path to exported Mac Installer Distribution .p12
  --installer-password P   Password for --installer-p12 (prompted if omitted)
  --installer-identity N   Override installer identity (auto-extracted from .p12)
  --profile PATH           Path to Mac App Store .provisionprofile

  -h, --help               Show this help
EOF
}

out=""
upload=false
repo=""
prompt=true
api_key=""
api_key_id=""
api_issuer=""
dev_id_p12=""
dev_id_pass=""
dev_id_id=""
dist_p12=""
dist_pass=""
dist_id=""
installer_p12=""
installer_pass=""
installer_id=""
profile=""

while (( $# > 0 )); do
  case "$1" in
    --out) out="$2"; shift 2 ;;
    --upload) upload=true; shift ;;
    --repo) repo="$2"; shift 2 ;;
    --no-prompt) prompt=false; shift ;;
    --api-key) api_key="$2"; shift 2 ;;
    --api-key-id) api_key_id="$2"; shift 2 ;;
    --api-issuer) api_issuer="$2"; shift 2 ;;
    --dev-id-p12) dev_id_p12="$2"; shift 2 ;;
    --dev-id-password) dev_id_pass="$2"; shift 2 ;;
    --dev-id-identity) dev_id_id="$2"; shift 2 ;;
    --dist-p12) dist_p12="$2"; shift 2 ;;
    --dist-password) dist_pass="$2"; shift 2 ;;
    --dist-identity) dist_id="$2"; shift 2 ;;
    --installer-p12) installer_p12="$2"; shift 2 ;;
    --installer-password) installer_pass="$2"; shift 2 ;;
    --installer-identity) installer_id="$2"; shift 2 ;;
    --profile) profile="$2"; shift 2 ;;
    -h|--help) usage; exit 0 ;;
    *) echo "Unknown option: $1" >&2; usage >&2; exit 64 ;;
  esac
done

# Strip surrounding quotes / drag-and-drop shell escapes and expand leading ~.
clean_path() {
  local p="$1"
  p="${p#"${p%%[![:space:]]*}"}"
  p="${p%"${p##*[![:space:]]}"}"
  if [[ "$p" == \'*\' && "$p" == *\' ]]; then
    p="${p#\'}"
    p="${p%\'}"
  elif [[ "$p" == \"*\" && "$p" == *\" ]]; then
    p="${p#\"}"
    p="${p%\"}"
  fi
  p="${p//\\ / }"
  if [[ "$p" == "~/"* ]]; then
    p="$HOME/${p#~/}"
  fi
  printf '%s' "$p"
}

ask() {
  local label="$1"
  local value=""
  read -r -p "$label: " value </dev/tty
  printf '%s' "$value"
}

ask_secret() {
  local label="$1"
  local value=""
  read -r -s -p "$label: " value </dev/tty
  echo "" >&2
  printf '%s' "$value"
}

require_file() {
  local label="$1"
  local path="$2"
  if [[ ! -f "$path" ]]; then
    echo "error: $label not found: $path" >&2
    exit 1
  fi
}

encode_b64() {
  base64 -i "$1" | tr -d '\r\n'
}

# Extracts the certificate Common Name (signing identity) from a .p12 file
# and verifies its password at the same time. Works with OpenSSL 3 and LibreSSL.
extract_p12_cn() {
  local p12="$1"
  local pass="$2"
  local cert=""

  if ! cert="$(openssl pkcs12 -nokeys -clcerts -in "$p12" -passin "pass:$pass" 2>/dev/null)"; then
    if ! cert="$(openssl pkcs12 -legacy -nokeys -clcerts -in "$p12" -passin "pass:$pass" 2>/dev/null)"; then
      if [[ -x /usr/bin/openssl ]]; then
        cert="$(/usr/bin/openssl pkcs12 -nokeys -clcerts -in "$p12" -passin "pass:$pass" 2>/dev/null)" || true
      fi
    fi
  fi

  if [[ -z "$cert" ]]; then
    echo "error: could not read $p12 (wrong password or invalid PKCS#12 file)" >&2
    return 1
  fi

  local cn
  cn="$(printf '%s\n' "$cert" \
    | openssl x509 -noout -subject -nameopt sep_multiline,utf8 2>/dev/null \
    | sed -n 's/^[[:space:]]*CN[[:space:]]*=[[:space:]]*//p' \
    | head -n 1)"

  if [[ -z "$cn" ]]; then
    echo "error: could not extract Common Name (CN) from $p12" >&2
    return 1
  fi
  printf '%s' "$cn"
}

env_escape() {
  local v="$1"
  if [[ "$v" != *"'"* ]]; then
    printf "'%s'" "$v"
    return
  fi
  v="${v//\\/\\\\}"
  v="${v//\"/\\\"}"
  v="${v//\$/\\\$}"
  v="${v//\`/\\\`}"
  printf '"%s"' "$v"
}

lines=()
add_env() {
  local key="$1"
  local val="$2"
  if [[ "$val" =~ ^[A-Za-z0-9_./+=:-]+$ ]]; then
    lines+=("${key}=${val}")
  else
    lines+=("${key}=$(env_escape "$val")")
  fi
}

if [[ "$prompt" == "true" ]]; then
  echo "Press Enter to skip any section you don't have ready yet." >&2
  echo "Tip: you can drag and drop files from Finder into the prompt." >&2
  echo "" >&2

  if [[ -z "$api_key" ]]; then
    echo "--- Shared: App Store Connect API Key (notarization + App Store upload) ---" >&2
    echo "  Create/download (.p8) & copy Issuer ID:" >&2
    echo "  https://appstoreconnect.apple.com/access/integrations/api" >&2
    echo "  (Team Keys -> + -> Developer or App Manager role -> Download AuthKey_XXXXXX.p8)" >&2
    api_key="$(ask "Path to AuthKey_XXXXXX.p8")"
  fi
  api_key="$(clean_path "$api_key")"
  if [[ -n "$api_key" ]]; then
    if [[ -z "$api_key_id" ]]; then
      base="$(basename "$api_key")"
      if [[ "$base" =~ ^AuthKey_([A-Za-z0-9]+)\.p8$ ]]; then
        api_key_id="${BASH_REMATCH[1]}"
        echo "Detected APPLE_API_KEY_ID=$api_key_id" >&2
      else
        api_key_id="$(ask "App Store Connect API Key ID")"
      fi
    fi
    if [[ -z "$api_issuer" ]]; then
      api_issuer="$(ask "App Store Connect API Issuer ID (UUID)")"
    fi
  fi

  if [[ -z "$dev_id_p12" ]]; then
    echo "" >&2
    echo "--- Mac Nightly: Developer ID Application certificate ---" >&2
    echo "  Create in Xcode (Settings -> Accounts -> Manage Certificates -> + -> Developer ID Application)" >&2
    echo "  or at: https://developer.apple.com/account/resources/certificates/add" >&2
    echo "  Then export cert + private key as .p12 from Keychain Access -> login -> My Certificates." >&2
    dev_id_p12="$(ask "Path to Developer ID Application .p12")"
  fi
  dev_id_p12="$(clean_path "$dev_id_p12")"
  if [[ -n "$dev_id_p12" && -z "$dev_id_pass" ]]; then
    dev_id_pass="$(ask_secret "Export password for Developer ID .p12")"
  fi

  if [[ -z "$dist_p12" ]]; then
    echo "" >&2
    echo "--- Mac App Store Release: Distribution + Installer certs + Profile ---" >&2
    echo "  Create 'Apple Distribution' and 'Mac Installer Distribution' certs:" >&2
    echo "  https://developer.apple.com/account/resources/certificates/add" >&2
    echo "  (Install both .cer files into Keychain Access, then export each with its private key as .p12)" >&2
    dist_p12="$(ask "Path to Apple Distribution .p12")"
  fi
  dist_p12="$(clean_path "$dist_p12")"
  if [[ -n "$dist_p12" && -z "$dist_pass" ]]; then
    dist_pass="$(ask_secret "Export password for Apple Distribution .p12")"
  fi

  if [[ -z "$installer_p12" ]]; then
    installer_p12="$(ask "Path to Mac Installer Distribution .p12")"
  fi
  installer_p12="$(clean_path "$installer_p12")"
  if [[ -n "$installer_p12" && -z "$installer_pass" ]]; then
    installer_pass="$(ask_secret "Export password for Mac Installer .p12")"
  fi

  if [[ -z "$profile" ]]; then
    echo "  Register App ID 'dev.reviewninja.mac' (if not already registered):" >&2
    echo "  https://developer.apple.com/account/resources/identifiers/add/bundleId" >&2
    echo "  Create & download a 'Mac App Store Connect' provisioning profile:" >&2
    echo "  https://developer.apple.com/account/resources/profiles/add" >&2
    profile="$(ask "Path to Mac App Store .provisionprofile")"
  fi
  profile="$(clean_path "$profile")"
fi

api_key="$(clean_path "$api_key")"
dev_id_p12="$(clean_path "$dev_id_p12")"
dist_p12="$(clean_path "$dist_p12")"
installer_p12="$(clean_path "$installer_p12")"
profile="$(clean_path "$profile")"

# Shared: App Store Connect API Key
if [[ -n "$api_key" ]]; then
  require_file "API key (.p8)" "$api_key"
  if [[ -z "$api_key_id" ]]; then
    base="$(basename "$api_key")"
    if [[ "$base" =~ ^AuthKey_([A-Za-z0-9]+)\.p8$ ]]; then
      api_key_id="${BASH_REMATCH[1]}"
    else
      echo "error: could not infer --api-key-id from filename '$base'; pass --api-key-id" >&2
      exit 1
    fi
  fi
  if [[ -z "$api_issuer" ]]; then
    echo "error: --api-issuer is required when --api-key is provided" >&2
    exit 1
  fi
  add_env "APPLE_API_KEY_BASE64" "$(encode_b64 "$api_key")"
  add_env "APPLE_API_KEY_ID" "$api_key_id"
  add_env "APPLE_API_ISSUER_ID" "$api_issuer"
fi

# Mac Nightly: Developer ID Application
if [[ -n "$dev_id_p12" ]]; then
  require_file "Developer ID .p12" "$dev_id_p12"
  if [[ -z "$dev_id_id" ]]; then
    dev_id_id="$(extract_p12_cn "$dev_id_p12" "$dev_id_pass")"
    echo "Detected APPLE_DEVELOPER_ID_IDENTITY=$dev_id_id" >&2
  fi
  add_env "APPLE_DEVELOPER_ID_CERT_P12_BASE64" "$(encode_b64 "$dev_id_p12")"
  add_env "APPLE_DEVELOPER_ID_CERT_PASSWORD" "$dev_id_pass"
  add_env "APPLE_DEVELOPER_ID_IDENTITY" "$dev_id_id"
fi

# Mac App Store: Apple Distribution
if [[ -n "$dist_p12" ]]; then
  require_file "Apple Distribution .p12" "$dist_p12"
  if [[ -z "$dist_id" ]]; then
    dist_id="$(extract_p12_cn "$dist_p12" "$dist_pass")"
    echo "Detected APPLE_DISTRIBUTION_IDENTITY=$dist_id" >&2
  fi
  add_env "APPLE_DISTRIBUTION_CERT_P12_BASE64" "$(encode_b64 "$dist_p12")"
  add_env "APPLE_DISTRIBUTION_CERT_PASSWORD" "$dist_pass"
  add_env "APPLE_DISTRIBUTION_IDENTITY" "$dist_id"
fi

# Mac App Store: Installer Distribution
if [[ -n "$installer_p12" ]]; then
  require_file "Mac Installer .p12" "$installer_p12"
  if [[ -z "$installer_id" ]]; then
    installer_id="$(extract_p12_cn "$installer_p12" "$installer_pass")"
    echo "Detected APPLE_INSTALLER_IDENTITY=$installer_id" >&2
  fi
  add_env "APPLE_INSTALLER_CERT_P12_BASE64" "$(encode_b64 "$installer_p12")"
  add_env "APPLE_INSTALLER_CERT_PASSWORD" "$installer_pass"
  add_env "APPLE_INSTALLER_IDENTITY" "$installer_id"
fi

# Mac App Store: Provisioning Profile
if [[ -n "$profile" ]]; then
  require_file "Provisioning profile" "$profile"
  add_env "APPLE_APPSTORE_PROVISIONING_PROFILE_BASE64" "$(encode_b64 "$profile")"
fi

if (( ${#lines[@]} == 0 )); then
  echo "No secrets generated (nothing provided)." >&2
  exit 0
fi

if [[ "$upload" == "true" ]]; then
  if ! command -v gh >/dev/null 2>&1; then
    echo "error: gh CLI not found; install it or use --out instead of --upload" >&2
    exit 1
  fi
  gh_args=(secret set -f -)
  if [[ -n "$repo" ]]; then
    gh_args+=(-R "$repo")
  fi
  printf '%s\n' "${lines[@]}" | gh "${gh_args[@]}"
  echo "" >&2
  echo "Uploaded ${#lines[@]} secrets to GitHub Actions." >&2
elif [[ -n "$out" ]]; then
  umask 077
  printf '%s\n' "${lines[@]}" > "$out"
  chmod 600 "$out"
  echo "" >&2
  echo "Wrote ${#lines[@]} secrets to $out (mode 600)." >&2
  echo "Upload to GitHub Actions with:" >&2
  echo "  gh secret set -f \"$out\"" >&2
  echo "Then delete the local file:" >&2
  echo "  rm -f \"$out\"" >&2
else
  printf '%s\n' "${lines[@]}"
fi
