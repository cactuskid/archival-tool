#!/usr/bin/env bash
# GNU/Linux; requires GNU tar/coreutils/findutils, flock, and rsync for --move.
set -Eeuo pipefail
umask 077
usage(){ echo "Usage: $0 DIRECTORY [--move NAS_DIRECTORY]"; }
[[ $# == 1 || $# == 3 ]] || { usage; exit 2; }
move=''; if (( $# == 3 )); then [[ $2 == --move && -n $3 ]] || { usage; exit 2; }; move=$3; fi
[[ -d $1 && ! -L $1 ]] || { echo 'Expected a real directory' >&2; exit 2; }
src=$(realpath -e -- "$1"); [[ $src != / ]] || exit 2
parent=$(dirname -- "$src"); name=$(basename -- "$src")
[[ $name != *$'\n'* && $name != *$'\r'* && $name != *\\* ]] || { echo 'Unsupported directory name' >&2; exit 2; }
out="$parent/${name}_archive"; placeholder="$parent/${name}_ARCHIVED.txt"
# Lock is advisory: stop jobs and writes before invoking --move.
exec 9>"$parent/.${name}.archive.lock"; flock -n 9 || exit 1
[[ ! -e $out && ! -L $out && ! -e $placeholder && ! -L $placeholder ]] || { echo 'Archive or placeholder already exists' >&2; exit 1; }
mkdir -- "$out"; log="$out/archive.log"; archive="$out/$name.tar.gz"
logmsg(){ printf '%s %s\n' "$(date -Is)" "$*" | tee -a "$log"; }
trap 'rc=$?; if (( rc != 0 )); then printf "%s FAILED (exit %s); inspect retained files\n" "$(date -Is)" "$rc" >> "$log" 2>/dev/null || true; fi' EXIT
logmsg "Archiving $src on $(hostname) as $(id -un)"
# Reject nested mounts and special files: they cannot safely be treated as ordinary project data.
if find "$src" -type s -o -type b -o -type c -o -type p | grep -q .; then echo 'Special files present; aborting' >&2; exit 1; fi
# Detect nested mountpoints, including bind mounts, via findmnt.
while IFS= read -r target; do
  if [[ $target == "$src" || $target == "$src/"* ]]; then echo "Mountpoint inside source: $target" >&2; exit 1; fi
done < <(findmnt -rn -o TARGET --raw | while IFS= read -r t; do printf '%b\n' "$t"; done)
# Capture names, types, ownership, sizes, timestamps and link targets for change detection.
manifest(){ LC_ALL=C find "$src" -printf '%p\t%y\t%i\t%U\t%G\t%m\t%s\t%T@\t%C@\t%l\0' | LC_ALL=C sort -z | sha256sum | cut -d' ' -f1; }
before=$(manifest)
{
 printf 'PROJECT ARCHIVE\n===============\nOriginal path: %s\nHost: %s\nArchived at: %s\nArchived by: %s\n' "$src" "$(hostname)" "$(date -Is)" "$(id -un)"
 stat --printf='Directory owner: %U (%u)\nGroup: %G (%g)\nPermissions: %A (%a)\nCreation (birth) date: %w\nDirectory modified: %y\nDirectory metadata changed: %z\n' -- "$src"
 printf 'Regular files: %s\n' "$(find "$src" -type f -printf . | wc -c)"
 printf 'Directories (including root): %s\n' "$(find "$src" -type d -printf . | wc -c)"
 printf 'Symbolic links: %s\n' "$(find "$src" -type l -printf . | wc -c)"
 printf 'Apparent bytes: %s\n' "$(du -sb -- "$src" | cut -f1)"
 printf 'Latest modification (any entry): %s\n' "$(find "$src" -printf '%T@\n' | sort -n | tail -1 | xargs -I{} date -d '@{}' -Is)"
 printf '\nTop-level contents (escaped names):\n'; LC_ALL=C ls -lAb -- "$src"
 printf '\nRestore: inspect archive with tar -tzf, then extract into an empty directory using tar -xzf.\nBirth date may be unavailable; symlinks are stored, not followed.\n'
} > "$out/README.txt"
logmsg 'Creating compressed archive (preserving ACLs, xattrs and sparse files)'
tar --acls --xattrs --numeric-owner --sparse -czf "$archive" -C "$parent" -- "$name" 2>>"$log"
gzip -t -- "$archive"
tar --acls --xattrs -dzf "$archive" -C "$parent" >>"$log" 2>&1
[[ $(manifest) == "$before" ]] || { logmsg 'Source changed during archiving'; exit 1; }
(cd "$out"; md5sum -- "$name.tar.gz" README.txt > MD5SUMS; md5sum -c MD5SUMS) >>"$log" 2>&1
logmsg 'Local archive verified against source'
[[ -n $move ]] || { logmsg 'Local-only mode; original retained'; exit 0; }
# Restrict remote syntax to SSH host:path; shell-quote all remote path arguments.
remote=0; host=''; destbase=$move
if [[ $move == *:* ]]; then
 remote=1; host=${move%%:*}; destbase=${move#*:}
 [[ $host =~ ^[a-zA-Z0-9_][a-zA-Z0-9_.@-]*$ && $destbase == /* ]] || { logmsg 'Use host:/absolute/path for remote destinations'; exit 2; }
else
 destbase=$(realpath -e -- "$move"); [[ -d $destbase ]] || exit 2
 [[ $destbase != "$src" && $destbase != "$src/"* && $destbase != "$out" && $destbase != "$out/"* ]] || exit 2
fi
dest="${destbase%/}/${name}_archive"; location=$dest; (( ! remote )) || location="$host:$dest"
# Require a fresh destination, never overwrite a previous archive.
if (( remote )); then
 q=$(printf '%q' "$dest"); ssh "$host" "bash -c $(printf '%q' "mkdir -- $q")"
else mkdir -- "$dest"; fi
logmsg "Transferring to $location"
rsync -a --protect-args -- "$out/" "$location/" >>"$log" 2>&1
verify(){
 if (( remote )); then
  local cmd="cd -- $(printf '%q' "$dest") && md5sum -c MD5SUMS"
  ssh "$host" "bash -c $(printf '%q' "$cmd")"
 else (cd "$dest"; md5sum -c MD5SUMS); fi
}
# Verify destination against the LOCAL manifest, not just its copied manifest.
if (( remote )); then
 cmd="cd -- $(printf '%q' "$dest") && md5sum -c -"
 ssh "$host" "bash -c $(printf '%q' "$cmd")" < "$out/MD5SUMS" >>"$log" 2>&1
else (cd "$dest"; md5sum -c - < "$out/MD5SUMS") >>"$log" 2>&1; fi
verify >>"$log" 2>&1
[[ $(manifest) == "$before" ]] || { logmsg 'Source changed during transfer; refusing deletion'; exit 1; }
tar --acls --xattrs -dzf "$archive" -C "$parent" >>"$log" 2>&1
logmsg 'Destination MD5 verified; source rechecked'
# Write placeholder before deletion. If deletion fails, retain local archive and log.
( set -o noclobber; printf 'Archive location: %s\nOriginal directory: %s\nVerified at: %s\nArchive MD5: %s\nRestore: retrieve the archive and extract with tar -xzf in an empty directory.\n' "$location" "$src" "$(date -Is)" "$(md5sum -- "$archive" | cut -d' ' -f1)" > "$placeholder" )
logmsg 'Removing original directory after successful verification'
rm -rf --one-file-system -- "$src"
[[ ! -e $src && ! -L $src ]] || { logmsg 'Source removal incomplete'; exit 1; }
logmsg 'Original directory removed; placeholder created'
# Sync final log and verify it independently before removing local archive bundle.
logmsg 'Final log transfer; local archive bundle will be removed only if verified'
rsync -a --protect-args -- "$log" "$location/" >/dev/null
loghash=$(md5sum -- "$log" | cut -d' ' -f1)
if (( remote )); then
 cmd="cd -- $(printf '%q' "$dest") && md5sum -c -"
 printf '%s  archive.log\n' "$loghash" | ssh "$host" "bash -c $(printf '%q' "$cmd")"
else printf '%s  archive.log\n' "$loghash" | (cd "$dest"; md5sum -c -); fi
rm -rf --one-file-system -- "$out"
printf 'Archive moved and verified: %s\n' "$location"
