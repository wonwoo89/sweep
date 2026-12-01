#!/usr/bin/env bash
# One-time signing setup on the release machine. Creates, in the login keychain:
#   1. "Sweep Local Signing" self-signed code signing certificate. Builds signed with it keep the same
#      designated requirement, so Full Disk Access survives updates (ad-hoc builds change it every build).
#   2. "Sweep Update Signing Key" Ed25519 private key. Releases are signed with it and the app only
#      installs updates whose signature matches Resources/update-public-key.txt.
#
#   scripts/setup-signing.sh                 create whatever is missing, write a backup folder
#   scripts/setup-signing.sh --restore DIR   import both from a backup folder (new Mac)
#   scripts/setup-signing.sh --status        show what is set up
#
# Use ONE set of keys for every release. A new update key breaks auto-update for every installed copy.
set -euo pipefail

cd "$(dirname "$0")/.."
ROOT=$PWD
CERT_NAME="Sweep Local Signing"
KEY_SERVICE="Sweep Update Signing Key"
KEY_ACCOUNT="sweep"
PUBKEY_FILE="$ROOT/Resources/update-public-key.txt"
KEYCHAIN="${SWEEP_KEYCHAIN:-$HOME/Library/Keychains/login.keychain-db}" # override only for testing
OPENSSL=/usr/bin/openssl # LibreSSL: its PKCS#12 output imports into the macOS keychain (OpenSSL 3+ does not by default)

has_cert() { security find-identity -p codesigning "$KEYCHAIN" 2>/dev/null | grep -q "\"$CERT_NAME\""; }
has_key() { security find-generic-password -s "$KEY_SERVICE" -a "$KEY_ACCOUNT" "$KEYCHAIN" >/dev/null 2>&1; }
read_key() { security find-generic-password -s "$KEY_SERVICE" -a "$KEY_ACCOUNT" -w "$KEYCHAIN"; }
store_key() { # $1 = base64 private key; passed on stdin so it never shows up in `ps`
  printf 'add-generic-password -U -s "%s" -a "%s" -l "%s" -w %s "%s"\n' "$KEY_SERVICE" "$KEY_ACCOUNT" "$KEY_SERVICE" "$1" "$KEYCHAIN" | security -i >/dev/null
  has_key || { echo "error: could not store the update key in the keychain" >&2; exit 1; }
}
pubkey_of_stored_key() { read_key | swift scripts/update-sign.swift pubkey; }

status() {
  if has_cert; then echo "✓ code signing certificate: $CERT_NAME"; else echo "✗ code signing certificate: missing"; fi
  if has_key; then
    local pub; pub=$(pubkey_of_stored_key)
    echo "✓ update signing key: $pub"
    if [[ -f "$PUBKEY_FILE" ]]; then
      if [[ "$(tr -d '[:space:]' < "$PUBKEY_FILE")" == "$pub" ]]; then echo "✓ $PUBKEY_FILE matches"
      else echo "✗ $PUBKEY_FILE does NOT match the keychain key"; fi
    else
      echo "✗ $PUBKEY_FILE missing"
    fi
  else
    echo "✗ update signing key: missing"
  fi
}

import_p12() { # $1 = p12 path, $2 = password
  security import "$1" -k "$KEYCHAIN" -P "$2" -T /usr/bin/codesign >/dev/null
  has_cert || { echo "error: certificate import failed" >&2; exit 1; }
}

