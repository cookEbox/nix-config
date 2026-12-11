#!/usr/bin/env bash
set -euo pipefail

# Private output files and predictable byte-oriented matching.
umask 077
export LC_ALL=C

usage() {
  cat <<'EOF'
Usage:
  concat [OPTIONS]
  concat [OUTPUT_DIR] [SCAN_ROOT]

Safely concatenate source/text files under SCAN_ROOT into one output file.

Default behaviour:
  * Uses `git ls-files -co --exclude-standard` inside Git repositories.
  * Respects .gitignore for untracked files.
  * Includes only an explicit allowlist of source/text file types.
  * Excludes build/cache/database/generated-output trees.
  * Excludes staticSite/, staticAssets/, minified JS/CSS and selected dependency lockfiles.
  * Retains flake.lock, cabal.project.freeze and stack.yaml.lock.
  * Excludes bulk blog/question/feed content by default.
  * Excludes filenames that look like credentials or private keys.
  * Skips files larger than 1 MiB by default.
  * Rejects symbolic links and files containing binary control bytes.
  * Writes privately and atomically; only recognised snapshots may be replaced.
  * Filename filtering is not a guarantee that included text contains no secrets.

Options:
  -s, --source DIR          Root directory to scan (default: .)
  -t, --target DIR          Output directory (default: .)
      --output-dir DIR      Alias for --target
  -o, --output NAME         Output filename (default: all_files_output.txt)
      --output-file NAME    Alias for --output
      --max-bytes N         Maximum input file size in bytes (default: 1048576)
      --include-sensitive   Disable filename-based secret filtering
      --include-static      Include staticSite/ and staticAssets/
      --include-content     Include bulk content/data trees (blogs, question CSVs, feed results)
      --no-git              Use find instead of Git (does not honour .gitignore)
  -v, --verbose             Report included and skipped candidate files
  -h, --help                Show this help and exit

Outputs:
  TARGET_DIR/OUTPUT

Examples:
  concat --source /path/to/project --target /tmp --output project.txt
  concat -s . -t /tmp -o all_files_output.txt
  concat -s . -t /tmp --max-bytes 2097152

Backwards-compatible positional usage:
  concat . /path/to/project
  concat /tmp .
EOF
}

if [ "$#" -eq 0 ]; then
  usage
  exit 0
fi

output_dir="."
base_dir="."
output_name="all_files_output.txt"
max_bytes=1048576
include_sensitive=0
include_static=0
include_content=0
use_git=1
verbose=0

while [ "$#" -gt 0 ]; do
  case "$1" in
    -h|--help)
      usage
      exit 0
      ;;

    -s|--source)
      if [ -z "${2:-}" ]; then
        echo "Error: --source requires a directory argument." >&2
        usage >&2
        exit 2
      fi
      base_dir="$2"
      shift 2
      ;;

    -t|--target|--output-dir)
      if [ -z "${2:-}" ]; then
        echo "Error: --target requires a directory argument." >&2
        usage >&2
        exit 2
      fi
      output_dir="$2"
      shift 2
      ;;

    -o|--output|--output-file)
      if [ -z "${2:-}" ]; then
        echo "Error: --output requires a filename argument." >&2
        usage >&2
        exit 2
      fi
      output_name="$2"
      shift 2
      ;;

    --max-bytes)
      if [ -z "${2:-}" ] || ! [[ "$2" =~ ^[0-9]+$ ]]; then
        echo "Error: --max-bytes requires a non-negative integer." >&2
        exit 2
      fi
      max_bytes="$2"
      shift 2
      ;;

    --include-sensitive)
      include_sensitive=1
      shift
      ;;

    --include-static)
      include_static=1
      shift
      ;;

    --include-content)
      include_content=1
      shift
      ;;

    -v|--verbose)
      verbose=1
      shift
      ;;

    --no-git)
      use_git=0
      shift
      ;;

    --)
      shift
      break
      ;;

    -*)
      echo "Error: unknown option: $1" >&2
      usage >&2
      exit 2
      ;;

    *)
      break
      ;;
  esac
done

# Backwards-compatible positional parsing:
#   concat [OUTPUT_DIR] [SCAN_ROOT]
if [ "$#" -gt 2 ]; then
  echo "Error: too many positional arguments." >&2
  usage >&2
  exit 2
fi

if [ "$#" -ge 1 ]; then
  output_dir="$1"
  shift
fi

if [ "$#" -ge 1 ]; then
  base_dir="$1"
  shift
fi

if [ ! -d "$base_dir" ]; then
  echo "Error: source directory does not exist or is not a directory: $base_dir" >&2
  exit 2
fi

