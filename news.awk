# This Source Code Form is licensed MPL-2.0: http://mozilla.org/MPL/2.0

/^##?[[:space:]]/ {
  if (found) exit
  for (i = 2; i <= NF; i++) {
    if ($i !~ /^v?[0-9]/) continue
    version = $i
    sub(/:.*/, "", version)
    sub(/^v/, "", version)
    if (!tag) { print version; exit }
    if ("v" version != tag) exit
    found = 1
    break
  }
  if (!found && $1 == "##") exit
}
found { print }