create() {
  local backup="$HOME/Desktop/sweep-signing-backup-$(date +%Y%m%d-%H%M%S)"
  local wrote=0
  umask 077

  # The repo already has a public key, so keys were created before (on this or another Mac).
  # Making new ones would change the app's identity and break updates; restore the originals instead.
  if [[ -f "$PUBKEY_FILE" ]] && { ! has_cert || ! has_key; }; then
    echo "error: this repo already has $PUBKEY_FILE, but the keychain is missing the certificate or the update key." >&2
    echo "       Restore both from your backup: scripts/setup-signing.sh --restore <backup dir>" >&2
    echo "       (New keys would make installed copies reject updates and lose Full Disk Access.)" >&2
    exit 1
  fi

  if has_cert; then
    echo "• certificate '$CERT_NAME' already exists, skipping"
  else
    echo "• creating code signing certificate '$CERT_NAME'"
    mkdir -p "$backup"
    local tmp; tmp=$(mktemp -d)
    cat > "$tmp/cert.cnf" <<EOF
[req]
distinguished_name=dn
x509_extensions=ext
prompt=no
[dn]
CN=$CERT_NAME
[ext]
basicConstraints=critical,CA:false
keyUsage=critical,digitalSignature
extendedKeyUsage=critical,codeSigning
EOF
    "$OPENSSL" req -x509 -newkey rsa:2048 -nodes -days 7300 -config "$tmp/cert.cnf" \
      -keyout "$tmp/key.pem" -out "$tmp/cert.pem" 2>/dev/null
    local pass; pass=$("$OPENSSL" rand -base64 24)
    "$OPENSSL" pkcs12 -export -inkey "$tmp/key.pem" -in "$tmp/cert.pem" -name "$CERT_NAME" \
      -out "$backup/$CERT_NAME.p12" -passout "pass:$pass"
    printf '%s\n' "$pass" > "$backup/p12-password.txt"
    rm -rf "$tmp"
    import_p12 "$backup/$CERT_NAME.p12" "$pass"
    wrote=1
  fi

  if has_key; then
    echo "• update signing key already exists, skipping"
  else
    echo "• creating update signing key"
    mkdir -p "$backup"
    local pair priv pub
    pair=$(swift scripts/update-sign.swift keygen)
    priv=$(sed -n 1p <<<"$pair"); pub=$(sed -n 2p <<<"$pair")
    store_key "$priv"
    printf '%s\n' "$priv" > "$backup/update-signing-key.txt"
    printf '%s\n' "$pub" > "$PUBKEY_FILE"
    echo "  wrote $PUBKEY_FILE (commit this file)"
    wrote=1
  fi

  if [[ $wrote == 1 ]]; then
    cat > "$backup/README.txt" <<EOF
Sweep signing backup ($(date +%Y-%m-%d))

$CERT_NAME.p12 + p12-password.txt   code signing certificate (keeps Full Disk Access across updates)
update-signing-key.txt              Ed25519 private key for release signatures

Store these in a password manager, then delete this folder.
Restore on another Mac:  scripts/setup-signing.sh --restore <this folder>
Losing the update key means installed copies can no longer auto-update.
EOF
    echo
    echo "Backup written to: $backup"
    echo "→ Save it to your password manager, then delete the folder."
  fi
  echo
  status
}

restore() {
  local dir="$1"
  [[ -d "$dir" ]] || { echo "error: $dir is not a folder" >&2; exit 1; }
  if [[ -f "$dir/$CERT_NAME.p12" ]]; then
    if has_cert; then echo "• certificate already present, skipping"
    else import_p12 "$dir/$CERT_NAME.p12" "$(tr -d '\n' < "$dir/p12-password.txt")"; echo "• certificate imported"; fi
  fi
  if [[ -f "$dir/update-signing-key.txt" ]]; then
    local priv pub
    priv=$(tr -d '[:space:]' < "$dir/update-signing-key.txt")
    pub=$(printf '%s' "$priv" | swift scripts/update-sign.swift pubkey)
    if [[ -f "$PUBKEY_FILE" && "$(tr -d '[:space:]' < "$PUBKEY_FILE")" != "$pub" ]]; then
      echo "error: this key does not match $PUBKEY_FILE; refusing to import" >&2
      exit 1
    fi
    store_key "$priv"
    [[ -f "$PUBKEY_FILE" ]] || printf '%s\n' "$pub" > "$PUBKEY_FILE"
    echo "• update signing key imported"
  fi
  echo
  status
}

case "${1:-}" in
  "") create ;;
  --restore) restore "${2:?usage: --restore DIR}" ;;
  --status) status ;;
  *) echo "usage: $0 [--restore DIR | --status]" >&2; exit 2 ;;
esac