# Normalise decimal input without shell-integer overflow or octal interpretation.
max_bytes="${max_bytes#"${max_bytes%%[!0]*}"}"
max_bytes="${max_bytes:-0}"

mkdir -p -- "$output_dir"
output_file="${output_dir%/}/${output_name}"
mkdir -p -- "$(dirname -- "$output_file")"
base_dir_abs="$(CDPATH= cd -- "$base_dir" && pwd -P)"
base_prefix="${base_dir_abs%/}/"
output_dir_abs="$(CDPATH= cd -- "$(dirname -- "$output_file")" && pwd -P)"
output_file_abs="${output_dir_abs%/}/${output_file##*/}"

separator='#####################################'
empty_snapshot='# concat snapshot (no included files)'

# Recognise both old and new snapshot headers, regardless of the filename.
# Keep the existing per-file header format for downstream tools.
is_snapshot_file() {
  local first second third fourth fifth

  {
    IFS= read -r -n 38 first || return 1
    [ "$first" = "$empty_snapshot" ] && return 0
    [ "$first" = "$separator" ] || return 1
    IFS= read -r -n 2 second || return 1
    [ "$second" = '#' ] || return 1
    IFS= read -r third || return 1
    case "$third" in '#         '?*) ;; *) return 1 ;; esac
    IFS= read -r -n 2 fourth || return 1
    [ "$fourth" = '#' ] || return 1
    IFS= read -r -n 38 fifth || return 1
    [ "$fifth" = "$separator" ]
  } < "$1"
}

check_output_destination() {
  if [ -L "$output_file_abs" ]; then
    printf 'Error: refusing symbolic-link output: %s\n' "$output_file_abs" >&2
    return 1
  fi

  if [ -e "$output_file_abs" ]; then
    if [ ! -f "$output_file_abs" ] || ! is_snapshot_file "$output_file_abs"; then
      printf 'Error: refusing to overwrite a non-snapshot file: %s\n' "$output_file_abs" >&2
      return 1
    fi
  fi
}

check_output_destination

# Stage both the candidate list and output in the destination filesystem.
# This makes enumeration failures visible and leaves an old snapshot intact
# until the replacement has been written successfully.
work_dir="$(mktemp -d "${output_dir_abs%/}/.concat.XXXXXXXX")"
cleanup() { rm -rf -- "$work_dir"; }
trap cleanup EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM
candidate_list="$work_dir/candidates"
temp_output="$work_dir/snapshot"
: > "$temp_output"

included=0
skipped_path=0
skipped_type=0
skipped_sensitive=0
skipped_size=0
skipped_binary=0
skipped_self=0
skipped_symlink=0
skipped_missing=0

# One list of directory patterns for both Git filtering and find pruning.
# Patterns may match a directory name or a sequence of path components.
excluded_trees=(
  '.git' '.hoogle' 'dist-newstyle' 'dist' '.stack-work'
  'result' 'result-*' '.direnv' '.cache' '.tmp' 'tmp' '.concat.*'
  'target' '.bloop' '.metals' '.bsp' '.scala-build' '.gradle' '.sbt'
  '.next' '.turbo' 'node_modules' 'coverage' '.nyc_output'
  '.parcel-cache' '.vite' '.svelte-kit'
  '.venv' 'venv' '__pycache__' '.mypy_cache' '.pytest_cache' '.ruff_cache' '.tox'
  '.idea' '.vscode' 'dbReal' 'dbReal.bak-*' 'static.out'
)

if [ "$include_static" -eq 0 ]; then
  excluded_trees+=('staticSite' 'staticAssets')
fi

if [ "$include_content" -eq 0 ]; then
  excluded_trees+=('config/backend/Blog' 'config/backend/questions' 'scripts/feed-results')
fi

is_excluded_path() {
  local rel="$1" pattern

  for pattern in "${excluded_trees[@]}"; do
    case "/$rel/" in */$pattern/*) return 0 ;; esac
  done

  if [ "$include_content" -eq 0 ]; then
    case "$rel" in
      config/backend/Chapter0.md|config/backend/test.html) return 0 ;;
    esac
  fi

  case "/$rel" in
    */node/node-packages.nix|*/node/node-env.nix) return 0 ;;
  esac

  return 1
}

is_generated_output() {
  case "$1" in
    all_files_output.txt|output.txt|ob-out.txt|ghcid-output.txt|\
    concat-output.txt|concat-*.txt|all_*_v[0-9]*.txt|funck_v[0-9]*.txt|\
    *.min.js|*.min.css|\
    package-lock.json|pnpm-lock.yaml|yarn.lock|Cargo.lock|Gemfile.lock|composer.lock)
      return 0
      ;;
  esac
  return 1
}

