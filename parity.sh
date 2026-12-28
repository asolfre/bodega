#!/bin/sh
# Compares what Bodega.app lists (BODEGA_DUMP file) with brew CLI output. Usage: ./parity.sh <dump.tsv>
set -u
export HOMEBREW_NO_AUTO_UPDATE=1
T="${TMPDIR:-/tmp}"
UI="$1"
brew info --json=v2 --installed 2>/dev/null > "$T/installed.json"
casks_out="$(brew list --cask --versions 2>/dev/null)"
casks_ok=$?
# Full version field: several kegs can be installed at once (e.g. "librsvg 2.63.2 2.62.1").
{ brew list --formula --versions | sed 's/^\([^ ]*\) /formula	\1	/'
  if [ "$casks_ok" -eq 0 ]; then
    printf '%s\n' "$casks_out" | sed '/^$/d; s/^\([^ ]*\) /cask	\1	/'
  else
    python3 -c 'import json,sys;[print("\t".join(("cask",c["token"],str(c["installed"])))) for c in json.load(open(sys.argv[1]))["casks"] if c.get("installed")]' "$T/installed.json"
  fi; } | sort > "$T/cli.tsv"
cut -f1-3 "$UI" | sort > "$T/ui.tsv"
brew outdated -q | sed 's#.*/##' | sort > "$T/cli-out"
awk -F'\t' '$4!=""{print $2}' "$UI" | sort > "$T/ui-out"
echo "cli: $(wc -l < "$T/cli.tsv") packages, $(wc -l < "$T/cli-out") outdated"
echo "ui:  $(wc -l < "$T/ui.tsv") packages, $(wc -l < "$T/ui-out") outdated"
ok=0
diff "$T/cli.tsv" "$T/ui.tsv" && echo "LIST+VERSIONS MATCH" || ok=1
diff "$T/cli-out" "$T/ui-out" && echo "OUTDATED MATCH" || ok=1
# Active version of each formula with several kegs, from the opt link (independent of brew list).
P="$(brew --prefix)"
brew list --formula --versions | awk 'NF>2{print $1}' | while read -r n; do
  printf '%s\t%s\n' "$n" "$(basename "$(readlink "$P/opt/$n")")"
done | sort > "$T/cli-active"
awk -F'\t' '$1=="formula" && split($3,v," ")>1 {print $2"\t"$5}' "$UI" | sort > "$T/ui-active"
echo "multi-version formulae: $(wc -l < "$T/cli-active")"
diff "$T/cli-active" "$T/ui-active" && echo "ACTIVE VERSIONS MATCH" || ok=1
brew list --pinned | sort > "$T/cli-pinned"
awk -F'\t' '$6=="1"{print $2}' "$UI" | sort > "$T/ui-pinned"
echo "pinned: cli=[$(tr '\n' ' ' < "$T/cli-pinned")] ui=[$(tr '\n' ' ' < "$T/ui-pinned")]"
diff "$T/cli-pinned" "$T/ui-pinned" && echo "PINNED MATCH" || ok=1
# Untrusted: brew info --installed skips untrusted formulae; untrusted casks fail per-cask brew info (independent of receipts).
brew list --formula -1 | sort > "$T/all-f"
python3 -c 'import json,sys;[print(f["name"]) for f in json.load(open(sys.argv[1]))["formulae"]]' "$T/installed.json" | sort > "$T/loadable"
{ comm -23 "$T/all-f" "$T/loadable"
  if [ "$casks_ok" -ne 0 ]; then
    python3 -c 'import json,sys;[print(c["token"]) for c in json.load(open(sys.argv[1]))["casks"]]' "$T/installed.json" | while read -r c; do
      brew info --json=v2 --cask "$c" 2>&1 >/dev/null | grep -q "Refusing to load cask" && printf '%s\n' "$c"
    done
  fi; } | sort -u > "$T/cli-untrusted"
awk -F'\t' '$7=="1"{print $2}' "$UI" | sort > "$T/ui-untrusted"
echo "untrusted: cli=[$(tr '\n' ' ' < "$T/cli-untrusted")] ui=[$(tr '\n' ' ' < "$T/ui-untrusted")]"
diff "$T/cli-untrusted" "$T/ui-untrusted" && echo "UNTRUSTED MATCH" || ok=1
# "not needed" on a formula only if brew would autoremove it. Bodega may tag fewer: in a chain only the top
# one, and none from an untrusted tap. So this checks only that every tagged formula is in brew's list.
brew autoremove -n | grep -v '^==>' | sed 's#.*/##' | sort > "$T/cli-autoremove"
awk -F'\t' '$1=="formula" && $8=="1"{print $2}' "$UI" | sort > "$T/ui-notneeded"
echo "not needed: cli=[$(tr '\n' ' ' < "$T/cli-autoremove")] ui=[$(tr '\n' ' ' < "$T/ui-notneeded")]"
extra=$(comm -23 "$T/ui-notneeded" "$T/cli-autoremove")
[ -z "$extra" ] && echo "NOT NEEDED MATCH" || { echo "tagged, but brew keeps: $extra"; ok=1; }
exit $ok
