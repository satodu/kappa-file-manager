#!/usr/bin/env bash
# Uso: packaging/release.sh 1.1.2 "mensagem curta"
# Sobe versão, testa, commita, cria a tag, espera o tarball do GitHub ficar
# estável, fixa o sha256 e publica no AUR. Para se qualquer passo falhar.
set -euo pipefail

VER="${1:?uso: $0 <versão> <mensagem>}"
MSG="${2:?uso: $0 <versão> <mensagem>}"
[[ "$VER" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo "versão inválida: $VER" >&2; exit 1; }

cd "$(git rev-parse --show-toplevel)"
[[ -z "$(git status --porcelain)" ]] || { echo "árvore suja: commite ou guarde antes" >&2; exit 1; }
[[ "$(git branch --show-current)" == main ]] || { echo "rode na main" >&2; exit 1; }

OLD="$(sed -n 's/^version = "\(.*\)"/\1/p' Cargo.toml | head -1)"
URL="https://github.com/satodu/kappa-file-manager/archive/refs/tags/v$VER.tar.gz"
AUR_DIR="$(mktemp -d)"
trap 'rm -rf "$AUR_DIR"' EXIT

echo "== testes"
cargo test --quiet
cargo build --release --quiet
if qmllint qml/*.qml 2>&1 | grep -qi "^error"; then echo "qmllint com erro" >&2; exit 1; fi

echo "== versão $OLD -> $VER"
sed -i "0,/^version = \"$OLD\"/s//version = \"$VER\"/" Cargo.toml
sed -i "s/^pkgver=.*/pkgver=$VER/" packaging/aur/PKGBUILD
sed -i "s/$OLD/$VER/g" packaging/aur/.SRCINFO
sed -i "s/Version \*\*$OLD\*\*/Version **$VER**/" README.md
cargo build --release --quiet   # atualiza Cargo.lock

git add -A
git commit -q -m "Release $VER: $MSG"
git tag "v$VER"
git push origin main "v$VER"

echo "== esperando o tarball ficar estável"
prev=""; same=0
for _ in $(seq 1 40); do
  sleep 15
  cur="$(curl -fsSL "$URL" | sha256sum | cut -d' ' -f1)" || continue
  if [[ "$cur" == "$prev" ]]; then same=$((same+1)); else same=0; fi
  prev="$cur"
  [[ $same -ge 3 ]] && break
done
[[ $same -ge 3 ]] || { echo "tarball não estabilizou" >&2; exit 1; }
echo "sha256 $prev"

OLDSUM="$(sed -n "s/^sha256sums=('\(.*\)')/\1/p" packaging/aur/PKGBUILD)"
sed -i "s/$OLDSUM/$prev/" packaging/aur/PKGBUILD packaging/aur/.SRCINFO
git commit -qam "AUR: pin checksum for v$VER"
git push origin main

echo "== AUR"
git clone -q ssh://aur@aur.archlinux.org/kappa-file-manager.git "$AUR_DIR"
cp packaging/aur/PKGBUILD packaging/aur/.SRCINFO "$AUR_DIR"/
git -C "$AUR_DIR" add -A
git -C "$AUR_DIR" commit -q -m "Update to $VER"
git -C "$AUR_DIR" push origin HEAD:master
echo "pronto: v$VER publicada"