is_sensitive_name() {
  local rel="$1" lower="$2"
  [ "$include_sensitive" -eq 1 ] && return 1

  case "$lower" in
    .env|.env.*|*secret*|*password*|*passwd*|*apikey*|*api_key*|\
    *access_token*|*refresh_token*|*private_key*|*sessionkey*|*credential*|\
    sendgridkey|stripe_key|gptapikey|\
    id_rsa|id_dsa|id_ecdsa|id_ed25519|\
    *.pem|*.p12|*.pfx|*.key|*.tfvars|*.tfvars.json|*.tfstate|*.tfstate.*)
      return 0
      ;;
  esac

  # Preserve project-specific credential exclusions, including nested projects.
  case "/$rel" in
    */config/backend/smtp.json|\
    */config/backend/neo4j/password|*/config/backend/neo4j/user|\
    */config/backend/neo4j/host|*/config/backend/neo4j/port|\
    */config/backend/neo4j/database)
      return 0
      ;;
  esac
  return 1
}

is_allowed_text_type() {
  local name="$1" lower="$2"

  case "$name" in
    README|LICENSE|COPYING|NOTICE|Makefile|Makefile.*|Dockerfile|Dockerfile.*|\
    flake.lock|cabal.project|cabal.project.freeze|stack.yaml.lock|\
    .gitignore|.gitattributes|.gitmodules|.editorconfig|.envrc|\
    .ghci|.ghcid|.ormolu|.sbtopts|.jvmopts|.java-version|.scala-version|.tool-versions|\
    .vimrc|.gvimrc|.xinitrc|.xprofile|.Xresources|.Xdefaults|.bashrc|.zshrc)
      return 0
      ;;
  esac

  case "$lower" in
    *.hs|*.lhs|*.hs-boot|*.lhs-boot|*.hsc|*.chs|*.cabal|*.nix|*.fk|\
    *.scala|*.sbt|*.sc|*.properties|*.java|*.kt|*.kts|*.gradle|\
    *.lua|*.vim|*.el|*.desktop|*.service|*.socket|*.timer|*.rules|\
    *.rasi|*.kdl|*.network|*.netdev|*.mount|*.automount|\
    *.tf|*.tfvars|*.hcl|*.py|*.go|*.rs|*.c|*.h|*.cc|*.cpp|*.cxx|*.hpp|*.mk|\
    *.md|*.markdown|*.org|*.sh|*.bash|*.zsh|*.fish|\
    *.yaml|*.yml|*.json|*.csv|*.html|*.htm|*.css|*.scss|*.sass|*.less|\
    *.js|*.jsx|*.ts|*.tsx|*.mjs|*.cjs|*.toml|*.ini|*.conf|*.cfg|*.txt|\
    *.sql|*.gql|*.graphql|*.proto|*.agda|*.dhall|*.xml|*.xsd|*.xslt)
      return 0
      ;;
  esac
  return 1
}

is_text_file() {
  local path="$1"
  # Compare the entire file after removing disallowed ASCII control bytes.
  # Permit tabs, LF, form feed and CR. This is a binary heuristic, not an
  # encoding validator: a binary file without these bytes can still pass.
  tr -d '\000-\010\013\016-\037\177' < "$path" | cmp -s "$path" -
}

exceeds_size_limit() {
  local size="$1"
  [ "${#size}" -gt "${#max_bytes}" ] || {
    [ "${#size}" -eq "${#max_bytes}" ] && [[ "$size" > "$max_bytes" ]]
  }
}

emit_candidates_git() {
  git -C "$base_dir_abs" ls-files -co --exclude-standard --deduplicate -z
}

emit_candidates_find() {
  local pattern
  local -a prune
  prune=(-path "*/${excluded_trees[0]}")
  for pattern in "${excluded_trees[@]:1}"; do
    prune+=(-o -path "*/$pattern")
  done

  # Relative paths ensure ancestors of SCAN_ROOT do not trigger exclusions.
  (
    CDPATH= cd -- "$base_dir_abs"
    find . -type d \( "${prune[@]}" \) -prune -o \
      \( -type f -o -type l \) -print0
  )
}

report() {
  if [ "$verbose" -eq 1 ]; then
    printf '%s %q [%s]\n' "$1" "$2" "$3" >&2
  fi
}

process_candidate() {
  local candidate="$1"
  local filepath rel name lower size parent physical_parent display_path

  rel="${candidate#./}"
  filepath="$base_prefix$rel"
  name="${rel##*/}"

  if [ "$filepath" = "$output_file_abs" ] || [ "$filepath" -ef "$output_file_abs" ]; then
    skipped_self=$((skipped_self + 1))
    report SKIP "$rel" 'output file itself'
    return 0
  fi

  if is_excluded_path "$rel" || is_generated_output "$name"; then
    skipped_path=$((skipped_path + 1))
    report SKIP "$rel" 'excluded path or generated output'
    return 0
  fi

  if [ -L "$filepath" ]; then
    skipped_symlink=$((skipped_symlink + 1))
    report SKIP "$rel" 'symbolic link'
    return 0
  fi

  if [ ! -f "$filepath" ]; then
    skipped_missing=$((skipped_missing + 1))
    report SKIP "$rel" 'missing or non-regular file'
    return 0
  fi

  # Check ancestors as well: Git may enumerate a formerly tracked path whose
  # parent has since become a symlink. Reject even in-root symlink traversal.
  parent="${filepath%/*}"
  parent="${parent:-/}"
  physical_parent="$(CDPATH= cd -- "$parent" && pwd -P)"
  if [ "$physical_parent" != "$parent" ]; then
    skipped_symlink=$((skipped_symlink + 1))
    report SKIP "$rel" 'symbolic-link ancestor'
    return 0
  fi

  lower="$(printf '%s' "$name" | tr '[:upper:]' '[:lower:]')"
  if is_sensitive_name "$rel" "$lower"; then
    skipped_sensitive=$((skipped_sensitive + 1))
    report SKIP "$rel" 'sensitive filename'
    return 0
  fi

  if ! is_allowed_text_type "$name" "$lower"; then
    skipped_type=$((skipped_type + 1))
    report SKIP "$rel" 'unsupported file type'
    return 0
  fi

  size="$(wc -c < "$filepath")"
  size="${size//[[:space:]]/}"
  if exceeds_size_limit "$size"; then
    skipped_size=$((skipped_size + 1))
    report SKIP "$rel" 'over size limit'
    return 0
  fi

  if ! is_text_file "$filepath"; then
    skipped_binary=$((skipped_binary + 1))
    report SKIP "$rel" 'binary control bytes or read failure'
    return 0
  fi

  if is_snapshot_file "$filepath"; then
    skipped_path=$((skipped_path + 1))
    report SKIP "$rel" 'previous snapshot'
    return 0
  fi

  # Keep ordinary paths unchanged, but escape line breaks and tabs so a
  # filename cannot disrupt the snapshot's line-oriented header.
  display_path="$rel"
  case "$rel" in
    *$'\n'*|*$'\r'*|*$'\t'*) printf -v display_path '%q' "$rel" ;;
  esac

  {
    printf '%s\n' "$separator" '#'
    printf '#         %s\n' "$display_path"
    printf '%s\n' '#' "$separator"
    cat -- "$filepath"
    printf '\n\n'
  } >> "$temp_output"

  included=$((included + 1))
  report INCLUDE "$rel" 'source/text'
}

# Materialise the list first, so a failed Git/find command cannot silently
# produce a partial snapshot (as can happen with process substitution).
if [ "$use_git" -eq 1 ] && \
    [ "$(git -C "$base_dir_abs" rev-parse --is-inside-work-tree 2>/dev/null || true)" = true ]; then
  enumeration='git'
  emit_candidates_git > "$candidate_list"
else
  enumeration='find'
  emit_candidates_find > "$candidate_list"
fi

while IFS= read -r -d '' candidate; do
  process_candidate "$candidate"
done < "$candidate_list"

if [ "$included" -eq 0 ]; then
  printf '%s\n' "$empty_snapshot" > "$temp_output"
fi

# Recheck before publishing. This protects against accidental overwrite, not
# against adversarial concurrent modification of the source or destination.
check_output_destination
mv -f -- "$temp_output" "$output_file_abs"

printf 'Created: %s\n' "$output_file_abs" >&2
printf 'Enumeration: %s\n' "$enumeration" >&2
printf 'Static assets included: %s\n' "$([ "$include_static" -eq 1 ] && echo yes || echo no)" >&2
printf 'Bulk content included: %s\n' "$([ "$include_content" -eq 1 ] && echo yes || echo no)" >&2
printf 'Included files: %d\n' "$included" >&2
printf 'Skipped by path/output rule: %d\n' "$skipped_path" >&2
printf 'Skipped by type allowlist: %d\n' "$skipped_type" >&2
printf 'Skipped as sensitive: %d\n' "$skipped_sensitive" >&2
printf 'Skipped over size limit: %d\n' "$skipped_size" >&2
printf 'Skipped as binary: %d\n' "$skipped_binary" >&2
printf 'Skipped output file itself: %d\n' "$skipped_self" >&2
printf 'Skipped symbolic links/ancestors: %d\n' "$skipped_symlink" >&2
printf 'Skipped missing/non-regular files: %d\n' "$skipped_missing" >&2
